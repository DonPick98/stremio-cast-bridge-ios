import SwiftUI
import GoogleCast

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


