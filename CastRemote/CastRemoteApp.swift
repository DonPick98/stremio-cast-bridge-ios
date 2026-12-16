import SwiftUI
import GoogleCast

#if CAST_R8_INPLACE
// A trial is a deliberate one-process choice. The traditional receiver wins on
// every other launch; never call setSharedInstanceWith twice or switch a live Cast.
enum R8InPlaceBoot {
    static let route = RouteState()
    final class RouteState:ObservableObject {
        @Published fileprivate(set) var value=Route.classic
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
    private static var configured=false
    private static var expires:Double?
    static var allowsClassicControls:Bool { route.value == .classic }
    private(set) static var requestedReceiver:String?
    private(set) static var selectedReceiver:String?
    private(set) static var restoreOnly=false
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
    static func choiceAtBoot(_ info:[String:Any], expires:Double?, now:Double,
                             openingURL:Bool) -> String? {
        guard !openingURL,let expires,expires.isFinite,now.isFinite,
              now<expires,expires-now<=180 else { return nil }
        return configuredID(info)
    }
    // END R8 INPLACE PURE GUARD

    @MainActor static func configure(openingURL:Bool) {
        guard !configured else { return }
        configured=true
        let date=launchExpiry()
        // didFinishLaunching may run before scene activation. An already
        // armed visit may show a chooser, but only a foreground tap can select R8.
        let info=Bundle.main.infoDictionary ?? [:]
        if !openingURL, let end=try? CB2Vault.r8ResumeHint(),
           let id=configuredID(info) {
            // The hint only proposes entering the profile. It is not a
            // session identifier or authority to pair, launch or LOAD.
            restoreOnly=true
            requestedReceiver=id
            expires=Double(end)
        } else {
            requestedReceiver=choiceAtBoot(info,expires:date,
                           now:Date().timeIntervalSince1970,openingURL:openingURL)
            expires=date
        }
        if requestedReceiver == nil { cancel() }
        route.value=requestedReceiver == nil ? .classic : .waiting
    }
    @MainActor static func selectTrial(interactive:Bool) -> Bool {
        guard interactive, route.value == .waiting, selectedReceiver == nil,
              let id=requestedReceiver,let expires,Date().timeIntervalSince1970<expires else { return false }
        if restoreOnly, (try? CB2Vault.r8ResumeHint()) != Int(expires) { return false }
        cancel()
        selectedReceiver=id
        requestedReceiver=nil
        AppDelegate.configureCast()
        route.value = .trial
        return true
    }
    @MainActor static func selectClassic() {
        guard route.value == .waiting else { return }
        cancel()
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
        R8InPlaceBoot.configure(openingURL:launchOptions?[.url] != nil)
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
                        if armed {
                            HStack {
                                Text("Chiudi e riapri Cast Bridge entro tre minuti per entrare nella prova R8.")
                                Button("Annulla") { R8InPlaceBoot.cancel(); armed=false }
                            }.font(.caption).padding(8)
                        } else {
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
    var body:some View {
        Group {
            switch route {
            case .waiting:
                VStack(spacing:18) {
                    Text("Cast Bridge").font(.title2)
                    Button(R8InPlaceBoot.restoreOnly ? "Riprendi i controlli R8" : "Entra nella prova R8") {
                        guard route == .waiting else { return }
                        guard R8InPlaceBoot.selectTrial(interactive:UIApplication.shared.applicationState == .active) else {
                            classic(nil);return
                        }
                    }.buttonStyle(.borderedProminent)
                    Button("Continua con il Cast classico") { classic(nil) }
                }
            case .classic: CastRetailScreen(initialURL:classicURL)
            case .trial: R8InPlaceScreen()
            }
        }.onOpenURL { url in
            // UIKit may deliver the scene URL only after didFinishLaunching.
            // While waiting, route that intent to retail, not to the trial.
            if route == .waiting { classic(url) }
        }
    }
    private func classic(_ url:URL?) {
        guard route == .waiting else { return }
        classicURL=url
        R8InPlaceBoot.selectClassic()
    }
}

@MainActor private struct R8InPlaceScreen:View {
    @Environment(\.scenePhase) private var phase
    @State private var scene=UUID()
    @State private var latestPhase:ScenePhase?
    @State private var handoffAttempt=false
    var body:some View {
        CB2PreviewView(directScene:scene)
            .onAppear { if latestPhase==nil { latestPhase=phase } }
            .onOpenURL { url in
                let current=latestPhase ?? phase
                if !CB2PreviewModel.shared.offerDirect(url,scene:scene,phase:current),
                   CB2R8DirectHandoff.candidate(url)==nil,current == .active {
                    handoffAttempt=true
                }
            }
            .onChange(of:phase) { value in
                latestPhase=value
                CB2PreviewModel.shared.updateDirect(scene:scene,phase:value)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                CB2PreviewModel.shared.updateDirect(scene:scene)
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
                CB2PreviewModel.shared.leaveDirect(scene:scene)
            }
            .onDisappear { CB2PreviewModel.shared.leaveDirect(scene:scene) }
            .alert("Sorgente per il percorso classico",isPresented:$handoffAttempt) {
                Button("OK",role:.cancel){}
            } message: {
                Text("Questa sessione usa R8. Per aprire il collegamento classico, termina la prova e riapri Cast Bridge. Non ho avviato il video.")
            }
            .safeAreaInset(edge:.bottom) {
                Text("R8 · Per tornare al percorso classico, termina la prova e riapri l’app.")
                    .font(.caption).padding(8)
            }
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


