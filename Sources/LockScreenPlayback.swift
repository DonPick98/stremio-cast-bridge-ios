import Foundation
import ActivityKit
import MediaPlayer
import UIKit
import AVFAudio
import MobileVLCKit

/// Finite UIKit assertion. Expiration always ends the assertion immediately;
/// cancellation work may finish asynchronously without risking a watchdog kill.
@MainActor final class CastBackgroundLease {
    private var identifier:UIBackgroundTaskIdentifier = .invalid
    private var expired=false
    var valid:Bool {identifier != .invalid}
    init(name:String,onExpiration:@escaping @MainActor ()->Void = {}) {
        let id=UIApplication.shared.beginBackgroundTask(withName:name) { [weak self] in
            guard let self else{return}
            self.expired=true;self.end()
            PlaybackDiagnostics.record(.app,["phase":"background_work_expired","kind":name])
            onExpiration()
        }
        if expired {if id != .invalid {UIApplication.shared.endBackgroundTask(id)}}
        else {identifier=id}
    }
    func end() {
        let id=identifier;identifier = .invalid
        if id != .invalid {UIApplication.shared.endBackgroundTask(id)}
    }
}

/// One audio session/helper for all local producers and caption workers.
/// Owners are reference-counted by identity so a replaced engine cannot stop
/// the background support already acquired by its successor.
@MainActor final class CastAudioSession {
    static let shared = CastAudioSession()
    private var owners = Set<String>()
    private var helper:VLCMediaPlayer?
    private var interrupted = false
    private var transitionTask:CastBackgroundLease?
    private var transitionExpired=false
    private var observers:[NSObjectProtocol] = []
    var isPlaying:Bool { helper?.isPlaying == true }
    private var needsLocalAudio:Bool { owners.contains { $0 != "now_playing" } }
    private init() {
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification,UIApplication.didEnterBackgroundNotification,UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else{return}
                    if name == UIApplication.didBecomeActiveNotification {self.transitionExpired=false}
                    if self.needsLocalAudio {self.beginTransition()}
                    self.activate(cause:"lifecycle")
                }
            })
        }
        observers.append(center.addObserver(forName:AVAudioSession.interruptionNotification,object:nil,queue:.main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            Task { @MainActor in
                guard let self else { return }
                self.interrupted = type == AVAudioSession.InterruptionType.began.rawValue
                PlaybackDiagnostics.record(.app,["phase":"audio_interruption","code":String(type),"status":String(options),"tracks":String(self.owners.count)])
                if !self.interrupted { self.activate(cause:"interruption_end") }
            }
        })
        for name in [AVAudioSession.routeChangeNotification,AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
                let reset = note.name == AVAudioSession.mediaServicesWereResetNotification
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
                Task { @MainActor in
                    guard let self else { return }
                    PlaybackDiagnostics.record(.app,["phase":reset ? "audio_reset":"audio_route","code":String(reason)])
                    if reset { self.helper?.stop(); self.helper = nil; self.interrupted = false }
                    self.activate(cause:reset ? "reset":"route")
                }
            })
        }
    }
    func acquire(_ owner:String) {
        let inserted = owners.insert(owner).inserted
        if needsLocalAudio && (inserted || !isPlaying) { beginTransition() }
        if inserted || (needsLocalAudio && !isPlaying) { activate(cause:"acquire") }
    }
    func release(_ owner:String) {
        guard owners.remove(owner) != nil else {return}
        if !owners.isEmpty {
            if !needsLocalAudio {
                helper?.stop(); helper=nil
                endTransition(); transitionExpired=false
            }
            if owner == "now_playing" {activate(cause:"release")}
            return
        }
        endTransition();transitionExpired=false
        helper?.stop(); helper = nil
        do { try AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
        catch { PlaybackDiagnostics.record(.error,PlaybackDiagnostics.errorFields(error,phase:"audio_deactivate")) }
        PlaybackDiagnostics.record(.app,["phase":"audio_idle"])
    }
    private func beginTransition() {
        guard transitionTask == nil,!transitionExpired else{return}
        transitionTask=CastBackgroundLease(name:"Cast service transition") { [weak self] in
            guard let self else{return}
            self.transitionExpired=true;self.endTransition()
            PlaybackDiagnostics.record(.app,["phase":"background_lease_expired"])
        }
        PlaybackDiagnostics.record(.app,["phase":"background_lease","result":transitionTask?.valid == true ? "acquired":"unavailable"])
    }
    private func endTransition() {
        transitionTask?.end();transitionTask=nil
    }
    private func activate(cause:String) {
        guard !owners.isEmpty, !interrupted else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // Apple's Now Playing eligibility requires a non-mixable session.
            // Preparation-only workers keep mixing; the media card owns this
            // choice independently of which engine currently supplies bytes.
            let options:AVAudioSession.CategoryOptions=owners.contains("now_playing") ? []:[.mixWithOthers]
            if session.category != .playback || session.mode != .moviePlayback || session.categoryOptions != options {
                try session.setCategory(.playback,mode:.moviePlayback,options:options)
            }
            try session.setActive(true)
            // A direct receiver owns playback. Publishing Now Playing alone
            // does not require decoding an endless local audio stream.
            guard needsLocalAudio else { return }
            if helper == nil {
                let player = VLCMediaPlayer(options:["--demux=rawaud"])
                player.media = VLCMedia(path:"/dev/zero"); helper = player
            }
            if !isPlaying { helper?.play() }
            PlaybackDiagnostics.shared.changed("audio_session",event:.app,["phase":"audio_active","kind":cause,"tracks":String(owners.count),"mode":session.categoryOptions.contains(.mixWithOthers) ? "mixed":"primary"])
        } catch { PlaybackDiagnostics.record(.error,PlaybackDiagnostics.errorFields(error,phase:"audio_activate")) }
    }
}

/// The system media card provides the draggable Lock Screen/Control Center
/// scrubber alongside the interactive remote.
@MainActor final class LockScreenPlayback {
    private var appliedSeekStep=PlaybackPreferences.seekStep()
    var handler: ((String) async -> Bool)?
    private(set) var active = false
    private var observers: [NSObjectProtocol] = []
    private var targets: [(MPRemoteCommand,Any)] = []
    private var seekTask: Task<Void,Never>?
    private var artwork: MPMediaItemArtwork?
    private var publishPolicy=SystemMediaPublishPolicy()
    private let panel=CastPlaybackPanel()
    init() {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand,"play")
        bind(center.pauseCommand,"pause")
        bind(center.togglePlayPauseCommand,"toggle")
        bind(center.stopCommand,"stop")
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value:PlaybackPreferences.seekStep())]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value:PlaybackPreferences.seekStep())]
        bind(center.skipBackwardCommand,"back")
        bind(center.skipForwardCommand,"forward")
        let seek = center.changePlaybackPositionCommand
        let token = seek.addTarget { [weak self] event in
            guard let value = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime, value.isFinite, value >= 0 else { return .commandFailed }
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.seekTask?.cancel()
                self.seekTask = Task {
                    try? await Task.sleep(nanoseconds:250_000_000)
                    guard !Task.isCancelled else { return }
                    _ = await self.handler?("seek:\(value)")
                }
            }
            return .success
        }
        targets.append((seek,token))
        for command in [center.nextTrackCommand,center.previousTrackCommand,center.changePlaybackRateCommand,center.changeRepeatModeCommand,center.changeShuffleModeCommand] { command.isEnabled = false }
        if let icon = UIImage(systemName:"play.tv.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:128,weight:.regular)) {
            artwork = MPMediaItemArtwork(boundsSize:icon.size) { _ in icon }
        }
        for name in [UIApplication.willResignActiveNotification,UIApplication.didEnterBackgroundNotification,UIApplication.didBecomeActiveNotification,AVAudioSession.interruptionNotification,AVAudioSession.routeChangeNotification,AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in Task { @MainActor in
                self?.publishPolicy.reset();self?.updateBackground()
            } })
        }
        clear()
    }
    private func bind(_ command:MPRemoteCommand,_ action:String) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                _ = await self.handler?(action)
            }
            return .success
        }
        targets.append((command,target))
    }
    func update(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,local:Bool) {
        active = true
        // Activate the eligible audio session before publishing metadata.
        updateBackground()
        let step=PlaybackPreferences.seekStep()
        if step != appliedSeekStep {
            appliedSeekStep=step
            let jump=NSNumber(value:step)
            MPRemoteCommandCenter.shared().skipBackwardCommand.preferredIntervals=[jump]
            MPRemoteCommandCenter.shared().skipForwardCommand.preferredIntervals=[jump]
        }
        let position=max(0,position.isFinite ? position:0)
        let duration=max(0,duration.isFinite ? duration:0)
        panel.publish(title:title,device:device,position:position,duration:duration,playing:playing,loading:loading,step:Int(step))
        guard publishPolicy.accept(title:title,device:device,position:position,duration:duration,playing:playing,loading:loading,local:local,step:step,foreground:UIApplication.shared.applicationState == .active,now:Date()) else{return}
        var info: [String:Any] = [
            MPMediaItemPropertyTitle:title,
            MPMediaItemPropertyArtist:device,
            MPNowPlayingInfoPropertyMediaType:MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream:false,
            MPNowPlayingInfoPropertyElapsedPlaybackTime:max(0,position.isFinite ? position : 0),
            MPNowPlayingInfoPropertyPlaybackRate:playing && !loading ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate:1.0
        ]
        if duration.isFinite && duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        PlaybackDiagnostics.shared.changed("now_playing",event:.app,["phase":"now_playing_publish","local":String(local),"mode":AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers) ? "mixed":"primary"])
        for (command,_) in targets { command.isEnabled = true }
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = duration.isFinite && duration > 0
    }
    func refreshNextUpdate(){publishPolicy.reset()}
    func clear(reason:String = "clear") {
        PlaybackDiagnostics.record(.app,["phase":"now_playing_clear","kind":reason])
        // Initialization in a background intent must not dismiss a live TV session.
        if active {panel.end()}
        active = false;publishPolicy.reset(); seekTask?.cancel(); seekTask = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        for (command,_) in targets { command.isEnabled = false }
        CastAudioSession.shared.release("now_playing")
    }
    private func updateBackground() {
        guard active else { CastAudioSession.shared.release("now_playing"); return }
        CastAudioSession.shared.acquire("now_playing")
    }
}


/// Interactive surface for receivers that run independently of iOS.
/// The system animates the clock without a per-second activity update.
@MainActor private final class CastPlaybackPanel {
    typealias State=CastActivityAttributes.ContentState
    private var current:Activity<CastActivityAttributes>?
    private var last:State?
    private var dismissed=false
    private var publishing:Task<Void,Never>?
    func publish(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,step:Int) {
        guard #available(iOS 17.0,*) else{return}
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if current != nil || !Activity<CastActivityAttributes>.activities.isEmpty {end()}
            dismissed=false
            return
        }
        guard !dismissed else{return}
        let now=Date()
        let status=(loading ? "Caricamento" : (playing ? "In riproduzione" : "In pausa"))+" · "+device
        let state=State(status:status,playing:playing && !loading,position:position,duration:duration,
                        updatedAt:now,title:title,skipSeconds:step)
        let content=ActivityContent(state:state,staleDate:now.addingTimeInterval(loading ? 60 : max(1800,duration-position+60)))
        if current == nil {current=Activity<CastActivityAttributes>.activities.first}
        guard let activity=current else {
            guard UIApplication.shared.applicationState == .active else{return}
            do {
                current=try Activity.request(attributes:CastActivityAttributes(title:title),content:content,pushType:nil)
                last=state
            } catch {
                dismissed=true
                PlaybackDiagnostics.record(.app,["phase":"controls_panel_unavailable","code":String((error as NSError).code)])
            }
            return
        }
        if activity.activityState == .dismissed || activity.activityState == .ended {
            current=nil;dismissed=true;return
        }
        if let old=last,old.title==state.title,old.status==state.status,old.playing==state.playing,
           old.duration==duration,old.skipSeconds==step {
            let elapsed=now.timeIntervalSince(old.updatedAt)
            let expected=old.position+(old.playing ? max(0,elapsed):0)
            if abs(position-expected)<2 && (!state.playing || elapsed<120) {return}
        }
        last=state
        let prior=publishing
        publishing=Task {
            await prior?.value
            guard !Task.isCancelled else{return}
            await activity.update(content)
        }
    }
    func end() {
        publishing?.cancel();publishing=nil;last=nil;current=nil;dismissed=false
        LegacyPlaybackActivities.retire()
    }
}

/// End only Cast Bridge playback activities.
@MainActor enum LegacyPlaybackActivities {
    static func retire() {
        for activity in Activity<CastActivityAttributes>.activities {
            Task {
                if #available(iOS 16.2,*) {await activity.end(nil,dismissalPolicy:.immediate)}
                else {await activity.end(dismissalPolicy:.immediate)}
            }
        }
    }
}

