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
        QAReceiverProbes.schedule()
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
    private var wantsPlay=true,forcedFreeze=false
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
        monitor=QAAVMonitor();frames=0;lastEmitted = -1;forcedFreeze=false;holdPlayback=false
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
        if let ids=status.activeTrackIDs,!ids.isEmpty{checkText(ids)}
        if current==1 && QALab.fallbackRequested {
            holdPlayback=true
        } else if QALab.mode=="exhausted" {holdPlayback=true}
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
            p.seek(to:CMTime(seconds:seek,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self,weak p] ready in
                Task{ @MainActor in
                    guard let self,let p,self.player === p else{return}
                    if !ready { QALab.event("seekError",seek,self.seq);return }
                    if self.wantsPlay {p.play()}
                }
            }
        } else if wantsPlay {p.play()}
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
        if forcedFreeze {
            // Held receiver reports PLAYING but its *fresh* clock is stopped.
            s.playerState = .playing;signal();return
        }
        var sample=false
        let t=p.currentTime()
        if t.isNumeric,t.seconds.isFinite,t.seconds>=0,item.status == .readyToPlay {s.streamPosition=t.seconds}
        if output.hasNewPixelBuffer(forItemTime:t),
           let frame=output.copyPixelBuffer(forItemTime:t,itemTimeForDisplay:nil),
           CVPixelBufferGetWidth(frame)>0 && CVPixelBufferGetHeight(frame)>0 {
            frames+=1
            if lastEmitted<0 || abs(s.streamPosition-lastEmitted)>=0.5 {
                QALab.event("frame",s.streamPosition,seq,frames)
                lastEmitted=s.streamPosition;sample=true
            }
        }
        if !wantsPlay {s.playerState = .paused}
        else if p.timeControlStatus == .playing && frames>0 {s.playerState = .playing}
        else {s.playerState = .buffering}
        if QALab.mode=="frozen",seq==1,frames>=4,s.streamPosition>=9.112 {
            p.pause();s.streamPosition=9.112;forcedFreeze=true;s.playerState = .playing
            QALab.event("frozen",s.streamPosition,seq,frames)
        }
        let current=seq
        signal()
        if sample,seq==current,let c=listener,c.hasLoaded,c.playing {
            let audio=(c.selectedAudio=="vlc_1")
            let expected=QALab.hevc ? "vlc_5":"vlc_12"
            let text=c.selectedSubtitle==expected || (c.selectedSubtitle=="embedded" && c.hasExtractedCaption)
            let flags=(audio ? 1:0)+(text ? 2:0)+(QAAVMonitor.audioEnabled(item) ? 4:0)
            QALab.event("senderClock",c.position,seq,flags)
        }
    }
    func pause()->QARequest {
        wantsPlay=false;player?.pause();QALab.event("pause",approximateStreamPosition(),seq)
        return QARequest()
    }
    func play()->QARequest {
        wantsPlay=true;if !forcedFreeze {player?.play()}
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
                let recovery=QALab.mode=="frozen"
                let anchor:Double
                if recovery && current>=2 {
                    guard let offset=QALab.lastAnchor,offset<=9.112 else{QALab.event("badText",0,current);return}
                    anchor=offset
                } else{anchor=0}
                let at=recovery ? 9.112-anchor:80.981
                let marker=recovery ? "CBQA ITA 03":"CBQA ITA 08"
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

// Receiver diagnostics run in the same foreground simulator process but NEVER
// stand in for app acceptance. Their clocks, bytes and outcomes are separate.
@MainActor private enum QAReceiverProbes {
    @MainActor private final class SeekState {var ready=false;var failed=false}
    private static var started=false
    static func schedule(){
        guard QALab.mode=="probes",!started else{return}
        started=true
        Task { @MainActor in
            for _ in 0..<100 {
                if UIApplication.shared.applicationState == .active {break}
                try? await Task.sleep(nanoseconds:100_000_000)
            }
            guard UIApplication.shared.applicationState == .active else{QALab.event("faultError");return}
            for seq in 1...6 {
                await probe(seq)
                try? await Task.sleep(nanoseconds:250_000_000)
            }
            QALab.event("probeComplete")
        }
    }
    private static func probe(_ seq:Int) async {
        let path:URL
        switch seq {
        case 1:path=QALab.root.appendingPathComponent("qa-ab/full.mp4")
        case 2:path=QALab.root.appendingPathComponent("qa-ab/reopen.mp4")
        case 3:path=QALab.root.appendingPathComponent("qa-ab/ranges.mp4")
        case 4:
            guard let file=Bundle.main.url(forResource:"qa-ab",withExtension:"mp4") else{QALab.event("faultError");return}
            path=file
        case 5:path=QALab.root.appendingPathComponent("video/meterAuto/ita.m3u8")
        case 6:path=QALab.root.appendingPathComponent("video/meterQuick/ita.m3u8")
        default:QALab.event("denied");return
        }
        let seek=seq>=5 ? 80.981 : 0
        QALab.event("probeBegin",seek,seq)
        let item=AVPlayerItem(url:path)
        let output=AVPlayerItemVideoOutput(pixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        item.add(output)
        let p=AVPlayer(playerItem:item)
        p.isMuted=true
        if seq==6 {p.automaticallyWaitsToMinimizeStalling=false}
        let monitor=QAAVMonitor()
        let state=SeekState();state.ready=(seek==0)
        defer{p.pause();p.replaceCurrentItem(with:nil)}
        if seek>0 {
            p.seek(to:CMTime(seconds:seek,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak p] ready in
                Task{ @MainActor in
                    guard let p,p.currentItem != nil else{return}
                    if !ready { state.failed=true;QALab.event("seekError",seek,seq);return }
                    state.ready=true
                    if seq==6 {p.playImmediately(atRate:1.0)} else {p.play()}
                }
            }
        } else {p.play()}
        let deadline=ProcessInfo.processInfo.systemUptime+(seq>=5 ? 30:14)
        var first:Double?,last:Double = -1
        var result=0
        while ProcessInfo.processInfo.systemUptime<deadline {
            try? await Task.sleep(nanoseconds:125_000_000)
            monitor.sample(p,item,seq)
            if item.status == .failed || p.status == .failed {result=2;break}
            if state.failed {result=3;break}
            guard state.ready else{continue}
            let t=p.currentTime()
            if t.isNumeric,t.seconds.isFinite,t.seconds>=0,item.status == .readyToPlay,
               output.hasNewPixelBuffer(forItemTime:t),
               let frame=output.copyPixelBuffer(forItemTime:t,itemTimeForDisplay:nil),
               CVPixelBufferGetWidth(frame)>0 && CVPixelBufferGetHeight(frame)>0 {
                guard abs(t.seconds-seek)<=1.5 || first != nil else{result=3;break}
                if first==nil {first=t.seconds}
                if last<0 || t.seconds-last>=0.35 {
                    last=t.seconds
                    QALab.event("probeFrame",last,seq,QAAVMonitor.audioEnabled(item) ? 1:0)
                }
                if let first,last>=first+1.5,p.timeControlStatus == .playing {result=1;break}
            }
        }
        QALab.event("probeEnd",last,seq,result)
    }
}
