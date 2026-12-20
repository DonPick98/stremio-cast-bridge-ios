import AVFoundation
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// An opt-in local probe of bundled, synthetic media. This is not a player.
@MainActor final class OfflinePlaybackLab: ObservableObject {
    enum Stage: String, Encodable, CaseIterable {
        case ui, fixture, embedded, metadata, videoDecode, audioDecode, textCues
        var label: String {
            switch self {
            case .ui: return "Comando nell’app"
            case .fixture: return "Identità del campione locale"
            case .embedded: return "Estrazione MKV senza SeekHead"
            case .metadata: return "Lettura video e tracce"
            case .videoDecode: return "Due immagini locali decodificate"
            case .audioDecode: return "Campioni audio decodificati dalla traccia attesa"
            case .textCues: return "Lettura delle due battute WebVTT"
            }
        }
    }
    enum Result: String, Encodable {
        case passed, failed, notRun, cancelled, timedOut
        var label: String {
            switch self {
            case .passed: return "Passato"
            case .failed: return "Non riuscito"
            case .notRun: return "Non eseguito"
            case .cancelled: return "Interrotto"
            case .timedOut: return "Tempo scaduto"
            }
        }
    }
    struct Entry: Encodable, Identifiable {
        var id: Stage { stage }
        let stage: Stage
        let result: Result
        let elapsedMs: Int?
    }
    private struct Report: Encodable {
        let format = "castbridge-no-tv.2"
        let build: String
#if targetEnvironment(simulator)
        let environment = "ios_simulator_lab"
#else
        let environment = "iphone_lab"
#endif
        let sample = "local_hevc_1080_two_tones_vtt_v1"
        let castTV = "not_run"
        let physicalPlayback = "not_run"
        let network = "not_used"
        let subtitlesOnScreen = "not_run"
        let originalAudio = "not_run"
        let timing = "15s_result_deadline_native_read_may_return_later"
        let steps: [Entry]
    }
    @Published private(set) var running = false
    @Published private(set) var steps: [Entry] = Stage.allCases.map { Entry(stage: $0, result: .notRun, elapsedMs: nil) }
    private var ticket: UUID?
    private var start = ContinuousClock.now
    private var expiresAt = ContinuousClock.now
    private var activeStep: Stage = .fixture
    private var work: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var generator: AVAssetImageGenerator?

    func begin() {
        guard ticket == nil, UIApplication.shared.applicationState == .active else { return }
        let id = UUID()
        ticket = id; running = true; activeStep = .fixture
        start = ContinuousClock.now
        expiresAt = start.advanced(by: .seconds(15))
        let cutoff = expiresAt
        steps = Stage.allCases.map { Entry(stage: $0, result: .notRun, elapsedMs: nil) }
        record(.ui, .passed, at: start)
        work = Task { [weak self] in
            guard let self else { return }
            await self.run(id)
        }
        deadline = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: cutoff) } catch { return }
            self?.stop(id, as: .timedOut, at: ContinuousClock.now)
        }
    }

    private func live(_ id: UUID, at now: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
        guard ticket == id else { return false }
        if now >= expiresAt { stop(id, as: .timedOut, at: now); return false }
        if Task.isCancelled || UIApplication.shared.applicationState != .active {
            stop(id, as: .cancelled, at: now); return false
        }
        return true
    }
    private func record(_ stage: Stage, _ result: Result, at now: ContinuousClock.Instant) {
        let elapsed = start.duration(to: now).components
        let ms = Int(max(0, elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
        if let index = steps.firstIndex(where: { $0.stage == stage }) {
            steps[index] = Entry(stage: stage, result: result, elapsedMs: ms)
        }
    }
    func cancel() {
        if let ticket { stop(ticket, as: .cancelled, at: ContinuousClock.now) }
    }
    private func stop(_ id: UUID, as outcome: Result, at now: ContinuousClock.Instant) {
        guard ticket == id else { return }
        record(activeStep, now >= expiresAt ? .timedOut : outcome, at: now)
        ticket = nil
        work?.cancel(); deadline?.cancel()
        generator?.cancelAllCGImageGeneration()
        work = nil; deadline = nil; generator = nil; running = false
    }
    private func finish(_ id: UUID) {
        guard live(id) else { return }
        ticket = nil
        deadline?.cancel(); deadline = nil; work = nil; generator = nil; running = false
    }
    private func advance(_ id: UUID, stage: Stage, passed: Bool) -> Bool {
        // The timer task cannot run while native synchronous reads block the
        // actor. Use the same monotonic observation for the veto and the row.
        let now = ContinuousClock.now
        guard live(id, at: now) else { return false }
        record(stage, passed ? .passed : .failed, at: now)
        return true
    }

    var report: Data? {
        guard !running, steps.first?.result == .passed else { return nil }
        let rawBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let build = rawBuild.range(of: #"^[0-9]{1,6}$"#, options: .regularExpression) == nil ? "unknown" : rawBuild
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(Report(build: build, steps: steps))
    }

    private func run(_ id: UUID) async {
        defer { finish(id) }
        guard live(id) else { return }
        guard let mkv=Bundle.main.url(forResource:"CastBridgeCaptionLab",withExtension:"mkv"),
              Self.pinned(mkv,bytes:131521,hash:"c7677db57f47d84fb4c6eb41281d248867499c629fe371468754cb7b484cf7a0") != nil,
              let movie = Bundle.main.url(forResource: "CastBridgeOfflineLab", withExtension: "mp4"),
              let sidecar = Bundle.main.url(forResource: "CastBridgeOfflineLab", withExtension: "vtt"),
              Self.pinned(movie, bytes: 309_132, hash: "f53d447495b142eb2c3f8af25a6252a0bb89332af7f205ac89de3195eca2b4be") != nil,
              let vtt = Self.pinned(sidecar, bytes: 100, hash: "679b39720aaec2f25c61bf964742d2cd3c6b641645ba768017f33837525f36ad") else {
            _ = advance(id, stage: .fixture, passed: false); return
        }
        guard advance(id, stage: .fixture, passed: true) else { return }

        activeStep = .embedded
        let result=try? await IndexedCaptionExtraction.extract(input:mkv,ordinal:0,language:"eng",format:"vtt",byteLimit:262144,timeLimit:3)
        guard live(id) else {return}
        let phrases=result.flatMap { try? WebVTTTimeline.segmentCues($0.text,delay:0) } ?? []
        let complete=result?.frames == 2 && phrases.count == 2 &&
            phrases[0].block.contains("EARLY CAPTION") && phrases[1].block.contains("LATE CAPTION") &&
            abs(phrases[0].start-1)<0.002 && abs(phrases[1].start-9)<0.002
        guard advance(id,stage:.embedded,passed:complete) else{return}

        activeStep = .metadata
        let metadata = try? await EmbeddedMediaEngine.inspect(movie)
        let languages = metadata?.audio.compactMap { CastQualityPolicy.languageID($0.language) }.sorted()
        let mediaShape = metadata?.video?.isHEVC == true && metadata?.video?.width == 1920 &&
            metadata?.video?.height == 1080 && metadata?.audio.count == 2 && languages == ["en", "ja"]
        guard advance(id, stage: .metadata, passed: mediaShape) else { return }

        let asset = AVURLAsset(url: movie)
        activeStep = .videoDecode
        let frameReader = AVAssetImageGenerator(asset: asset)
        frameReader.maximumSize = CGSize(width: 320, height: 180)
        frameReader.requestedTimeToleranceBefore = .zero
        frameReader.requestedTimeToleranceAfter = .zero
        generator = frameReader
        let frameCheck: Bool
        do {
            let first = try await frameReader.image(at: CMTime(value: 3, timescale: 12))
            guard live(id) else { return }
            let second = try await frameReader.image(at: CMTime(value: 15, timescale: 12))
            let a = Self.imageDigest(first.image), b = Self.imageDigest(second.image)
            let firstTime = CMTimeGetSeconds(first.actualTime), secondTime = CMTimeGetSeconds(second.actualTime)
            frameCheck = firstTime.isFinite && secondTime.isFinite && abs(firstTime - 0.25) < 0.09 &&
                abs(secondTime - 1.25) < 0.09 && a != nil && b != nil && a != b
        } catch { frameCheck = false }
        guard advance(id, stage: .videoDecode, passed: frameCheck) else { return }
        generator = nil

        activeStep = .audioDecode
        let audio = (try? await decodeTone(asset, id: id)) == true
        guard advance(id, stage: .audioDecode, passed: audio) else { return }

        activeStep = .textCues
        let cueCheck: Bool
        if let text = String(data: vtt, encoding: .utf8),
           let cues = try? WebVTTTimeline.segmentCues(text, delay: 0), cues.count == 2 {
            cueCheck = abs(cues[0].start - 0.25) < 0.002 && abs(cues[0].end - 0.70) < 0.002 &&
                abs(cues[1].start - 1.25) < 0.002 && abs(cues[1].end - 1.75) < 0.002 &&
                cues[0].block.contains("LAB sample one") && cues[1].block.contains("LAB sample two")
        } else { cueCheck = false }
        _ = advance(id, stage: .textCues, passed: cueCheck)
    }

    private static func pinned(_ url: URL, bytes: Int, hash: String) -> Data? {
        guard url.isFileURL, let n = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              n == bytes, let data = try? Data(contentsOf: url), data.count == bytes,
              digest(data) == hash else { return nil }
        return data
    }
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func imageDigest(_ image: CGImage) -> String? {
        guard image.width > 0, image.height > 0, let data = image.dataProvider?.data else { return nil }
        let bytes = data as Data
        guard !bytes.isEmpty, bytes.count <= 512_000 else { return nil }
        return digest(bytes)
    }

    private func decodeTone(_ asset: AVAsset, id: UUID) async throws -> Bool {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var matching = [AVAssetTrack]()
        for track in tracks {
            guard live(id) else { return false }
            if let lang = try await track.load(.languageCode), CastQualityPolicy.languageID(lang) == "en" {
                matching.append(track)
            }
        }
        guard live(id), tracks.count == 2, matching.count == 1, let track = matching.first else { return false }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        var nonSilent = 0
        for _ in 0..<8 {
            guard live(id) else { return false }
            let next = output.copyNextSampleBuffer()
            guard live(id) else { return false }
            guard let sample = next else { break }
            guard CMSampleBufferGetNumSamples(sample) > 0,
                  let format = CMSampleBufferGetFormatDescription(sample),
                  let spec = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  spec.mFormatID == kAudioFormatLinearPCM, spec.mBitsPerChannel == 16,
                  let buffer = CMSampleBufferGetDataBuffer(sample) else { return false }
            let size = CMBlockBufferGetDataLength(buffer)
            guard size >= 2, size.isMultiple(of: 2), size <= 32_768 else { return false }
            var pcm = [UInt8](repeating: 0, count: size)
            let copied: OSStatus = pcm.withUnsafeMutableBytes { bytes in
                guard let destination = bytes.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: size, destination: destination)
            }
            guard copied == kCMBlockBufferNoErr else { return false }
            if stride(from: 0, to: size, by: 2).contains(where: { offset in
                let sample = Int16(bitPattern: UInt16(pcm[offset]) | (UInt16(pcm[offset + 1]) << 8))
                return abs(Int(sample)) > 32
            }) { nonSilent += 1 }
            if nonSilent >= 2 { return live(id) && reader.status != .failed }
            await Task.yield()
        }
        return false
    }
}

struct OfflineLabDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
