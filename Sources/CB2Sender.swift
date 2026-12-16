// Private, explicitly compiled client. Never replaces or issues a standard LOAD.
// Use a dedicated authenticated Cast session, not a localhost debug socket.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CryptoKit
import GoogleCast

@MainActor final class CB2CastChannel: GCKCastChannel {
    typealias Reply = CB2Wire.Reply
    private var waiting: (request: String, continuation: CheckedContinuation<Reply, Error>)?
    private var timer: Task<Void,Never>?
    init() { super.init(namespace: CB2Wire.namespace) }
    override func didReceiveTextMessage(_ message: String) {
        guard let request = waiting?.request, let reply = try? CB2Wire.decode(message),
              reply.request == request else { return }
        finish(request,result:.success(reply))
    }
#if CAST_R8_INPLACE
    private(set) var disconnectionEpoch = UUID()
#endif
    override func didDisconnect() {
#if CAST_R8_INPLACE
        // An SDK callback can invalidate the existing association without
        // changing GCKCastSession or replacing this channel instance.
        disconnectionEpoch = UUID()
#endif
        invalidate()
    }
    func invalidate() {
        guard let request = waiting?.request else { return }
        finish(request,result:.failure(CB2Failure.uncertain))
    }
    private func finish(_ request:String, result:Result<Reply,Error>) {
        guard let pending = waiting, request == pending.request else { return }
        waiting = nil; timer?.cancel(); timer = nil
        pending.continuation.resume(with:result)
    }
    func exchange(_ bytes: Data, request: String, milliseconds: Int,
                  beforeDispatch:@escaping @MainActor () -> Bool) async throws -> Reply {
        try Task.checkCancellation()
        guard waiting == nil else { throw CB2Failure.busy }
        guard isConnected, bytes.count <= CB2Wire.maxBytes, (1...5000).contains(milliseconds),
              let wire = String(data:bytes,encoding:.utf8) else { throw CB2Failure.unavailable }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (cc: CheckedContinuation<Reply,Error>) in
                guard !Task.isCancelled else { cc.resume(throwing:CancellationError()); return }
                waiting = (request,cc)
                timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds:UInt64(milliseconds) * 1_000_000) }
                    catch { return }
                    self?.finish(request,result:.failure(CB2Failure.uncertain))
                }
                var e: GCKError?
                // Last, synchronous authorization fence. Do not yield,
                // schedule or log the sensitive payload after this point.
                guard !Task.isCancelled, isConnected, beforeDispatch() else {
                    finish(request,result:.failure(CB2Failure.changed))
                    return
                }
                if !sendTextMessage(wire,error:&e) {
                    finish(request,result:.failure(CB2Failure.uncertain))
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.finish(request,result:.failure(CancellationError())) }
        })
    }
}

@MainActor final class CB2Sender {
    private weak var session: GCKCastSession?
#if CAST_R8_INPLACE
    private var channel = CB2CastChannel()
#else
    private let channel = CB2CastChannel()
#endif
    private var owner: CB2Owner?
    private var operation: UUID?
    private var lease = ""
    private var serial = 0
    private var scope = ""
    private var lastObservation = 0
    private(set) var status: CB2Status?
    var connected: Bool { owner != nil && CB2Wire.opaque(lease) && session != nil && channel.isConnected }
    var channelReady: Bool { channel.isConnected }
#if CAST_R8_INPLACE
    // Do not accept the readiness of a channel reattached during this wait.
    // The returned check also fences changes to the SDK's identity on the same object.
    func captureAttachment(_ selected:GCKCastSession) throws -> @MainActor () throws -> Bool {
        let captured = try scopeOf(selected)
        guard session === selected, scope == captured else { throw CB2Failure.changed }
        let attached = channel
        let epoch = attached.disconnectionEpoch
        return { [weak self,weak selected,weak attached] in
            guard let self, let selected, let attached, self.channel === attached,
                  attached.disconnectionEpoch == epoch,
                  self.session === selected, self.scope == captured,
                  (try? self.scopeOf(selected)) == captured else { throw CB2Failure.changed }
            return attached.isConnected
        }
    }
#endif
    var delivery: String? { owner?.delivery }
    var busy: Bool { operation != nil }
    private var nowMs: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    private func scopeOf(_ s: GCKCastSession) throws -> String {
        guard ReceiverConfiguration.independent else { throw CB2Failure.unavailable }
        let manager = GCKCastContext.sharedInstance().sessionManager
        guard manager.hasConnectedCastSession(),
              manager.currentCastSession === s, let app = s.applicationMetadata?.applicationID,
              app == ReceiverConfiguration.applicationID,
              let sid = s.sessionID, !sid.isEmpty else { throw CB2Failure.unavailable }
        let device: String? = s.device.deviceID
        guard let device, !device.isEmpty else { throw CB2Failure.unavailable }
        let tuple = [app,device,sid].map { String($0.utf8.count) + ":" + $0 }.joined()
        return CB2Wire.hex(SHA256.hash(data:Data(tuple.utf8)))
    }
    // Capture what was selected at the gesture, not whichever session
    // becomes current while waiting for the channel or for a pending poll.
    func selectedTarget() throws -> @MainActor () -> Bool {
        guard ReceiverConfiguration.independent,
              let selected = GCKCastContext.sharedInstance().sessionManager.currentCastSession
        else { throw CB2Failure.unavailable }
        let stamp = try scopeOf(selected)
        return { [weak self,weak selected] in
            guard let self, let selected else { return false }
            return (try? self.scopeOf(selected)) == stamp
        }
    }
    func detach() {
        operation = nil; status = nil
        channel.invalidate(); session?.remove(channel); session = nil
        owner = nil; lease = ""; serial = 0; scope = ""; lastObservation = 0
        // Do not stop or reload the remote film. The only resume record is in the keychain.
    }
    // A channel can remain connected after STOP was accepted, an ACK was
    // lost or CAF rotated its sender. Forget that lease only, never the film,
    // a different panel, or the key needed to authenticate its terminal state.
    @discardableResult func retireLease(of expected:String) -> Bool {
        guard operation == nil, owner?.delivery == expected else { return false }
        lease = ""; owner = nil; status = nil
        serial = 0; lastObservation = 0
        return true
    }
    func attach(_ selected: GCKCastSession) throws {
        let id = try scopeOf(selected)
        if session === selected && scope == id { return }
#if CAST_R8_INPLACE
        detach()
        // The channel is the attachment epoch. Disconnect/readiness callbacks
        // from the old SDK object cannot satisfy or invalidate the new wait,
        // even if the SDK returns to the same Cast session object.
        channel = CB2CastChannel()
        scope = id; session = selected; selected.add(channel)
#else
        detach(); scope = id; session = selected; selected.add(channel)
#endif
    }
    // A button from a retired panel has no authority even to rotate the
    // currently active control lease. Check before HELLO and after every await.
    func ownsPanel(_ expected:String) -> Bool {
        guard CB2Wire.opaque(expected), !scope.isEmpty,
              let stored = try? CB2Vault.read(scope), stored.delivery == expected,
              stored.loadIssued, owner == nil || owner?.delivery == expected else { return false }
        return true
    }
    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard operation == ticket, let s = session, try scopeOf(s) == scope,
              channel.isConnected else { throw CB2Failure.changed }
    }
    private func begin() throws -> UUID {
        guard operation == nil else { throw CB2Failure.busy }
        let job = UUID(); operation = job
        do { try check(job); return job } catch { operation = nil; throw error }
    }
    private func finish(_ job: UUID) { if operation == job { operation = nil } }
    private func reply(_ job:UUID, _ bytes:Data, _ id:String, timeout:Int = 1400,
                       beforeDispatch:@escaping @MainActor () -> Bool = { true }) async throws -> CB2Wire.Reply {
        try check(job)
        let r = try await channel.exchange(bytes,request:id,milliseconds:timeout) { [weak self] in
            guard let self, (try? self.check(job)) != nil else { return false }
            return beforeDispatch()
        }
        try check(job)
        guard r.ok else { throw CB2Failure.rejected }
        return r
    }
    // A restore rotates the lease, fencing in-flight commands from a prior
    // connection. Its only authority is the selected app's original owner key.
    private func pair(_ job:UUID, with record:CB2Owner, fresh:Bool,
                      current: @escaping @MainActor () -> Bool, deadline:TimeInterval? = nil, sourceProof:String="mpd256") async throws -> CB2Status {
        func limit(_ cap:Int) throws -> Int {
            guard let deadline else { return cap }
            let remaining = (deadline - ProcessInfo.processInfo.systemUptime) * 1000
            guard remaining.isFinite, remaining >= 1 else { throw CB2Failure.expired }
            return Int(min(Double(cap), remaining))
        }
        guard record.matches(scope), current() else { throw CB2Failure.changed }
        let hello = try CB2Wire.nonce()
        let raw = try CB2Wire.data(["v":2,"type":"hello","request":hello])
        let h = try await reply(job,raw,hello,timeout:try limit(850),beforeDispatch:current)
        guard current(), (!fresh || h.source == sourceProof), h.captions == "vtt1", h.proof == "p256", h.routes?.contains("dash") == true,
              let nonce = h.challenge, CB2Wire.opaque(nonce), record.matches(scope) else { throw CB2Failure.unavailable }
        let req = try CB2Wire.nonce()
        var body: [String:Any] = [:]
        if fresh { body["publicKey"] = try CB2Wire.hex(record.signingKey().publicKey.x963Representation) }
        if !fresh { body["reportClosed"] = true }
        let m = try CB2Wire.signed(type:fresh ? "bind":"restore", request:req, owner:record,
                                   choice:record.choice,lease:nonce,serial:1,body:body)
        let r = try await reply(job,m,req,timeout:try limit(950),beforeDispatch:current)
        if !fresh, current(), r.delivery == record.delivery, r.generation == record.generation,
           r.closed == true, r.lease == nil, r.status == nil {
            guard try CB2Vault.read(scope)?.delivery == record.delivery else { throw CB2Failure.changed }
#if CAST_R8_INPLACE
            try CB2Vault.clear(scope)
            try? CB2Vault.clearR8Hint(expires:record.expires)
            detach()
#else
            try CB2Vault.clear(scope); detach()
#endif
            throw CB2Failure.closed(record.delivery)
        }
        guard current(), r.delivery == record.delivery, r.generation == record.generation,
              let newLease = r.lease, CB2Wire.opaque(newLease), newLease != nonce,
              let s = r.status, r.choice == s.choice, !s.pending,
              !fresh || (s.choice == record.choice && s.route == nil && s.text == "missing")
        else { throw CB2Failure.uncertain }
        owner = record; lease = newLease; serial = 0; lastObservation = 0
        try remember(s, allowChoiceChange: !fresh)
        return s
    }
    private func remember(_ s:CB2Status, allowChoiceChange:Bool) throws {
        guard var record = owner, record.matches(scope), CB2Wire.opaque(s.choice),
              s.choice == record.choice || allowChoiceChange, s.observation >= lastObservation,
              ["ready","missing","off"].contains(s.text),
              (s.route == nil && s.audio == nil) ||
              (s.route == "dash" && record.loadIssued && s.audio == record.audio),
              !s.confirmed || s.validObservation else { throw CB2Failure.uncertain }
        if s.choice != record.choice {
            record.choice = s.choice
            if record.loadIssued { try CB2Vault.write(record) }
            owner = record
        }
        lastObservation = s.observation; status = s
    }
    private func send(_ job:UUID, _ type:String, _ body:[String:Any] = [:],
                      choice:String? = nil, timeout:Int = 1400,
                      beforeDispatch:@escaping @MainActor () -> Bool = { true }) async throws -> CB2Wire.Reply {
        try check(job)
        guard let record = owner, record.matches(scope), CB2Wire.opaque(lease),
              serial < CB2Wire.maxInt else { throw CB2Failure.unavailable }
        serial += 1
        let sent = serial, req = try CB2Wire.nonce(), chosen = choice ?? record.choice
        let m = try CB2Wire.signed(type:type, request:req, owner:record, choice:chosen,
                                    lease:lease, serial:sent, body:body)
        let r = try await reply(job,m,req,timeout:timeout,beforeDispatch:beforeDispatch)
        guard r.delivery == record.delivery, r.generation == record.generation, r.lease == lease,
              r.choice == chosen, r.serial == sent, record.matches(scope) else { throw CB2Failure.uncertain }
        return r
    }
    private func read(_ job:UUID, reconcile:Bool = false, timeout:Int = 1400) async throws -> CB2Status {
        guard let s = try await send(job,"status",timeout:timeout).status else { throw CB2Failure.uncertain }
        try remember(s,allowChoiceChange:reconcile)
        return s
    }
    private func captions(_ job:UUID, proof:CB2CaptionEvidence, choice:String,
                          current: @escaping @MainActor () -> Bool) async throws {
        guard let o = owner, proof.selection.source == o.source, proof.selection.revision == o.revision else {
            throw CB2Failure.changed
        }
        let binding = CB2CaptionTransfer.Binding(delivery:o.delivery,generation:o.generation,choice:choice,
                                                  lang:proof.selection.lang,role:proof.selection.role)
        let transfer = try CB2CaptionTransfer(binding:binding,selection:proof.selection,
                                              receipt:proof.receipt,text:proof.text,id:CB2Wire.nonce())
        func valid() throws {
            try check(job)
            guard current(), proof.expiresAt > Int(Date().timeIntervalSince1970) else { throw CB2Failure.changed }
        }
        try valid()
        let stillWanted: @MainActor () -> Bool = {
            current() && proof.expiresAt > Int(Date().timeIntervalSince1970)
        }
        do {
            _ = try await send(job,"select",["lang":binding.lang,"role":binding.role],choice:choice,
                               beforeDispatch:stillWanted)
            try valid()
            let end = nowMs + 3000
            while !transfer.ready(current:binding) {
                try valid()
                let body = try transfer.nextBody(current:binding,nowMs:nowMs)
                let left = Int(end - nowMs)
                guard left > 0 else { throw CB2Failure.expired }
                let ack = try await send(job,"text",body,choice:choice,timeout:min(1400,left)) { [weak self] in
                    guard let self, self.nowMs < end else { return false }
                    return stillWanted()
                }
                try valid()
                try transfer.accept(ack.acknowledgment(),current:binding,nowMs:nowMs)
            }
            try valid()
            guard var live = owner, live.delivery == o.delivery else { throw CB2Failure.changed }
            live.choice = choice
            if live.loadIssued { try CB2Vault.write(live) }
            owner = live
            let observed = try await read(job)
            try valid()
            guard observed.choice == choice, !observed.pending, observed.text == "ready" else {
                throw CB2Failure.uncertain
            }
        } catch {
            // A commit can reach the renderer while the last ACK is lost.
            // Reconcile on the old choice, never retransmit or auto-LOAD.
            // The one-way discard is fenced by this same job/lease/choice.
            // A cancellation may only retire a stage, never a committed track.
            if operation == job {
                await Task { @MainActor [weak self] in
                    guard let self, self.operation == job else { return }
                    _ = try? await self.send(job,"discard",choice:choice,timeout:600)
                    _ = try? await self.read(job,reconcile:true)
                }.value
            }
            throw error
        }
    }
#if CAST_R8_INPLACE
    func start(_ request:any CB2PlayableRequest, startup:CB2R8StartupSample.Sink?) async throws -> CB2Status {
        try await CB2R8StartupSample.$cast.withValue(startup) { try await start(request) }
    }
#endif
    func start(_ request:any CB2PlayableRequest) async throws -> CB2Status {
#if CAST_R8_INPLACE
        guard !R8InPlaceBoot.restoreOnly, try CB2Vault.r8ResumeHint()==nil else { throw CB2Failure.busy }
        var bindTiming:CB2R8StartupSample.Stamp?
        var loadTiming:CB2R8StartupSample.Stamp?
        var statusTiming:CB2R8StartupSample.Stamp?
        defer {
            bindTiming?.finish(false)
            loadTiming?.finish(false)
            statusTiming?.finish(false)
        }
#endif
        let job = try begin(); defer { finish(job) }
        try request.validate()
        guard owner == nil, try CB2Vault.read(scope) == nil else { throw CB2Failure.busy }
        try request.begin()
#if CAST_R8_INPLACE
        // The authorization to read DASH bytes is separately bounded by
        // mediaUntil. A paused or ended delivery may still need STOP/status
        // after that resource deadline; do not expire the control key then.
#endif
        let o = CB2Owner(scope:scope, delivery:try CB2Wire.nonce(), audio:request.audio, source:request.source,
                         revision:request.revision, generation:1, expires:Int(Date().timeIntervalSince1970)+86_400,
                         choice:try CB2Wire.nonce(), loadIssued:false, secret:P256.Signing.PrivateKey().rawRepresentation)
        // A pre-LOAD bind has no authority to start media. Its key is
        // deliberately volatile: before an irreversible send the receiver
        // owns at most a 60s staging record, never a film to recover.
        func current() -> Bool { (try? request.validate()) != nil }
        do {
#if CAST_R8_INPLACE
            bindTiming=CB2R8StartupSample.beginCast(.castBind)
#endif
            _ = try await pair(job,with:o,fresh:true,current:current,sourceProof:request.sourceProof)
#if CAST_R8_INPLACE
            bindTiming?.finish(true);bindTiming=nil
#endif
            try request.validate()
            if let proof=request.openingText,request.sourceProof=="mpd256" {
                try await captions(job,proof:proof,choice:o.choice,current:current)
            } else if request.openingText==nil,request.sourceProof=="r8mpd1" {
                // A separate local user action approved A/V-only. Signed
                // OFF uses the original choice before the one R8 LOAD.
                _ = try await send(job,"off",["explicit":true],choice:o.choice,beforeDispatch:current)
                try request.validate()
                let check = try await read(job)
                guard check.text=="off",check.choice==o.choice,!check.pending else { throw CB2Failure.uncertain }
            } else { throw CB2Failure.rejected }
            try request.validate()
            try check(job)
            var issued = o; issued.loadIssued = true
            try CB2Vault.write(issued); owner = issued
        } catch {
#if CAST_R8_INPLACE
            bindTiming?.finish(false);bindTiming=nil
#endif
            // Release a proven, empty staging session, never another delivery.
            if operation == job, owner?.delivery == o.delivery, owner?.loadIssued == false {
                await Task { @MainActor [weak self] in
                    guard let self, self.operation == job, self.owner?.delivery == o.delivery,
                          self.owner?.loadIssued == false else { return }
                    _ = try? await self.send(job,"stop",timeout:600)
                }.value
            }
            if operation == job { detach() }
            throw error
        }
        // Persist before the single LOAD. A lost ACK can only trigger a
        // signed read under that key; no speculative replay or fallback.
        let savedScope = scope
        var attempted = false
#if CAST_R8_INPLACE
        var hintReserved=false
#endif
        do {
            try request.validate() // after Keychain, before encoding
#if CAST_R8_INPLACE
            loadTiming=CB2R8StartupSample.beginCast(.castLoadReply)
#endif
            let m = try await send(job,"load",request.loadBody) { [weak self] in
                guard let self, self.owner?.delivery == o.delivery,
                      self.scope == savedScope, self.owner?.choice == o.choice,
                      self.owner?.loadIssued == true, current() else { return false }
#if CAST_R8_INPLACE
                if request.sourceProof=="r8mpd1" {
                    // This callback returns directly into sendTextMessage on
                    // the main actor. No flash write during the async staging.
                    do { try CB2Vault.reserveR8Hint(expires:o.expires);hintReserved=true }
                    catch { return false }
                    guard (try? self.check(job)) != nil,current() else { return false }
                }
#endif
                attempted = true
                return true
            }
#if CAST_R8_INPLACE
            loadTiming?.finish(true);loadTiming=nil
#endif
            guard m.accepted == true else { throw CB2Failure.uncertain }
            // Once emitted, expiry does not license a resend or a fresh route.
            // Read only what that same owner actually has.
#if CAST_R8_INPLACE
            statusTiming=CB2R8StartupSample.beginCast(.castInitialStatus)
            let result=try await read(job)
            statusTiming?.finish(true);statusTiming=nil
            return result
#else
            return try await read(job)
#endif
        } catch {
#if CAST_R8_INPLACE
            loadTiming?.finish(false);loadTiming=nil
            statusTiming?.finish(false);statusTiming=nil
            // Clear only the hint this attempt reserved and only if the final
            // synchronous dispatch fence did not grant permission to send.
            if !attempted && hintReserved { try? CB2Vault.clearR8Hint(expires:o.expires) }
#endif
            if !attempted, let stored = try? CB2Vault.read(savedScope), stored.delivery == o.delivery {
                try? CB2Vault.clear(savedScope)
                if operation == job, owner?.delivery == o.delivery {
                    await Task { @MainActor [weak self] in
                        guard let self, self.operation == job, self.owner?.delivery == o.delivery else { return }
                        _ = try? await self.send(job,"stop",timeout:600)
                    }.value
                    if operation == job, owner?.delivery == o.delivery { detach() }
                }
            }
            throw error
        }
    }
    func restore(expected:String? = nil, deadline:TimeInterval? = nil) async throws -> CB2Status {
        let job = try begin(); defer { finish(job) }
        guard let o = try CB2Vault.read(scope), expected == nil || expected == o.delivery
            else { throw CB2Failure.unavailable }
        return try await pair(job,with:o,fresh:false,current:{ [weak self] in
            self?.ownsPanel(expected ?? o.delivery) == true
        },deadline:deadline)
    }
    // No pairing, restore, state update, control dispatch or retry on this path.
    func fieldReport(expected:String, current:@escaping @MainActor () -> Bool) async throws -> Data {
        guard current(), connected, ownsPanel(expected), owner?.delivery == expected else {
            throw CB2Failure.changed
        }
        let job = try begin(); defer { finish(job) }
        let r = try await send(job,"status",["report":true],beforeDispatch:{ [weak self] in
            self?.delivery == expected && current()
        })
        guard current(), ownsPanel(expected), owner?.delivery == expected,
              let rows = r.summary, Set(rows.keys) == CB2Wire.fieldKeys,
              let v = rows["format"], v == 1, let loads = rows["loads"], loads == 1
              else { throw CB2Failure.invalid }
        struct Export: Encodable {
            let version = "r7.receiver.1"
            let origin = "acceptedDashLoad"
            let hardwareVerified = false
            let displayVerified = false
            let observations: [String:Int?]
        }
        return try JSONEncoder().encode(Export(observations:rows))
    }
    func verify() async throws -> CB2Status {
        let job = try begin(); defer { finish(job) }
        return try await read(job,reconcile:true,timeout:550)
    }
    func replaceText(_ proof:CB2CaptionEvidence, current: @escaping @MainActor () -> Bool) async throws -> CB2Status {
        let job = try begin(); defer { finish(job) }
        try await captions(job,proof:proof,choice:CB2Wire.nonce(),current:current)
        guard let s = status else { throw CB2Failure.uncertain }
        return s
    }
    enum Control { case play, pause, toggle, seek(Int), volume(Int), stop, explicitTextOff }
    func perform(_ action:Control) async throws -> CB2Status? {
        let job = try begin(); defer { finish(job) }
        var body: [String:Any] = [:]
        let command: String
        switch action {
        case .toggle:
            let s = try await read(job)
            guard s.controlsProven else { throw CB2Failure.uncertain }
            command = s.state == "paused" ? "play" : "pause"
        case .pause: command = "pause"
        case .play: command = "play"
        case .seek(let ms):
            guard (0..<172_800_000).contains(ms) else { throw CB2Failure.invalid }
            command = "seek"; body["positionMs"] = ms
        case .volume(let level):
            guard (0...1000).contains(level) else { throw CB2Failure.invalid }
            command = "volume"; body["level"] = level
        case .stop: command = "stop"
        case .explicitTextOff:
            let next = try CB2Wire.nonce()
            _ = try await send(job,"off",["explicit":true],choice:next)
            let s = try await read(job,reconcile:true)
            guard s.choice == next, !s.pending, s.text == "off" else { throw CB2Failure.uncertain }
            return s
        }
        let r = try await send(job,command,body)
        if case .volume(let level) = action {
            guard r.level == level else { throw CB2Failure.uncertain }
        } else { guard r.accepted == true else { throw CB2Failure.uncertain } }
        if case .stop = action {
#if CAST_R8_INPLACE
            let expiry=owner?.expires
            try CB2Vault.clear(scope)
            if let expiry { try? CB2Vault.clearR8Hint(expires:expiry) }
            detach(); return nil
#else
            try CB2Vault.clear(scope); detach(); return nil
#endif
        }
        return try await read(job)
    }
}
#endif
