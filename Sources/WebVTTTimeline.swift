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

enum WebVTTTimeline {
    private static let timing = #"^(\d{2,}:\d{2}:\d{2}\.\d{3}|\d{2}:\d{2}\.\d{3})\s+-->\s+(\d{2,}:\d{2}:\d{2}\.\d{3}|\d{2}:\d{2}\.\d{3})(.*)$"#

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
