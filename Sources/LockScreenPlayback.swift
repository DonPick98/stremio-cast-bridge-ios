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
    private var activationRetry:Task<Void,Never>?
    private var retryCount=0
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
                    if name == UIApplication.didBecomeActiveNotification {
                        self.transitionExpired=false
                        self.cancelActivationRetry()
                    }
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
                self.cancelActivationRetry()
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
                    if reset { self.cancelActivationRetry(); self.helper?.stop(); self.helper = nil; self.interrupted = false }
                    self.activate(cause:reset ? "reset":"route")
                }
            })
        }
    }
    func acquire(_ owner:String) {
        let inserted = owners.insert(owner).inserted
        if needsLocalAudio && (inserted || !isPlaying) { beginTransition() }
        if inserted && owner=="now_playing" {cancelActivationRetry()}
        if activationRetry == nil && (inserted || (needsLocalAudio && !isPlaying && retryCount==0)) { activate(cause:"acquire") }
    }
    func release(_ owner:String) {
        guard owners.remove(owner) != nil else {return}
        if owners.isEmpty || owner=="now_playing" {cancelActivationRetry()}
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
    private func cancelActivationRetry() {
        activationRetry?.cancel();activationRetry=nil;retryCount=0
    }
    private func retryIfTemporarilyUnavailable(_ error:NSError) {
        // !pla can be transient across lock / audio interruptions. Avoid a
        // tight acquire loop or keeping a dead session alive indefinitely.
        let delays:[UInt64]=[500_000_000,1_500_000_000,3_000_000_000,6_000_000_000]
        guard error.domain==NSOSStatusErrorDomain,error.code==561015905,
              activationRetry==nil,retryCount<delays.count,!interrupted,!owners.isEmpty else{return}
        let delay=delays[retryCount];retryCount+=1
        activationRetry=Task { [weak self] in
            do {try await Task.sleep(nanoseconds:delay)} catch {return}
            guard !Task.isCancelled,let self else{return}
            self.activationRetry=nil
            self.activate(cause:"bounded_retry")
        }
    }
    private func activate(cause:String) {
        guard !owners.isEmpty, !interrupted else { return }
        if cause=="route",activationRetry != nil {return}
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
            cancelActivationRetry()
            // A direct receiver owns playback. Publishing Now Playing alone
            // does not require decoding an endless local audio stream.
            guard needsLocalAudio else { return }
            if helper == nil {
                let player = VLCMediaPlayer(options:["--demux=rawaud"])
                player.media = VLCMedia(path:"/dev/zero"); helper = player
            }
            if !isPlaying { helper?.play() }
            PlaybackDiagnostics.shared.changed("audio_session",event:.app,["phase":"audio_active","kind":cause,"tracks":String(owners.count),"mode":session.categoryOptions.contains(.mixWithOthers) ? "mixed":"primary"])
        } catch {
            PlaybackDiagnostics.record(.error,PlaybackDiagnostics.errorFields(error,phase:"audio_activate"))
            retryIfTemporarilyUnavailable(error as NSError)
        }
    }
}

@MainActor protocol CastPlaybackPanelPresenting: AnyObject {
    var onUnavailable:(()->Void)? {get set}
    /// True only when an interactive activity is actually available, including
    /// when its current content was fresh enough to skip an IPC update.
    func publish(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,step:Int) -> Bool
    func end()
    func setClassicDelivery(_ delivery:String?, canSeek:Bool)
}
extension CastPlaybackPanelPresenting {
    func setClassicDelivery(_ delivery:String?, canSeek:Bool) {}
}

/// Prefer the interactive Cast remote. Keep Apple's media card as the sole
/// fallback on iOS 16, permission denial, dismissal, or a failed/background
/// start. Neither presentation owns the local HTTP producer or caption workers.
@MainActor final class LockScreenPlayback {
    private var appliedSeekStep=PlaybackPreferences.seekStep()
    var handler: ((String) async -> Bool)?
    private(set) var active = false
    private var observers: [NSObjectProtocol] = []
    private var targets: [(MPRemoteCommand,Any)] = []
    private var seekTask: Task<Void,Never>?
    private var artwork: MPMediaItemArtwork?
    private var publishPolicy=SystemMediaPublishPolicy()
    private let panel: any CastPlaybackPanelPresenting
    private var usesSystemPlayer = false
    private var latest:(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,local:Bool,at:TimeInterval,delivery:String?,canSeek:Bool)?
    init(panel: (any CastPlaybackPanelPresenting)? = nil) {
        self.panel = panel ?? CastPlaybackPanel()
        self.panel.onUnavailable={ [weak self] in self?.refreshPresentation() }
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
                guard let self, self.usesSystemPlayer else { return }
                self.seekTask?.cancel()
                self.seekTask = Task {
                    try? await Task.sleep(nanoseconds:250_000_000)
                    guard !Task.isCancelled,self.usesSystemPlayer else { return }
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
                self?.publishPolicy.reset()
                if name == UIApplication.didBecomeActiveNotification {self?.refreshPresentation()}
                else {self?.updateBackground()}
            } })
        }
        clear()
    }
    private func bind(_ command:MPRemoteCommand,_ action:String) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.usesSystemPlayer else { return }
                _ = await self.handler?(action)
            }
            return .success
        }
        targets.append((command,target))
    }
    private func refreshPresentation() {
        guard active,let value=latest else{return}
        let elapsed=value.playing && !value.loading ? max(0,ProcessInfo.processInfo.systemUptime-value.at):0
        let position=value.position+elapsed
        update(title:value.title,device:value.device,position:value.duration>0 ? min(value.duration,position):position,
               duration:value.duration,playing:value.playing,loading:value.loading,local:value.local,classicDelivery:value.delivery,classicCanSeek:value.canSeek)
    }
    func update(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,local:Bool,classicDelivery:String?=nil,classicCanSeek:Bool=false) {
        active = true
        let step=PlaybackPreferences.seekStep()
        let position=max(0,position.isFinite ? position:0)
        let duration=max(0,duration.isFinite ? duration:0)
        latest=(title,device,position,duration,playing,loading,local,ProcessInfo.processInfo.systemUptime,classicDelivery,classicCanSeek)
        panel.setClassicDelivery(classicDelivery,canSeek:classicCanSeek)
        if panel.publish(title:title,device:device,position:position,duration:duration,playing:playing,loading:loading,step:Int(step)) {
            if usesSystemPlayer { clearSystemPlayer(reason:"cast_panel") }
            PlaybackDiagnostics.shared.changed("controls_surface",event:.app,["phase":"controls_surface","mode":"panel"])
            return
        }
        // Requesting an activity is a foreground operation. If playback
        // started in background, keep system controls until a panel exists.
        usesSystemPlayer = true
        updateBackground()
        PlaybackDiagnostics.shared.changed("controls_surface",event:.app,["phase":"controls_surface","mode":"system"])
        if step != appliedSeekStep {
            appliedSeekStep=step
            let jump=NSNumber(value:step)
            MPRemoteCommandCenter.shared().skipBackwardCommand.preferredIntervals=[jump]
            MPRemoteCommandCenter.shared().skipForwardCommand.preferredIntervals=[jump]
        }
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
        // Initialization in a background intent must not dismiss a live TV session.
        let wasActive=active
        active = false;latest=nil
        if wasActive {panel.end()}
        clearSystemPlayer(reason:reason)
    }
    private func clearSystemPlayer(reason:String) {
        usesSystemPlayer = false
        publishPolicy.reset(); seekTask?.cancel(); seekTask = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        for (command,_) in targets { command.isEnabled = false }
        // Release only the non-mixing media-card claim. A remux, a local
        // server, and a caption extractor retain their independent leases.
        CastAudioSession.shared.release("now_playing")
        PlaybackDiagnostics.record(.app,["phase":"now_playing_clear","kind":reason])
    }
    private func updateBackground() {
        guard active,usesSystemPlayer else { return }
        CastAudioSession.shared.acquire("now_playing")
    }
}


/// Interactive surface for receivers that run independently of iOS.
/// The system animates the clock without a per-second activity update.
@MainActor private final class CastPlaybackPanel: CastPlaybackPanelPresenting {
    typealias State=CastActivityAttributes.ContentState
    var onUnavailable:(()->Void)?
    private var current:Activity<CastActivityAttributes>?
    private var observation:Task<Void,Never>?
    private var last:State?
    private var dismissed=false
    private var publishing:Task<Void,Never>?
    private var classicDelivery:String?
    private var classicCanSeek=false
    func setClassicDelivery(_ delivery:String?,canSeek:Bool) {
        classicDelivery=delivery;classicCanSeek=canSeek
    }
    private func observe(_ activity:Activity<CastActivityAttributes>) {
        observation?.cancel()
        observation=Task { [weak self] in
            let updates=activity.activityStateUpdates
            // It can end between request() and this task's first turn.
            if activity.activityState == .ended || activity.activityState == .dismissed {
                if !Task.isCancelled {self?.lost(activity.id)}
                return
            }
            for await state in updates {
                guard !Task.isCancelled,self?.current?.id==activity.id else{return}
                if state == .ended || state == .dismissed {self?.lost(activity.id);return}
            }
        }
    }
    private func lost(_ id:String) {
        guard current?.id==id else{return}
        observation?.cancel();observation=nil
        publishing?.cancel();publishing=nil
        current=nil;last=nil;dismissed=true
        onUnavailable?()
    }
    func publish(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,step:Int) -> Bool {
        guard #available(iOS 17.0,*) else{return false}
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if current != nil || !Activity<CastActivityAttributes>.activities.isEmpty {end()}
            dismissed=false
            return false
        }
        guard !dismissed else{return false}
        let now=Date()
        let status=(loading ? "Caricamento" : (playing ? "In riproduzione" : "In pausa"))+" · "+device
        let state=State(status:status,playing:playing && !loading,position:position,duration:duration,
                        updatedAt:now,title:title,skipSeconds:step,classicDelivery:classicDelivery,classicCanSeek:classicCanSeek)
        let content=ActivityContent(state:state,staleDate:now.addingTimeInterval(loading ? 60 : max(1800,duration-position+60)))
        if current == nil {
            current=Activity<CastActivityAttributes>.activities.first {
                !LegacyPlaybackActivities.isRetiring($0.id) && ($0.activityState == .active || $0.activityState == .stale)
            }
            if let current { observe(current);LegacyPlaybackActivities.retire(except:current.id) }
        }
        guard let activity=current else {
            guard UIApplication.shared.applicationState == .active else{return false}
            do {
                let created=try Activity.request(attributes:CastActivityAttributes(title:title),content:content,pushType:nil)
                current=created
                observe(created)
                last=state
                return created.activityState == .active || created.activityState == .stale
            } catch {
                dismissed=true
                PlaybackDiagnostics.record(.app,["phase":"controls_panel_unavailable","code":String((error as NSError).code)])
                return false
            }
        }
        if activity.activityState == .dismissed || activity.activityState == .ended {
            observation?.cancel();observation=nil;publishing?.cancel();publishing=nil
            current=nil;dismissed=true;return false
        }
        guard activity.activityState == .active || activity.activityState == .stale else {return false}
        if let old=last,old.title==state.title,old.status==state.status,old.playing==state.playing,
           old.duration==duration,old.skipSeconds==step,old.classicDelivery==state.classicDelivery,old.classicCanSeek==state.classicCanSeek {
            let elapsed=now.timeIntervalSince(old.updatedAt)
            let expected=old.position+(old.playing ? max(0,elapsed):0)
            if activity.activityState == .active,abs(position-expected)<2 && (!state.playing || elapsed<120) {return true}
        }
        last=state
        let prior=publishing
        publishing=Task {
            await prior?.value
            guard !Task.isCancelled else{return}
            await activity.update(content)
        }
        return true
    }
    func end() {
        observation?.cancel();observation=nil
        publishing?.cancel();publishing=nil;last=nil;current=nil;dismissed=false
        LegacyPlaybackActivities.retire()
    }
}

/// End only Cast Bridge playback activities.
@MainActor enum LegacyPlaybackActivities {
    // Ending is asynchronous. A source change must not adopt a panel still
    // listed by ActivityKit but already scheduled for immediate retirement.
    private static var retiring = Set<String>()
    static func isRetiring(_ id:String) -> Bool {retiring.contains(id)}
    static func retire(except keptID:String? = nil) {
        for activity in Activity<CastActivityAttributes>.activities {
            guard activity.id != keptID,retiring.insert(activity.id).inserted else {continue}
            Task {
                defer { retiring.remove(activity.id) }
                if #available(iOS 16.2,*) {await activity.end(nil,dismissalPolicy:.immediate)}
                else {await activity.end(dismissalPolicy:.immediate)}
            }
        }
    }
}

