import Foundation

enum SubtitleLanguage {
    static func code(_ value:String) -> String {
        let v = value.lowercased().split(separator:"-").first.map(String.init) ?? value.lowercased()
        return ["italian":"it","english":"en","french":"fr","german":"de","spanish":"es","ita":"it","eng":"en","fra":"fr","fre":"fr","spa":"es","deu":"de","ger":"de","jpn":"ja","por":"pt","zho":"zh","chi":"zh","rus":"ru","kor":"ko","nld":"nl","dut":"nl"][v] ?? v
    }
    static func name(_ value:String) -> String { Locale.current.localizedString(forLanguageCode:code(value))?.capitalized ?? value }
}

struct OnlineSubtitle:Decodable, Identifiable, Equatable {
    let id:String
    let url:URL
    let lang:String
    var label:String? = nil
    var subtitleFileName:String? = nil
    var movieReleaseName:String? = nil
    var releaseGroup:String? = nil
    var releaseFormat:String? = nil
    var fpsMilli:Int? = nil
    var provider:String? = nil
    var title:String { String((subtitleFileName ?? movieReleaseName ?? label ?? "Versione \(id)").prefix(300)) }
    var detail:String { String([movieReleaseName,releaseFormat,fpsMilli.map{String(format:"%.3f fps",Double($0)/1000)}].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ").prefix(400)) }
    static func safeURL(_ url:URL) -> URL? {
        var candidate = url
        if url.host == "127.0.0.1", url.port == 11470, url.path == "/subtitles.vtt",
           let raw = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "from"})?.value, let inner = URL(string:raw) { candidate = inner }
        guard candidate.scheme == "https", candidate.host != nil, candidate.user == nil, candidate.password == nil else { return nil }
        return candidate
    }
    func score(filename:String?,fps:Double) -> Int {
        guard let filename else { return 0 }
        func words(_ text:String) -> Set<String> { Set(text.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted).filter{$0.count >= 3}) }
        let source = words(filename), release = words(title + " " + (movieReleaseName ?? ""))
        var score = source.intersection(release).count * 10
        func episode(_ text:String) -> [Int]? {
            let r = try! NSRegularExpression(pattern:#"(?i)(?:s(\d{1,2})e(\d{1,3})|\b(\d{1,2})x(\d{1,3})\b)"#)
            let ns = text as NSString
            guard let m = r.firstMatch(in:text,range:NSRange(location:0,length:ns.length)) else { return nil }
            let pair = m.range(at:1).location != NSNotFound ? [1,2] : [3,4]
            return pair.compactMap{Int(ns.substring(with:m.range(at:$0)))}
        }
        if let a = episode(filename), let b = episode(title) { score += a == b ? 100 : -1000 }
        if let fpsMilli, fps > 0, abs(Double(fpsMilli)/1000-fps) < 0.05 { score += 5 }
        return score
    }
}

enum SubtitleCatalogError:LocalizedError {
    case identity, response, http(Int), limited(Int)
    var errorDescription:String? {
        switch self {
        case .identity: return "Questo contenuto non ha un identificativo utilizzabile da OpenSubtitles."
        case .response: return "OpenSubtitles ha restituito un elenco non leggibile."
        case .http(let code): return "OpenSubtitles non è disponibile in questo momento (HTTP \(code))."
        case .limited(let seconds): return "OpenSubtitles limita le richieste. Riprova tra \(seconds) secondi."
        }
    }
}

/// Prepared concurrently with media inspection. A download alone is not evidence
/// of compatibility. Validate again against the actual cut and resume position.
struct OpeningCaption {
    let row:OnlineSubtitle
    let text:String
    let count:Int
    let last:Double
    init(row:OnlineSubtitle,text:String) throws {
        let cues=try WebVTTTimeline.phrases(text)
        self.row=row;self.text=text;count=cues.count;last=cues.map{$0.end}.max() ?? 0
    }
    func matches(language:String,type:String,id:String,fps:Double,duration:Double,position:Double)->Bool {
        !SubtitleCatalog.replacements([row],language:language,type:type,id:id,filename:nil,fps:fps).isEmpty &&
        SubtitleCatalog.usableReplacement(count:count,last:last,duration:duration,position:position)
    }
}

enum SubtitleCatalog {
    // A provider's episode-specific response can omit episode labels. Reject any
    // explicit contradictory episode, including in secondary release metadata.
    static func replacements(_ rows:[OnlineSubtitle],language:String,type:String,id:String,
                             filename:String?,fps:Double)->[OnlineSubtitle] {
        let wanted=SubtitleLanguage.code(language)
        guard wanted.range(of:"^[a-z]{2}$",options:.regularExpression) != nil,
              !["xx","zz"].contains(wanted) else{return []}
        let parts=id.split(separator:":",omittingEmptySubsequences:false)
        let series=type=="series"
        guard series ? (parts.count==3 && Int(parts[1]) != nil && Int(parts[2]) != nil) : type=="movie" else{return []}
        let episode=try! NSRegularExpression(pattern:#"(?i)(?<![a-z0-9])(?:s(\d{1,2})[ ._-]*[ex](\d{1,3})|(\d{1,2})x(\d{1,3}))(?!\d)"#)
        var ranked=[(row:OnlineSubtitle,score:Int,order:Int)]()
        for (order,row) in rows.enumerated() {
            guard SubtitleLanguage.code(row.lang)==wanted,OnlineSubtitle.safeURL(row.url) != nil else{continue}
            let label=[row.label,row.subtitleFileName,row.movieReleaseName,row.releaseGroup,row.releaseFormat]
                .compactMap{$0}.joined(separator:" ")
            guard label.utf8.count<=2048,
                  label.range(of:#"(?i)(?:^|[^a-z])(forced|forzat[ioae]|signs?|songs|cartelli|commentary|commento|trailer)(?:$|[^a-z])"#,options:.regularExpression)==nil else{continue}
            guard label.range(of:#"(?i)(?:e|x)\d{1,3}(?:[ ._-]*[ex]|-)(?:\d{1,3})(?!\d)"#,options:.regularExpression)==nil else{continue}
            let ns=label as NSString
            let matches=episode.matches(in:label,range:NSRange(location:0,length:ns.length))
            guard matches.allSatisfy({ match in
                guard series else{return false}
                let a=match.range(at:1).location==NSNotFound ? 3:1
                return Int(ns.substring(with:match.range(at:a)))==Int(parts[1]) &&
                    Int(ns.substring(with:match.range(at:a+1)))==Int(parts[2])
            }) else{continue}
            if let milli=row.fpsMilli,milli>0,fps>0,abs(Double(milli)/1000-fps)>0.1 {continue}
            var score=row.score(filename:filename,fps:fps)
            if !matches.isEmpty {score+=100}
            if let milli=row.fpsMilli,fps>0,abs(Double(milli)/1000-fps)<0.05 {score+=20}
            ranked.append((row,score,order))
        }
        return ranked.sorted { $0.score==$1.score ? $0.order<$1.order : $0.score>$1.score }.map{$0.row}
    }

    static func usableReplacement(count:Int,last:Double,duration:Double,position:Double)->Bool {
        guard count>0,last.isFinite,last>position else{return false}
        guard duration>0 else{return true}
        return last<=duration+30 && (duration<600 || (count>=10 && last>=duration*0.6))
    }

    static func sourceURL(_ subtitles:[OnlineSubtitle],language:String,fallback:URL?,fallbackLanguage:String?,automatic:Bool=false) -> URL? {
        let wanted=SubtitleLanguage.code(language)
        guard !["none","off","und", ""].contains(wanted) else{return nil}
        if automatic,["auto","unk","unknown","xxx","mis","mul","zxx"].contains(wanted) {return nil}
        for subtitle in subtitles where SubtitleLanguage.code(subtitle.lang)==wanted {
            if let url=OnlineSubtitle.safeURL(subtitle.url){return url}
        }
        // A legacy manual handoff may omit the language. This is not
        // evidence of English for an automatic selection.
        guard let fallback,let label=fallbackLanguage ?? (automatic ? nil:"en"),
              SubtitleLanguage.code(label)==wanted else{return nil}
        return OnlineSubtitle.safeURL(fallback)
    }
    static func requestURL(type:String,id:String,filename:String?,size:Int64?,hash:String?) throws -> URL {
        guard ["movie","series"].contains(type), id.range(of:#"^tt[0-9]+(?::[0-9]+:[0-9]+)?$"#,options:.regularExpression) != nil else { throw SubtitleCatalogError.identity }
        var extra:[URLQueryItem] = []
        if let hash, hash.range(of:#"^[0-9a-fA-F]{16}$"#,options:.regularExpression) != nil { extra.append(URLQueryItem(name:"videoHash",value:hash.lowercased())) }
        if let size, size > 0 { extra.append(URLQueryItem(name:"videoSize",value:String(size))) }
        if let filename, !filename.isEmpty { extra.append(URLQueryItem(name:"filename",value:String(filename.prefix(500)))) }
        var query = URLComponents(); query.queryItems = extra
        let base = URL(string:"https://opensubtitles-v3.strem.io")!.appendingPathComponent("subtitles").appendingPathComponent(type).appendingPathComponent(id)
        if extra.isEmpty { return base.appendingPathExtension("json") }
        // Add-on extra arguments occupy one path segment, not the URL query.
        return base.appendingPathComponent((query.percentEncodedQuery ?? "") + ".json")
    }
    static func decode(_ data:Data,filename:String?,fps:Double) throws -> [OnlineSubtitle] {
        struct Response:Decodable { let subtitles:[OnlineSubtitle] }
        guard data.count <= 2_097_152, let response = try? JSONDecoder().decode(Response.self,from:data) else { throw SubtitleCatalogError.response }
        var seen:Set<String> = []
        return response.subtitles.prefix(500).filter { OnlineSubtitle.safeURL($0.url) != nil && seen.insert($0.id+"|"+$0.lang).inserted }
            .enumerated().sorted { let a = $0.element.score(filename:filename,fps:fps), b = $1.element.score(filename:filename,fps:fps); return a == b ? $0.offset < $1.offset : a > b }.map(\.element)
    }
    static func search(type:String,id:String,filename:String?,size:Int64?,hash:String?,fps:Double) async throws -> [OnlineSubtitle] {
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 12; config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        let session = URLSession(configuration:config); defer { session.invalidateAndCancel() }
        let url = try requestURL(type:type,id:id,filename:filename,size:size,hash:hash)
        let (bytes,response) = try await session.bytes(from:url)
        guard let http = response as? HTTPURLResponse else { throw SubtitleCatalogError.response }
        if http.statusCode == 429 { throw SubtitleCatalogError.limited(min(3600,max(1,Int(http.value(forHTTPHeaderField:"Retry-After") ?? "60") ?? 60))) }
        guard http.statusCode == 200 else { throw SubtitleCatalogError.http(http.statusCode) }
        var data = Data()
        for try await byte in bytes { guard data.count < 2_097_152 else { throw SubtitleCatalogError.response }; data.append(byte) }
        return try decode(data,filename:filename,fps:fps)
    }
    static func hash(first:Data,last:Data,size:Int64) -> String? {
        guard first.count == 65536, last.count == 65536, size >= 131072 else { return nil }
        var value = UInt64(size)
        for data in [first,last] {
            let b = [UInt8](data)
            for i in stride(from:0,to:b.count,by:8) { var word:UInt64 = 0; for j in 0..<8 { word |= UInt64(b[i+j]) << (8*j) }; value = value &+ word }
        }
        return String(format:"%016llx",value)
    }
}

struct SubtitleWindow {
    let center:Double
    // Keep the number of Cast tracks and the server's memory budget stable.
    // Tenth-second adjustments cluster around the applied delay.
    private static let offsets = [-50,-40,-30,-20,-10,-5,-4,-3,-2,-1,0,1,2,3,4,5,10,20,30,40,50]
    private let centerTenths:Int
    private static func tenths(_ value:Double) -> Int {
        value.isFinite ? Int((min(300,max(-300,value))*10).rounded()) : 0
    }
    static func normalized(_ value:Double) -> Double { Double(tenths(value))/10 }
    static func alignmentDelay(playbackTime:Double,cueEnd:Double) -> Double? {
        guard playbackTime.isFinite, cueEnd.isFinite, playbackTime >= 0, cueEnd >= 0 else { return nil }
        let delay = playbackTime-cueEnd
        guard (-300...300).contains(delay) else { return nil }
        return normalized(delay)
    }
    init(center:Double) {
        centerTenths = Self.tenths(center)
        self.center = Double(centerTenths)/10
    }
    func identifier(kind:Int,delay:Double) -> Int? {
        guard delay.isFinite,(-300...300).contains(delay) else { return nil }
        let delta = Self.tenths(delay)-centerTenths
        guard Self.offsets.contains(delta) else { return nil }
        if delta == 0 { return kind }
        let suffix = delta.isMultiple(of:5) ? delta/5 + 10 : 100 + delta
        return kind*10000 + suffix
    }
    func delay(for id:Int) -> Double {
        guard id >= 10000 else { return center }
        let suffix = id%10000
        let delta = suffix < 21 ? (suffix-10)*5 : suffix-100
        return Double(centerTenths+delta)/10
    }
    func variants(kind:Int) -> [(id:Int,delay:Double)] {
        Self.offsets.compactMap { delta in
            let delay = Double(centerTenths+delta)/10
            guard (-300.0...300.0).contains(delay), let id = identifier(kind:kind,delay:delay) else { return nil }
            return (id,delay)
        }
    }
    static func kind(_ id:Int) -> Int { id < 10000 ? id : id/10000 }
}

enum SubtitleFrameRate {
    static let options:[Double] = [24000.0/1001,24,25,30000.0/1001,30,50,60000.0/1001,60]
    static func canonical(_ value:Double) -> Double? {
        guard value.isFinite,(10...120).contains(value) else { return nil }
        return options.first(where:{abs($0-value)<0.001}) ?? value
    }
    static func scale(source:Double?,video:Double?) -> Double {
        guard let source = source.flatMap(canonical), let video = video.flatMap(canonical),
              (0.25...4).contains(source/video) else { return 1 }
        return source/video
    }
    static func anchoredDelay(at playbackTime:Double,delay:Double,from oldScale:Double,to newScale:Double) -> Double? {
        let sourceTime = max(0,(playbackTime-delay)/oldScale)
        return SubtitleWindow.alignmentDelay(playbackTime:playbackTime,cueEnd:sourceTime*newScale)
    }
}
