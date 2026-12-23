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

/// First automatic RD LOAD only. Reserve text URLs up front; do not mark a
/// text track active until a complete document is bound to the same movie.
struct RemoteTextStartup {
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
    // Cold handoffs only. A source change during playback retains its live clock.
    static func initial(_ value:Double,duration:Double,liveHandoff:Bool)->Double {
        let point=validated(value,duration:duration)
        guard !liveHandoff,duration.isFinite,duration>0 else{return point}
        return duration-point <= min(30,duration*0.02) ? 0 : point
    }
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

    /// Keep a TV-fed delivery running instead of replacing it from the
    /// background. This does not claim that a phone-fed stream is autonomous.
    func canApplyToLoadedDelivery(foreground: Bool, mediaServedByPhone: Bool) -> Bool {
        self != .none && (foreground || mediaServedByPhone)
    }
}

/// A trailing-edge debounce. A newer tap invalidates both the old timer and
/// its eventual transport/preparation completion, even after dispatch.
struct PlaybackSeekIntent {
    static func fraction(x:Double,width:Double)->Double? {
        guard width.isFinite,width>24,x.isFinite else{return nil}
        return min(1,max(0,(x-12)/(width-24)))
    }
    static func clamped(_ value:Double,duration:Double,local:Bool)->Double {
        guard value.isFinite else{return 0}
        let target=max(0,value)
        guard duration.isFinite,duration>0 else{return target}
        return min(target,max(0,duration-(local ? 1 : 0)))
    }
    private(set) var generation = UUID()
    private var deadline:TimeInterval = 0
    private(set) var pending = false
    mutating func submit(now:TimeInterval,settle:TimeInterval=0.3) {
        generation=UUID();deadline=now+min(0.3,max(0,settle));pending=true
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

/// Requires two actual advancing receiver samples on the same scoped PLAY.
struct BufferedResumeWitness {
    let start:Double
    let began:TimeInterval
    private var first:(time:Double,received:TimeInterval)?
    private var mostRecent:TimeInterval?
    private var discontinuity=false

    init(start:Double,now:TimeInterval) {self.start=start;began=now}

    mutating func observe(_ time:Double,at now:TimeInterval,fresh:Bool,playing:Bool) {
        guard fresh,!discontinuity else{return}
        let elapsed=now-began
        guard playing,elapsed.isFinite,elapsed>=0,elapsed<=5 else {
            first=nil;mostRecent=nil;return
        }
        guard time.isFinite,time>=max(0,start-1),time<=start+elapsed+1 else {
            first=nil;mostRecent=nil;discontinuity=true;return
        }
        guard let first else {self.first=(time,now);return}
        let media=time-first.time,wall=now-first.received
        // A seek from a second controller can keep our media ID. Do not turn
        // its position jump into a successful PLAY of the old position.
        guard wall>=0,media>=(-0.25),media<=wall+0.5 else {
            self.first=nil;mostRecent=nil;discontinuity=true;return
        }
        if media>=0.25 {
            self.first=(time,now)
            mostRecent=now
        }
    }

    func recentMovement(at now:TimeInterval)->Bool {
        guard let mostRecent else{return false}
        return now>=mostRecent && now-mostRecent<=1.5 && now-began<=5
    }
}

/// Recovery intent survives a disconnected Cast socket. Only an actual start
/// consumes a retry; repeated callbacks for the same outage coalesce.
struct PlaybackRecoveryState {
    private(set) var pending = false
    private(set) var attempts = 0
    let limit = 2
    private var captionFallbackPending = false
    private var exhaustionReported = false
    mutating func reportExhaustion() -> Bool {
        guard attempts >= limit, !pending, !exhaustionReported else { return false }
        exhaustionReported = true
        return true
    }
    func retrySameProducer(mode:String,code:Int64?)->Bool {
        // AVERROR_EXTERNAL identifies a backend failure, not a receiver codec
        // rejection. Allow one fresh H264 producer before changing formats.
        attempts==0 && !pending && mode=="ffmpegH264" && code == -542398533
    }
    mutating func request(captionFallback:Bool = false) -> Bool {
        if pending { return true }
        captionFallbackPending = captionFallback && attempts == limit
        guard attempts < limit || captionFallbackPending else { return false }
        pending = true; return true
    }
    mutating func begin(connected:Bool, blocked:Bool) -> Bool {
        guard pending, connected, !blocked, attempts < limit || captionFallbackPending else { return false }
        captionFallbackPending = false; pending = false; attempts += 1; return true
    }
    mutating func reset() { self = Self() }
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

    mutating func settleUnconfirmedTerminal(now:TimeInterval) -> Bool {
        guard pending,let connectedAt,now-connectedAt>=10 else{return false}
        reset();return true
    }

    mutating func reset() { self = Self() }
}

struct CastNaturalEndWitness {
    struct Scope:Equatable {
        let source:UUID
        let stream:UUID
        let seek:UUID
        let client:ObjectIdentifier
        let session:ObjectIdentifier
        let media:Int
    }
    private var scope:Scope?
    private var lastRaw:Double?
    private var lastAt:TimeInterval?
    private var lastDuration:Double?
    private var proved: (at:TimeInterval,remaining:Double)?
    private var reported=false
    private var firstProbe=false
    private var bridgeProbe=false
    private var finalProbe=false
    private var lastProbe:TimeInterval?

    private mutating func bind(_ next:Scope) {
        if scope != next {self=Self();scope=next}
    }

    mutating func pause(scope next:Scope) {
        bind(next);lastRaw=nil;lastAt=nil;lastDuration=nil;proved=nil
    }

    mutating func observe(scope next:Scope,raw:Double,duration:Double,now:TimeInterval) {
        bind(next)
        guard raw.isFinite,duration.isFinite,now.isFinite,duration>0,raw>=0,raw<=duration+1 else{return}
        if let p=lastRaw,let at=lastAt,let priorDuration=lastDuration {
            if raw==p,duration==priorDuration {return}
            proved=nil
            let elapsed=now-at
            let remaining=max(0,duration-raw)
            // Two raw advancing callbacks, not a timer estimate. The extra tail
            // room admits the 5 s background cadence; expected end remains narrow.
            if duration==priorDuration,elapsed>0,elapsed<=8,raw-p>=0.15,
               raw-p>=0.55*elapsed-0.25,raw-p<=1.55*elapsed+0.25,remaining<=5.5 {
                proved=(now,remaining)
            }
        }
        lastRaw=raw;lastAt=now;lastDuration=duration
    }

    mutating func shouldProbe(scope next:Scope,estimate:Double,duration:Double,now:TimeInterval) -> Bool {
        bind(next)
        guard estimate.isFinite,duration.isFinite,now.isFinite,duration>0,estimate>=0,
              estimate<=duration+1,(lastProbe.map{now-$0>=1.8} ?? true),
              (proved.map{now-$0.at>$0.remaining+1.25} ?? true) else{return false}
        let remaining=duration-estimate
        if remaining<=5.5 {
            guard !finalProbe else{return false}
            finalProbe=true
        } else if remaining<=8 {
            guard !bridgeProbe else{return false}
            bridgeProbe=true
        } else {
            guard remaining<=12,!firstProbe else{return false}
            firstProbe=true
        }
        lastProbe=now
        return true
    }

    mutating func consume(scope next:Scope,now:TimeInterval) -> Bool {
        guard scope==next,let proved,now.isFinite else{return false}
        let elapsed=now-proved.at
        guard elapsed>=max(0,proved.remaining-0.8),elapsed<=proved.remaining+1.25 else{return false}
        self.proved=nil
        return true
    }

    mutating func reportUnconfirmed(scope next:Scope,now:TimeInterval) -> Bool {
        bind(next)
        guard !reported else{return false}
        // A recent progressing clock still far from end rejects the claim
        // without changing the new delivery's visible status.
        if let at=lastAt,let raw=lastRaw,let duration=lastDuration,
           now>=at,now-at<=6,duration-raw>max(6,now-at+2) {return false}
        reported=true
        return true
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
    mutating func observe(position:Double, now:Date, expectedToAdvance:Bool, fresh:Bool=true,afterRemoteSeek:Bool=false,localStartupBuffer:Bool=false) -> Bool {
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
            if healthySince == nil || now.timeIntervalSince(progress) > (afterRemoteSeek ? 10 : 5) { healthySince = now }
            lastPosition = position; lastProgress = now
            lastProbe=nil;unanswered=0
            stable = now.timeIntervalSince(healthySince ?? now) >= 15
            return false
        }
        let elapsed=now.timeIntervalSince(progress)
        if elapsed > (afterRemoteSeek ? 10 : 5) { healthySince = nil; stable = false }
        // The SDK exposes its LAST status between receiver callbacks. A local
        // timer reading that same raw timestamp 20 times isn't a stalled TV.
        // Require two recent independent observations. A lone late callback
        // (e.g. on wake) must not reload the movie either.
        let threshold:TimeInterval = localStartupBuffer ? 10 : (afterRemoteSeek ? 12 : 20)
        if fresh,elapsed >= threshold,let gap=freshGap,(0.2...8).contains(gap) {return true}
        if !fresh,elapsed >= threshold-5,unanswered<2,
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
    private(set) var awaitingRemoteSeek = false
    private var seekSentAt:TimeInterval?
    private var loadSentAt: TimeInterval?
    private var nextStatusProbe: TimeInterval?
    private var statusProbeCount = 0

    mutating func queue(at value:Double) { if value.isFinite { queuedTarget = max(0,value) } }
    mutating func consumeQueued() -> Double? { let value = queuedTarget; queuedTarget = nil; return value }
    mutating func cancelActive() {
        target = nil
        seekSentAt=nil
        awaitingRemoteSeek = false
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
    mutating func beginRemoteSeek(at value:Double,now:TimeInterval=ProcessInfo.processInfo.systemUptime) {
        guard value.isFinite else {return}
        begin(at:value)
        awaitingRemoteSeek=true;seekSentAt=now
    }
    // A sender estimate can cross the destination even when the TV ignored SEEK.
    // Only the active receiver's clock can commit a remote seek.
    mutating func observeRemoteSeek(reported:Double,ready:Bool,fresh:Bool,playing:Bool=false,
                                    now:TimeInterval=ProcessInfo.processInfo.systemUptime) -> Bool {
        guard awaitingRemoteSeek,queuedTarget == nil,fresh,ready,let target,
              reported.isFinite,reported >= 0 else {return false}
        // A delayed status can arrive after playback has already advanced.
        // Never allow elapsed time to excuse a clock behind the destination.
        let elapsed=now-(seekSentAt ?? now)
        let advance=playing && elapsed.isFinite ? min(8,max(0,elapsed)):0
        guard reported>=target-3,reported<=target+max(3,advance+0.75) else{return false}
        cancelActive()
        return true
    }
    // Measure from the actual LOAD, not the beginning of transcode/preparation.
    // The clock must include time the phone spent asleep.
    mutating func dispatchedLoad(now:TimeInterval) {
        guard now.isFinite else { return }
        awaitingRemoteSeek=false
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

    mutating func observe(_ value: Double, ready: Bool,
                          freshPlayingLoad: (reported:Double,now:TimeInterval)? = nil) -> Bool {
        guard !awaitingRemoteSeek, ready, value.isFinite, value >= 0 else { return false }
        if let target,abs(value-target) > 3 {
            // A TV can keep playing while iOS suspends the sender. Only a
            // fresh, owned, accepted PLAYING load may exceed the normal seek
            // tolerance. Approximate time alone is never confirmation.
            guard let sample=freshPlayingLoad,let loadSentAt,
                  sample.now.isFinite,sample.now>=loadSentAt,sample.reported.isFinite,
                  sample.reported >= target+0.25, value > target,
                  abs(value-sample.reported) <= 3,
                  sample.reported-target <= sample.now-loadSentAt+3 else { return false }
        }
        cancelActive()
        return true
    }
    func checkpoint(lastGood:Double,confirmed:Double?)->Double? {
        let value=(target != nil || queuedTarget != nil) ? confirmed:lastGood
        guard let value,value.isFinite,value>=0 else{return nil}
        return value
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

enum CaptionHLSRetry {
    static func shouldRetry(failed:Bool, sameSource:Bool, embedded:Bool, separate:Bool,
                            overlay:Bool, extracting:Bool, available:Bool) -> Bool {
        failed && sameSource && embedded && !separate && !overlay && !extracting && !available
    }
}

struct LiveTextSlots {
    struct Identity:Hashable { let key:String; let delay:Double; let scale:Double }
    static let pool=Set(82001...82008)
    private(set) var ids=Set<Int>()
    private var bindings=[Identity:Int]()
    mutating func reserve(){ids=Self.pool}
    private var retired=Set<Int>()
    var next:Int? {ids.subtracting(bindings.values).subtracting(retired).min()}
    mutating func retire(_ id:Int) {
        guard let key=bindings.first(where:{$0.value==id})?.key else{return}
        bindings[key]=nil
        retired.insert(id)
    }
    func lookup(_ key:Identity)->Int? {bindings[key]}
    mutating func commit(_ key:Identity,id:Int) {
        guard next==id,bindings[key]==nil else{return}
        bindings[key]=id
    }
}

enum CaptionWarmPolicy {
    static func reusable(origin:Double?,sameTrack:Bool,bytes:Int)->Bool {
        guard let origin,sameTrack,abs(origin)<0.05 else{return false}
        return (1...1_048_576).contains(bytes)
    }
    static func skipIndex(key:String,miss:String?,elapsed:Double)->Bool {
        key == miss && elapsed >= 0 && elapsed < 90
    }
    static func allowed(menu:Bool,foreground:Bool,stable:Bool,lowPower:Bool,
                        thermal:Int,battery:Float,charging:Bool) -> Bool {
        guard foreground,!lowPower,thermal<2 else{return false}
        guard charging || battery<0 || battery>0.20 else{return false}
        return menu || stable
    }
    static func preferIndexedCopy(width:Int,height:Int,hevc:Bool,copyable:Bool,indexed:Bool) -> Bool {
        hevc && copyable && indexed && (width>1920 || height>1080) &&
        (1...3840).contains(width) && (1...2160).contains(height)
    }
}
