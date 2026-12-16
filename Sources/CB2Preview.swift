// Isolated preview entry, never selected by a URL or by the production build.
// No competing legacy player, automatic conversion or unscoped remote command.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CryptoKit
import SwiftUI
import GoogleCast
import ActivityKit
import UIKit

@MainActor final class CB2PreviewModel: ObservableObject {
    static let shared = CB2PreviewModel()
    private let sender = CB2Sender()
    private var watch: Task<Void,Never>?
    private var processing = false
    @Published private var foregroundVisit = UUID()
    @Published private(set) var exportNotice: String?
#if CAST_R8_INPLACE
    @Published private(set) var firstPlay=CB2R8FirstPlayReport()
    @Published private(set) var firstPlayCopied=false
    private var firstPlayPoint=CB2R8FirstPlayReport.Point.pick
    private var firstPlayOwner:String?
    private var firstPlayAttempt:UUID?
    private weak var firstPlayRequest:CB2R8Request?
    private func reportAttempt(for request:any CB2PlayableRequest)->UUID? {
        guard let bound=firstPlayRequest,bound === request else { return nil }
        return firstPlayAttempt
    }
    func preparedR8FirstPlay(_ request:CB2R8Request,attempt:UUID) {
        guard firstPlayAttempt == attempt else { return }
        firstPlayRequest=request
        reportR8(attempt,.requestReady)
    }
    func beginFirstPlayReport(_ attempt:UUID) {
        firstPlay=CB2R8FirstPlayReport();firstPlayCopied=false;firstPlayOwner=nil
        firstPlayRequest=nil;firstPlayAttempt=attempt
        reportR8(attempt,.pick)
    }
    func reportR8(_ attempt:UUID?,_ point:CB2R8FirstPlayReport.Point,_ result:CB2R8FirstPlayReport.Result = .progress) {
        guard let attempt, firstPlayAttempt == attempt else { return }
        firstPlayPoint=point
        let previousCount=firstPlay.events.count
        firstPlay.record(point,result,at:uptime)
        if firstPlay.events.count != previousCount { firstPlayCopied=false }
    }
    func firstPlayIssue(_ error:Error, attempt:UUID?) {
        let issue:CB2R8FirstPlayReport.Result
        switch error {
        case is CancellationError: issue = .cancelled
        case let err as URLError:
            issue = err.code == .timedOut ? .timeout : err.code == .cancelled ? .cancelled : .network
        case let err as CB2R8IntakeFailure:
            switch err {
            case .timeout: issue = .timeout
            case .association,.pick: issue = .notMatched
            case .format,.variant: issue = .unsupported
            case .gateway,.resource: issue = .responseRefused
            case .account,.shape: issue = .invalid
            }
        default: issue = .notConfirmed
        }
        reportR8(attempt,firstPlayPoint,issue)
    }
    func copyFirstPlay() {
        guard UIApplication.shared.applicationState == .active,let text=firstPlay.encoded() else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text":text]],
            options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
        firstPlayCopied=true
    }
#endif
    // Explicit, foreground-only. The watch loop never creates a report, never
    // writes to the pasteboard and does not add a background heartbeat.
    func copyFieldReport(_ expected:String) {
        guard !processing, delivery == expected, sender.delivery == expected,
              UIApplication.shared.applicationState == .active else { return }
        let visit = foregroundVisit
        let live: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.foregroundVisit == visit && self.delivery == expected &&
                self.sender.delivery == expected && UIApplication.shared.applicationState == .active &&
                self.sender.connected
        }
        exportNotice = nil
        processing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.processing = false }
            do {
                if let shared = self.poll {
                    self.poll = nil
                    _ = try await shared.work.value
                }
                try Task.checkCancellation()
                guard live() else { return }
                let data = try await self.sender.fieldReport(expected:expected,current:live)
                try Task.checkCancellation()
                guard live(), let text = String(data:data,encoding:.utf8) else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text":text]],
                    options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
                self.exportNotice = "Dati anonimi copiati per 5 minuti."
            } catch {
                if live() { self.exportNotice = "Dati della prova non disponibili." }
            }
        }
    }
    private var poll: (id:UUID, work:Task<CB2Status, Error>)?
    // Prepared only by the native collector. A failed replacement always
    // withdraws the previous offer; reselecting A creates a new visit.
    private let selection = CB2Selection()
    private var offer: CB2Request?
    @Published private(set) var offered: UUID?
    // The preview has its own app identity and intentionally does not
    // register the retail deep link. The trusted, pre-armed native owner
    // must independently hold these observations. No clipboard payload,
    // Scriptable report or current catalogue can construct this intake.
    private var reference: CB2Selection.ReturnReference?
    @Published private(set) var checkingReturn: UUID?

    func collectNativeReturn(expected:CB2Selection.Attempt,
                             handoff:BridgeHandoff, unfiltered:AddonResponse,
                             origin:CB2Selection.Origin, original:CB2Selection.Original,
                             inspection:RDPreparedMedia, program:CB2Selection.Program,
                             captionTrack:String, text:CB2Selection.TextRecord,
                             material:CB2Selection.Prepared, signature:Data,
                             trustedIssuer:P256.Signing.PublicKey, positionMs:Int=0) async throws {
        guard selection.awaitingGesture(expected), !processing, delivery == nil,
              sender.delivery == nil, UIApplication.shared.applicationState == .active
        else { throw CB2Failure.changed }
        // Do not request a fresh source page. A late or different response's
        // ephemeral rowID will not match this unfiltered catalogue.
        let pick = try beginSelection(handoff,unfiltered:unfiltered,manualRow:original.row,
            expected:expected,origin:origin,trustedIssuer:trustedIssuer)
        try await acceptCollected(pick,original:original,inspection:inspection,program:program,
            captionTrack:captionTrack,text:text,material:material,signature:signature,
            trustedIssuer:trustedIssuer,positionMs:positionMs)
    }

    func dismissReturn(_ expected: UUID) {
        guard checkingReturn == expected, offer?.id == expected else { return }
        withdrawOffer()
        if delivery == nil { message = "Nessuna nuova riproduzione." }
    }

    func confirmReturn(_ values:[String], for id:UUID, foreground:UUID) {
        guard foreground == foregroundVisit, checkingReturn == id,
              let request = offer, request.id == id, selection.offerID == id,
              offered == nil, !processing, delivery == nil, sender.delivery == nil,
              UIApplication.shared.applicationState == .active else { return }
        guard let reference, reference.matches(values,for:id), (try? request.validate()) != nil else {
            withdrawOffer()
            message = "La scelta è diversa o è scaduta. Riapri la sorgente."
            return
        }
        // Consume once for this foreground visit. Keep only the prior
        // digest for a fresh comparison if the phone leaves this app.
        // Never start, LOAD or auto-resume from paste.
        checkingReturn = nil
        offered = id
        message = "Il link corrisponde · Audio e sottotitoli della selezione"
    }
    var pasteVisit:UUID { foregroundVisit }

    func withdrawOffer() {
        reference = nil; checkingReturn = nil
        offered = nil
        offer?.withdraw()
        offer = nil
        selection.invalidate()
    }
    // These are in-process ingress points, not URL handlers. The selected
    // UUID is valid only in this original, unfiltered add-on response.
    func armSelection(accountRevision:String, epoch:CB2Selection.AccountEpoch,
                      trustedIssuer:P256.Signing.PublicKey) throws -> CB2Selection.Attempt {
        // A rejected new intent is not cancellation of the one that owns
        // an in-flight channel. Its owner can still explicitly revoke it.
        guard ReceiverConfiguration.independent, !processing, delivery == nil, sender.delivery == nil else { throw CB2Failure.busy }
        withdrawOffer()
        return try selection.arm(accountRevision:accountRevision,epoch:epoch,trustedIssuer:trustedIssuer)
    }
    private func beginSelection(_ handoff:BridgeHandoff, unfiltered:AddonResponse,
                        manualRow:UUID? = nil, expected:CB2Selection.Attempt, origin:CB2Selection.Origin,
                        trustedIssuer:P256.Signing.PublicKey) throws -> CB2Selection.Pick {
        guard selection.awaitingGesture(expected) else { throw CB2Failure.changed }
        guard delivery == nil else { throw CB2Failure.busy }
        message = "Verifico audio e sottotitoli."
        do { return try selection.select(handoff:handoff,unfiltered:unfiltered,manualRow:manualRow,
                                         expected:expected,origin:origin,trustedIssuer:trustedIssuer) }
        catch { message = "Non ho potuto confermare il file scelto."; throw error }
    }
    // Call only from the same authorized native collection. The collector
    // supplies trustedIssuer independently from both signed responses. It
    // must not substitute a similarly named download or call a service here.
    private func acceptCollected(_ pick:CB2Selection.Pick, original:CB2Selection.Original,
                         inspection:RDPreparedMedia, program:CB2Selection.Program,
                         captionTrack:String, text:CB2Selection.TextRecord,
                         material:CB2Selection.Prepared, signature:Data,
                         trustedIssuer:P256.Signing.PublicKey, positionMs:Int=0) async throws {
        let captured = foregroundVisit
        guard selection.current(pick), offered == nil, delivery == nil else { throw CB2Failure.changed }
        do {
            let c = try selection.identify(pick,original:original,inspection:inspection,
                                           program:program,captionTrack:captionTrack)
            let proof: CB2CaptionEvidence
            switch text {
            case .sidecar(let bytes,let record,let sig):
                proof = try CB2CaptionEvidence.verifySidecar(selection:c.subtitle, payload:bytes,
                    manifest:record,signature:sig,trustedIssuer:trustedIssuer,now:Int(Date().timeIntervalSince1970))
            case .embedded(let snapshot,let record):
                guard record.file == c.revision, record.episode == c.source,
                      Int64(record.objectBytes) == original.bytes,
                      String(record.objectSHA256.prefix(32)) == original.objectRevision
                else { throw CB2Failure.changed }
                proof = try await CB2CaptionEvidence.verifyEmbedded(selection:c.subtitle,
                    object:snapshot,proof:record) { [weak self] in self?.selection.current(c) == true }
            }
            try Task.checkCancellation()
            guard selection.current(c), delivery == nil else { throw CB2Failure.changed }
            let stamp=Int(Date().timeIntervalSince1970)
            let captions=try CB2CaptionEvidence.textGate(.requiredEnglish,expected:c.subtitle,proof:proof,now:stamp)
            guard captions.permitsOpening(now:stamp) else { throw CB2Failure.changed }
            let request = try selection.prepare(c,text:proof,material:material,signature:signature,
                                                 trustedIssuer:trustedIssuer,positionMs:positionMs)
            guard captured == foregroundVisit, sender.delivery == nil, !processing,
                  UIApplication.shared.applicationState == .active else { throw CB2Failure.changed }
            reference = try CB2Selection.ReturnReference(requestID:request.id,original:original)
            try stage(request)
        } catch {
            if selection.current(pick), offered == nil {
                withdrawOffer()
                message = "Audio o sottotitoli non verificati per questo file."
            }
            throw error
        }
    }
    private func stage(_ request:CB2Request) throws {
        guard selection.offerID == request.id, delivery == nil else { throw CB2Failure.changed }
        try request.validate()
        if offered != request.id { offer?.withdraw() }
        offer = request
        guard reference?.requestID == request.id else { throw CB2Failure.changed }
        checkingReturn = request.id
        message = "Verifica la versione prima di inviarla."
    }
    func acceptOffer(_ expected:UUID) {
        guard let request = offer, offered == expected, request.id == expected,
              selection.offerID == expected, delivery == nil, !processing else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        do { try request.validate() }
        catch {
            withdrawOffer()
            message = "La scelta è scaduta. Riapri il titolo."
            return
        }
        let foreground = foregroundVisit
        guard let target = try? sender.selectedTarget() else {
            // Definitely no messages sent. Do not spend or auto-start the
            // offer when a receiver appears. A new tap is still mandatory.
            message = "Seleziona la TV e riprova."
            return
        }
        processing = true
        reference = nil
        offer = nil; offered = nil
        do {
            try request.bindTarget { [weak self] in
                self?.foregroundVisit == foreground &&
                UIApplication.shared.applicationState == .active && target()
            }
        } catch {
            processing = false
            request.withdraw()
            message = "La TV o la scelta sono cambiate. Riapri il titolo."
            return
        }
        // The selected session and foreground epoch were bound synchronously,
        // before scheduling work that may execute on a later main-actor turn.
        Task { @MainActor in
            defer { processing = false }
            do { try await start(request) }
            catch {
                if delivery == nil, offered == nil, selection.offerID == expected {
                    message = "Avvio non confermato. Verifico lo stato della TV."
                }
            }
        }
    }
    // User action separate from native media intake. Capture the selected
    // TV on the tap, not after a suspension or before selecting the file.
    func acceptR8AV(_ request:CB2R8Request)->Bool {
#if CAST_R8_INPLACE
        let reportAttempt=reportAttempt(for:request)
        reportR8(reportAttempt,.castRequested)
        guard !R8InPlaceBoot.restoreOnly, !processing, delivery==nil, sender.delivery==nil, offered==nil,checkingReturn==nil,
              UIApplication.shared.applicationState == .active,
              let target=try? sender.selectedTarget() else {
            reportR8(reportAttempt,.castRequested,.notConfirmed)
            return false
        }
#else
        guard !processing, delivery==nil, sender.delivery==nil, offered==nil,checkingReturn==nil,
              UIApplication.shared.applicationState == .active,
              let target=try? sender.selectedTarget() else { return false }
#endif
        let visit=foregroundVisit
        do {
            try request.bindTarget { [weak self] in
                self?.foregroundVisit==visit && UIApplication.shared.applicationState == .active && target()
            }
        } catch { return false }
        processing=true
        message="Avvio la prova audio e video."
        Task { @MainActor in
            defer { processing=false }
            do { try await start(request) }
            catch {
#if CAST_R8_INPLACE
                firstPlayIssue(error,attempt:reportAttempt)
#endif
                if delivery==nil { message="Avvio non confermato. Nessun secondo invio automatico." }
            }
        }
        return true
    }
    private var nextRestore: TimeInterval = 0
    private var published: (String, Int, Bool, TimeInterval)?
    @Published private(set) var status: CB2Status?
    @Published private(set) var delivery: String?
    @Published private(set) var message = "Seleziona il ricevitore di prova."
    @Published private(set) var time = "–:––"
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private init() {}

    // Paste may confirm a previously observed master. Only a trusted
    // Swift caller with a still-current source and coverage proof can start it.
    private func start(_ request:any CB2PlayableRequest) async throws {
#if CAST_R8_INPLACE
        let attempt=request.sourceProof=="r8mpd1" ? reportAttempt(for:request) : nil
#endif
        try request.validate()
        if let busy = poll {
            poll = nil
            _ = try? await busy.work.value
        }
        try request.validate()
        guard UIApplication.shared.applicationState == .active else { throw CB2Failure.changed }
        try await attach()
        try request.validate()
#if CAST_R8_INPLACE
        reportR8(attempt,.channelReady)
#endif
        let result = try await sender.start(request)
        try request.validate()
#if CAST_R8_INPLACE
        if let attempt,firstPlayAttempt == attempt {
            firstPlayOwner=sender.delivery;reportR8(attempt,.receiverStatus)
        }
#endif
        await show(result)
    }
    // A future proof-producing R8 picker may call only this gate. Leave the
    // old controlled replacement capable of its pre-existing SDH/languages.
    func replaceVerifiedEnglish(_ proof:CB2CaptionEvidence, expected:CB2CaptionEvidence.Selection,
                                current:@escaping @MainActor ()->Bool) async throws {
        try proof.checkEnglish(expected,now:Int(Date().timeIntervalSince1970))
        try await replaceText(proof,current:current)
    }
    func replaceText(_ proof:CB2CaptionEvidence, current: @escaping @MainActor () -> Bool) async throws {
        guard !processing, current(), UIApplication.shared.applicationState == .active,
              let expected = delivery, sender.delivery == expected else { throw CB2Failure.busy }
        processing = true; defer { processing = false }
        let foreground = foregroundVisit
        let stillCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self, self.foregroundVisit == foreground, self.delivery == expected, self.sender.delivery == expected,
                  UIApplication.shared.applicationState == .active, current() else { return false }
            // No synchronous Keychain lookup on each message or ACK.
            return true
        }
        // Coalesce only a pending observation of this same delivery. Do not
        // retry text messages, rotate a different binding, or queue media.
        if let shared = poll {
            poll = nil
            _ = try await shared.work.value
        }
        try Task.checkCancellation()
        guard stillCurrent(), sender.ownsPanel(expected) else { throw CB2Failure.changed }
        let result = try await sender.replaceText(proof,current:stillCurrent)
        guard stillCurrent(), sender.ownsPanel(expected) else { throw CB2Failure.changed }
        await show(result)
    }
    func active(_ flag: Bool) {
        if !flag { foregroundVisit = UUID() }
        if !flag, let id = offered {
            offered = nil
            if reference?.requestID == id, offer?.id == id {
                checkingReturn = id
                message = "Ricontrolla la versione scelta."
            } else {
                withdrawOffer()
            }
        }
        watch?.cancel(); watch = nil
        // A claimed observation is no longer in poll. Only a background
        // read with no explicit claimant is retired; never touch playback.
        if let idle = poll {
            poll = nil
            idle.work.cancel()
        }
        guard flag, ReceiverConfiguration.independent else { return }
        nextRestore = 0
        watch = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
            }
        }
    }
    private func attach() async throws {
        guard ReceiverConfiguration.independent,
              let selected = GCKCastContext.sharedInstance().sessionManager.currentCastSession else {
            sender.detach(); throw CB2Failure.unavailable
        }
        try sender.attach(selected)
        for _ in 0..<10 {
            if sender.channelReady { return }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        if sender.channelReady { return } // include the 500 ms boundary
        throw CB2Failure.unavailable
    }
    private func monitor(expected:String? = nil) async throws -> CB2Status {
        let until = uptime + 1.95
        try await attach()
        try Task.checkCancellation()
        if let expected, !sender.ownsPanel(expected) { throw CB2Failure.changed }
        do {
            let state: CB2Status
            if sender.connected, let old = sender.delivery {
                do {
                    state = try await sender.verify()
                } catch {
                    // Exactly one read-only repair, including while a button is
                    // pressed from the lock screen. Never issue or retry a
                    // transport command as part of this reconnection.
                    try Task.checkCancellation()
                    guard sender.retireLease(of:old), sender.ownsPanel(old),
                          uptime < until, expected == nil || expected == old else { throw error }
                    state = try await sender.restore(expected:old,deadline:until)
                }
            } else {
                state = try await sender.restore(expected:expected,deadline:until)
            }
            try Task.checkCancellation()
            guard uptime <= until else { throw CB2Failure.expired }
            if let expected, !sender.ownsPanel(expected) { throw CB2Failure.changed }
            return state
        } catch CB2Failure.closed(let retired) {
            await endPanel(retired)
            throw CB2Failure.unavailable
        }
    }
    private func refresh() async {
        if !Task.isCancelled, let offer, (try? offer.validate()) == nil {
            withdrawOffer()
            message = "La scelta è scaduta. Riapri il titolo."
        }
        guard !Task.isCancelled, !processing, !sender.busy, poll == nil,
              UIApplication.shared.applicationState == .active, uptime >= nextRestore else { return }
        // Coalesce only observation. One explicit gesture can take ownership
        // of this read; no queued media commands and no second RESTORE.
        let id = UUID()
        let work = Task { @MainActor [weak self] () throws -> CB2Status in
            guard let self else { throw CB2Failure.changed }
            return try await self.monitor()
        }
        poll = (id,work)
        do {
            let state = try await work.value
            guard poll?.id == id else { return }
            try Task.checkCancellation()
            poll = nil
            guard sender.delivery != nil, !processing else { return }
            await show(state)
        } catch {
            guard poll?.id == id else { return }
            poll = nil
            if Task.isCancelled { return }
            // No blind replay after a lost response. Rotate the lease on
            // the next bounded reconnect attempt, not the playback session.
            sender.detach(); nextRestore = uptime + 2
            unknown()
        }
    }
    private func unknown() {
        exportNotice = nil; status = nil; delivery = nil; time = "–:––"
        if offered != nil, selection.offerID == offered { return }
        if checkingReturn != nil, selection.offerID == checkingReturn { return }
        message = ReceiverConfiguration.independent ? "In attesa della sessione TV." : "Ricevitore di prova non configurato."
    }
    private func show(_ state:CB2Status) async {
        guard let owner = sender.delivery else { unknown(); return }
        if owner != delivery { exportNotice = nil }
        if checkingReturn != nil || offered != nil { withdrawOffer() }
        status = state; delivery = owner
#if CAST_R8_INPLACE
        if owner == firstPlayOwner, state.route=="dash", state.state=="playing", state.proven,
           firstPlay.events.contains(where:{$0.point == .channelReady && $0.result == .progress}) {
            reportR8(firstPlayAttempt,.videoClockObserved)
        }
#endif
        guard state.controlsProven, let ms = state.positionMs else {
            message = state.state == "ended" ? "Riproduzione terminata." : "Posizione TV da confermare."
            time = "–:––"
            if state.state == "ended" || state.state == "failed" { await endPanel(owner) }
            return
        }
        let playing = state.state == "playing"
        time = String(format:"%d:%02d:%02d",ms/3_600_000,(ms/60_000)%60,(ms/1000)%60)
        message = state.commandError=="notMoved" ? "Salto non disponibile. La posizione non è cambiata." :
            (playing ? "In riproduzione sulla TV." : "In pausa sulla TV.")
#if !CAST_R8_INPLACE
        if #available(iOS 17.0,*) {
            if let old = published, old.0 == owner, old.2 == playing, uptime - old.3 < 12,
               abs(Double(ms - old.1) - (playing ? (uptime - old.3)*1000 : 0)) < 500 { return }
            let now = Date()
            let state = CastActivityAttributes.ContentState(status:message, playing:playing,
                position:Double(ms)/1000, duration:Double(state.durationMs ?? 0)/1000, updatedAt:now,
                title:"Cast Bridge",skipSeconds:Int(PlaybackPreferences.seekStep()), previewDelivery:owner)
            // Extrapolation on the panel is visual only, never a seek basis.
            let data = ActivityContent(state:state,staleDate:now.addingTimeInterval(30))
            // Only a proved replacement can retire this preview's older panel.
            // Do not touch activities created for another receiver or app mode.
            for stale in Activity<CastActivityAttributes>.activities {
                if let old = stale.content.state.previewDelivery, old != owner {
                    await stale.end(nil,dismissalPolicy:.immediate)
                    guard sender.delivery == owner else { return }
                }
            }
            let panels = Activity<CastActivityAttributes>.activities
            if let panel = panels.first(where:{ $0.content.state.previewDelivery == owner }) {
                await panel.update(data)
            } else if panels.isEmpty, UIApplication.shared.applicationState == .active,
                      ActivityAuthorizationInfo().areActivitiesEnabled {
                do {
                    _ = try Activity<CastActivityAttributes>.request(attributes:.init(title:"Cast Bridge"),content:data,pushType:nil)
                } catch { return }
            } else { return }
            published = (owner,ms,playing,uptime)
        }
#endif
    }
    private func endPanel(_ owner:String) async {
        if #available(iOS 17.0,*) {
            for panel in Activity<CastActivityAttributes>.activities where panel.content.state.previewDelivery == owner {
                await panel.end(nil,dismissalPolicy:.immediate)
            }
        }
        published = nil
    }
    // Same command vocabulary as the production panel, but every preview
    // intent carries its own immutable delivery. Unscoped commands fail closed.
    func control(_ command:String, on expected:String) async -> Bool {
        guard !processing, (poll != nil || !sender.busy), CB2Wire.opaque(expected),
              delivery == nil || delivery == expected else { return false }
        processing = true; defer { processing = false }
        let lease = CastBackgroundLease(name:"TV control") { [weak self] in self?.sender.detach() }
        defer { lease.end() }
        guard UIApplication.shared.applicationState == .active || lease.valid else { return false }
        do {
            let observed: CB2Status
            if let shared = poll {
                guard sender.delivery == nil || sender.delivery == expected else { return false }
                poll = nil
                observed = try await shared.work.value
            } else {
                observed = try await monitor(expected:expected)
            }
            try Task.checkCancellation()
            guard sender.ownsPanel(expected), sender.delivery == expected else { return false }
            let action: CB2Sender.Control
            switch command {
            case "stop": action = .stop
            case "toggle":
                guard observed.controlsProven else { return false }
                action = observed.state == "playing" ? .pause : .play
            case "forward","back":
                guard observed.controlsProven, let p = observed.positionMs else { return false }
                let offset = Int(PlaybackPreferences.seekStep() * 1000)
                let ceiling=observed.durationMs.map { max(0,$0-1) } ?? 43_200_000
                action = .seek(max(0,min(ceiling,p+(command == "forward" ? offset : -offset))))
            case "pause": action = .pause
            case "play": action = .play
            default:
                if command.hasPrefix("seek:"), let s = Double(command.dropFirst(5)),
                   s.isFinite, (0..<172800).contains(s) {
                    action = .seek(Int((s*1000).rounded()))
                } else if command.hasPrefix("volume:"), let n = Int(command.dropFirst(7)),(0...1000).contains(n) {
                    action = .volume(n)
                } else { return false }
            }
            guard sender.delivery == expected else { return false }
            if let s = try await sender.perform(action) { await show(s) }
            else { unknown(); await endPanel(expected) }
            return true // accepted or observed; show() independently validates progress.
        } catch {
            // The KEY is retained even on STOP timeout. No replay. The next
            // gesture or foreground poll can ask for an authenticated receipt.
            sender.retireLease(of:expected)
            if delivery == expected { unknown() }
            return false
        }
    }
}

@MainActor struct CB2PreviewView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = CB2PreviewModel.shared
    var body: some View {
        VStack(spacing:24) {
            HStack { Text("Cast Bridge").font(.title2.bold()); Spacer()
#if CAST_R8_INPLACE
                if ReceiverConfiguration.independent && !R8InPlaceBoot.restoreOnly {
                    CastButton().frame(width:44,height:44)
                }
#else
                if ReceiverConfiguration.independent { CastButton().frame(width:44,height:44) }
#endif
            }
            Spacer()
            Image(systemName:"tv").font(.system(size:44))
            Text(model.message).font(.headline).multilineTextAlignment(.center)
            Text(model.time).monospacedDigit().font(.largeTitle)
#if CAST_R8_INPLACE
            if !model.firstPlay.events.isEmpty {
                Button("Copia diagnostica di avvio") { model.copyFirstPlay() }.font(.subheadline)
                if model.firstPlayCopied { Text("Rapporto anonimo copiato sul telefono.").font(.caption) }
            }
#endif
            if let id = model.checkingReturn, model.delivery == nil {
                let visit = model.pasteVisit
                VStack(spacing:10) {
                    Text("Da Stremio").font(.headline)
                    Text("Confronta sul telefono il link del video scelto. Non verrà aperto né inviato.")
                        .font(.subheadline).multilineTextAlignment(.center)
                    PasteButton(payloadType:String.self) { values in
                        model.confirmReturn(values,for:id,foreground:visit)
                    }.id(visit)
                    Button("Annulla") { model.dismissReturn(id) }.buttonStyle(.bordered)
                }
            }

            if let id = model.offered, model.delivery == nil {
                Button("Riproduci sulla TV") { model.acceptOffer(id) }
                    .buttonStyle(.borderedProminent)
            }
#if CAST_R8_INPLACE
            if R8InPlaceBoot.restoreOnly {
                if model.delivery==nil {
                    Text("Attendo la sessione già aperta; non avvierò un altro video.").font(.caption)
                }
            } else if model.delivery == nil, model.offered == nil, model.checkingReturn == nil {
                CB2R8IntakeView(model:model)
            }
#else
            if model.delivery == nil, model.offered == nil, model.checkingReturn == nil {
                CB2R8IntakeView(model:model)
            }
#endif
            if let delivery = model.delivery {
                HStack(spacing:28) {
                    control("back","gobackward","Indietro",delivery)
                    control("toggle",model.status?.state == "playing" ? "pause.fill":"play.fill","Riproduci o metti in pausa",delivery)
                    control("forward","goforward","Avanti",delivery)
                    control("stop","stop.fill","Interrompi",delivery)
                }.font(.title2)
                if model.status?.route == "dash" {
                    Button("Copia dati di prova") { model.copyFieldReport(delivery) }
                        .font(.subheadline)
                    if let note = model.exportNotice { Text(note).font(.caption) }
                }
                if let level = model.status?.volume {
                    HStack {
                        control("volume:"+String(max(0,level-50)),"speaker.minus","Riduci volume",delivery)
                        Text("\(level/10)%").monospacedDigit()
                        control("volume:"+String(min(1000,level+50)),"speaker.plus","Aumenta volume",delivery)
                    }
                }
            }
            Spacer()
        }.padding(24).preferredColorScheme(.dark)
            .onAppear { model.active(phase == .active) }
            .onChange(of:phase) { model.active($0 == .active) }
            .onDisappear { model.active(false) }
    }
    private func control(_ command:String,_ icon:String,_ label:String,_ owner:String) -> some View {
        Button { Task { _ = await model.control(command,on:owner) } } label: {
            Image(systemName:icon).frame(minWidth:44,minHeight:44)
        }.accessibilityLabel(label)
    }
}

@MainActor private struct CB2R8IntakeView: View {
    @Environment(\.scenePhase) private var phase
    let model:CB2PreviewModel
    @State private var key=""
#if CAST_R8_INPLACE
    @State private var savedAccess=false
#endif
    @State private var master:String?
    @State private var candidate:CB2R8Intake.Choice?
    @State private var prepared:CB2R8Request?
    @State private var nonce=UUID()
    @State private var busy=false
    @State private var consumed=false
    @State private var notice="Copia in Stremio il link diretto del video scelto."
    @State private var work:Task<Void,Never>?

    var body: some View {
        VStack(spacing:8) {
            Text("Da Stremio · Prova audio e video").font(.subheadline.bold())
            Text(notice).font(.footnote).multilineTextAlignment(.center)
            if master==nil && !busy && !consumed && prepared==nil {
                PasteButton(payloadType:String.self) { values in
#if CAST_R8_INPLACE
                    let attempt=UUID()
                    if phase == .active { model.beginFirstPlayReport(attempt) }
#endif
                    guard phase == .active, values.count==1,let value=values.first,
                          CB2R8Policy.locator(value,stream:false) != nil else {
#if CAST_R8_INPLACE
                        if phase == .active { model.reportR8(attempt,.pick,.notMatched) }
#endif
                        notice="Serve il link diretto della sorgente, non il nome o il ticket."
                        return
                    }
#if CAST_R8_INPLACE
                    nonce=attempt;master=value
#else
                    nonce=UUID();master=value
#endif
                    notice="Link acquisito. Verifico solo questa sorgente nel tuo account."
                }
            }
            if master != nil && prepared == nil && !consumed {
#if CAST_R8_INPLACE
                if candidate==nil {
                    Button("Verifica con l’accesso già salvato") { checkSavingChoice(true) }
                        .buttonStyle(.bordered).disabled(busy)
                }
#endif
                SecureField("Chiave Real-Debrid",text:$key)
                    .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder).disabled(busy || candidate != nil)
                if candidate==nil {
                    #if CAST_R8_INPLACE
                    Button("Verifica con la chiave inserita") { checkSavingChoice(false) }
                        .buttonStyle(.bordered).disabled(busy || !CB2R8Policy.credential(key))
#else
                    Button("Verifica la sorgente esatta") { check() }
                        .buttonStyle(.bordered).disabled(busy || !CB2R8Policy.credential(key))
#endif
                }
            }
            if candidate != nil && !consumed && !busy {
                Text("La prova chiede una conversione della sola sorgente scelta. L’audio originale e i sottotitoli non sono verificati.").font(.caption)
                Button("Prepara la prova senza sottotitoli") { prepare() }
                    .buttonStyle(.bordered)
            }
            if let prepared, !consumed {
                Button("Riproduci sulla TV") {
                    if model.acceptR8AV(prepared) {
                        consumed=true
                        notice="Richiesta di avvio in corso. Il primo fotogramma non è ancora confermato."
                    } else { notice="Seleziona la TV di prova, oppure riparti se la scelta è scaduta." }
                }.buttonStyle(.borderedProminent)
            }
            if busy { ProgressView() }
            if master != nil || prepared != nil || busy || consumed {
                Button(consumed ? "Nuova prova" : "Annulla") { reset() }.font(.caption)
            }
        }
        .onChange(of:phase) { if $0 == .background { reset() } }
        .onDisappear { reset() }
    }
    private func reset() {
        nonce=UUID();work?.cancel();work=nil
        prepared?.withdraw();prepared=nil
        master=nil;key="";candidate=nil;busy=false;consumed=false
#if CAST_R8_INPLACE
        savedAccess=false
#endif
        notice="Copia in Stremio il link diretto del video scelto."
    }
    private func active(_ expected:UUID)->Bool {
        nonce==expected && phase == .active && UIApplication.shared.applicationState == .active
    }
#if CAST_R8_INPLACE
    private func checkSavingChoice(_ saved:Bool) {
        guard !busy,!consumed,master != nil,active(nonce) else { return }
        savedAccess=saved
        check()
    }
#endif
    private func check() {
#if CAST_R8_INPLACE
        guard !busy,!consumed,let master,active(nonce) else { return }
        let expected=nonce
        let credential:String
        do {
            if savedAccess { credential=try CB2R8SavedAccount.load() }
            else {
                guard CB2R8Policy.credential(key) else { return }
                credential=key
            }
        } catch {
            model.firstPlayIssue(error,attempt:expected)
            notice="Non c’è un accesso già salvato utilizzabile. Se vuoi, usa la chiave sul telefono."
            return
        }
        if savedAccess { key="" }
#else
        guard !busy,!consumed,let master,CB2R8Policy.credential(key) else { return }
        let expected=nonce,credential=key
#endif
        busy=true
        work=Task { @MainActor in
            defer { if nonce==expected { busy=false;work=nil } }
            do {
#if CAST_R8_INPLACE
                let intake=CB2R8Intake(step:{ stage in
                    if active(expected) { model.reportR8(expected,stage) }
                })
                let pick=try await intake.select(master:master,key:credential) { active(expected) }
#else
                let pick=try await CB2R8Intake().select(master:master,key:credential) { active(expected) }
#endif
                guard active(expected) else { return }
#if CAST_R8_INPLACE
                model.reportR8(expected,.sourceMatched)
#endif
                candidate=pick
                notice="Ho trovato lo stesso link nell’account. Nessun’altra versione verrà usata."
            } catch {
                if nonce==expected {
#if CAST_R8_INPLACE
                    model.firstPlayIssue(error,attempt:expected)
#endif
                    key=""
                    notice="Non ho confermato la sorgente o il formato. Non ho avviato conversioni."
                }
            }
        }
    }
    private func prepare() {
#if CAST_R8_INPLACE
        guard !busy,!consumed,let candidate,active(nonce) else { return }
        let credential:String
        do {
            if savedAccess { credential=try CB2R8SavedAccount.load() }
            else {
                guard CB2R8Policy.credential(key) else { return }
                credential=key
            }
        } catch {
            model.firstPlayIssue(error,attempt:nonce)
            notice="L’accesso salvato è cambiato o non è disponibile. Ricomincia con la stessa sorgente."
            return
        }
        guard let approval=try? CB2CaptionEvidence.textGate(.previewWithoutText,expected:nil,proof:nil,
                    now:Int(Date().timeIntervalSince1970)) else { return }
        let expected=nonce
#else
        guard !busy,!consumed,let candidate,CB2R8Policy.credential(key),
              let approval=try? CB2CaptionEvidence.textGate(.previewWithoutText,expected:nil,proof:nil,
                    now:Int(Date().timeIntervalSince1970)) else { return }
        let expected=nonce,credential=key
#endif
        self.candidate=nil;master=nil;key="";busy=true
        notice="Preparo una sola variante della sorgente."
        work=Task { @MainActor in
            defer { if nonce==expected { busy=false;work=nil } }
            do {
#if CAST_R8_INPLACE
                let intake=CB2R8Intake(step:{ stage in
                    if active(expected) { model.reportR8(expected,stage) }
                })
                let ready=try await intake.prepare(candidate,key:credential,approval:approval) { active(expected) }
#else
                let ready=try await CB2R8Intake().prepare(candidate,key:credential,approval:approval) { active(expected) }
#endif
                guard active(expected) else { return }
#if CAST_R8_INPLACE
                model.preparedR8FirstPlay(ready,attempt:expected)
#endif
                prepared=ready
                notice="Sorgente preparata. L’avvio e le immagini saranno verificati sul ricevitore."
            } catch {
                if nonce==expected {
#if CAST_R8_INPLACE
                    model.firstPlayIssue(error,attempt:expected)
#endif
                    consumed=true
                    notice="Non ho confermato la preparazione. Nessun tentativo automatico."
                }
            }
        }
    }
}
#endif
