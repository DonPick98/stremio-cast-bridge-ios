import Foundation
import CryptoKit

struct RemoteCaptionKey:Hashable,Sendable {
    static let reserved=71001...71006
    let identity:String
    let delay:Double
    let scale:Double
    func registered(_ id:Int?,urls:[Int:URL],loaded:[Int:URL])->Int? {
        guard let id,Self.reserved.contains(id),let url=urls[id],url==loaded[id] else{return nil}
        return id
    }
}

/// A new RD LOAD with no playing movie, including recovery. Reserve text
/// URLs up front; do not mark a
/// text track active until a complete document is bound to the same movie.
struct RemoteTextStartup {
    // Choosing where video plays is never consent to a full-file text scan.
    // An interrupted attempt is not a failure; a known issue, by contrast,
    // must keep its original disclosure and retry policy.
    enum StartMode { case existing, prepare, keepOff, unavailable }
    static func startMode(hasLoaded:Bool,embedded:Bool,independent:Bool,
                          knownIssue:Bool,slotsDisabled:Bool) -> StartMode {
        guard !hasLoaded,embedded,!independent else{return .existing}
        if knownIssue {return .keepOff}
        return slotsDisabled ? .unavailable:.prepare
    }
    struct Context:Equatable {
        let source:UUID, stream:UUID, choice:UUID
        let session:ObjectIdentifier
        let manifest:URL
        let audio:String, subtitle:String
    }
    enum Decision {case wait, discard, activate}
    let context:Context
    private(set) var receiverID:Int?
    // Text eligible for remote delivery is broader than the subset we can
    // index without walking the movie. MP4 mov_text needs explicit opt-in.
    static func remoteText(_ media:RDPreparedMedia,key:String)->Bool {
        key.hasPrefix("vlc_") && media.subtitles.contains{$0.key==key && $0.isRemoteText}
    }
    static func indexCandidate(_ media:RDPreparedMedia,key:String) -> Bool {
        guard key.hasPrefix("vlc_"),media.directContentType=="video/x-matroska",
              let track=media.subtitles.first(where:{$0.key==key}) else{return false}
        // The VLC label is a hint, not proof of container or completeness.
        let codec=track.codec.lowercased().trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
        return ["subt","subrip","utf8","srt","ssa","ass"].contains(codec)
    }
    static func registered(slots:[Int:URL],loaded:[Int:URL]) -> Bool {
        !slots.isEmpty && slots.allSatisfy{RemoteCaptionKey.reserved.contains($0.key) && loaded[$0.key]==$0.value}
    }
    mutating func decision(current:Context?,sessionID:Int?,ownsMedia:Bool,ready:Bool,
                           busy:Bool,trackAlreadyActive:Bool) -> Decision {
        guard current==context,!trackAlreadyActive else{return .discard}
        guard ready,ownsMedia,let sessionID,sessionID>0 else{return .wait}
        if let receiverID,receiverID != sessionID {return .discard}
        receiverID=sessionID
        return busy ? .wait:.activate
    }
}

enum PlaybackResume {
    static func validated(_ value:Double,duration:Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        guard duration.isFinite, duration > 0 else { return value }
        // An out-of-range or completed resume must restart, never clamp to
        // the final second and generate an unplayably short replacement stream.
        guard value < max(0,duration-min(10,duration*0.02)) else { return 0 }
        return value
    }
}

enum PlaybackReadiness {
    static func progressed(actual:Double,start:Double,paused:Bool) -> Bool {
        paused || (actual.isFinite && start.isFinite && actual >= start+0.25)
    }
}

/// A network LOAD may surface PLAYING after its timer cleared loadPending.
/// Retain only the outstanding request's identity and last *raw* receiver clock.
/// A proposed fallback, an estimate or a delayed ACK is not progress.
struct NetworkLoadWitness {
    let source:UUID, stream:UUID, choice:UUID
    let client:ObjectIdentifier, session:ObjectIdentifier?, peer:String?
    let previous:Int?, start:Double, remote:URL?, downloadID:String?
    private let sent:ContinuousClock.Instant
    private(set) var receiver:Int?, floor:Double
    private var ready:(raw:Double,playing:Bool)?
    private(set) var expired=false
    var acknowledged=false

    init(source:UUID,stream:UUID,choice:UUID,client:AnyObject,session:AnyObject?,peer:String?,
         previous:Int?,start:Double,remote:URL?,downloadID:String?,now:ContinuousClock.Instant = .now) {
        self.source=source;self.stream=stream;self.choice=choice
        self.client=ObjectIdentifier(client);self.session=session.map(ObjectIdentifier.init)
        self.peer=peer;self.previous=previous;self.start=start;self.remote=remote
        floor=start;sent=now;self.downloadID=downloadID
    }
    mutating func expire() {expired=true}
    // Some receivers legitimately reuse an ID. Only reject reversion once
    // this LOAD has actually announced a different session.
    func ownsPending(id:Int,raw:Double,playing:Bool)->Bool {
        guard let receiver else{return true}
        return id==receiver && ready?.raw==raw && ready?.playing==playing
    }
    mutating func sample(id:Int,raw:Double,estimate:Double,playing:Bool,requestedPause:Bool,paused:Bool=false,
                         now:ContinuousClock.Instant = .now)->Bool {
        guard id>0,id != previous,receiver==nil || receiver==id,
              start.isFinite,start>=0,raw.isFinite,raw>=0,now>=sent,
              raw-start<=Double(sent.duration(to:now).components.seconds)+3 else{return false}
        let known=receiver != nil
        receiver=id
        guard expired,known else {
            ready=(playing || paused) ? (raw,playing):nil
            floor=max(floor,raw)
            return false
        }
        guard acknowledged,estimate.isFinite,estimate>=0,abs(estimate-raw)<=3 else{return false}
        // A requested pause is a valid paused result, never proof of play.
        if requestedPause {return !playing && abs(raw-start)<=3}
        return playing && estimate>start && PlaybackReadiness.progressed(actual:raw,start:floor,paused:false)
    }
}

/// The resume point belongs to the film/episode, independently of the file,
/// quality, torrent, add-on or expiring download link selected for it.
struct PlaybackContent: Equatable {
    let type: String
    let id: String
    var positionKey: String {
        let digest = SHA256.hash(data:Data((type + "|" + id).utf8)).map { String(format:"%02x",$0) }.joined()
        return "cast.position.content." + digest
    }
}

/// A cancelled preparation must never publish progress or errors into its successor.
struct PlaybackRequestState {
    private(set) var generation = UUID()
    mutating func invalidate() { generation = UUID() }
    func accepts(_ value: UUID) -> Bool { value == generation }
}

/// A selection made before the first LOAD can replace an in-flight remote
/// preparation. Keep that start intent across a burst of audio/text changes;
/// a selection alone (e.g. after Stop) must not start a movie.
enum PlaybackTrackIntent {
    case none, change, resumeStartup

    mutating func enqueue(interruptedStartup: Bool = false) {
        if interruptedStartup { self = .resumeStartup }
        else if self == .none { self = .change }
    }

    func canStart(wantsPlayback: Bool, retryingFailure: Bool) -> Bool {
        wantsPlayback && (self == .resumeStartup || (self == .change && retryingFailure))
    }
}

/// A trailing-edge debounce. A newer tap invalidates both the old timer and
/// its eventual transport/preparation completion, even after dispatch.
struct PlaybackSeekIntent {
    private(set) var generation = UUID()
    private var deadline:TimeInterval = 0
    private(set) var pending = false
    mutating func submit(now:TimeInterval) {
        generation=UUID();deadline=now+0.3;pending=true
    }
    func accepts(_ token:UUID)->Bool {token==generation}
    func delay(for token:UUID,now:TimeInterval)->TimeInterval? {
        guard accepts(token),pending,now.isFinite else{return nil}
        return max(0,min(0.3,deadline-now))
    }
    mutating func dispatched(_ token:UUID) {
        guard accepts(token) else{return};pending=false
    }
    mutating func cancel() {generation=UUID();pending=false}
}

/// The receiver's relative clock belongs to its LOAD, not to the lifetime of
/// the local encoder. Releasing an encoder must not erase this mapping.
struct ReceiverPlaybackClock {
    private(set) var offset:Double = 0
    mutating func load(offset:Double) {
        self.offset=offset.isFinite ? max(0,offset):0
    }
    func capture(relative:Double,loaded:Bool,suspended:Bool)->Double? {
        guard loaded,!suspended,relative.isFinite,relative>=0 else{return nil}
        let original=relative+offset
        return original.isFinite ? original:nil
    }
}

enum SystemCastControl {
    static func toggle(for state:String?) -> String? {
        switch state {
        case "PLAYING","BUFFERING": return "PAUSE"
        case "PAUSED": return "PLAY"
        default: return nil
        }
    }
    static func stopped(_ states:[[String:Any]],session:Int)->Bool {
        states.isEmpty || states.contains {
            ($0["mediaSessionId"] as? Int)==session && ($0["playerState"] as? String)=="IDLE"
        }
    }
    static func validContext(saved:String,current:String?,age:Double)->Bool {
        !saved.isEmpty && saved==current && age.isFinite && age>=0 && age<86400
    }
}

struct PlaybackIntent {
    private(set) var pending: Bool?
    mutating func request(_ playing:Bool) { pending = playing }
    mutating func accepts(_ playing:Bool) -> Bool {
        if let pending, pending != playing { return false }
        pending = nil; return true
    }
    mutating func reset() { pending = nil }
}

/// Recovery intent survives a disconnected Cast socket. Only an actual start
/// consumes a retry; repeated callbacks for the same outage coalesce.
struct PlaybackRecoveryState {
    private(set) var pending = false
    private(set) var attempts = 0
    let limit = 2
    func retrySameProducer(mode:String,code:Int64?)->Bool {
        // AVERROR_EXTERNAL identifies a backend failure, not a receiver codec
        // rejection. Allow one fresh H264 producer before changing formats.
        attempts==0 && !pending && mode=="ffmpegH264" && code == -542398533
    }
    mutating func request() -> Bool {
        guard attempts < limit else { return false }
        pending = true; return true
    }
    mutating func begin(connected:Bool, blocked:Bool) -> Bool {
        guard pending, connected, !blocked, attempts < limit else { return false }
        pending = false; attempts += 1; return true
    }
    // Last no-encode alternative for an unconfirmed remote start. Repeating
    // callbacks, a slow copy probe and retries cannot renew this allowance.
    private var initialRemote: (source:UUID,id:String,audio:String,session:ObjectIdentifier,
                                peer:String,started:ContinuousClock.Instant)?
    private(set) var remoteRejected = false
    private(set) var returnSpent = false
    // A PAUSED sent by the previous producer, or the retired receiver's
    // PLAYING at a frozen time, is not confirmation of the new delivery.
    func ignoreRetiredStatus(loaded:Bool,loadPending:Bool) -> Bool {
        returnSpent && !loaded && !loadPending
    }
    mutating func startedRemote(source:UUID,id:String,audio:String,session:AnyObject,peer:String,
                                now:ContinuousClock.Instant = .now) {
        guard initialRemote==nil,attempts==0,!pending else {return}
        // 20 s LOAD timer + up to 2 s on wake + ~10 s HLS/copy probes
        // in the failing trace. Bound renewed validation as well as total time.
        initialRemote=(source,id,audio,ObjectIdentifier(session),peer,now)
    }
    // Record a single prepared HLS load. An initial refusal does not change
    // the source frame, but an observed clock, new intent or track does.
    private var initialHLS:(stream:UUID,choice:UUID,target:Double,previous:Int)?
    mutating func rememberHLS(stream:UUID,choice:UUID,target:Double?,previous:Int) {
        guard remoteRejected,!pending,attempts==1,previous>0,let target,target.isFinite,target>0 else {
            initialHLS=nil;return
        }
        initialHLS=(stream,choice,target,previous)
    }
    func sameHLSRetry(source:UUID,id:String?,audio:String,session:AnyObject?,peer:String?,
                      stream:UUID,choice:UUID,target:Double,mediaSession:Int)->Bool {
        guard remoteRejected,!pending,attempts==2,let first=initialHLS,
              mediaSession>0,mediaSession != first.previous,
              first.stream==stream,first.choice==choice,first.target==target else{return false}
        return matches(source,id,audio,session,peer)
    }
    mutating func rejectedRemote() {
        remoteRejected=initialRemote != nil && attempts==0
    }
    mutating func claimRemoteReturn(source:UUID,id:String?,audio:String,session:AnyObject?,peer:String?,
                                    now:ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard remoteRejected,!pending,attempts==1,let first=initialRemote else{return nil}
        // Spend the final retry before starting async work, even if expired or
        // invalidated. An obsolete socket cannot retry against a different TV.
        attempts=limit;remoteRejected=false;returnSpent=true
        let until=first.started.advanced(by:.seconds(42))
        guard matches(source,id,audio,session,peer),now<until else{return nil}
        return min(until, now.advanced(by:.seconds(6)))
    }
    private func matches(_ source:UUID,_ id:String?,_ audio:String,_ session:AnyObject?,_ peer:String?)->Bool {
        guard let first=initialRemote,let session else{return false}
        return first.source==source && first.id==id && first.audio==audio &&
            first.session==ObjectIdentifier(session) && first.peer==peer
    }
    // A genuinely advancing receiver can recover while its replacement is
    // being resolved. Never interrupt it on the basis of a stale clock.
    func acceptsLateClock(source:UUID,id:String?,audio:String,session:AnyObject?,peer:String?,
                          start:Double,raw:Double,observed:Double,now:ContinuousClock.Instant = .now)->Bool {
        guard returnSpent,let first=initialRemote,matches(source,id,audio,session,peer),
              PlaybackReadiness.progressed(actual:raw,start:start,paused:false),
              observed.isFinite,observed>start,abs(raw-observed)<=3 else{return false}
        return raw-start<=Double(first.started.duration(to:now).components.seconds)+3
    }
    mutating func reset() { self=Self() }
}

/// Reconnecting without media is not evidence that the caption transport failed.
enum CaptionRouteRecovery: Equatable {
    case preserve, tryNormalized, trySeparateText
    static func forInterruption(transportOnly:Bool, normalized:Bool)->Self {
        if transportOnly { return .preserve }
        return normalized ? .trySeparateText : .tryNormalized
    }
}

struct CastReconnectSchedule {
    private var nextAttempt = 0
    private static let initialDelays: [TimeInterval] = [1, 2, 4, 8, 12]

    mutating func delay(foreground: Bool) -> TimeInterval {
        guard nextAttempt < Self.initialDelays.count else { return foreground ? 30 : 60 }
        defer { nextAttempt += 1 }
        return Self.initialDelays[nextAttempt]
    }
}

enum CastStatusCadence {
    static func interval(foreground: Bool, connected: Bool, deliveringLocally: Bool,
                         starting: Bool, ownsPlayback: Bool) -> TimeInterval? {
        guard connected else { return nil }
        if foreground || deliveringLocally || starting { return 1 }
        return ownsPlayback ? 5 : nil
    }
}

/// A connected sender is not proof that the receiver has restored its media
/// status. An empty cached status cannot invalidate an existing delivery.
struct CastRejoinStatus {
    enum Decision: Equatable { case wait, owned, otherMedia, stopped, missing }
    private(set) var pending = false
    private var connectedAt: TimeInterval?
    private var receivedStatus = false
    private var lastRequest: TimeInterval?

    mutating func disconnected() {
        pending = true
        connectedAt = nil
        receivedStatus = false
        lastRequest = nil
    }

    mutating func shouldRequest(now: TimeInterval) -> Bool {
        guard pending else { return false }
        if connectedAt == nil { connectedAt = now }
        if let lastRequest, now - lastRequest < (now - (connectedAt ?? now) < 15 ? 5 : 15) { return false }
        lastRequest = now; return true
    }

    mutating func observe(now: TimeInterval, fresh: Bool, matches: Bool,
                          hasMedia: Bool, idle: Bool, stopped: Bool) -> Decision {
        guard let connectedAt else { return .wait }
        receivedStatus = receivedStatus || fresh
        // The SDK may invoke its session callback before the media listener
        // is rebound. A later status query provides the needed fresh sample.
        guard receivedStatus else { return .wait }
        if stopped { return .stopped }
        if matches { return .owned }
        if hasMedia { return .otherMedia }
        return idle && now - connectedAt >= 5 ? .missing : .wait
    }

    mutating func reset() { self = Self() }
}

/// A receiver can drop mediaInformation on a terminal error. Never identify
/// a movie by mediaSessionID alone: arm on a *new*, owned BUFFERING after LOAD
/// ACK. Require both a distinct status callback after GET_STATUS and the
/// completion of that exact query. Repeated SDK objects are not evidence.
struct PendingHLSError {
    let token=UUID()
    let source:UUID, stream:UUID, choice:UUID
    let session:ObjectIdentifier, client:ObjectIdentifier, peer:String
    let previous:Int
    private(set) var buffering:Int?
    private(set) var first:AnyObject?
    private(set) var request:AnyObject?
    private(set) var reply:AnyObject?
    private(set) var acknowledged=false
    enum Action { case wait, query, discard }
    mutating func receive(_ status:AnyObject, id:Int, ownedBuffering:Bool, detachedError:Bool) -> Action {
        guard id>0,id != previous else{return .discard}
        if ownedBuffering,first==nil,buffering==nil || buffering==id {
            buffering=id;return .wait
        }
        guard detachedError,buffering==id else{return .discard}
        guard let first else{first=status;return .query}
        if status === first {return reply==nil ? .wait:.discard}
        guard request != nil else{return .discard}
        reply=status;return .wait
    }
    mutating func sent(_ query:AnyObject) {request=query}
    mutating func acknowledge(_ query:AnyObject)->Bool {
        guard request===query else{return false}
        acknowledged=true;return true
    }
    func confirmed(_ status:AnyObject?)->Bool {
        acknowledged && status != nil && reply===status
    }
}

enum PlaybackCompletion {
    static func detachedEnd(finished:Bool,hasLoaded:Bool,pending:Bool,informationPresent:Bool,currentSession:Int,lastSession:Int?) -> Bool {
        guard let lastSession,lastSession>0 else { return false }
        return finished && hasLoaded && !pending && !informationPresent && currentSession==lastSession
    }
}

/// Receiver state acknowledgements do not reset a stall unless its actual
/// media clock advances. User pauses and new timelines explicitly reset it.
struct PlaybackProgressMonitor {
    private var lastPosition:Double?
    private var lastProgress:Date?
    private var healthySince:Date?
    private var lastFresh:Date?
    private var lastProbe:Date?
    private var unanswered=0
    private(set) var shouldProbe=false
    private(set) var stable = false
    mutating func observe(position:Double, now:Date, expectedToAdvance:Bool, fresh:Bool=true) -> Bool {
        shouldProbe=false
        guard expectedToAdvance, position.isFinite, position >= 0 else { reset(); return false }
        let freshGap=lastFresh.map{now.timeIntervalSince($0)}
        if fresh {
            if freshGap.map({$0>=0.2}) ?? true {lastFresh=now}
            unanswered=0
        }
        guard let previous = lastPosition, let progress = lastProgress else {
            lastPosition = position; lastProgress = now; healthySince = now; return false
        }
        if position < previous - 3 || now<progress {
            reset(); return observe(position:position,now:now,expectedToAdvance:true,fresh:fresh)
        }
        if position >= previous + 0.25 {
            if now.timeIntervalSince(progress) > 5 { healthySince = now }
            lastPosition = position; lastProgress = now
            lastProbe=nil;unanswered=0
            stable = now.timeIntervalSince(healthySince ?? now) >= 15
            return false
        }
        let elapsed=now.timeIntervalSince(progress)
        if elapsed > 5 { healthySince = nil; stable = false }
        // The SDK exposes its LAST status between receiver callbacks. A local
        // timer reading that same raw timestamp 20 times isn't a stalled TV.
        // Require two recent independent observations. A lone late callback
        // (e.g. on wake) must not reload the movie either.
        if fresh,elapsed>=20,let gap=freshGap,(0.2...8).contains(gap) {return true}
        if !fresh,elapsed>=15,unanswered<2,
           lastFresh.map({now.timeIntervalSince($0)>=4}) ?? true,
           lastProbe.map({now.timeIntervalSince($0)>=5}) ?? true {
            shouldProbe=true;lastProbe=now;unanswered+=1
        }
        return false
    }
    mutating func reset() { self=Self() }
}

/// Keep the requested original-media position until the receiver confirms it.
/// An old status or a zero position during LOAD is not a seek confirmation.
struct PlaybackTimeline {
    private(set) var target: Double?
    private(set) var queuedTarget: Double?
    private var loadSentAt: TimeInterval?
    private var nextStatusProbe: TimeInterval?
    private var statusProbeCount = 0

    mutating func queue(at value:Double) { if value.isFinite { queuedTarget = max(0,value) } }
    mutating func consumeQueued() -> Double? { let value = queuedTarget; queuedTarget = nil; return value }
    mutating func cancelActive() {
        target = nil
        loadSentAt = nil; nextStatusProbe = nil; statusProbeCount = 0
    }
    func restoring(_ checkpoint:PlaybackTimeline) -> PlaybackTimeline {
        var restored=checkpoint
        // The failed replacement never reached its requested position. Accept
        // the previous receiver clock again, retaining only newer queued intent.
        restored.cancelActive()
        restored.queuedTarget=queuedTarget ?? checkpoint.queuedTarget
        return restored
    }
    mutating func begin(at value: Double) {
        guard value.isFinite else { return }
        cancelActive()
        target = max(0,value)
    }
    // Measure from the actual LOAD, not the beginning of transcode/preparation.
    // The clock must include time the phone spent asleep.
    mutating func dispatchedLoad(now:TimeInterval) {
        guard now.isFinite else { return }
        loadSentAt=now; nextStatusProbe=now+1; statusProbeCount=0
    }

    /// A receiver may only report position zero until explicitly queried.
    /// Never refresh on every timer tick or replay missed probes after sleep.
    mutating func shouldProbeLoad(now:TimeInterval) -> Bool {
        guard let nextStatusProbe,now.isFinite,now >= nextStatusProbe,statusProbeCount < 4 else { return false }
        statusProbeCount += 1
        self.nextStatusProbe = now + Double(1 << statusProbeCount)
        return true
    }

    mutating func observe(_ value: Double, ready: Bool, localAnchor: Double? = nil,
                          requireMotion: Bool = false,
                          freshPlayingLoad: (reported:Double,now:TimeInterval)? = nil) -> Bool {
        guard ready, value.isFinite, value >= 0 else { return false }
        // Confirm a local LOAD relative to its actual decoder origin. Keep
        // target untouched until success, including across failed retries.
        if let anchor = localAnchor, !anchor.isFinite || anchor < 0 { return false }
        if requireMotion && localAnchor == nil { return false }
        if let expected = localAnchor ?? target, requireMotion || abs(value-expected) > 3 {
            // A TV can keep playing while iOS suspends the sender. Only a
            // fresh, owned, accepted PLAYING load may exceed the normal seek
            // tolerance. Approximate time alone is never confirmation.
            guard let sample=freshPlayingLoad,let loadSentAt,
                  sample.now.isFinite,sample.now>=loadSentAt,sample.reported.isFinite,
                  sample.reported >= expected+0.25, value > expected,
                  abs(value-sample.reported) <= 3,
                  sample.reported-expected <= sample.now-loadSentAt+3 else { return false }
        }
        cancelActive()
        return true
    }
    mutating func reset() { cancelActive(); queuedTarget = nil }
}


/// Throttle timer refreshes while immediately publishing state/title changes or
/// a real clock discontinuity. This does not keep the app executing in background.
struct LiveActivityUpdatePolicy {
    private struct Signature:Equatable {
        let title:String,status:String
        let playing:Bool
        let duration:Double,step:Double
    }
    private var signature:Signature?
    private var at:Date?
    private var position:Double=0
    private var playing=false
    mutating func accept(title:String,status:String,playing:Bool,position:Double,duration:Double,step:Double,now:Date)->Bool {
        guard position.isFinite,position>=0,duration.isFinite,duration>=0 else{return false}
        let key=Signature(title:title,status:status,playing:playing,duration:duration,step:step)
        let elapsed=at.map{max(0,now.timeIntervalSince($0))} ?? .infinity
        let expected=self.position+(self.playing && elapsed.isFinite ? elapsed:0)
        guard signature != key || elapsed>=30 || abs(position-expected)>3 else{return false}
        signature=key;at=now;self.position=position;self.playing=playing;return true
    }
}

/// Count confirmed delivery per segment, not the furthest absolute media time.
/// Replaying adds real work; a seek itself never earns completed units.
struct BackgroundPlaybackWork {
    private(set) var active=false
    private(set) var total:Int64=1
    private(set) var completed:Int64=0
    private var last:Double=0
    private var duration:Double=0
    private var delivered:Double=0
    mutating func begin(duration:Double,position:Double)->Bool {
        guard !active,duration.isFinite,duration>0,duration<=7*24*3600,
              position.isFinite,position>=0,position<duration else{return false}
        self.duration=duration;last=position;delivered=0
        total=max(1,Int64((duration-position)*1000));completed=0;active=true
        return true
    }
    mutating func rebase(duration:Double,position:Double) {
        guard active,duration.isFinite,duration>0,duration<=7*24*3600,
              position.isFinite,position>=0,position<duration else{return}
        self.duration=duration;last=position
        total=completed+max(1,Int64((duration-position)*1000))
    }
    mutating func update(position:Double?) {
        guard active,let position,position.isFinite,position>=last else{return}
        let current=min(duration,position)
        delivered=min(9_000_000_000,delivered+max(0,current-last));last=current
        // Completion is owned by the receiver's natural-end event, not a seek.
        completed=max(completed,min(total-1,Int64(delivered*1000)))
    }
    mutating func finish(){active=false}
}

/// iOS extrapolates the media clock. Health polling remains independent; only
/// redundant Now Playing IPC is coalesced between real transport changes.
struct SystemMediaPublishPolicy {
    private struct State:Equatable {
        let title:String,device:String
        let playing:Bool,loading:Bool,local:Bool,foreground:Bool
        let duration:Double,step:Double
    }
    private var previous:State?
    private var at:Date?
    private var position:Double=0
    mutating func reset(){previous=nil;at=nil}
    mutating func accept(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,local:Bool,step:Double,foreground:Bool,now:Date)->Bool {
        guard position.isFinite,duration.isFinite,position>=0,duration>=0 else{return false}
        let next=State(title:title,device:device,playing:playing,loading:loading,local:local,foreground:foreground,duration:duration,step:step)
        let elapsed=at.map{now.timeIntervalSince($0)} ?? .infinity
        let running=previous.map{$0.playing && !$0.loading} ?? false
        var expected=self.position+(running && elapsed.isFinite ? max(0,elapsed):0)
        if let previous,previous.duration>0 {expected=min(expected,previous.duration)}
        let jump=abs(position-expected)>(running ? 1:0.05)
        let changed=previous != next
        let interval:Double=foreground ? 2:10
        guard changed || elapsed<0 || jump || (playing && !loading && elapsed>=interval) else{return false}
        previous=next;at=now;self.position=position;return true
    }
}


/// Receiver BUFFERING alone cannot distinguish the network, source, or decoder.
enum BufferingConnectionNotice: Equatable {
    case phoneOffline, receiverTransport, undetermined
}

struct BufferingConnectionAssessment {
    private(set) var startedAt: TimeInterval?
    private var generation: UUID?
    private var receiverFaultObserved = false

    mutating func clear() {
        startedAt = nil; generation = nil; receiverFaultObserved = false
    }

    mutating func update(active: Bool, stream: UUID, now: TimeInterval, local: Bool,
                         phoneOffline: Bool, receiverFaultAt: TimeInterval?) -> BufferingConnectionNotice? {
        guard active, now.isFinite else { clear(); return nil }
        if generation != stream || startedAt.map({ now < $0 }) != false {
            clear()
            generation = stream; startedAt = now
        }
        guard let start = startedAt else { return nil }
        // A transport failure can precede the Cast BUFFERING callback slightly.
        // Old failures and evidence from a different delivery route don't count.
        if local, let fault = receiverFaultAt, fault >= start - 2, fault <= now, now - fault <= 12 {
            receiverFaultObserved = true
        }
        if local, now - start >= 3 {
            if phoneOffline { return .phoneOffline }
            if receiverFaultObserved { return .receiverTransport }
        }
        return now - start >= 8 ? .undetermined : nil
    }
}
