import ActivityKit
import Foundation
import AppIntents
#if !CAST_WIDGET
import UIKit
#endif

struct CastActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var playing: Bool
        var position: Double
        var duration: Double
        var updatedAt: Date
        var title:String? = nil
        var skipSeconds:Int? = nil
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
        var previewDelivery: String? = nil
#endif
    }
    var title: String
}

@MainActor enum CastActivityCommands {
    static var handler: ((String) async -> Bool)?
    static var usesLocalStream = false
    static func send(_ command: String) async -> Bool {
#if CAST_R8_INPLACE && !CAST_WIDGET
        guard R8InPlaceBoot.allowsClassicControls else { return false }
#endif
#if CAST_AUTONOMOUS_PREVIEW
        // Previous unscoped shortcuts may exist even after replacing the app.
        // Never send them through a raw DMR channel or resolve them to a new film.
        return false
#else
#if !CAST_WIDGET
        if let handler { return await handler(command) }
        if usesLocalStream { return false }
        if CastDirectControl.hasSavedSession { return await CastDirectControl.perform(command) }
#endif
        for _ in 0..<20 {
            if let handler {
                return await handler(command)
            }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch {return false}
        }
#if !CAST_WIDGET
        return await CastDirectControl.perform(command)
#else
        return false
#endif
#endif
    }
    static func perform(_ command: String) async {
#if CAST_R8_INPLACE && !CAST_WIDGET
        guard R8InPlaceBoot.allowsClassicControls else { return }
#endif
#if CAST_AUTONOMOUS_PREVIEW
        return
#else
        guard await send(command) else {
            for activity in Activity<CastActivityAttributes>.activities {
                var state = activity.contentState
                state.status = "Apri Cast Bridge per riconnettere"
                state.updatedAt = Date()
                if #available(iOS 16.2, *) {
                    await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)))
                } else { await activity.update(using: state) }
            }
            return
        }
#endif
    }
}

@available(iOS 17.0, *)
struct CastSeekIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Vai al minutaggio"
    static var openAppWhenRun: Bool = false
    @Parameter(title:"Secondi") var seconds: Double
    init() {}
    init(seconds: Double) { self.seconds = seconds }
    func perform() async throws -> some IntentResult {
        guard seconds.isFinite, seconds >= 0 else { return .result() }
        await CastActivityCommands.perform("seek:\(seconds)")
        return .result()
    }
}

@available(iOS 17.0, *)
struct CastStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Interrompi trasmissione"
    static var openAppWhenRun: Bool = false
    func perform() async throws -> some IntentResult {
        guard await CastActivityCommands.send("stop") else { throw CastControlFailure() }
        return .result()
    }
}

struct CastControlFailure:LocalizedError {
    var errorDescription:String? { "TV non raggiungibile o sessione terminata. Controlla la rete Wi-Fi." }
}

@available(iOS 17.0, *)
struct CastToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Riproduci o metti in pausa"
    static var openAppWhenRun: Bool = false
    func perform() async throws -> some IntentResult {
        guard await CastActivityCommands.send("toggle") else { throw CastControlFailure() }
        return .result()
    }
}
@available(iOS 17.0, *)
struct CastBackIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Indietro"
    static var openAppWhenRun: Bool = false
    func perform() async throws -> some IntentResult {
        await CastActivityCommands.perform("back")
        return .result()
    }
}
@available(iOS 17.0, *)
struct CastForwardIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Avanti"
    static var openAppWhenRun: Bool = false
    func perform() async throws -> some IntentResult {
        await CastActivityCommands.perform("forward")
        return .result()
    }
}

#if CAST_AUTONOMOUS_PREVIEW
@available(iOS 17.0, *)
struct CB2ControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Controlla questa riproduzione"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Riproduzione") var owner: String
    @Parameter(title: "Comando") var action: String
    init() {}
    init(_ action: String, on owner: String?) {
        self.owner = owner ?? ""
        self.action = action
    }
    func perform() async throws -> some IntentResult {
#if CAST_WIDGET
        let accepted = false
#else
        guard ["stop","toggle","forward","back"].contains(action) else { throw CastControlFailure() }
        let accepted = await CB2PreviewModel.shared.control(action,on:owner)
#endif
        guard accepted else { throw CastControlFailure() }
        return .result()
    }
}
#endif
