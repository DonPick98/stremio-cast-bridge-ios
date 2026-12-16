#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
// Cast Bridge v2 lab. Foundation + CryptoKit only. Not part of a shipping target.
// The caller supplies an independent coverage receipt and a current binding.
// This state machine neither sends messages nor starts a player.
import Foundation
import CryptoKit

@MainActor final class CB2CaptionTransfer {
    struct Binding: Codable, Equatable {
        let delivery: String
        let generation: Int
        let choice: String
        let lang: String
        let role: String
    }
    struct Selection: Codable, Equatable {
        let source: String
        let revision: String
        let track: String
        let lang: String
        let role: String
    }
    // A trusted verifier must bind independently established coverage to the
    // exact selected, normalized, timed UTF-8 bytes BEFORE constructing this.
    // A progressive range, EOF alone, or counting rows in those bytes is not proof.
    struct Receipt: Codable {
        let source: String
        let revision: String
        let track: String
        let lang: String
        let role: String
        let proof: String
        let complete: Bool
        let cues: Int
        let sha256: String
    }
    enum Failure: Error { case invalid, coverage, document, integrity, binding, timeout, state, ack, size }
    static let partBytes = 8192
    static let maximumBody = 11776
    static let maximumDocument = 1_048_576
    let parts: Int
    let binding: Binding
    private let id: String
    private let checksum: String
    private let cues: Int
    private let proof: String
    private let budget: Double
    private var bytes: Data
    private var cursor = -1
    private var waiting: (op: String, next: Int)?
    private var started: Double?
    private var last: Double?
    private var stopped = false
    private var aborted = false
    private var confirmed = false

    private static func hex(_ value: String, length: Int = 32) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func language(_ value: String) -> Bool {
        value.utf8.count == 2 && value.utf8.allSatisfy { (97...122).contains($0) }
    }
    private static func milliseconds(_ value: String) throws -> Int {
        let c = Array(value.utf8)
        guard c.count == 9 || c.count == 12 else { throw Failure.document }
        func digit(_ i: Int) throws -> Int {
            guard (48...57).contains(c[i]) else { throw Failure.document }
            return Int(c[i]) - 48
        }
        func two(_ i: Int) throws -> Int { try digit(i) * 10 + digit(i + 1) }
        let k = c.count - 9
        guard (k == 0 || c[2] == 58), c[k + 2] == 58, c[k + 5] == 46 else { throw Failure.document }
        let hour: Int
        if k == 0 { hour = 0 } else { hour = try two(0) }
        let min = try two(k), sec = try two(k + 3)
        let ms = try two(k + 6) * 10 + digit(k + 8)
        let result = ((hour * 60 + min) * 60 + sec) * 1000 + ms
        guard min < 60, sec < 60, result <= 172_800_000 else { throw Failure.document }
        return result
    }

    // Only the normalized, time-stamped plain subset. This is a transport
    // guard; it is not an issuer, demux or independent coverage certificate.
    static func validatePlain(_ raw: String, cues: Int) throws {
        guard (1...maximumDocument).contains(raw.utf8.count),
              (1...16384).contains(cues) else { throw Failure.size }
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard text.hasPrefix("WEBVTT\n\n"), !text.contains("<"),
              text.range(of: #"[\x00-\x08\x0B-\x1F\x7F\uFEFF\uFFFD]"#, options: .regularExpression) == nil,
              text.range(of: #"(?:[a-z][a-z0-9+.-]{0,20}://|(?:bearer|basic)\s+[a-z0-9+/_.-]{12,}|[?&](?:access_token|token|key|auth)=)"#,
                         options: [.regularExpression, .caseInsensitive]) == nil else { throw Failure.document }

        var count = 0, bodyBytes = 0, start = -1, end = -1
        var reading = false, lines = ""
        var overlapping: [(start: Int, end: Int, plain: String, size: Int)] = []
        func flush() throws {
            guard reading else { return }
            let plain = lines.replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
            guard plain.range(of: #"[^\s\u00AD\u061C\u180E\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFE00-\uFE0F]"#,
                              options: .regularExpression) != nil else { throw Failure.document }
            overlapping.removeAll { $0.end <= start }
            guard overlapping.count < 8,
                  !overlapping.contains(where: { $0.start == start && $0.end == end && $0.plain == plain }),
                  overlapping.reduce(bodyBytes, { $0 + 1 + $1.size }) <= 16384 else { throw Failure.document }
            overlapping.append((start, end, plain, bodyBytes))
            reading = false
        }
        for line in text.dropFirst(8).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { try flush(); continue }
            if !reading {
                guard line.utf8.count <= 29, count < cues else { throw Failure.document }
                let row = String(line).components(separatedBy: " --> ")
                guard row.count == 2 else { throw Failure.document }
                let previous = start
                start = try milliseconds(row[0])
                end = try milliseconds(row[1])
                guard previous <= start, start < end else { throw Failure.document }
                count += 1
                reading = true
                lines = ""
                bodyBytes = 0
            } else {
                bodyBytes += (bodyBytes == 0 ? 0 : 1) + line.utf8.count
                guard bodyBytes <= 8192, !String(line).contains("-->") else { throw Failure.document }
                if !lines.isEmpty { lines.append("\n") }
                lines.append(contentsOf: line)
            }
        }
        try flush()
        guard count == cues else { throw Failure.document }
    }

    // ACK bodies have a fixed five-field ASCII vocabulary. Compare exact
    // lexemes, not coerced NSNumber/JSONDecoder values. The outer dispatcher
    // must independently reject ambiguity BEFORE decoding the signed envelope.
    private func matchesACK(_ data: Data, op: String, next: Int) -> Bool {
        guard (1...512).contains(data.count),
              data.allSatisfy({ (32...126).contains($0) || $0 == 9 || $0 == 10 || $0 == 13 }),
              let ascii = String(data: data, encoding: .ascii) else { return false }
        let spaces = CharacterSet(charactersIn: " \r\n\t")
        let raw = ascii.trimmingCharacters(in: spaces)
        guard raw.first == "{", raw.last == "}" else { return false }
        var fields = ["\"ok\"":"true", "\"op\"":"\"\(op)\"", "\"id\"":"\"\(id)\"",
                      "\"next\"":String(next), "\"ready\"":op == "commit" ? "true" : "false"]
        let rows = raw.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard rows.count == fields.count else { return false }
        for row in rows {
            let pair = row.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2,
                  let expected = fields.removeValue(forKey: String(pair[0]).trimmingCharacters(in: spaces)),
                  expected == String(pair[1]).trimmingCharacters(in: spaces) else { return false }
        }
        return fields.isEmpty
    }

    init(binding: Binding, selection: Selection, receipt: Receipt, text: String,
         id: String, timeoutMs: Int = 3000) throws {
        guard [id, binding.delivery, binding.choice].allSatisfy({ Self.hex($0) }),
              Self.language(binding.lang), ["full", "sdh"].contains(binding.role),
              (1...9_007_199_254_740_991).contains(binding.generation),
              (1...10000).contains(timeoutMs) else { throw Failure.invalid }
        guard [selection.source, selection.revision, selection.track].allSatisfy({ Self.hex($0) }),
              selection.lang == binding.lang, selection.role == binding.role,
              receipt.source == selection.source, receipt.revision == selection.revision,
              receipt.track == selection.track, receipt.lang == selection.lang,
              receipt.role == selection.role, receipt.complete,
              ["index","demux","sidecar"].contains(receipt.proof),
              (1...16384).contains(receipt.cues), Self.hex(receipt.sha256, length: 64) else { throw Failure.coverage }
        guard (1...Self.maximumDocument).contains(text.utf8.count) else { throw Failure.size }
        let encoded = Data(text.utf8)
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        guard digest == receipt.sha256 else { throw Failure.integrity }
        try Self.validatePlain(text, cues: receipt.cues)
        self.id = id
        self.binding = binding
        self.cues = receipt.cues
        self.proof = receipt.proof
        self.checksum = digest
        self.bytes = encoded
        self.parts = (encoded.count + Self.partBytes - 1) / Self.partBytes
        self.budget = Double(timeoutMs)
    }

    private func check(_ current: Binding?, _ now: Double) throws {
        guard current == binding else { throw Failure.binding }
        guard !stopped, !confirmed else { throw Failure.state }
        guard now.isFinite, now >= 0 else { throw Failure.timeout }
        if let began = started, let prior = last {
            guard now >= prior, now - began < budget, now - prior < 3000 else { throw Failure.timeout }
        } else {
            started = now
        }
        last = now
    }

    private func body(_ value: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= Self.maximumBody else { throw Failure.size }
        return value
    }

    // nowMs is from a monotonic clock. The dispatcher must validate the current
    // delivery immediately before actual send and before accepting its response.
    func nextBody(current: Binding?, nowMs: Double) throws -> [String: Any] {
        do {
            try check(current, nowMs)
            guard waiting == nil else { throw Failure.state }
            if cursor == -1 {
                waiting = ("begin", 0)
                return try body(["op":"begin", "id":id, "lang":binding.lang, "role":binding.role,
                                 "proof":proof, "bytes":bytes.count, "cues":cues, "sha256":checksum])
            }
            if cursor == parts {
                waiting = ("commit", parts)
                return try body(["op":"commit", "id":id])
            }
            guard (0..<parts).contains(cursor) else { throw Failure.state }
            let start = cursor * Self.partBytes
            let end = min(start + Self.partBytes, bytes.count)
            waiting = ("part", cursor + 1)
            return try body(["op":"part", "id":id, "index":cursor,
                             "data":bytes.subdata(in: start..<end).base64EncodedString()])
        } catch { invalidate(); throw error }
    }
    func accept(_ data: Data, current: Binding?, nowMs: Double) throws {
        do {
            try check(current, nowMs)
            guard let expected = waiting,
                  matchesACK(data, op: expected.op, next: expected.next) else { throw Failure.ack }
            waiting = nil
            cursor = expected.next
            if expected.op == "commit" {
                confirmed = true
                bytes.removeAll(keepingCapacity: false)
            }
        } catch { invalidate(); throw error }
    }
    func ready(current: Binding?) -> Bool { confirmed && !stopped && current == binding }
    private func invalidate() {
        stopped = true
        waiting = nil
        confirmed = false
        bytes.removeAll(keepingCapacity: false)
    }
    // The returned body, if any, belongs to the original binding only. A
    // canceled in-flight commit also needs the dispatcher's binding fence.
    func abort() throws -> [String: Any]? {
        let needsAbort = started != nil && !aborted && !confirmed
        invalidate()
        aborted = true
        guard needsAbort else { return nil }
        return try body(["op":"abort", "id":id])
    }
}
#endif
