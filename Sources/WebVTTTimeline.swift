import Foundation

enum SubtitleFetchError:LocalizedError {
    case http(Int),format,limit
    var errorDescription:String? {
        switch self {
        case .http(let status):return "La sorgente sottotitoli ha risposto con HTTP \(status). Prova un’altra versione o riprova più tardi."
        case .format:return "Il file ricevuto non contiene sottotitoli SRT, ASS o WebVTT leggibili."
        case .limit:return "Il file sottotitoli supera il limite supportato di 1 MiB."
        }
    }
}

struct SubtitleCue: Identifiable, Sendable {
    let id:Int
    let start:Double
    let end:Double
    let text:String

    static func searchKey(_ text:String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
            .folding(options:[.caseInsensitive,.diacriticInsensitive],locale:.current)
    }

    /// Keep the last started phrase in view through gaps in the dialogue.
    static func followedID(in cues:[SubtitleCue],playbackTime:Double,delay:Double,timeScale:Double = 1) -> Int? {
        guard playbackTime.isFinite, delay.isFinite, timeScale.isFinite, timeScale > 0, !cues.isEmpty else { return nil }
        let sourceTime = (playbackTime-delay)/timeScale
        var start = 0
        var end = cues.count
        while start < end {
            let middle = start+(end-start)/2
            if cues[middle].start <= sourceTime { start = middle+1 }
            else { end = middle }
        }
        return cues[max(0,start-1)].id
    }
}

enum SubtitleCalibration {
    static let markCount = 5
    static let minimumGap = 12.0

    struct Mark {
        let cueStart:Double
        let playbackTime:Double
    }
    struct Result {
        let delay:Double
        let scale:Double
    }
    enum Failure:LocalizedError {
        case spacing, inconsistent, outsideRange
        var errorDescription:String? {
            switch self {
            case .spacing: return "Scegli cinque battute distanziate di almeno 12 secondi."
            case .inconsistent: return "Le battute segnate non coincidono abbastanza. Annulla l’ultima o ricomincia da una frase riconoscibile."
            case .outsideRange: return "La correzione supera cinque minuti. Controlla di aver scelto la versione giusta dei sottotitoli."
            }
        }
    }

    static func fit(_ marks:[Mark]) throws -> Result {
        guard marks.count == markCount,
              marks.allSatisfy({$0.cueStart.isFinite && $0.playbackTime.isFinite && $0.cueStart >= 0 && $0.playbackTime >= 0}) else { throw Failure.spacing }
        for (previous,next) in zip(marks,marks.dropFirst()) {
            guard next.cueStart-previous.cueStart >= minimumGap-0.001,
                  next.playbackTime-previous.playbackTime >= minimumGap*0.5 else { throw Failure.spacing }
        }
        let slopes = marks.indices.dropLast().flatMap { i in
            marks[(i+1)...].map { later in
                (later.playbackTime-marks[i].playbackTime)/(later.cueStart-marks[i].cueStart)
            }
        }
        var scale = median(slopes)
        guard (0.8...1.25).contains(scale) else { throw Failure.inconsistent }
        var delay = median(marks.map { $0.playbackTime-$0.cueStart*scale })
        let errors = marks.map { abs($0.playbackTime-($0.cueStart*scale+delay)) }
        guard errors.filter({$0 <= 0.65}).count >= 4 else { throw Failure.inconsistent }
        let span = marks[markCount-1].cueStart-marks[0].cueStart
        if abs(scale-1)*span < max(0.15,2*median(errors)) {
            scale = 1
            delay = median(marks.map { $0.playbackTime-$0.cueStart })
        }
        guard (-300...300).contains(delay) else { throw Failure.outsideRange }
        return Result(delay:delay,scale:scale)
    }

    private static func median(_ values:[Double]) -> Double {
        let ordered = values.sorted()
        let middle = ordered.count/2
        return ordered.count.isMultiple(of:2) ? (ordered[middle-1]+ordered[middle])/2 : ordered[middle]
    }
}

/// Conservative one-shot matching against an embedded text track from the
/// same file. Timing comes from raw cues, not the current manual correction.
enum SubtitleAutoSync {
    struct Match: Sendable {
        let delay: Double
        let support: Int
        let coverage: Double
        let residual: Double
        func outranks(_ other: Self) -> Bool {
            if support != other.support { return support > other.support }
            if abs(coverage - other.coverage) > 0.001 { return coverage > other.coverage }
            if abs(residual - other.residual) > 0.03 { return residual < other.residual }
            return abs(delay) < abs(other.delay)
        }
    }

    static func automaticDelay(_ match: Match?) -> Double? {
        guard let match, match.support >= 10, match.coverage >= 0.60,
              match.residual <= 0.18, abs(match.delay) >= 0.70 else { return nil }
        return match.delay
    }

    private struct Anchor {
        let start: Double
        let duration: Double
    }

    static func usableLabel(_ label: String) -> Bool {
        let words = label.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return !words.contains { ["forced", "forzati", "forzato", "forzate", "sign", "signs",
                                  "cartelli", "songs", "commentary", "commento"].contains($0) }
    }

    static func match(reference: [SubtitleCue], candidate: [SubtitleCue]) -> Match? {
        let referenceKeys = anchors(reference), candidateKeys = anchors(candidate)
        let pairs = candidateKeys.compactMap { key, cue -> (Double, Double)? in
            guard let baseline = referenceKeys[key],
                  abs(baseline.duration - cue.duration) <= 1.2 else { return nil }
            return (cue.start, baseline.start - cue.start)
        }.sorted { $0.0 < $1.0 }
        guard pairs.count >= 8, let first = pairs.first, let last = pairs.last,
              last.0 - first.0 >= 90 else { return nil }
        let count = pairs.count / 3
        let coverage = Double(pairs.count) / Double(max(referenceKeys.count, candidateKeys.count))
        guard coverage >= 0.45 else { return nil }
        let offset = median(pairs.map { $0.1 })
        guard abs(offset) <= 30, abs(median(pairs.prefix(count).map { $0.1 }) -
              median(pairs.suffix(count).map { $0.1 })) <= 0.35 else { return nil }
        let errors = pairs.map { abs($0.1 - offset) }
        let support = errors.filter { $0 <= 0.35 }.count
        guard Double(support) / Double(pairs.count) >= 0.85 else { return nil }
        // Display/apply on the same tenth-second grid as the existing timing UI.
        let delay = (offset * 10).rounded() / 10
        return Match(delay: delay == 0 ? 0 : delay, support: support, coverage: coverage,
                     residual: median(errors))
    }

    private static func anchors(_ cues: [SubtitleCue]) -> [String: Anchor] {
        var unique: [String: Anchor] = [:]
        var repeated = Set<String>()
        for cue in cues.prefix(6_000) {
            if Task.isCancelled { return [:] }
            guard cue.start.isFinite, cue.end.isFinite, cue.start >= 0,
                  (0.25...12).contains(cue.end - cue.start) else { continue }
            let text = SubtitleCue.searchKey(String(cue.text.prefix(360)))
            let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            guard words.count >= 4, words.joined().count >= 14 else { continue }
            let key = words.joined(separator: " ")
            if repeated.contains(key) { continue }
            if unique.removeValue(forKey: key) != nil { repeated.insert(key); continue }
            unique[key] = Anchor(start: cue.start, duration: cue.end - cue.start)
        }
        return unique
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

enum WebVTTTimeline {
    private static let timing = #"^(\d{2,}:\d{2}:\d{2}\.\d{3}|\d{2}:\d{2}\.\d{3})\s+-->\s+(\d{2,}:\d{2}:\d{2}\.\d{3}|\d{2}:\d{2}\.\d{3})(.*)$"#

    struct SegmentCue {
        let start:Double
        let end:Double
        let block:String
    }

    /// A packet-copy seek drops a phrase that began before the keyframe.
    /// Carry only locally available cues that span the new origin (including
    /// a delayed display). Rebase the original blocks, preserving VTT markup.
    static func landingCues(_ cues:[SegmentCue],from:Double,to:Double,delay:Double) -> [SegmentCue] {
        guard from.isFinite,to.isFinite,from>=0,to>=from,delay.isFinite,abs(delay)<=3 else{return []}
        let delta=to-from
        let crossing=cues.filter{$0.start-delay<delta && $0.end>delta}
        guard !crossing.isEmpty,crossing.count<=24 else{return []}
        let text="WEBVTT\n\n"+crossing.map(\.block).joined(separator:"\n\n")+"\n\n"
        guard text.utf8.count<=65_536,
              let data=try? rebased(text,offset:delta,droppingEmptyCues:true) else{return []}
        return (try? segmentCues(String(decoding:data,as:UTF8.self),delay:0)) ?? []
    }

    static func withLandingCues(_ landing:[SegmentCue],journal:[SegmentCue]) -> [SegmentCue] {
        guard !landing.isEmpty else{return journal}
        // Some demuxers do emit the overlapping cue. Never change a block
        // already advertised in a segment for a few ms of ASS rounding.
        func payload(_ cue:SegmentCue) -> String {
            cue.block.split(separator:"\n").drop(while:{!$0.contains(" --> ")}).dropFirst().joined(separator:"\n")
        }
        return landing+journal.filter { value in
            !landing.contains { prior in
                abs(prior.start-value.start)<0.025 && abs(prior.end-value.end)<0.025 && payload(prior)==payload(value)
            }
        }
    }

    static func segmentCues(_ source:String, delay:Double) throws -> [SegmentCue] {
        let adjusted = try rebased(source,offset:0,delay:delay,droppingEmptyCues:true)
        let stamp = try NSRegularExpression(pattern:timing)
        return String(decoding:adjusted,as:UTF8.self).components(separatedBy:"\n\n").compactMap { block in
            guard let line = block.split(separator:"\n").prefix(2).first(where:{$0.contains(" --> ")}) else { return nil }
            let text = String(line) as NSString
            guard let match = stamp.firstMatch(in:text as String,range:NSRange(location:0,length:text.length)),
                  let start = seconds(text.substring(with:match.range(at:1))),
                  let end = seconds(text.substring(with:match.range(at:2))) else { return nil }
            return SegmentCue(start:start,end:end,block:block)
        }
    }

    /// Read the unshifted source cues. A previously applied delay must never
    /// be included in the timestamps used to calculate a new delay.
    static func phrases(_ source:String) throws -> [SubtitleCue] {
        guard source.utf8.count <= 1_048_576 else { throw StreamHeaderError.tooLarge }
        let text = source.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
            .replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        guard text.hasPrefix("WEBVTT") else { throw StreamHeaderError.invalid }
        let stamp = try NSRegularExpression(pattern:timing)
        let markup = try NSRegularExpression(pattern:#"</?(?:[biucv]|lang|ruby|rt)(?:[. ].*?)?>|<\d{2,}:\d{2}(?::\d{2})?\.\d{3}>"#)
        let entities = ["&lt;":"<","&gt;":">","&nbsp;":" ","&lrm;":"\u{200e}","&rlm;":"\u{200f}","&amp;":"&"]
        let entityPattern = try NSRegularExpression(pattern:#"&(?:lt|gt|nbsp|lrm|rlm|amp);"#)
        var cues:[SubtitleCue] = []
        for (index,block) in text.components(separatedBy:"\n\n").dropFirst().enumerated() {
            try Task.checkCancellation()
            let lines = block.split(separator:"\n",omittingEmptySubsequences:false)
            guard let first = lines.first,
                  first != "NOTE", !first.hasPrefix("NOTE "), !first.hasPrefix("NOTE\t"),
                  first != "STYLE", first != "REGION" else { continue }
            let timingIndex = first.contains("-->") ? 0 : 1
            guard lines.indices.contains(timingIndex) else { continue }
            let line = String(lines[timingIndex])
            let nsLine = line as NSString
            guard let match = stamp.firstMatch(in:line,range:NSRange(location:0,length:nsLine.length)),
                  let start = seconds(nsLine.substring(with:match.range(at:1))),
                  let end = seconds(nsLine.substring(with:match.range(at:2))), end > start else { continue }
            let payload = lines.dropFirst(timingIndex+1).joined(separator:"\n")
            let plain = markup.stringByReplacingMatches(in:payload,range:NSRange(payload.startIndex...,in:payload),withTemplate:"")
            let visible = NSMutableString(string:plain)
            for entity in entityPattern.matches(in:plain,range:NSRange(plain.startIndex...,in:plain)).reversed() {
                let value = (plain as NSString).substring(with:entity.range)
                if let decoded = entities[value] { visible.replaceCharacters(in:entity.range,with:decoded) }
            }
            let phrase = visible.trimmingCharacters(in:.whitespacesAndNewlines)
            if !phrase.isEmpty { cues.append(SubtitleCue(id:index,start:start,end:end,text:phrase)) }
        }
        return cues.sorted { ($0.start,$0.id) < ($1.start,$1.id) }
    }

    static func rebased(_ text:String, offset:Double, delay:Double = 0, timeScale:Double = 1, droppingEmptyCues:Bool = false) throws -> Data {
        let source = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        guard source.utf8.count <= 1_048_576, source.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("WEBVTT"), offset.isFinite, offset >= 0, delay.isFinite, abs(delay) <= 300, (0.25...4).contains(timeScale) else { throw StreamHeaderError.invalid }
        let origin = offset-delay
        let normalized = source.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        let regex = try NSRegularExpression(pattern:timing)
        let inline = try NSRegularExpression(pattern:#"<(\d{2,}:\d{2}:\d{2}\.\d{3}|\d{2}:\d{2}\.\d{3})>"#)
        var output: [String] = []
        for block in normalized.components(separatedBy:"\n\n") {
            var lines = block.components(separatedBy:"\n").filter{!$0.hasPrefix("X-TIMESTAMP-MAP")}
            if let first = lines.first, first == "NOTE" || first.hasPrefix("NOTE ") || first.hasPrefix("NOTE\t") || first == "STYLE" || first == "REGION" {
                output.append(lines.joined(separator:"\n")); continue
            }
            guard let i = lines.firstIndex(where:{$0.contains("-->")}) else { if !lines.joined(separator:"\n").isEmpty { output.append(lines.joined(separator:"\n")) }; continue }
            let line = lines[i] as NSString
            guard let match = regex.firstMatch(in:lines[i],range:NSRange(location:0,length:line.length)),
                  let start = seconds(line.substring(with:match.range(at:1))), let end = seconds(line.substring(with:match.range(at:2))) else { throw StreamHeaderError.invalid }
            if droppingEmptyCues && end == start && i <= 1 && !lines.dropFirst(i+1).contains(where:{$0.contains("-->")}) { continue }
            guard end > start else { throw StreamHeaderError.invalid }
            let rebasedEnd = end*timeScale-origin
            if rebasedEnd <= 0 { continue }
            let rebasedStart = max(0,start*timeScale-origin)
            let firstStamp = time(rebasedStart), lastStamp = time(rebasedEnd)
            if firstStamp == lastStamp { continue }
            lines[i] = firstStamp + " --> " + lastStamp + line.substring(with:match.range(at:3))
            if i+1 < lines.count {
                for j in (i+1)..<lines.count {
                    let original = lines[j] as NSString
                    let matches = inline.matches(in:lines[j],range:NSRange(location:0,length:original.length))
                    let changed = NSMutableString(string:lines[j])
                    for tag in matches.reversed() {
                        if let t = seconds(original.substring(with:tag.range(at:1))) {
                            let shifted = t*timeScale-origin
                            changed.replaceCharacters(in:tag.range,with:shifted <= 0 ? "" : "<\(time(shifted))>")
                        }
                    }
                    lines[j] = changed as String
                }
            }
            output.append(lines.joined(separator:"\n"))
        }
        if output.isEmpty { output = ["WEBVTT"] }
        return Data((output.joined(separator:"\n\n")+"\n\n").utf8)
    }
    private static func seconds(_ text:String) -> Double? {
        let parts = text.split(separator:":").compactMap{Double($0)}
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({$0.isFinite && $0 >= 0}), parts[0] < 10_000, let second = parts.last, second < 60, parts[parts.count-2] < 60 else { return nil }
        return parts.count == 3 ? parts[0]*3600+parts[1]*60+second : parts[0]*60+second
    }
    private static func time(_ seconds:Double) -> String {
        let n = Int((seconds*1000).rounded())
        return String(format:"%02d:%02d:%02d.%03d",n/3_600_000,(n/60_000)%60,(n/1000)%60,n%1000)
    }
    #if canImport(Darwin)
    static func fetch(_ url:URL,configuration:URLSessionConfiguration = .ephemeral) async throws -> String {
        guard url.scheme == "https", url.user == nil, url.password == nil else { throw StreamHeaderError.invalid }
        let config = configuration
        config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 10
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        let session = URLSession(configuration:config,delegate:CaptionRedirectGuard(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse else { throw StreamHeaderError.network }
        guard http.statusCode == 200 else { throw SubtitleFetchError.http(http.statusCode) }
        var data = Data()
        for try await byte in bytes { guard data.count < 1_048_576 else { throw SubtitleFetchError.limit }; data.append(byte) }
        do { return try SubtitleDocument.normalize(data) }
        catch { throw SubtitleFetchError.format }
    }
    #endif
}
#if canImport(Darwin)
private final class CaptionRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse, newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}
#endif
