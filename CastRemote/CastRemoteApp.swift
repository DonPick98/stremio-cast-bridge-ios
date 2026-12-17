import SwiftUI
import GoogleCast

#if CAST_R8_INPLACE
// A trial is a deliberate one-process choice. The traditional receiver wins on
// every other launch; never call setSharedInstanceWith twice or switch a live Cast.
enum R8InPlaceBoot {
    static let route = RouteState()
    final class RouteState:ObservableObject {
        @Published fileprivate(set) var value=Route.classic
        @Published fileprivate(set) var restoreOnly=false
    }
    enum Route { case waiting, classic, trial }
    private static let nextKey = "cast.r8inplace.oneLaunchUntil"
    private static let ticketFile = "CastBridge-R8-next-launch.1"
    private static func ticketURL() throws -> URL {
        try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                    appropriateFor:nil,create:true).appendingPathComponent(ticketFile)
    }
    private static func launchExpiry() -> Double? {
        // Old Defaults state is deliberately not authoritative after update.
        UserDefaults.standard.removeObject(forKey:nextKey)
        guard let url=try? ticketURL(),let reader=try? FileHandle(forReadingFrom:url) else { return nil }
        defer { try? reader.close() }
        guard let bytes=try? reader.read(upToCount:65),!bytes.isEmpty,bytes.count<=64,
              let value=String(data:bytes,encoding:.utf8),let end=Double(value) else { return nil }
        return end
    }
    // A profile preference, never session or media authority. A missing,
    // oversized or unknown record is Classic; writes are atomic.
    private static func preferenceURL() throws -> URL {
        try ticketURL().deletingLastPathComponent().appendingPathComponent("CastBridge-R8-profile.1")
    }
    private static func persistentSetting() -> Bool? {
        guard let url=try? preferenceURL(),let reader=try? FileHandle(forReadingFrom:url) else { return nil }
        defer { try? reader.close() }
        guard let value=try? reader.read(upToCount:32) else { return nil }
        return persistentValue(value)
    }
    static var prefersPersistentTrial:Bool { persistentSetting()==true }
    static func setPersistentTrial(_ enabled:Bool) -> Bool {
        guard !enabled || canOffer else { return false }
        do {
            try Data((enabled ? "r8-profile.1" : "classic-profile.1").utf8)
                .write(to:preferenceURL(),options:.atomic)
            cancel()
            return true
        } catch { return false }
    }
    private(set) static var persistentWaiting=false
    private static var picker: (scene:UUID,until:TimeInterval)?
    @MainActor static func takePickerOffer(scene:UUID,sceneActive:Bool) -> Bool {
        guard let pending=picker,pending.scene==scene else { return false }
        guard ProcessInfo.processInfo.systemUptime<pending.until,route.value == .trial,!restoreOnly else {
            picker=nil
            return false
        }
        guard sceneActive,UIApplication.shared.applicationState == .active else { return false }
        picker=nil
        return true
    }
    private static var configured=false
    private static var expires:Double?
    static var allowsClassicControls:Bool { route.value == .classic }
    private(set) static var requestedReceiver:String?
    private(set) static var selectedReceiver:String?
    private(set) static var restoreOnly:Bool {
        get { route.restoreOnly }
        set { route.restoreOnly=newValue }
    }
    @MainActor static func releaseRestoreAfterTerminal() {
        guard route.value == .trial,restoreOnly,prefersPersistentTrial else { return }
        // Only callers handling the same owner's terminal acknowledgement
        // may ask. An unavailable or unreadable hint never frees the gate.
        do {
            guard try CB2Vault.r8ResumeHintIsAbsent() else { return }
            restoreOnly=false
        } catch { return }
    }
    static var isTrial:Bool { selectedReceiver != nil }
    static var canOffer:Bool { configuredID(Bundle.main.infoDictionary ?? [:]) != nil }

    // BEGIN R8 INPLACE PURE GUARD
    static func configuredID(_ info:[String:Any]) -> String? {
        let base="app.example.castbridge"
        guard (info["CastBridgePrivateInPlaceR8"] as? Bool)==true,
              (info["CastBridgeCanonicalBundleID"] as? String)==base,
              let name=info["CFBundleIdentifier"] as? String,
              name==base || ((info["ALTBundleIdentifier"] as? String)==base &&
                name.range(of:"^app[.]example[.]castbridge[.][A-Z0-9]{10}$",options:.regularExpression) != nil &&
                name.utf8.count==base.utf8.count+11),
              let legacy=info["CastBridgeReceiverAppID"] as? String,
              legacy=="CC1AD845",
              let trial=info["CastBridgeR8TrialReceiverAppID"] as? String,
              trial != legacy, trial != "00000000", trial != "ABCD1234",
              trial.utf8.count==8, trial.range(of:"^[A-F0-9]{8}$",options:.regularExpression) != nil,
              let bonjour=info["NSBonjourServices"] as? [String],
              bonjour==["_googlecast._tcp","_\(legacy)._googlecast._tcp","_\(trial)._googlecast._tcp"]
        else { return nil }
        return trial
    }
    static func persistentValue(_ value:Data) -> Bool? {
        if value==Data("r8-profile.1".utf8) { return true }
        if value==Data("classic-profile.1".utf8) { return false }
        return nil
    }
    static func persistentChoice(_ info:[String:Any], enabled:Bool, openingURL:Bool) -> String? {
        guard enabled,!openingURL else { return nil }
        return configuredID(info)
    }
    static func choiceAtBoot(_ info:[String:Any], expires:Double?, now:Double,
                             openingURL:Bool) -> String? {
        guard !openingURL,let expires,expires.isFinite,now.isFinite,
              now<expires,expires-now<=180 else { return nil }
        return configuredID(info)
    }
    // END R8 INPLACE PURE GUARD

    static func exactControls(_ url:URL?) -> Bool {
        url?.absoluteString == "stremiocast://controls"
    }
    @MainActor static func configure(openingURL:Bool,resumeControls:Bool=false) {
        guard !configured else { return }
        configured=true
        let date=launchExpiry()
        // didFinishLaunching may run before scene activation. An already
        // armed visit may show a chooser, but only a foreground tap can select R8.
        let info=Bundle.main.infoDictionary ?? [:]
        let saved=persistentSetting()
        if (!openingURL || resumeControls),saved != false,let end=try? CB2Vault.r8ResumeHint(),
           let id=configuredID(info) {
            // The hint only proposes entering the profile. It is not a
            // session identifier or authority to pair, launch or LOAD.
            restoreOnly=true
            requestedReceiver=id
            expires=Double(end)
        } else if let id=persistentChoice(info,enabled:saved == true,openingURL:openingURL) {
            // Let the first foreground Cast action (or the explicit Classic
            // bypass) commit the SDK, rather than taking over a session at boot.
            persistentWaiting=true
            requestedReceiver=id
        } else {
            requestedReceiver=choiceAtBoot(info,expires:date,
                           now:Date().timeIntervalSince1970,openingURL:openingURL)
            expires=date
        }
        if requestedReceiver == nil { cancel() }
        route.value=requestedReceiver == nil ? .classic : .waiting
    }
    @MainActor static func selectTrial(interactive:Bool,scene:UUID) -> Bool {
        guard interactive, route.value == .waiting, selectedReceiver == nil,
              let id=requestedReceiver else { return false }
        if persistentWaiting {
            guard prefersPersistentTrial,canOffer,!restoreOnly else { return false }
        } else {
            guard let expires,Date().timeIntervalSince1970<expires else { return false }
            if restoreOnly, (try? CB2Vault.r8ResumeHint()) != Int(expires) { return false }
        }
        let showPicker=persistentWaiting
        cancel()
        persistentWaiting=false
        selectedReceiver=id
        requestedReceiver=nil
        AppDelegate.configureCast()
        picker=showPicker ? (scene,ProcessInfo.processInfo.systemUptime+15) : nil
        route.value = .trial
        return true
    }
    @MainActor static func selectClassic() {
        guard route.value == .waiting else { return }
        cancel()
        persistentWaiting=false;picker=nil;restoreOnly=false
        requestedReceiver=nil
        AppDelegate.configureCast()
        route.value = .classic
    }
    static func arm() -> Bool {
        do {
            let end=Date().timeIntervalSince1970+180
            try Data(String(end).utf8).write(to:ticketURL(),options:.atomic)
            return true
        } catch { return false }
    }
    static func cancel() {
        UserDefaults.standard.removeObject(forKey:nextKey)
        if let file=try? ticketURL() { try? FileManager.default.removeItem(at:file) }
    }
}
#endif

#if CAST_R8_INPLACE
@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    private static var castConfigured=false
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        R8InPlaceBoot.configure(openingURL:launchOptions?[.url] != nil,
                                resumeControls:R8InPlaceBoot.exactControls(launchOptions?[.url] as? URL))
        if R8InPlaceBoot.requestedReceiver == nil { Self.configureCast() }
        return true
    }
    static func configureCast() {
        guard !castConfigured else { return }
        castConfigured=true
        let criteria=GCKDiscoveryCriteria(applicationID:ReceiverConfiguration.applicationID)
        let options=GCKCastOptions(discoveryCriteria:criteria)
        options.suspendSessionsWhenBackgrounded=false
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().useDefaultExpandedMediaControls=true
    }
}
#else
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
#if CAST_AUTONOMOUS_PREVIEW
        guard ReceiverConfiguration.independent else { return true }
#endif
        let criteria = GCKDiscoveryCriteria(applicationID: ReceiverConfiguration.applicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        options.suspendSessionsWhenBackgrounded = false
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().useDefaultExpandedMediaControls = true
        return true
    }
}

#endif

@main struct CastRemoteApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
#if CAST_AUTONOMOUS_PREVIEW
    var body: some Scene {
        WindowGroup {
            if ReceiverConfiguration.independent { CB2PreviewView() }
            else { Text("Configura il ricevitore della prova privata prima di continuare.") }
        }
    }
#elseif CAST_R8_INPLACE
    var body: some Scene {
        WindowGroup {
            R8InPlaceLaunchChoice()
        }
    }
#else
    @StateObject private var controller = CastController()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(controller)
                .onOpenURL { controller.open($0) }
                .onAppear {
                    controller.refreshConnection()
#if CAST_ENGINE_TESTING
                    if ProcessInfo.processInfo.environment["CAST_ENGINE_SELFTEST"] == "1" { Task { await NativeEngineValidation.run() } }
#endif
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { controller.refreshConnection(retryImmediately:true);StremioSync.shared.flush() }
                    else { controller.savePlaybackPosition(phase:phase == .inactive ? "inactive":"background") }
                }
        }
    }
#endif
}

#if CAST_R8_INPLACE
@MainActor private struct CastRetailScreen:View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller = CastController()
#if CAST_R8_INPLACE
    @State private var armed = false
    @State private var armFailed = false
    @State private var persistentTrial=R8InPlaceBoot.prefersPersistentTrial
    @State private var preferenceNotice:String?
    @State var initialURL:URL? = nil
    init(initialURL:URL?=nil) { _initialURL=State(initialValue:initialURL) }
#endif
    var body:some View {
            ContentView().environmentObject(controller)
                .onOpenURL {
#if CAST_R8_INPLACE
                    R8InPlaceBoot.cancel();armed=false
#endif
                    controller.open($0)
                }
                .onAppear {
                    controller.refreshConnection()
                    if let url=initialURL { initialURL=nil;controller.open(url) }
#if CAST_ENGINE_TESTING
                    if ProcessInfo.processInfo.environment["CAST_ENGINE_SELFTEST"] == "1" { Task { await NativeEngineValidation.run() } }
#endif
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { controller.refreshConnection(retryImmediately:true);StremioSync.shared.flush() }
                    else { controller.savePlaybackPosition(phase:phase == .inactive ? "inactive":"background") }
                }
#if CAST_R8_INPLACE
                .onChange(of:controller.connected) { connected in
                    if connected { R8InPlaceBoot.cancel();armed=false }
                }
                .safeAreaInset(edge:.bottom) {
                    if R8InPlaceBoot.canOffer {
                        DisclosureGroup("Impostazioni sviluppatore") {
                            Button(persistentTrial ? "Disattiva nuovo percorso Cast" : "Usa il nuovo percorso Cast") {
                                let next = !persistentTrial
                                if R8InPlaceBoot.setPersistentTrial(next) {
                                    persistentTrial=next;armed=false;armFailed=false
                                    preferenceNotice="Salvato. Vale dalla prossima apertura dell’app; la sessione attuale non cambia."
                                } else {
                                    preferenceNotice="Preferenza non salvata. Il percorso corrente non cambia."
                                }
                            }.font(.caption).padding(8)
                            if let preferenceNotice { Text(preferenceNotice).font(.caption).padding(8) }
                            if armed {
                                HStack {
                                    Text("Chiudi e riapri Cast Bridge entro tre minuti per entrare nella prova R8.")
                                    Button("Annulla") { R8InPlaceBoot.cancel(); armed=false }
                                }.font(.caption).padding(8)
                            } else if !persistentTrial {
                                Button("Prova R8 al prossimo avvio") {
                                    guard controller.canArmR8Trial else { return }
                                    armed=R8InPlaceBoot.arm()
                                    armFailed = !armed
                                }.font(.caption).padding(8).disabled(!controller.canArmR8Trial)
                                if armFailed {
                                    Text("Non ho salvato l’avvio della prova. Il Cast classico resta attivo.")
                                        .font(.caption).padding(8)
                                }
                            }
                        }.padding(.horizontal,12)

                    }
                }
#endif
    }
}
#endif

#if CAST_R8_INPLACE
@MainActor private struct R8InPlaceLaunchChoice:View {
    @ObservedObject private var boot = R8InPlaceBoot.route
    private var route:R8InPlaceBoot.Route { boot.value }
    @State private var classicURL:URL?
    @State private var scene=UUID()
    @State private var preferenceError=false
    var body:some View {
        Group {
            switch route {
            case .waiting:
                VStack(spacing:18) {
                    Text("Cast Bridge").font(.title2)
                    Button(R8InPlaceBoot.restoreOnly ? "Riprendi i controlli R8" :
                           R8InPlaceBoot.persistentWaiting ? "Cast" : "Entra nella prova R8") {
                        guard route == .waiting,UIApplication.shared.applicationState == .active else { return }
                        if !R8InPlaceBoot.selectTrial(interactive:true,scene:scene),!R8InPlaceBoot.persistentWaiting {
                            classic(nil)
                        }
                    }.buttonStyle(.borderedProminent)
                    Button("Continua con il Cast classico") { classic(nil) }
                    if R8InPlaceBoot.persistentWaiting {
                        Button("Ripristina Cast classico") {
                            if R8InPlaceBoot.setPersistentTrial(false) { classic(nil) }
                            else { preferenceError=true }
                        }.font(.caption)
                        if preferenceError { Text("Preferenza non salvata. Puoi usare Cast classico per questa apertura.").font(.caption) }
                    }
                }
            case .classic: CastRetailScreen(initialURL:classicURL)
            case .trial: R8InPlaceScreen(scene:scene)
            }
        }.onOpenURL { url in
            // UIKit may deliver the scene URL only after didFinishLaunching.
            // While waiting, route that intent to retail, not to the trial.
            if route == .waiting {
                if R8InPlaceBoot.restoreOnly && R8InPlaceBoot.exactControls(url) { return }
                classic(url)
            }
        }
    }
    private func classic(_ url:URL?) {
        guard route == .waiting else { return }
        classicURL=url
        R8InPlaceBoot.selectClassic()
    }
}

// R8 only: observe the SDK; picker visibility is not an SDK signal.
@MainActor private final class R8DiscoveryTrace:NSObject,ObservableObject,GCKSessionManagerListener {
    private enum Scan:String { case activeNotObserved, activeZeroEligible, sdkEligiblePickerUnknown }
    private enum Launch:String { case notObserved, starting, startedExactReceiver, startedUnverified, failed }
    @Published private var scan:Scan?
    @Published private var launch:Launch = .notObserved
    var canCopy:Bool { scan != nil }
    private var activeSeen=false,eligibleSeen=false
    private var deadline:TimeInterval=0
    private var isSceneActive:(@MainActor ()->Bool)?
    private weak var manager:GCKSessionManager?
    private weak var starting:GCKSession?
    private var sampler:Task<Void,Never>?
    private var live:Bool {
        isSceneActive?()==true && UIApplication.shared.applicationState == .active &&
            R8InPlaceBoot.isTrial && !R8InPlaceBoot.restoreOnly
    }
    private var acceptsEvents:Bool { live && ProcessInfo.processInfo.systemUptime<deadline }

    func begin(_ context:GCKCastContext,scene:@escaping @MainActor ()->Bool) {
        clear()
        isSceneActive=scene
        guard live else { clear();return }
        deadline=ProcessInfo.processInfo.systemUptime+15
        manager=context.sessionManager
        manager?.add(self)
        sampler=Task { @MainActor [weak self,weak context] in
            while !Task.isCancelled {
                guard let self,let context else { return }
                guard self.live else { self.clear();return }
                if !self.acceptsEvents {
                    if self.scan==nil { self.scan = .activeNotObserved }
                    self.stopObserving()
                    return
                }
                let discovery=context.discoveryManager
                self.activeSeen = self.activeSeen || discovery.discoveryActive
                self.eligibleSeen = self.eligibleSeen || discovery.deviceCount>0
                if self.eligibleSeen { self.scan = .sdkEligiblePickerUnknown }
                else if self.activeSeen { self.scan = .activeZeroEligible }
                do { try await Task.sleep(nanoseconds:250_000_000) } catch { return }
            }
        }
    }

    private func stopObserving() {
        sampler?.cancel();sampler=nil
        manager?.remove(self);manager=nil;starting=nil;isSceneActive=nil;deadline=0
    }
    func clear() {
        stopObserving();scan=nil;launch = .notObserved;activeSeen=false;eligibleSeen=false
    }

    @objc(sessionManager:willStartSession:)
    func sessionManager(_ manager:GCKSessionManager,willStart session:GCKSession) {
        guard acceptsEvents,self.manager === manager,session is GCKCastSession,launch == .notObserved else { return }
        starting=session;launch = .starting
    }
    func sessionManager(_ manager:GCKSessionManager,didStart session:GCKSession) {
        guard acceptsEvents,self.manager === manager,starting === session,launch == .starting else { return }
        // The SDK start callback alone does not identify which receiver
        // started, and its application metadata may not be populated yet.
        let observed=(session as? GCKCastSession)?.applicationMetadata?.applicationID
        let expected=R8InPlaceBoot.selectedReceiver
        starting=nil
        launch = expected != nil && observed == expected ? .startedExactReceiver : .startedUnverified
    }
    @objc(sessionManager:didFailToStartSession:withError:)
    func sessionManager(_ manager:GCKSessionManager,didFailToStart session:GCKSession,withError _:Error) {
        guard acceptsEvents,self.manager === manager,starting === session,launch == .starting else { return }
        starting=nil;launch = .failed
    }

    func copy(sceneActive:Bool) {
        guard sceneActive,UIApplication.shared.applicationState == .active,let scan,
              R8InPlaceBoot.isTrial,!R8InPlaceBoot.restoreOnly else { return }
        let count=eligibleSeen ? "oneOrMore" : "zeroObserved"
        let report="route=r8; scan=\(scan.rawValue); eligible=\(count); picker=unknown; launch=\(launch.rawValue)"
        UIPasteboard.general.setItems([["public.utf8-plain-text":report]],
                                     options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
    }
}

@MainActor private struct R8InPlaceScreen:View {
    @Environment(\.scenePhase) private var phase
    let scene:UUID
    @StateObject private var discoveryTrace=R8DiscoveryTrace()
    @State private var latestPhase:ScenePhase?
    @State private var handoffAttempt=false
    @State private var persistentTrial=R8InPlaceBoot.prefersPersistentTrial
    @State private var profileSaved=false
    @State private var profileError=false
    var body:some View {
        CB2PreviewView(directScene:scene)
            .onAppear {
                if latestPhase==nil { latestPhase=phase }
                showPendingPicker(phase)
            }
            .onOpenURL { url in
                if R8InPlaceBoot.exactControls(url) { return }
                let current=latestPhase ?? phase
                if !CB2PreviewModel.shared.offerDirect(url,scene:scene,phase:current),
                   CB2R8DirectHandoff.candidate(url)==nil,current == .active {
                    handoffAttempt=true
                }
            }
            .onChange(of:phase) { value in
                latestPhase=value
                if value != .active { discoveryTrace.clear() }
                CB2PreviewModel.shared.updateDirect(scene:scene,phase:value)
                showPendingPicker(value)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                CB2PreviewModel.shared.updateDirect(scene:scene)
                showPendingPicker(latestPhase ?? phase)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
                discoveryTrace.clear()
                CB2PreviewModel.shared.leaveDirect(scene:scene)
            }
            .onDisappear {
                discoveryTrace.clear()
                CB2PreviewModel.shared.leaveDirect(scene:scene)
            }
            .alert("Sorgente per il percorso classico",isPresented:$handoffAttempt) {
                Button("OK",role:.cancel){}
            } message: {
                Text("Questa sessione usa R8. Per aprire il collegamento classico, termina la prova e riapri Cast Bridge. Non ho avviato il video.")
            }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:4) {
                    if phase == .active,discoveryTrace.canCopy {
                        Button("Copia diagnostica ricerca TV") {
                            discoveryTrace.copy(sceneActive:(latestPhase ?? phase) == .active)
                        }.font(.caption)
                    }
                    if persistentTrial || profileSaved || profileError {
                        DisclosureGroup("Impostazioni sviluppatore") {
                            if !profileSaved {
                                Button("Usa Cast classico dalla prossima apertura") {
                                    profileSaved=R8InPlaceBoot.setPersistentTrial(false)
                                    profileError = !profileSaved
                                    if profileSaved { persistentTrial=false }
                                }.font(.caption)
                            }
                            if profileSaved { Text("Cast classico alla prossima apertura. Non ho fermato la TV.").font(.caption) }
                            if profileError { Text("Non ho salvato la preferenza. Il percorso corrente non cambia.").font(.caption) }
                        }
                    } else {
                        Text("R8 · Per tornare al percorso classico, termina la prova e riapri l’app.").font(.caption)
                    }
                }.padding(8)
            }
    }
    private func showPendingPicker(_ value:ScenePhase) {
        guard R8InPlaceBoot.takePickerOffer(scene:scene,sceneActive:value == .active),
              !CB2PreviewModel.shared.hasExactTarget() else { return }
        let cast=GCKCastContext.sharedInstance()
        discoveryTrace.begin(cast) { (latestPhase ?? phase) == .active }
        cast.discoveryManager.startDiscovery()
        cast.presentCastDialog()
    }

}
#endif

struct CastButton: UIViewRepresentable {
    static let diameter: CGFloat = 44

    // Size the actual UIKit hit target as well as its SwiftUI background.
    // Keep Google Cast's native glyphs, animation and tap handling.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: GCKUICastButton, context: Context) -> CGSize? {
        CGSize(width: Self.diameter, height: Self.diameter)
    }

    func makeUIView(context: Context) -> GCKUICastButton {
        let button = GCKUICastButton(frame: .zero)
        button.tintColor = .white
        return button
    }
    func updateUIView(_ uiView: GCKUICastButton, context: Context) {}
}


