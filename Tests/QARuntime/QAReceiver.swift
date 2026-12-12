// Receiver transport only. This is not a Chromecast or the Google network stack.
// All GCK builder objects, AVPlayer decode and app-side state handling are real.
#if !targetEnvironment(simulator) || !CAST_RUNTIME_TESTING
#error("Simulator-only QA transport")
#endif
import Foundation
import AVFoundation
import GoogleCast
import QuartzCore
import UIKit

@MainActor protocol QARequestDelegate:AnyObject {}
@MainActor protocol QASessionManagerListener:AnyObject {}
@MainActor protocol QARemoteMediaClientListener:AnyObject {}

@MainActor final class QARequest:NSObject {
    static var next=0
    let requestID:Int
    weak var delegate:CastController?
    private var cancelled=false
    override init() {
        QARequest.next += 1
        requestID=QARequest.next
        super.init()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds:60_000_000)
            guard let self,!self.cancelled else{return}
            self.delegate?.requestDidComplete(self)
        }
    }
    func cancel(){cancelled=true}
}
@MainActor final class QADevice:NSObject {
    let modelName=QALab.legacy ? "Chromecast":"Google TV Streamer"
    let ipAddress="127.0.0.1"
    let friendlyName:String?="QA • Simulatore"
}
@MainActor class QASession:NSObject {}
@MainActor final class QACastSession:QASession {
    let device=QADevice()
    let remoteMediaClient:QARemoteMediaClient?=QARemoteMediaClient()
    private(set) var currentDeviceVolume:Float=0.25
    private(set) var currentDeviceMuted=false
    func setDeviceVolume(_ value:Float){currentDeviceVolume=value}
    func setDeviceMuted(_ value:Bool){currentDeviceMuted=value}
    func add(_ channel:GCKCastChannel){QALab.event("denied")}
    func remove(_ channel:GCKCastChannel){}
}
@MainActor final class QASessionManager:NSObject {
    enum Phase { case connected,connecting }
    let connectionState:Phase = .connected
    let currentCastSession:QACastSession?=QACastSession()
    func hasConnectedCastSession()->Bool {currentCastSession != nil}
    func add(_ controller:CastController){}
    func startSession(with device:QADevice)->Bool {false}
}
@MainActor final class QACastContext:NSObject {
    static let singleton=QACastContext()
    static func sharedInstance()->QACastContext{
        return singleton
    }
    let sessionManager=QASessionManager()
    func presentDefaultExpandedMediaControls(){QALab.event("unsupportedDirect")}
}
@MainActor final class QAMediaStatus:NSObject {
    enum State:Int {case unknown=0,idle,playing,paused,buffering,loading}
    enum Reason:Int {case none=0,finished,cancelled,interrupted,error}
    var mediaSessionID=0
    var mediaInformation:GCKMediaInformation?
    var streamPosition:Double=0
    var playerState:State = .buffering
    var idleReason:Reason = .none
    var activeTrackIDs:[NSNumber]?
}
@MainActor final class QARemoteMediaClient:NSObject {
    private weak var listener:CastController?
    private(set) var mediaStatus:QAMediaStatus?
    private var monitor=QAAVMonitor()
    private var player:AVPlayer?
    private var frameOutput:AVPlayerItemVideoOutput?
    private var ticking:Task<Void,Never>?
    private var seq=0,frames=0
    private var wantsPlay=true
    private var observedReady=false,issuedPlay=false
    private var holdPlayback=false
    private var startAt=0.0,startedAt=0.0,lastEmitted:Double = -1
    private var attached=false
    func add(_ controller:CastController){
        listener=controller
        if !attached {
            attached=true
            let nc=NotificationCenter.default
            nc.addObserver(self,selector:#selector(background),name:UIApplication.didEnterBackgroundNotification,object:nil)
            nc.addObserver(self,selector:#selector(foreground),name:UIApplication.didBecomeActiveNotification,object:nil)
        }
    }
    @objc private func background(){ QALab.event("background",approximateStreamPosition(),seq) }
    @objc private func foreground(){ QALab.event("foreground",approximateStreamPosition(),seq) }
    func remove(_ controller:CastController){if listener===controller {listener=nil}}
    private func signal(){listener?.remoteMediaClient(self,didUpdate:mediaStatus)}
    func requestStatus(){
        Task{ [weak self] in
            await Task.yield()
            guard let self,self.mediaStatus != nil else{return}
            self.signal()
        }
    }
    func approximateStreamPosition()->Double{mediaStatus?.streamPosition ?? 0}
    func setTextTrackStyle(_ style:GCKMediaTextTrackStyle?){}
    func loadMedia(with value:GCKMediaLoadRequestData)->QARequest {
        let reply=QARequest()
        ticking?.cancel();player?.pause();player=nil;frameOutput=nil
        seq+=1;let current=seq
        monitor=QAAVMonitor();frames=0;lastEmitted = -1;observedReady=false;issuedPlay=false;holdPlayback=false
        let status=QAMediaStatus()
        status.mediaInformation=value.mediaInformation
        status.mediaSessionID=current
        status.activeTrackIDs=value.activeTrackIDs
        wantsPlay=(value.autoplay as NSNumber?)?.boolValue ?? false
        startAt=value.startTime.isFinite && value.startTime>=0 && value.startTime<132 ? value.startTime:0
        status.streamPosition=startAt
        startedAt=ProcessInfo.processInfo.systemUptime
        mediaStatus=status
        guard let target=value.mediaInformation?.contentURL,target.scheme=="http",target.host=="127.0.0.1" else{
            QALab.event("denied",0,current);reject();return reply
        }
        let remote=target.port==QALab.root.port
        let isHLS=((value.mediaInformation?.contentType as String?)?.lowercased().contains("mpegurl") ?? false) || target.pathExtension=="m3u8"
        QALab.event(remote ? "remoteLoad":isHLS ? "localHLS":"localCopy",startAt,current,wantsPlay ? 1:0)
        if let c=listener {
            let state=c.selectedSubtitle=="none" ? 0:
                (c.selectedSubtitle=="vlc_5" || (c.selectedSubtitle=="embedded" && c.hasExtractedCaption)) ? 1:2
            let audio=(c.selectedAudio=="vlc_1" ? 4:0)
            QALab.event("loadChoice",startAt,current,state+audio)
        } else {QALab.event("loadChoice",startAt,current,3)}
        if let ids=status.activeTrackIDs,!ids.isEmpty{checkText(ids)}
        if current==1 && QALab.fallbackRequested {
            holdPlayback=true
        } else if QALab.family=="exhausted" {holdPlayback=true}
        else {decode(target,seek:startAt)}
        ticking=Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:125_000_000)
                guard !Task.isCancelled,let self,self.seq==current else{return}
                self.tick()
            }
        }
        return reply
    }
    private func decode(_ url:URL,seek:Double) {
        let item=AVPlayerItem(url:url)
        let output=AVPlayerItemVideoOutput(pixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        item.add(output);frameOutput=output
        let p=AVPlayer(playerItem:item)
        p.isMuted=true
        self.player=p
        if seek>0 {
            QALab.event("avSeek",seek,seq)
            p.seek(to:CMTime(seconds:seek,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self,weak p] ready in
                Task{ @MainActor in
                    guard let self,let p,self.player === p else{return}
                    if !ready { QALab.event("seekError",seek,self.seq);return }
                    QALab.event("avSeekOK",seek,self.seq)
                    if self.wantsPlay {
                        p.play()
                        self.issuedPlay=true;QALab.event("avPlayIssued",seek,self.seq)
                    }
                }
            }
        } else if wantsPlay {p.play();issuedPlay=true;QALab.event("avPlayIssued",0,seq)}
    }
    private func reject(){
        guard let s=mediaStatus,s.playerState != .idle else{return}
        s.playerState = .idle;s.idleReason = .error
        QALab.event("receiverError",s.streamPosition,seq)
        signal()
    }
    private func tick(){
        guard let s=mediaStatus,s.playerState != .idle else{return}
        let elapsed=ProcessInfo.processInfo.systemUptime-startedAt
        if holdPlayback {
            if elapsed >= (seq==1 ? 16.0:2.5) { reject() }
            else {s.playerState = .buffering;signal()}
            return
        }
        guard let p=player,let item=p.currentItem,let output=frameOutput else{reject();return}
        monitor.sample(p,item,seq)
        if item.status == .failed {
            QALab.event("decodeFailure",s.streamPosition,seq)
            reject();return
        }
        if !observedReady,item.status == .readyToPlay {observedReady=true;QALab.event("itemReady",0,seq)}
        var sample=false
        let t=p.currentTime()
        if t.isNumeric,t.seconds.isFinite,t.seconds>=0,item.status == .readyToPlay {s.streamPosition=t.seconds}
        if output.hasNewPixelBuffer(forItemTime:t),
           let frame=output.copyPixelBuffer(forItemTime:t,itemTimeForDisplay:nil),
           CVPixelBufferGetWidth(frame)>0 && CVPixelBufferGetHeight(frame)>0 {
            frames+=1
            if frames==1 {QALab.event("pixel",t.isNumeric && t.seconds.isFinite ? max(-1,t.seconds) : -1,seq)}
            // Do not call a pre-roll sample a playing frame. This observes playback, not controller state.
            if t.isNumeric,t.seconds.isFinite,t.seconds>=0,item.status == .readyToPlay,
               issuedPlay,p.timeControlStatus == .playing,wantsPlay,
               lastEmitted<0 || abs(s.streamPosition-lastEmitted)>=0.5 {
                QALab.event("frame",s.streamPosition,seq,frames)
                lastEmitted=s.streamPosition;sample=true
            }
        }
        if !wantsPlay {s.playerState = .paused}
        else if p.timeControlStatus == .playing && frames>0 {s.playerState = .playing}
        else {s.playerState = .buffering}
        let current=seq
        signal()
        if sample,seq==current,let c=listener,c.hasLoaded,c.playing {
            let audio=(c.selectedAudio=="vlc_1")
            let expected=QALab.hevc ? "vlc_5":"vlc_12"
            let text=c.selectedSubtitle==expected || (c.selectedSubtitle=="embedded" && c.hasExtractedCaption)
            let flags=(audio ? 1:0)+(text ? 2:0)+(QAAVMonitor.audioEnabled(item) ? 4:0)
            if QALab.mutedText && c.selectedSubtitle != "none" {QALab.event("offViolation",0,seq)}
            QALab.event("senderClock",c.position,seq,flags)
        }
    }
    func pause()->QARequest {
        wantsPlay=false;player?.pause();QALab.event("pause",approximateStreamPosition(),seq)
        return QARequest()
    }
    func play()->QARequest {
        wantsPlay=true;player?.play()
        QALab.event("play",approximateStreamPosition(),seq)
        return QARequest()
    }
    func stop()->QARequest {
        ticking?.cancel();player?.pause();mediaStatus?.playerState = .idle;mediaStatus?.idleReason = .cancelled
        QALab.event("stop",approximateStreamPosition(),seq)
        requestStatus()
        return QARequest()
    }
    func seek(with options:GCKMediaSeekOptions)->QARequest {
        let target=max(0,min(131,options.interval))
        player?.seek(to:CMTime(seconds:target,preferredTimescale:600))
        QALab.event("seek",target,seq)
        return QARequest()
    }
    func setActiveTrackIDs(_ ids:[NSNumber])->QARequest {
        mediaStatus?.activeTrackIDs=ids
        QALab.event("edit",approximateStreamPosition(),seq,ids.count)
        checkText(ids)
        return QARequest()
    }
    private static func spansResume(_ vtt:String,marker:String,at:Double)->Bool {
        func time(_ field:String)->Double? {
            let atoms=field.split(separator:":").compactMap{Double($0)}
            guard atoms.count==2 || atoms.count==3 else{return nil}
            return atoms.reduce(0){$0*60+$1}
        }
        let lines=vtt.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        for (i,line) in lines.enumerated() where line.contains(marker) && i>0 {
            let interval=lines[i-1].components(separatedBy:" --> ")
            if interval.count==2,let a=time(interval[0]),let b=time(String(interval[1].prefix(while:{$0 != " "}))),
               a<=at,at<b{return true}
        }
        return false
    }
    private func checkText(_ ids:[NSNumber]){
        if QALab.mutedText && !ids.isEmpty {QALab.event("offViolation",0,seq)}
        guard let i=ids.first?.intValue,let track=mediaStatus?.mediaInformation?.mediaTracks?.first(where:{$0.identifier==i}),
              let ref=track.contentIdentifier as String?,let url=URL(string:ref),url.host=="127.0.0.1",url.scheme=="http" else {
            if !ids.isEmpty{QALab.event("badText",0,seq)}
            return
        }
        let current=seq
        Task{ [weak self] in
            do {
                let (d,r)=try await QALab.http.data(from:url)
                guard let self,self.seq==current,self.mediaStatus?.activeTrackIDs?.first?.intValue==i else{return}
                let text=String(decoding:d,as:UTF8.self)
                let at=80.981,marker="CBQA ITA 08"
                let valid=(r as? HTTPURLResponse)?.statusCode==200 && text.hasPrefix("WEBVTT") &&
                    Self.spansResume(text,marker:marker,at:at) && !text.contains("CBQA ENG") && !text.contains("CBQA FRA")
                QALab.event(valid ? "vtt":"badText",self.approximateStreamPosition(),current,d.count)
            } catch {
                guard let self,self.seq==current,self.mediaStatus?.activeTrackIDs?.first?.intValue==i else{return}
                QALab.event("badText",0,current)
            }
        }
    }
}

// Non-controlling instrumentation: no AVPlayer state is changed by the observer.
@MainActor private final class QAAVMonitor {
    private var lastTime:Double = -1
    private var lastCode:Int = -1
    private var failed=false
    static func audioEnabled(_ item:AVPlayerItem)->Bool {
        item.tracks.contains{$0.isEnabled && $0.assetTrack?.mediaType == .audio}
    }
    func sample(_ player:AVPlayer,_ item:AVPlayerItem,_ load:Int){
        let now=ProcessInfo.processInfo.systemUptime
        let status=item.status == .failed ? 2:item.status == .readyToPlay ? 1:0
        let control=player.timeControlStatus == .playing ? 2:player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? 1:0
        let why=player.reasonForWaitingToPlay
        let reason=why == nil ? 0:why == .toMinimizeStalls ? 1:why == .evaluatingBufferingRate ? 2:why == .noItemToPlay ? 3:9
        let code=status*100+control*10+reason
        if code != lastCode || now-lastTime>=1 {
            lastTime=now;lastCode=code
            let time=player.currentTime().seconds
            var ahead=0.0
            if time.isFinite {
                for value in item.loadedTimeRanges {
                    let r=value.timeRangeValue
                    let end=r.start.seconds+r.duration.seconds
                    if r.start.seconds<=time+0.12,end.isFinite {ahead=max(ahead,end-time)}
                }
            }
            QALab.event("avWait",min(999,ahead),load,code)
        }
        guard !failed,item.status == .failed || player.status == .failed else{return}
        failed=true
        var issue=(item.error ?? player.error) as NSError?
        for depth in 0..<3 {
            guard let error=issue else{break}
            let name:String
            switch error.domain {
            case "AVFoundationErrorDomain":name="avFoundation"
            case "NSOSStatusErrorDomain":name="avOSStatus"
            case "CoreMediaErrorDomain":name="avCoreMedia"
            case "NSURLErrorDomain":name="avNetwork"
            default:name="avOther"
            }
            QALab.event(name,Double(depth),load,Int(Int32(clamping:error.code)))
            issue=error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let n=item.errorLog()?.events.last?.errorStatusCode {
            QALab.event("avLastError",0,load,Int(Int32(clamping:n)))
        }
    }
}
