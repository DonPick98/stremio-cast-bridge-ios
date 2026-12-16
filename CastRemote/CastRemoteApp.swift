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
    static let nextKey = "cast.r8inplace.oneLaunchUntil"
    private static var configured=false
    private static var expires:Double?
    static var allowsClassicControls:Bool { route.value == .classic }
    private(set) static var requestedReceiver:String?
    private(set) static var selectedReceiver:String?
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
    static func choose(_ info:[String:Any], expires:Double?, now:Double,
                       interactive:Bool, openingURL:Bool) -> String? {
        guard interactive,!openingURL,let expires,expires.isFinite,now.isFinite,
              now<expires,expires-now<=180 else { return nil }
        return configuredID(info)
    }
    // END R8 INPLACE PURE GUARD

    static func configure(interactive:Bool, openingURL:Bool) {
        guard !configured else { return }
        configured=true
        let defaults=UserDefaults.standard
        let date=defaults.object(forKey:nextKey) as? Double
        defaults.removeObject(forKey:nextKey)
        requestedReceiver=choose(Bundle.main.infoDictionary ?? [:],expires:date,
                 now:Date().timeIntervalSince1970,interactive:interactive,openingURL:openingURL)
        expires=date
        route.value=requestedReceiver == nil ? .classic : .waiting
    }
    @MainActor static func selectTrial(interactive:Bool) -> Bool {
        guard interactive, route.value == .waiting, selectedReceiver == nil,
              let id=requestedReceiver,let expires,Date().timeIntervalSince1970<expires else { return false }
        selectedReceiver=id
        requestedReceiver=nil
        AppDelegate.configureCast()
        route.value = .trial
        return true
    }
    @MainActor static func selectClassic() {
        guard route.value == .waiting else { return }
        requestedReceiver=nil
        AppDelegate.configureCast()
        route.value = .classic
    }
    static func arm() {
        UserDefaults.standard.set(Date().timeIntervalSince1970+180,forKey:nextKey)
    }
    static func cancel() { UserDefaults.standard.removeObject(forKey:nextKey) }
}
#endif

#if CAST_R8_INPLACE
@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    private static var castConfigured=false
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        R8InPlaceBoot.configure(interactive:application.applicationState != .background,
                                openingURL:launchOptions?[.url] != nil)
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
                                R8InPlaceBoot.arm();armed=true
                            }.font(.caption).padding(8).disabled(!controller.canArmR8Trial)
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
                    Button("Entra nella prova R8") {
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
    @State private var handoffAttempt=false
    var body:some View {
        CB2PreviewView()
            .onOpenURL { _ in handoffAttempt=true }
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


