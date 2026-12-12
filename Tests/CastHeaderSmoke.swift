// Test-only app entry point inserted by verify-cast-header-ui.py into a
// disposable copy. This file must never be added to the application target.
#if targetEnvironment(simulator)
import SwiftUI
import GoogleCast
import UIKit

@main struct CastHeaderSmokeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        UserDefaults.standard.set(false, forKey: "cast.updates.automatic")
    }

    var body: some Scene {
        WindowGroup { SmokeScene() }
    }
}

@MainActor private struct SmokeScene: View {
    @StateObject private var cast = CastController()
    private let mode = ProcessInfo.processInfo.environment["CAST_UI_CASE"] ?? "idle"

    var body: some View {
        ContentView().environmentObject(cast)
            .dynamicTypeSize(mode == "ax" ? .accessibility5 : .large)
            .frame(maxWidth: ["narrow", "ax"].contains(mode) ? 320 : .infinity)
            .smokeFrame("viewport")
            .task {
                installFixture()
                // Wait for layout to settle after navigation and safe-area changes.
                for _ in 0..<25 {
                    let before = HeaderFrames.boxes
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled { return }
                    if before["cast-settings"] != nil, before["cast-device"] != nil,
                       before == HeaderFrames.boxes, !nativeButtons.isEmpty { break }
                }
                report()
            }
    }

    private func installFixture() {
        guard mode != "idle" else { return }
        // Never call choose, load, or a credential-dependent API from this test.
        let rows = #"""
        [{"name":"Demo","url":"https://example.invalid/a","behaviorHints":{"filename":"Sintesi.S01E02.1080p.x264.mkv","videoSize":1800000000}},
         {"name":"Demo","url":"https://example.invalid/b","behaviorHints":{"filename":"Sintesi.S01E02.2160p.HEVC.mkv","videoSize":5400000000}}]
        """#
        let sources = try! JSONDecoder().decode([AddonStream].self, from: Data(rows.utf8))
        cast.sources = sources
        cast.message = ""
        guard mode != "sources" else { return }
        cast.selectedSource = sources[0]
        cast.prepared = RDPreparedMedia.native(
            audio: [RDTrack(key: "a1", language: "ita", label: "Italiano", codec: "aac")],
            subtitles: [RDTrack(key: "s1", language: "eng", label: "English", codec: "subrip")],
            defaultAudio: "a1", url: URL(string: "https://example.invalid/a")!,
            contentType: "video/mp4", direct: true, videoConversion: false,
            description: "H.264 · 1080p", duration: 7_200)
        cast.selectedAudio = "a1"
        cast.selectedSubtitle = "s1"
        guard mode != "connect" else { return }
        cast.connected = mode != "rejoin"
        cast.duration = 7_200
        cast.position = 3_925
        cast.playing = true
        cast.hasLoaded = true
    }

    private var nativeButtons: [GCKUICastButton] {
        func collect(_ view: UIView) -> [GCKUICastButton] {
            if let button = view as? GCKUICastButton { return [button] }
            return view.subviews.flatMap(collect)
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).filter(\.isKeyWindow).flatMap(collect)
    }

    private func report() {
        let frames = HeaderFrames.boxes.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
        let controls = nativeButtons.map { button -> [String: Any] in
            let box = button.bounds
            let points = [CGPoint(x: box.midX, y: 1), CGPoint(x: box.midX, y: box.maxY - 1),
                          CGPoint(x: 1, y: box.midY), CGPoint(x: box.maxX - 1, y: box.midY)]
            return ["size": [box.width, box.height],
                    "edges": points.allSatisfy { button.point(inside: $0, with: nil) }]
        }
        let result: [String: Any] = ["mode": mode, "frames": frames, "buttons": controls]
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let data = try! JSONSerialization.data(withJSONObject: result)
        try! data.write(to: directory.appendingPathComponent("ui-\(mode).json"), options: .atomic)
    }
}

@MainActor private enum HeaderFrames {
    static var boxes: [String: CGRect] = [:]
}

extension View {
    // Background readers receive the final proposal without affecting hit testing.
    @MainActor func smokeFrame(_ key: String) -> some View {
        background {
            GeometryReader { proxy in
                let box = proxy.frame(in: .global)
                Color.clear.onAppear { HeaderFrames.boxes[key] = box }
                    .onChange(of: box) { HeaderFrames.boxes[key] = $0 }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
#endif
