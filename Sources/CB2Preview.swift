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
    @Published private(set) var receiverCheckText:String?
    // Capability-only on explicit tap: a selected exact Cast session is not
    // CAF readiness, a decoded frame, or permission to request media.
    // Capture a target before the one-gesture preparation. The qualifier
    // follows the same source visit, foreground visit and Cast session.
    func pinPrimaryTarget(for visit:UUID)->(@MainActor ()->Bool)? {
        guard ReceiverConfiguration.independent,!R8InPlaceBoot.restoreOnly,
              ownsSourceVisit(visit),UIApplication.shared.applicationState == .active,
              !processing,delivery==nil,sender.delivery==nil,offered==nil,checkingReturn==nil,
              (try? CB2Vault.r8ResumeHintAllowsNewPlayback()) == true,
              let selected=try? sender.selectedTarget() else { return nil }
        let foreground=foregroundVisit
        return { [weak self] in
            guard let self,self.foregroundVisit==foreground,self.ownsSourceVisit(visit),
                  UIApplication.shared.applicationState == .active else { return false }
            return selected()
        }
    }
    func hasExactTarget() -> Bool {
        guard UIApplication.shared.applicationState == .active,
              let scope=try? sender.selectedTarget() else { return false }
        return scope()
    }
    func checkReceiverWithoutMedia() {
        guard ReceiverConfiguration.independent,!R8InPlaceBoot.restoreOnly,
              UIApplication.shared.applicationState == .active,!processing,
              delivery==nil,sender.delivery==nil,activeSourceVisit==nil else { return }
        let attempt=UUID()
        firstPlay=CB2R8FirstPlayReport();firstPlayCopied=false;firstPlayOwner=nil
        firstPlayRequest=nil;firstPlayAttempt=attempt
        if let scope=try? sender.selectedTarget(),scope() {
            reportR8(attempt,.castProfileChecked)
            receiverCheckText="Ricevitore R8 selezionato. Nessun video è stato avviato."
        } else {
            reportR8(attempt,.castProfileChecked,.notConfirmed)
            receiverCheckText="Ricevitore R8 non confermato. Nessun video è stato avviato."
        }
    }
    private struct DirectOffer {
        let exact:String
        let scene:UUID
        let epoch:UUID
        let until:TimeInterval
    }
    private var incomingDirect:DirectOffer?
    private var incomingDirectPhase:ScenePhase?
    private var incomingExpiry:Task<Void,Never>?
    @Published private var incomingDirectEpoch:UUID?
    private var activeSourceVisit:UUID?
    private var directIdle:Bool {
        R8InPlaceBoot.route.value == .trial &&
        ReceiverConfiguration.independent && !R8InPlaceBoot.restoreOnly &&
        !processing && delivery==nil && sender.delivery==nil && offered==nil &&
        checkingReturn==nil && activeSourceVisit==nil
    }
    // Passive only, including UIKit's inactive-to-active transition: no
    // account read, verification, networking, or impact on an active delivery.
    func offerDirect(_ url:URL,scene:UUID,phase:ScenePhase) -> Bool {
        if let old=incomingDirect,uptime>=old.until { discardDirect(old.epoch,scene:old.scene) }
        let app=UIApplication.shared.applicationState
        guard directIdle,incomingDirect==nil,
              phase == .active || phase == .inactive,
              app == .active || app == .inactive,
              let exact=CB2R8DirectHandoff.candidate(url) else { return false }
        let offer=DirectOffer(exact:exact,scene:scene,epoch:UUID(),until:uptime+30)
        incomingDirect=offer
        let epoch=offer.epoch
        incomingExpiry=Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:30_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.discardDirect(epoch,scene:scene)
        }
        updateDirect(scene:scene,phase:phase)
        return true
    }
    func updateDirect(scene:UUID,phase:ScenePhase?=nil) {
        guard let offer=incomingDirect,offer.scene==scene else { return }
        // A notification can execute a closure from an older SwiftUI render.
        // On app activation use the scene phase last delivered by onChange.
        if let phase { incomingDirectPhase=phase }
        guard let phase=incomingDirectPhase else { return }
        let app=UIApplication.shared.applicationState
        if phase == .background || app == .background || uptime>=offer.until || !directIdle {
            discardDirect(offer.epoch,scene:scene)
        } else {
            incomingDirectEpoch=phase == .active && app == .active ? offer.epoch : nil
        }
    }
    func visibleDirect(scene:UUID?,phase:ScenePhase) -> UUID? {
        guard let offer=incomingDirect,offer.scene==scene,phase == .active,incomingDirectPhase == .active,
              UIApplication.shared.applicationState == .active,directIdle,uptime<offer.until,
              incomingDirectEpoch==offer.epoch else { return nil }
        return offer.epoch
    }
    func leaveDirect(scene:UUID) {
        guard let offer=incomingDirect,offer.scene==scene else { return }
        discardDirect(offer.epoch,scene:scene)
    }
    func discardDirect(_ expected:UUID,scene:UUID) {
        guard let offer=incomingDirect,offer.epoch==expected,offer.scene==scene else { return }
        incomingExpiry?.cancel();incomingExpiry=nil;incomingDirect=nil
        incomingDirectPhase=nil;incomingDirectEpoch=nil
    }
    func takeDirect(_ epoch:UUID,scene:UUID,phase:ScenePhase,for visit:UUID) -> String? {
        guard visibleDirect(scene:scene,phase:phase)==epoch,
              let offer=incomingDirect,claimSourceVisit(visit) else { return nil }
        return offer.exact
    }
    func claimSourceVisit(_ attempt:UUID)->Bool {
        guard activeSourceVisit==nil else { return false }
        activeSourceVisit=attempt
        if let offer=incomingDirect { discardDirect(offer.epoch,scene:offer.scene) }
        return true
    }
    func claimCatalogVisit(_ attempt:UUID)->Bool {
        guard directIdle,UIApplication.shared.applicationState == .active else { return false }
        return claimSourceVisit(attempt)
    }
    func ownsSourceVisit(_ attempt:UUID)->Bool { activeSourceVisit==attempt }
    func retireSourceVisit(_ attempt:UUID) {
        if activeSourceVisit==attempt { activeSourceVisit=nil }
    }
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
    func reportR8DeclaredText(_ attempt:UUID,_ declared:CB2R8MPD.TextInventory) {
        guard firstPlayAttempt == attempt else { return }
        if firstPlay.recordTextDeclarations(declared) { firstPlayCopied=false }
    }
    func startupObserver(_ attempt:UUID?)->CB2R8StartupSample.Sink? {
        guard let attempt else { return nil }
        return { [weak self] sample in
            guard let self, self.firstPlayAttempt==attempt,
                  UIApplication.shared.applicationState == .active else { return }
            if self.firstPlay.recordStartup(sample) { self.firstPlayCopied=false }
        }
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
#if CAST_R8_INPLACE
        let timing=startupObserver(attempt)
        try await CB2R8StartupSample.measure(.castAttach,timing) { try await attach() }
#else
        try await attach()
#endif
        try request.validate()
#if CAST_R8_INPLACE
        reportR8(attempt,.channelReady)
        let result = try await sender.start(request,startup:timing)
#else
        let result = try await sender.start(request)
#endif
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
        if !flag {
            foregroundVisit = UUID()
#if CAST_R8_INPLACE
            receiverCheckText=nil
#endif
        }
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
#if CAST_R8_INPLACE
        let ready = try sender.captureAttachment(selected)
        for attempt in 0...10 {
            try Task.checkCancellation()
            if try ready() { return }
            if attempt < 10 { try await Task.sleep(nanoseconds:50_000_000) }
        }
#else
        for _ in 0..<10 {
            if sender.channelReady { return }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        if sender.channelReady { return } // include the 500 ms boundary
#endif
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
#if CAST_R8_INPLACE
            R8InPlaceBoot.releaseRestoreAfterTerminal()
#endif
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
            else {
#if CAST_R8_INPLACE
                if case .stop = action { R8InPlaceBoot.releaseRestoreAfterTerminal() }
#endif
                unknown(); await endPanel(expected)
            }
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
#if CAST_R8_INPLACE
    @ObservedObject private var boot=R8InPlaceBoot.route
    private let directScene:UUID?
    init(directScene:UUID?=nil) { self.directScene=directScene }
#endif
    var body: some View {
        VStack(spacing:24) {
            HStack { Text("Cast Bridge").font(.title2.bold()); Spacer()
#if CAST_R8_INPLACE
                if ReceiverConfiguration.independent && !boot.restoreOnly {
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
            if boot.restoreOnly {
                if model.delivery==nil {
                    Text("Attendo la sessione già aperta; non avvierò un altro video.").font(.caption)
                }
            } else if model.delivery == nil, model.offered == nil, model.checkingReturn == nil {
                CB2R8IntakeView(model:model,directScene:directScene)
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
#if !CAST_R8_INPLACE
                if model.status?.route == "dash" {
                    Button("Copia dati di prova") { model.copyFieldReport(delivery) }
                        .font(.subheadline)
                    if let note = model.exportNotice { Text(note).font(.caption) }
                }
#endif
                if let level = model.status?.volume {
                    HStack {
                        control("volume:"+String(max(0,level-50)),"speaker.minus","Riduci volume",delivery)
                        Text("\(level/10)%").monospacedDigit()
                        control("volume:"+String(min(1000,level+50)),"speaker.plus","Aumenta volume",delivery)
                    }
                }
            }
#if CAST_R8_INPLACE
            diagnosticControls
#endif
            Spacer()
        }.padding(24).preferredColorScheme(.dark)
            .onAppear { model.active(phase == .active) }
            .onChange(of:phase) { model.active($0 == .active) }
            .onDisappear { model.active(false) }
    }
#if CAST_R8_INPLACE
    @ViewBuilder private var diagnosticControls:some View {
        let canCheck = !boot.restoreOnly && model.delivery==nil
        let canExportReceiver = model.delivery != nil && model.status?.route == "dash"
        if canCheck || canExportReceiver || !model.firstPlay.events.isEmpty {
            DisclosureGroup("Diagnostica") {
                if canCheck {
                    Button("Verifica ricevitore senza video") { model.checkReceiverWithoutMedia() }.font(.caption)
                    if let result=model.receiverCheckText { Text(result).font(.caption) }
                }
                if !model.firstPlay.events.isEmpty {
                    Button("Copia diagnostica di avvio") { model.copyFirstPlay() }.font(.caption)
                    if model.firstPlayCopied { Text("Rapporto anonimo copiato sul telefono.").font(.caption) }
                }
                if canExportReceiver,let delivery=model.delivery {
                    Button("Copia dati di prova") { model.copyFieldReport(delivery) }.font(.caption)
                    if let note=model.exportNotice { Text(note).font(.caption) }
                }
            }.font(.caption)
        }
    }
#endif
    private func control(_ command:String,_ icon:String,_ label:String,_ owner:String) -> some View {
        Button { Task { _ = await model.control(command,on:owner) } } label: {
            Image(systemName:icon).frame(minWidth:44,minHeight:44)
        }.accessibilityLabel(label)
    }
}

@MainActor private struct CB2R8IntakeView: View {
    @Environment(\.scenePhase) private var phase
    let model:CB2PreviewModel
#if CAST_R8_INPLACE
    private let directScene:UUID?
    init(model:CB2PreviewModel,directScene:UUID?=nil) {
        self.model=model;self.directScene=directScene
    }
#endif
    @State private var key=""
#if CAST_R8_INPLACE
    @State private var savedAccess=false
    @State private var catalogRows:[CB2R8Intake.CatalogPick]?
    @State private var catalogPickUntil:TimeInterval?
    @State private var catalogExpiry:Task<Void,Never>?
    @State private var singlePlayTarget:(@MainActor ()->Bool)?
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
#if CAST_R8_INPLACE
            Text("Sorgente · Prova audio e video").font(.subheadline.bold())
#else
            Text("Da Stremio · Prova audio e video").font(.subheadline.bold())
#endif
            Text(notice).font(.footnote).multilineTextAlignment(.center)
#if CAST_R8_INPLACE
            if phase == .active && UIApplication.shared.applicationState == .active &&
               !busy && !consumed && prepared==nil && candidate==nil && master==nil {
                if let rows=catalogRows {
                    if !rows.isEmpty {
                        ScrollView {
                            VStack(alignment:.leading,spacing:4) {
                                ForEach(rows) { row in
                                    Button { pickCatalog(row.id) } label: {
                                        VStack(alignment:.leading) {
                                            Text(row.name).fixedSize(horizontal:false,vertical:true)
                                            if let bytes=row.bytes { Text("\(bytes) byte").font(.caption) }
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                    }.buttonStyle(.bordered)
                                }
                            }
                        }.frame(maxHeight:200)
                            .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in
                                if catalogRows != nil { reset() }
                            }
                    }
                    Button("Chiudi i download") { reset() }.font(.caption)
                } else {
                    Button("Scegli dai Download Real-Debrid") { openCatalog() }.buttonStyle(.bordered)
                }
            }
#endif
            if master==nil && !busy && !consumed && prepared==nil {
#if CAST_R8_INPLACE
                if candidate==nil && catalogRows==nil { r8LinkIntake }
#else
                PasteButton(payloadType:String.self) { values in
                    guard phase == .active, values.count==1,let value=values.first,
                          CB2R8Policy.locator(value,stream:false) != nil else {
                        notice="Serve il link diretto della sorgente, non il nome o il ticket."
                        return
                    }
                    nonce=UUID();master=value
                    notice="Link acquisito. Verifico solo questa sorgente nel tuo account."
                }
#endif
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
#if CAST_R8_INPLACE
                Button("Riproduci senza sottotitoli") {
                    guard active(nonce),!busy,!consumed else { return }
                    guard let target=model.pinPrimaryTarget(for:nonce),target() else {
                        if !model.hasExactTarget() {
                            notice="Collega il ricevitore R8 prima di avviare. Non ho chiesto la conversione."
                        } else if (try? CB2Vault.r8ResumeHintAllowsNewPlayback()) != true {
                            notice="La sessione precedente o il suo stato salvato impediscono un nuovo avvio. Non ho chiesto la conversione."
                        } else {
                            notice="La sorgente o la sessione selezionata non sono più pronte per l’avvio. Non ho chiesto la conversione."
                        }
                        return
                    }
                    singlePlayTarget=target
                    prepare()
                }.buttonStyle(.borderedProminent)
                DisclosureGroup("Altre opzioni di prova") {
                    Button("Prepara la prova senza sottotitoli") {
                        singlePlayTarget=nil
                        prepare()
                    }.buttonStyle(.bordered)
                }.font(.caption)
#else
                Button("Prepara la prova senza sottotitoli") { prepare() }
                    .buttonStyle(.bordered)
#endif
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
#if CAST_R8_INPLACE
            if master==nil && prepared==nil && !busy && !consumed && candidate != nil {
                Button("Annulla") { reset() }.font(.caption)
            }
#endif
            if master != nil || prepared != nil || busy || consumed {
                Button(consumed ? "Nuova prova" : "Annulla") {
                    reset()
                }.font(.caption)
            }
        }
        .onChange(of:phase) { if $0 == .background { reset() } }
        .onDisappear { reset() }
    }
    private func reset() {
#if CAST_R8_INPLACE
        model.retireSourceVisit(nonce)
#endif
        nonce=UUID();work?.cancel();work=nil
        prepared?.withdraw();prepared=nil
        master=nil;key="";candidate=nil;busy=false;consumed=false
#if CAST_R8_INPLACE
        savedAccess=false;catalogRows=nil;catalogPickUntil=nil
        catalogExpiry?.cancel();catalogExpiry=nil;singlePlayTarget=nil
#endif
        notice="Copia in Stremio il link diretto del video scelto."
    }
    private func active(_ expected:UUID)->Bool {
#if CAST_R8_INPLACE
        guard model.ownsSourceVisit(expected) else { return false }
#endif
#if CAST_R8_INPLACE
        return nonce==expected && phase == .active && UIApplication.shared.applicationState == .active
#else
        nonce==expected && phase == .active && UIApplication.shared.applicationState == .active
#endif
    }
#if CAST_R8_INPLACE
    @ViewBuilder private var r8LinkIntake:some View {
        if catalogRows == nil,let scene=directScene,let offer=model.visibleDirect(scene:scene,phase:phase) {
            Button("Usa il link ricevuto") {
                let visit=UUID()
                guard let exact=model.takeDirect(offer,scene:scene,phase:phase,for:visit) else {
                    notice="Il riferimento è scaduto. Non ho avviato il video."
                    return
                }
                nonce=visit
                model.beginFirstPlayReport(visit)
                master=exact
                notice="Link acquisito. Verifico solo questa sorgente nel tuo account."
            }.buttonStyle(.bordered)
            Button("Ignora il link") { model.discardDirect(offer,scene:scene) }.font(.caption)
        }
        PasteButton(payloadType:String.self) { values in
            let attempt=UUID()
            guard phase == .active,catalogRows==nil,model.claimSourceVisit(attempt) else { return }
            model.beginFirstPlayReport(attempt)
            guard phase == .active, values.count==1,let value=values.first,
                  CB2R8Policy.locator(value,stream:false) != nil else {
                model.retireSourceVisit(attempt)
                model.reportR8(attempt,.pick,.notMatched)
                notice="Serve il link diretto della sorgente, non il nome o il ticket."
                return
            }
            nonce=attempt;master=value
            notice="Link acquisito. Verifico solo questa sorgente nel tuo account."
        }
    }
    private func openCatalog() {
        guard !busy,!consumed,catalogRows==nil,master==nil,candidate==nil,prepared==nil,phase == .active else { return }
        let expected=UUID()
        guard model.claimCatalogVisit(expected) else { return }
        nonce=expected
        model.beginFirstPlayReport(expected)
        let credential:String
        do { credential=try CB2R8SavedAccount.load() }
        catch {
            model.retireSourceVisit(expected)
            model.firstPlayIssue(error,attempt:expected)
            notice="Non c’è un accesso già salvato utilizzabile. Non ho aperto i download."
            return
        }
        busy=true
        notice="Leggo i download già presenti nel tuo account."
        work=Task { @MainActor in
            defer { if nonce==expected { busy=false;work=nil } }
            do {
                let intake=CB2R8Intake(step:{ stage in
                    if active(expected) { model.reportR8(expected,stage) }
                },observedStartup:model.startupObserver(expected))
                let rows=try await intake.listCatalog(key:credential) { active(expected) }
                guard active(expected) else { return }
                catalogRows=rows
                if let until=rows.first?.expires {
                    let seconds=max(0,until-ProcessInfo.processInfo.systemUptime)
                    catalogExpiry=Task { @MainActor in
                        do { try await Task.sleep(nanoseconds:UInt64(seconds*1_000_000_000)) } catch { return }
                        guard !Task.isCancelled,nonce==expected,catalogRows != nil else { return }
                        reset();notice="L’elenco dei download è scaduto. Nessuna conversione avviata."
                    }
                }
                notice=rows.isEmpty ? "Non vedo versioni distinguibili tra i download recenti."
                                    : "Scegli un file dai download. Non è la selezione automatica di Stremio."
            } catch {
                if nonce==expected {
                    model.retireSourceVisit(expected)
                    model.firstPlayIssue(error,attempt:expected)
                    notice="Non ho aperto i download. Nessun video è stato avviato."
                }
            }
        }
    }
    private func pickCatalog(_ id:UUID) {
        let expected=nonce
        guard !busy,!consumed,active(expected),let row=catalogRows?.first(where:{ $0.id==id }) else { return }
        guard ProcessInfo.processInfo.systemUptime<row.expires else {
            reset();notice="L’elenco dei download è scaduto. Nessuna conversione avviata."
            return
        }
        catalogRows=nil;catalogExpiry?.cancel();catalogExpiry=nil
        let credential:String
        do { credential=try CB2R8SavedAccount.load() }
        catch {
            model.retireSourceVisit(expected)
            model.firstPlayIssue(error,attempt:expected)
            notice="L’accesso salvato non è più disponibile. Nessuna conversione avviata."
            return
        }
        busy=true
        notice="Verifico solo il download scelto."
        work=Task { @MainActor in
            defer { if nonce==expected { busy=false;work=nil } }
            do {
                let intake=CB2R8Intake(step:{ stage in
                    if active(expected) { model.reportR8(expected,stage) }
                },observedStartup:model.startupObserver(expected))
                let pick=try await intake.select(row:row,key:credential) { active(expected) }
                guard active(expected) else { return }
                model.reportR8(expected,.sourceMatched)
                savedAccess=true;candidate=pick;catalogPickUntil=row.expires
                notice="Ho verificato il download scelto. Nessuna conversione avviata."
            } catch {
                if nonce==expected {
                    model.retireSourceVisit(expected)
                    model.firstPlayIssue(error,attempt:expected)
                    notice="Il file o l’accesso non corrisponde più, oppure il formato non è supportato. Nessuna conversione avviata."
                }
            }
        }
    }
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
                },observedStartup:model.startupObserver(expected))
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
        let playTarget=singlePlayTarget
        singlePlayTarget=nil
        guard !busy,!consumed,let candidate,active(nonce),playTarget?() != false else { return }
        if let until=catalogPickUntil,ProcessInfo.processInfo.systemUptime>=until {
            reset();notice="La scelta dai download è scaduta. Nessuna conversione avviata."
            return
        }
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
        let expected=nonce,selectionDeadline=catalogPickUntil
        let current: @MainActor ()->Bool = { active(expected) && playTarget?() != false }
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
                if let selectionDeadline,ProcessInfo.processInfo.systemUptime>=selectionDeadline {
                    reset();notice="La scelta dai download è scaduta. Nessuna conversione avviata."
                    return
                }
                let intake=CB2R8Intake(step:{ stage in
                    if active(expected) { model.reportR8(expected,stage) }
                },observedText:{ declared in
                    if active(expected) { model.reportR8DeclaredText(expected,declared) }
                },observedStartup:model.startupObserver(expected))
                let ready=try await intake.prepareCatalogAware(candidate,key:credential,approval:approval,
                                                               catalogDispatchUntil:selectionDeadline,current:current)
#else
                let ready=try await CB2R8Intake().prepare(candidate,key:credential,approval:approval) { active(expected) }
#endif
                guard active(expected) else { return }
#if CAST_R8_INPLACE
                model.preparedR8FirstPlay(ready,attempt:expected)
                if playTarget != nil {
                    // Confirm again at use. The request keeps this same
                    // closure through begin, attach, signing and LOAD.
                    consumed=true
                    guard current(),model.acceptR8AV(ready) else {
                        ready.withdraw()
                        notice="Il ricevitore o la scelta sono cambiati. Non ho avviato il video."
                        return
                    }
                    notice="Richiesta di avvio in corso. Il primo fotogramma non è ancora confermato."
                    return
                }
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
