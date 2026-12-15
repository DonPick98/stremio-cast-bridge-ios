import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum CastContentIdentity {
    static func matches(expected: String, contentURL: String?, contentID: String?) -> Bool {
        !expected.isEmpty && (contentURL == expected || contentID == expected)
    }
}

/// A track reported by Real-Debrid for this particular file.
struct RDTrack: Identifiable, Hashable {
    let key: String
    let language: String
    let label: String
    let codec: String
    var channels: Int? = nil
    var id: String { key }
}

enum RDQuality: String, CaseIterable {
    case medium, high, original
}

enum RDResolverError: LocalizedError {
    case invalidConfiguration, invalidFile, fileNotIdentified
    case fileNotReady(String, Int?)
    case rateLimited(Int)
    case apiFailure(status: Int, code: Int?, stage: String)
    case unavailable, invalidResponse, invalidTrack, invalidStream, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "La configurazione Real-Debrid non è valida."
        case .invalidFile: return "Il file selezionato non può essere identificato."
        case .fileNotIdentified: return "Non riesco a trovare esattamente il file scelto."
        case .fileNotReady(let state, let progress):
            let labels = ["queued":"in coda", "downloading":"in download", "magnet_conversion":"lettura torrent", "waiting_files_selection":"attesa selezione file", "compressing":"compressione", "uploading":"preparazione collegamento"]
            return "Questa sorgente non è pronta per lo streaming. Real-Debrid è ancora in stato \(labels[state] ?? "file non pronto")\(progress.map { " (\($0)%)" } ?? "") dopo l’attesa massima. Scegli un’altra sorgente o controlla la preparazione nel tuo account RD."
        case .rateLimited(let seconds): return "Real-Debrid limita le richieste. Attendi almeno \(seconds) secondi prima di riprovare."
        case .apiFailure(let status, let code, let stage):
            let diagnostic = "HTTP \(status)\(code.map { ", RD \($0)" } ?? "") · \(stage)"
            if code == 35 { return "Real-Debrid rifiuta questo file (\(diagnostic))." }
            if code == 36 { return "Real-Debrid segnala un limite di utilizzo (\(diagnostic))." }
            return "Real-Debrid non ha completato la richiesta (\(diagnostic))."
        case .unavailable: return "Il file non è disponibile su Real-Debrid."
        case .invalidResponse: return "Real-Debrid ha restituito una risposta non valida."
        case .invalidTrack: return "La traccia scelta non è disponibile."
        case .invalidStream: return "Il collegamento video ricevuto non è valido."
        case .http(let code): return "Real-Debrid ha risposto con errore \(code)."
        }
    }
}

/// Shared, in-memory pacing across resolvers. No tokens or links are persisted.
actor RDRequestGate {
    static let shared = RDRequestGate()
    private var next: [String:Date] = [:]
    private var blocked: [String:Date] = [:]
    private var torrents: [String:(String,Date)] = [:]
    func enter(_ account: String) async throws {
        try Task.checkCancellation()
        if let until = blocked[account], until > Date() { throw RDResolverError.rateLimited(Int(ceil(until.timeIntervalSinceNow))) }
        let when = max(Date(), next[account] ?? .distantPast)
        next[account] = when.addingTimeInterval(0.4)
        let delay = when.timeIntervalSinceNow
        if delay > 0 { try await Task.sleep(nanoseconds:UInt64(delay*1e9)) }
        try Task.checkCancellation()
        if let until = blocked[account], until > Date() { throw RDResolverError.rateLimited(Int(ceil(until.timeIntervalSinceNow))) }
    }
    func block(_ account: String, seconds: Int) { blocked[account] = Date().addingTimeInterval(Double(seconds)) }
    func torrent(_ key: String) -> String? {
        guard let (id,time) = torrents[key], Date().timeIntervalSince(time) < 300 else { torrents[key] = nil; return nil }
        return id
    }
    func remember(_ id: String, key: String) {
        if torrents.count >= 64, let oldest = torrents.min(by:{$0.value.1 < $1.value.1})?.key { torrents[oldest] = nil }
        torrents[key] = (id,Date())
    }
    func forget(_ key: String) { torrents[key] = nil }
}

/// FFprobe stream metadata, never encoder throughput. Preserve rational rates
/// and do not impose a fixed cadence when nominal and average disagree.
struct VideoCadenceProbe {
    let frameRate:Double
    let fixedCadence:Bool
    static func parse(_ data:Data,codec:String,width:Int,height:Int)->Self? {
        guard data.count<=65536,let doc=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let streams=doc["streams"] as? [[String:Any]],streams.count<=64 else{return nil}
        let video=streams.first { stream in
            stream["codec_type"] as? String == "video" &&
            ((stream["disposition"] as? [String:Any])?["attached_pic"] as? NSNumber)?.boolValue != true
        }
        guard let video else{return nil}
        func canonical(_ value:String)->String {
            let v=value.lowercased()
            return ["hvc1":"hevc","hev1":"hevc","avc1":"h264","vp80":"vp8","vp90":"vp9","av01":"av1","mp4v":"mpeg4"][v] ?? v
        }
        guard canonical(video["codec_name"] as? String ?? "")==canonical(codec),
              width<=0 || (video["width"] as? NSNumber)?.intValue==width,
              height<=0 || (video["height"] as? NSNumber)?.intValue==height else{return nil}
        func rate(_ raw:Any?)->Double? {
            guard let text=raw as? String,text.count<=64 else{return nil}
            let parts=text.split(separator:"/",omittingEmptySubsequences:false)
            let result:Double?
            if parts.count==2,let numerator=Double(parts[0]),let denominator=Double(parts[1]),denominator>0 {result=numerator/denominator}
            else if parts.count==1 {result=Double(text)}
            else {return nil}
            guard let result,result.isFinite,result>0,result<=1000 else{return nil}
            return result
        }
        let average=rate(video["avg_frame_rate"]),nominal=rate(video["r_frame_rate"])
        guard let frameRate=average ?? nominal else{return nil}
        let agrees:Bool
        if let average,let nominal {agrees=abs(average-nominal)<0.002}
        else {agrees=false}
        return Self(frameRate:frameRate,fixedCadence:agrees)
    }
}

enum CastQualityPolicy {
    static func languageID(_ value:String)->String? {
        let code=value.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            .split(whereSeparator:{$0=="-" || $0=="_"}).first.map(String.init) ?? ""
        guard (2...3).contains(code.count),code.allSatisfy({$0.isASCII && $0.isLetter}),
              !["und","unk","mul","mis","zxx","xxx"].contains(code) else{return nil}
        let aliases=["fre":"fra","ger":"deu","chi":"zho","dut":"nld","cze":"ces","gre":"ell","rum":"ron"]
        let language=Locale.LanguageCode(aliases[code] ?? code)
        return language.identifier(.alpha2)
    }
    static func uniqueAudio(_ tracks:[RDTrack],key:String)->RDTrack? {
        guard let picked=tracks.first(where:{$0.key==key}) else{return nil}
        if tracks.count==1 {return picked}
        guard let lang=languageID(picked.language),
              tracks.filter({languageID($0.language)==lang}).count==1 else{return nil}
        return picked
    }
    static func remoteAudio(_ local:[RDTrack],key:String,server:[RDTrack])->RDTrack? {
        guard local.count==server.count,let picked=uniqueAudio(local,key:key) else{return nil}
        if local.count==1 {
            if let a=languageID(picked.language),let b=languageID(server[0].language),a != b {return nil}
            return server[0]
        }
        guard let lang=languageID(picked.language) else{return nil}
        let candidates=server.filter{languageID($0.language)==lang}
        guard candidates.count==1,let match=candidates.first,
              languageID(String(match.key.prefix(while:{$0.isLetter})))==lang else{return nil}
        return match
    }
    static func canOfferRemote(media:RDPreparedMedia,audio:String,subtitle:String)->Bool {
        guard media.downloadID != nil,uniqueAudio(media.audio,key:audio) != nil else {return false}
        if ["none","external","embedded"].contains(subtitle) {return true}
        guard let track=media.subtitles.first(where:{$0.key==subtitle}) else {return false}
        return track.isRemoteText
    }
    static func shouldTryRemote(media:RDPreparedMedia,audio:String,subtitle:String,direct:Bool,alreadyAttempted:Bool)->Bool {
        !direct && !alreadyAttempted && canOfferRemote(media:media,audio:audio,subtitle:subtitle)
    }
    static func canSendRemote(subtitle:String,registeredID:Int?,independent:Bool)->Bool {
        if subtitle=="none" {return true}
        return independent || (["embedded","external"].contains(subtitle) && registeredID != nil)
    }
    static func requiresPermission(copyable:Bool,burn:Bool,failedCopy:Bool,approved:Bool)->Bool {
        !approved && (!copyable || burn || failedCopy)
    }
}

enum CastReceiverVideoProfile: String {
    case classic, thirdGeneration, ultra, googleTV

    init(modelName:String?) {
        let name = (modelName ?? "").lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        switch name {
        case "chromecast ultra": self = .ultra
        case "chromecast with google tv", "chromecast with google tv (4k)", "chromecast with google tv (hd)", "google tv streamer", "google tv streamer (4k)": self = .googleTV
        case "chromecast (3rd gen)", "chromecast (3rd generation)", "chromecast 3rd gen", "chromecast 3rd generation": self = .thirdGeneration
        default: self = .classic
        }
    }

    var allowsHEVC:Bool { self == .ultra || self == .googleTV }
    var supportsProgressiveCaptions:Bool {self == .ultra || self == .googleTV}

    func canCopy(_ video:VideoFormat) -> Bool {
        if video.isHEVC {
            // The fMP4 header validates the actual profile when metadata is incomplete.
            return allowsHEVC && [0,1,2].contains(video.profile) &&
                video.isWithin(width:3840,height:2160,fps:60) &&
                (video.level <= 51 || (120...153).contains(video.level))
        }
        if self == .thirdGeneration || self == .ultra {
            return video.isH264 && video.profile <= 100 && video.level <= 42 &&
                video.isWithin(width:1920,height:1080,fps:60)
        }
        if self == .classic {
            let maxFPS:Double = video.width<=1280 && video.height<=720 ? 60:30
            return video.isH264 && video.level<=41 && video.profile<=100 &&
                video.isWithin(width:1920,height:1080,fps:maxFPS)
        }
        return !video.requiresConversion
    }

    // This supplements, but never replaces, playlist syntax/URI validation.
    // Unknown dimensions, a media playlist or one undecidable variant are
    // not evidence that the whole rendition is unusable on the receiver.
    func permitsHLSMaster(_ playlist:String) -> Bool {
        guard self == .classic || self == .thirdGeneration else {return true}
        let prefix="#EXT-X-STREAM-INF:"
        guard playlist.contains(prefix) else {return true}
        var variants=0
        for line in playlist.split(whereSeparator:\.isNewline) {
            let item=line.trimmingCharacters(in:.whitespaces)
            if item.hasPrefix("#EXTINF:") {return true}
            guard item.hasPrefix(prefix) else {continue}
            variants+=1
            // Bound optional work independently of the 2 MiB response cap.
            guard variants<=128,let attributes=Self.hlsAttributes(item.dropFirst(prefix.count)),
                  excludesLegacyVideo(attributes) else {return true}
        }
        return variants==0
    }

    // Attribute lists may contain commas and even "CODECS=" inside quoted
    // values. Never match fragments of a different (e.g. supplemental) key.
    private static func hlsAttributes(_ input:Substring) -> [Substring:Substring]? {
        guard input.utf8.count<=4096 else {return nil}
        var fields=[Substring:Substring](),rest=input
        while !rest.isEmpty {
            guard let equal=rest.firstIndex(of:"=") else {return nil}
            let key=rest[..<equal]
            guard !key.isEmpty,fields[key]==nil,
                  key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0==45 }) else {return nil}
            rest=rest[rest.index(after:equal)...]
            let end:Substring.Index
            if rest.first=="\"" {
                guard let close=rest.dropFirst().firstIndex(of:"\"") else {return nil}
                end=rest.index(after:close)
            } else {
                end=rest.firstIndex(of:",") ?? rest.endIndex
                guard !rest[..<end].contains(where:{$0=="\"" || $0.isWhitespace}) else {return nil}
            }
            guard end>rest.startIndex else {return nil}
            fields[key]=rest[..<end]
            rest=rest[end...]
            if rest.isEmpty {break}
            guard rest.first=="," else {return nil}
            rest=rest.dropFirst()
            if rest.isEmpty {return nil}
        }
        return fields
    }

    private func excludesLegacyVideo(_ fields:[Substring:Substring]) -> Bool {
        func digits(_ text:Substring) -> Bool {!text.isEmpty && text.utf8.allSatisfy{(48...57).contains($0)}}
        var width=0,height=0,rate=0.0,vp8=false,unsupported:Bool?
        if let size=fields["RESOLUTION"] {
            let parts=size.split(separator:"x",omittingEmptySubsequences:false)
            guard parts.count==2,parts.allSatisfy(digits),
                  let a=Int(parts[0]),let b=Int(parts[1]),a>0,b>0 else {return false}
            width=max(a,b);height=min(a,b)
        }
        if let raw=fields["FRAME-RATE"] {
            let parts=raw.split(separator:".",omittingEmptySubsequences:false)
            guard parts.count<=2,parts.allSatisfy(digits),let fps=Double(raw),fps.isFinite,fps>0 else {return false}
            rate=fps
        }
        if let raw=fields["CODECS"] {
            guard raw.first=="\"",raw.last=="\"" else {return false}
            for entry in raw.dropFirst().dropLast().split(separator:",",omittingEmptySubsequences:false) {
                let codec=entry.trimmingCharacters(in:.whitespaces).lowercased()
                let parts=codec.split(separator:".",omittingEmptySubsequences:false)
                guard let name=parts.first,!parts.contains("") else {return false}
                if ["mp4a","ac-3","ec-3","opus","flac","wvtt","stpp"].contains(String(name)) {continue}
                guard unsupported==nil else {return false} // ambiguous video codecs
                switch name {
                case "avc1","avc3":
                    if parts.count==1 {unsupported=false;continue}
                    guard parts.count==2,parts[1].count==6,parts[1].allSatisfy(\.isHexDigit),
                          let profile=Int(parts[1].prefix(2),radix:16),let level=Int(parts[1].suffix(2),radix:16),
                          [66,77,88,100,110,122,244].contains(profile),
                          [9,10,11,12,13,20,21,22,30,31,32,40,41,42,50,51,52,60,61,62].contains(level) else {return false}
                    unsupported=profile>100 || level>(self == .classic ? 41:42)
                case "hvc1","hev1","dvhe","dvh1","av01","vp09","vp9":
                    guard parts.count==1 || (parts.count>=3 && parts.dropFirst().allSatisfy({ $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } })) else {return false}
                    unsupported=true
                case "vp8","vp08":vp8=true;unsupported=false
                default:return false
                }
            }
            guard unsupported != nil else {return false} // possible audio-only variant
        }
        // The third generation raises the 1080p AVC ceiling, not VP8.
        let maxFPS:Double = (self == .classic || vp8) && (width>1280 || height>720) ? 30:60
        return unsupported==true || width>1920 || height>1080 || rate>maxFPS+0.01
    }

    // Never let the receiver silently pick another language in a
    // progressive file. Multi-audio stays on the explicit track mapper.
    func supportsOriginal(_ media:RDPreparedMedia, audioKey:String, modelName:String?) -> Bool {
        guard media.audio.count == 1, let audio=media.audio.first, audio.key==audioKey,
              media.defaultAudioKey==audioKey else { return false }
        if canLoadDirect(media,audioKey:audioKey) {return true}
        if media.directContentType=="video/mp4",media.directCompatible,audio.canCopyForCast {
            // A generic compatibility flag cannot override known receiver limits.
            if let video=media.video,self == .classic || self == .thirdGeneration {return canCopy(video)}
            return true
        }
        guard let video=media.video,video.width>0,video.height>0,video.frameRate>0,
              (1...2).contains(audio.channels ?? 0) else {return false}
        let codec=video.codec.lowercased()
        let streamer=["google tv streamer","google tv streamer (4k)"].contains((modelName ?? "").lowercased().trimmingCharacters(in:.whitespaces))
        if media.directContentType=="video/mp4",streamer,["av1","av01"].contains(codec) {
            return audio.canCopyForCast && video.profile==0 && (1...13).contains(video.level) && video.isWithin(width:3840,height:2160,fps:60)
        }
        guard media.directContentType=="video/webm",["vorb","vorbis","opus"].contains(audio.codec.lowercased()) else {return false}
        if ["vp80","vp8"].contains(codec) {
            return video.isWithin(width:1920,height:1080,fps:video.height<=720 ? 60 : 30)
        }
        return allowsHEVC && ["vp90","vp9","vp09"].contains(codec) && [0,2].contains(video.profile)
            && video.isWithin(width:3840,height:2160,fps:60)
    }

    func canLoadDirect(_ media:RDPreparedMedia, audioKey:String) -> Bool {
        guard media.directContentType == "video/mp4", media.audio.count == 1,
              audioKey == media.defaultAudioKey, media.audio.first?.canCopyForCast == true,
              let video = media.video, video.profile > 0, video.level > 0 else { return false }
        return video.width > 0 && video.height > 0 && video.frameRate > 0 && canCopy(video)
    }
}

/// Best-effort list badge from existing provider metadata only. The real
/// media probe, audio, subtitles and playback routing remain independent.
enum SourceVideoCompatibility {
    private static let avc = expression(#"(?i)(?<![a-z0-9])(?:h[ ._-]?264|x264|avc1?)(?![a-z0-9])"#)
    private static let hevc = expression(#"(?i)(?<![a-z0-9])(?:h[ ._-]?265|x265|hevc|hvc1|hev1)(?![a-z0-9])"#)
    private static let other = expression(#"(?i)(?<![a-z0-9])(?:av1|av01|vp[89]|vp0[89]|xvid|divx|mpeg[ ._-]?[24])(?![a-z0-9])"#)
    private static let uncertainProfile = expression(#"(?i)(?<![a-z0-9])(?:dolby[ ._-]?vision|dovi|dv|4:2:2|4:4:4|yuv422p(?:10le)?|yuv444p(?:10le)?|1[246][ ._-]?bit|hi444p|hi422p)(?![a-z0-9])"#)
    private static let avcHighDepth = expression(#"(?i)(?<![a-z0-9])(?:hi10p|high[ ._-]?10|10[ ._-]?bit|hdr10(?:plus)?|hdr)(?![a-z0-9])"#)
    private static let resolution = expression(#"(?i)(?<![a-z0-9])(480|576|720|1080|1440|2160|4320)p([0-9]{2,3}(?:\.[0-9]{1,3})?)?(?![a-z0-9])"#)
    private static let frameRate = expression(#"(?i)(?<![a-z0-9])([0-9]{2,3}(?:[.,][0-9]{1,3})?)[ ._-]*fps(?![a-z0-9])"#)
    private static let explicit4K = expression(#"(?i)(?<![a-z0-9])(?:4k|uhd)(?![a-z0-9])"#)
    private static let dimensions = expression(#"(?i)(?<![0-9])([0-9]{3,5})[×x]([0-9]{3,5})(?![0-9])"#)

    struct Hint {
        let video: VideoFormat
        func mayCopy(on receiverModelName: String?) -> Bool {
            let model=(receiverModelName ?? "").lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            let receiver=CastReceiverVideoProfile(modelName:model)
            let known4K=receiver == .ultra || ["chromecast with google tv (4k)","google tv streamer","google tv streamer (4k)"].contains(model)
            let allow4K=video.isHEVC && known4K
            guard video.height<=(allow4K ? 2160:1080),video.width<=(allow4K ? 3840:1920) else{return false}
            return receiver.canCopy(video)
        }
    }

    static func hint(_ label: String) -> Hint? {
        guard !label.isEmpty,label.utf8.count<=4096 else{return nil}
        let ns=label as NSString
        let range=NSRange(location:0,length:ns.length)
        func matches(_ regex:NSRegularExpression)->[NSTextCheckingResult]{regex.matches(in:label,range:range)}
        func group(_ match:NSTextCheckingResult,_ index:Int)->String? {
            let r=match.range(at:index)
            return r.location == NSNotFound ? nil:ns.substring(with:r)
        }
        let isAVC = !matches(avc).isEmpty
        let isHEVC = !matches(hevc).isEmpty
        guard isAVC != isHEVC,matches(other).isEmpty,matches(uncertainProfile).isEmpty,
              !isAVC || matches(avcHighDepth).isEmpty else{return nil}
        let sizes=matches(resolution)
        let geometry=matches(dimensions).compactMap{match -> (Int,Int)? in
            guard let w=group(match,1).flatMap(Int.init),let h=group(match,2).flatMap(Int.init) else{return nil}
            return (w,h)
        }
        var heights=Set(sizes.compactMap{group($0,1).flatMap(Int.init)})
        if heights.isEmpty {heights=Set(geometry.map{$0.1})}
        guard heights.count == 1,let height=heights.first,
              (matches(explicit4K).isEmpty || height == 2160) else{return nil}
        guard geometry.allSatisfy({ $0.1<=height }) else{return nil}
        let rates=(sizes.compactMap{group($0,2)}+matches(frameRate).compactMap{group($0,1)})
            .compactMap{Double($0.replacingOccurrences(of:",",with:"."))}
        guard Set(rates).count<=1,rates.allSatisfy({$0>0}) else{return nil}
        let width=geometry.map{$0.0}.max() ?? 0
        return Hint(video:VideoFormat(codec:isAVC ? "h264":"hevc",width:width,height:height,frameRate:rates.first ?? 0))
    }

    private static func expression(_ pattern:String)->NSRegularExpression { try! NSRegularExpression(pattern:pattern) }
}

struct VideoFormat: Equatable {
    let codec: String
    let width: Int
    let height: Int
    let frameRate: Double
    var bitrate: Int = 0
    var profile: Int = 0
    var level: Int = 0
    var fixedCadence:Bool = true

    var isH264:Bool { ["h264","avc","avc1"].contains(codec.lowercased()) }
    var isHEVC:Bool { ["hevc","h265","hvc1","hev1"].contains(codec.lowercased()) }

    func isWithin(width:Int,height:Int,fps:Double) -> Bool {
        self.width <= width && self.height <= height && frameRate.isFinite && frameRate <= fps + 0.01
    }

    var frameRateLabel: String {
        guard frameRate.isFinite, frameRate > 0 else { return "fps non rilevati" }
        return String(format:abs(frameRate.rounded()-frameRate) < 0.001 ? "%.0f fps" : "%.3f fps",locale:Locale(identifier:"en_US_POSIX"),frameRate)
    }
    var label: String {
        [width > 0 && height > 0 ? "\(width)×\(height)" : "risoluzione non rilevata",frameRateLabel].joined(separator:" · ")
    }
    // Missing metadata is not proof that H.264 needs to be re-encoded. The
    // original is tried through the gateway before receiver-driven fallback.
    var requiresConversion: Bool {
        guard isH264 else { return true }
        let limit: Double = height > 0 && height <= 720 ? 60 : 30
        return profile > 100 || (level > 0 && level > 42) || width > 1920 || height > 1080 || (frameRate.isFinite && frameRate > limit+0.01)
    }
    // VLC 3's avcodec encoder quantizes millisecond Matroska timestamps to
    // whole frame ticks. Explicit NTSC cadence activates its fps timestamp
    // filter instead of rejecting adjacent pictures with duplicate tick values.
    var vlcFrameRate:String? {
        guard fixedCadence,conversionFrameRate==nil,frameRate.isFinite else{return nil}
        for rate in [24000,30000,60000] where abs(frameRate-Double(rate)/1001)<0.002 {
            return "\(rate)/1001"
        }
        for rate in [24,25,30,50,60] where abs(frameRate-Double(rate))<0.002 {
            return String(rate)
        }
        return nil
    }
    var conversionFrameRate: Double? {
        let limit: Double = height > 0 && height <= 720 ? 60 : 30
        return frameRate.isFinite && frameRate > limit+0.01 ? limit : nil
    }
    var conversionKeyframeInterval:Int {
        let rate=conversionFrameRate ?? (frameRate.isFinite && frameRate>0 ? frameRate:30)
        return max(1,Int((rate*2).rounded()))
    }
    var conversionBitrate: Int {
        let fallback = height > 720 ? 10_000 : 6_000
        return bitrate > 0 ? min(12_000,max(fallback,bitrate/1000)) : fallback
    }
}

extension RDTrack {
    var canCopyForCast:Bool {
        ["aac","mp3"].contains(codec.lowercased()) && (1...2).contains(channels ?? 0)
    }

    // This file is also compiled by the standalone resolver tests.
    var isRemoteText:Bool {
        let value=codec.lowercased().trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
        return ["subt","srt","subrip","utf8","ssa","ass","webv","wvtt","webvtt","tx3g","mov_text","text","ttml","stpp"].contains(value)
    }

    var isBitmapSubtitle:Bool {
        ["bdpg","pgs","hdmv_pgs_subtitle","spu","vobsub","dvd_subtitle","dvbs","dvb_subtitle"].contains(codec.lowercased())
    }
}

/// A validated original file and, when available, HLS conversion variants.
/// Conversion selects one audio track and can burn a subtitle into the picture.
struct RDPreparedMedia {
    // The transcode URL identifies Real-Debrid's default audio track. It is not
    // necessarily the original language, so the user can still change it.
    let audio: [RDTrack]
    let subtitles: [RDTrack]
    let defaultAudioKey: String
    let directURL: URL
    let directContentType: String
    let directCompatible: Bool
    let videoDescription: String
    let duration: Double
    let requiresVideoConversion: Bool
    var video: VideoFormat? = nil
    var downloadID:String? = nil
    fileprivate let variants: [String: String]

    static func native(audio:[RDTrack],subtitles:[RDTrack],defaultAudio:String,url:URL,contentType:String,direct:Bool,videoConversion:Bool,description:String,duration:Double,video:VideoFormat? = nil) -> Self {
        Self(audio:audio,subtitles:subtitles,defaultAudioKey:defaultAudio,directURL:url,directContentType:contentType,directCompatible:direct,videoDescription:description,duration:duration,requiresVideoConversion:videoConversion,video:video,variants:[:])
    }

    var availableQualities: [RDQuality] { RDQuality.allCases.filter { variants[$0.rawValue] != nil } }

    var audioCodecsDescription: String {
        Array(Set(audio.map { $0.codec.trimmingCharacters(in:.whitespacesAndNewlines).uppercased() }.filter { !$0.isEmpty })).sorted().joined(separator:" / ")
    }
    var directAudioNotice: String? {
        let codecs = audio.map { $0.codec.lowercased().replacingOccurrences(of:"-",with:"").replacingOccurrences(of:"_",with:"") }
        if codecs.contains(where:{ ["ac3","eac3","ec3"].contains($0) }) {
            return "Audio Dolby (\(audioCodecsDescription)): nel file originale la riproduzione dipende anche dal supporto della TV. Il video può partire senza audio."
        }
        if codecs.contains(where:{ $0.contains("dts") || $0.contains("truehd") }) {
            return "Audio \(audioCodecsDescription): il Chromecast classico può riprodurre il video senza decodificare questa traccia."
        }
        if audio.count > 1 { return "Nel percorso diretto il Chromecast sceglie l’audio del file: la traccia può essere diversa da quella selezionata per la conversione." }
        if codecs.isEmpty || codecs.contains("") { return "Il formato audio non è indicato: l’avvio del video non conferma che l’audio sia riproducibile." }
        return nil
    }

    func streamURL(audio: String, subtitle: String? = nil, quality: RDQuality = .high) throws -> URL {
        guard self.audio.contains(where: { $0.key == audio }),
              subtitle == nil || subtitles.contains(where: { $0.key == subtitle }) else {
            throw RDResolverError.invalidTrack
        }
        let sub = subtitle ?? "none"
        guard let raw = variants[quality.rawValue],
              var components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host.range(of: #"^(?:[a-z0-9-]+\.)?stream\.real-debrid\.com$"#, options: .regularExpression) != nil,
              components.user == nil, components.password == nil, components.port == nil else {
            throw RDResolverError.invalidStream
        }
        var parts = components.path.components(separatedBy: "/")
        guard parts.count == 7, parts[0].isEmpty, parts[1] == "t",
              parts[2].range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              parts[6].range(of: #"^[a-zA-Z0-9_-]+\.m3u8$"#, options: .regularExpression) != nil,
              audio.range(of: #"^[a-zA-Z]{2,3}[0-9]{1,3}$"#, options: .regularExpression) != nil,
              sub == "none" || sub.range(of: #"^[a-zA-Z]{2,3}[0-9]{1,3}$"#, options: .regularExpression) != nil else {
            throw RDResolverError.invalidStream
        }
        parts[3] = audio
        parts[4] = sub
        parts[5] = "aac"
        components.path = parts.joined(separator: "/")
        guard let url = components.url else { throw RDResolverError.invalidStream }
        return url
    }
}

/// All RD calls run on the phone's connection, preserving IP-bound debrid links.
/// Preparing a torrent can add it to the account and select a file in that torrent.
struct RDNativeResolver {
    private let apiKey: String
    private let session: URLSession
    private let pollDelay: UInt64
    private let maxPreparationChecks: Int
    private var account: String { SHA256.hash(data:Data(apiKey.utf8)).map{String(format:"%02x",$0)}.joined() }

    init(apiKey: String, session: URLSession = .shared, pollDelay: UInt64 = 5_000_000_000, maxPreparationChecks: Int = 36) {
        self.apiKey = apiKey
        self.session = session
        self.pollDelay = pollDelay
        self.maxPreparationChecks = min(36,max(1,maxPreparationChecks))
    }

    func prepare(torrentHash: String, filename: String, videoSize: Int64? = nil,
                 onProgress: @escaping @Sendable (String,Int?) async -> Void = {_,_ in}) async throws -> RDPreparedMedia {
        let link = try await resolveTorrentLink(torrentHash:torrentHash,filename:filename,videoSize:videoSize,onProgress:onProgress)
        return try await prepare(directLink:link)
    }
    // A successful explicit file selection can make the link usable
    // immediately. Lend it ONE of the late status checks, not an extra
    // retry loop. Leave large listings, custom waits and unrelated
    // downloading/queued sources on their existing schedule.
    struct SelectionPoll {
        let selection:Int
        let last:Int
        let accepted:ContinuousClock.Instant

        init?(status:String,files:Int,check:Int,limit:Int,delay:UInt64,now:ContinuousClock.Instant) {
            guard status=="waiting_files_selection",(1...64).contains(files),
                  delay==5_000_000_000,check>=0,limit-check>=4 else{return nil}
            selection=check;last=limit-1;accepted=now
        }
        // A provisional read may hit a gateway while RD is committing the
        // new selection. Never retry a rate limit, application error, or
        // explicit Retry-After; the original check is the only second chance.
        enum Deferred:Error {case gateway}
        static func deferGateway(status:Int,code:Int?,retryAfter:String?,until:ContinuousClock.Instant?,now:ContinuousClock.Instant)->Bool {
            guard let until,now<until,code==nil,retryAfter==nil else{return false}
            return status==502 || status==503 || status==504
        }
        func due(check:Int,now:ContinuousClock.Instant,deadline:ContinuousClock.Instant)->ContinuousClock.Instant {
            let when:ContinuousClock.Instant
            switch check {
            case selection+1: when=accepted.advanced(by:.milliseconds(500))
            case selection+2: when=accepted.advanced(by:.seconds(5))
            // The penultimate regular poll moved to the front. Preserve
            // both the total request ceiling and the final readiness window.
            case last: when=now.advanced(by:.seconds(10))
            default: when=now.advanced(by:.seconds(5))
            }
            return min(deadline,max(now,when))
        }
    }

    func resolveTorrentLink(torrentHash: String, filename: String, videoSize: Int64? = nil,
                 onProgress: @escaping @Sendable (String,Int?) async -> Void = {_,_ in}) async throws -> URL {
        guard torrentHash.range(of: #"^[a-fA-F0-9]{40}$"#, options: .regularExpression) != nil,
              !filename.isEmpty, filename.count <= 500 else { throw RDResolverError.invalidFile }
        let cacheKey = account + "|" + torrentHash.lowercased() + "|" + basename(filename) + "|" + String(videoSize ?? 0)
        let id: String
        if let saved = await RDRequestGate.shared.torrent(cacheKey) { id = saved }
        else {
            let added = try await api("torrents/addMagnet", form: ["magnet": "magnet:?xt=urn:btih:\(torrentHash)"])
            guard let newID = added["id"] as? String, validID(newID) else { throw RDResolverError.invalidResponse }
            id = newID
            await RDRequestGate.shared.remember(id,key:cacheKey)
        }
        let infoPath = "torrents/info/\(id)"
        let wanted = basename(filename)
        guard !wanted.isEmpty else { throw RDResolverError.invalidFile }
        var info: [String:Any] = [:]
        var chosen:(id:Int,bytes:Int64?)?
        let deadline = ContinuousClock.now.advanced(by:.seconds(180))
        var selectedPoll:SelectionPoll?
        for check in 0..<maxPreparationChecks {
            try Task.checkCancellation()
            if check > 0 {
                let now=ContinuousClock.now
                guard now < deadline else { break }
                if let selectedPoll {
                    let due=selectedPoll.due(check:check,now:now,deadline:deadline)
                    try await Task.sleep(until:due,clock:.continuous)
                } else {
                    try await Task.sleep(nanoseconds:pollDelay)
                }
            }
            let provisional=selectedPoll.flatMap { check==$0.selection+1 ? $0.accepted.advanced(by:.seconds(5)):nil }
            do { info = try await api(infoPath,provisional:provisional) }
            catch SelectionPoll.Deferred.gateway {continue}
            catch { await RDRequestGate.shared.forget(cacheKey); throw error }
            let status = info["status"] as? String ?? ""
            let rawProgress = (info["progress"] as? NSNumber)?.intValue
            let progress = rawProgress.map { min(100,max(0,$0)) }
            await onProgress(status,progress)
            if ["magnet_error", "error", "virus", "dead"].contains(status) {
                await RDRequestGate.shared.forget(cacheKey)
                throw RDResolverError.unavailable
            }
            guard let files = info["files"] as? [[String:Any]], !files.isEmpty else { continue }
            var matches = files.filter { basename($0["path"] as? String ?? "") == wanted }
            if matches.count > 1, let videoSize { matches = matches.filter { ($0["bytes"] as? NSNumber)?.int64Value == videoSize } }
            guard matches.count == 1, let targetID = (matches[0]["id"] as? NSNumber)?.intValue, targetID > 0 else { throw RDResolverError.fileNotIdentified }
            let bytes=(matches[0]["bytes"] as? NSNumber)?.int64Value
            // A post-selection listing can briefly omit our exact file and
            // expose only a selected namesake. Never follow that other link.
            if let chosen,chosen.id != targetID || (chosen.bytes != nil && chosen.bytes != bytes) {
                if let provisional,ContinuousClock.now<provisional {continue}
                throw RDResolverError.fileNotIdentified
            }
            if (matches[0]["selected"] as? NSNumber)?.intValue != 1 {
                if chosen==nil {
                    _ = try await api("torrents/selectFiles/\(id)",form:["files":String(targetID)])
                    chosen=(targetID,bytes)
                    selectedPoll=SelectionPoll(status:status,files:files.count,check:check,
                        limit:maxPreparationChecks,delay:pollDelay,now:.now)
                }
                continue
            }
            guard status == "downloaded" else { continue }
            guard let links = info["links"] as? [String] else { throw RDResolverError.invalidResponse }
            let selected = files.filter { ($0["selected"] as? NSNumber)?.intValue == 1 }
            guard selected.count == links.count,
                  let index = selected.firstIndex(where:{($0["id"] as? NSNumber)?.intValue == targetID}),
                  let link = URL(string:links[index]) else { throw RDResolverError.invalidResponse }
            await onProgress("reading_metadata",100)
            return link
        }
        let progress = (info["progress"] as? NSNumber)?.intValue
        throw RDResolverError.fileNotReady(info["status"] as? String ?? "",progress.map{min(100,max(0,$0))})
    }

    /// Resolves on the phone; metadata and conversion can then remain entirely local.
    func originalFile(directLink: URL) async throws -> (download:URL,filename:String,id:String) {
        guard isRealDebridLink(directLink) else { throw RDResolverError.invalidStream }
        let unrestricted = try await api("unrestrict/link", form: ["link": directLink.absoluteString])
        guard let id = unrestricted["id"] as? String, validID(id) else { throw RDResolverError.invalidResponse }
        guard let rawDownload = unrestricted["download"] as? String,
              let download = URL(string: rawDownload), download.scheme?.lowercased() == "https",
              let downloadHost = download.host?.lowercased(),
              downloadHost.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+download\.real-debrid\.com$"#, options: .regularExpression) != nil,
              download.user == nil, download.password == nil, download.port == nil else {
            throw RDResolverError.invalidStream
        }
        return (download,unrestricted["filename"] as? String ?? download.lastPathComponent,id)
    }
    // The service does not promise video packet copy, even for a playlist
    // named "original". Prefer validated HLS renditions, never "original".
    struct RemotePlan {
        let id:String
        let input:URL
        let account:String
        let audio:[RDTrack]
        let urls:[String:URL]
        let created:TimeInterval
        let quality:RDQuality
        let prefersCompact:Bool
        // Candidate URLs come only from the same API response, not a second
        // probe. They are never used before validating the selected audio.
        let alternateURLs:[String:URL]
        func usable(id:String,media:RDPreparedMedia,account:String,now:TimeInterval)->Bool {
            self.id==id && input==media.directURL && self.account==account && audio==media.audio &&
            now>=created && now-created<600
        }
    }
    func remoteCompatibilityURL(id:String,original:RDPreparedMedia,audioKey:String) async throws -> URL {
        try await remoteSelection(id:id,original:original,audioKey:audioKey,cached:nil).url
    }
    func remoteSelection(id:String,original:RDPreparedMedia,audioKey:String,cached:RemotePlan?,preferCompact:Bool=false,receiver:CastReceiverVideoProfile?=nil) async throws -> (url:URL,plan:RemotePlan) {
        guard validID(id),original.downloadID==id,
              CastQualityPolicy.uniqueAudio(original.audio,key:audioKey) != nil else {throw RDResolverError.invalidTrack}
        if let plan=cached,plan.prefersCompact==preferCompact,
           plan.usable(id:id,media:original,account:account,now:ProcessInfo.processInfo.systemUptime),
           let url=plan.urls[audioKey] {
            let compatible:Bool?
            do {compatible=try await validateRendition(url,receiver:receiver)}
            catch RDResolverError.invalidStream {compatible=nil} // stale URL: refresh as before
            try Task.checkCancellation()
            if let compatible {
                if compatible {return (url,plan)}
                // A structurally valid but impossible master is not a stale
                // ticket. Do not fetch it twice or refresh account metadata.
                guard let alternate=plan.alternateURLs[audioKey],alternate != url,
                      try await validateRendition(alternate,receiver:receiver) else {throw RDResolverError.invalidStream}
                try Task.checkCancellation()
                return (alternate,RemotePlan(id:id,input:plan.input,account:account,audio:plan.audio,
                    urls:plan.alternateURLs,created:plan.created,quality:plan.quality == .medium ? .high:.medium,
                    prefersCompact:preferCompact,alternateURLs:plan.urls))
            }
        }
        async let conversion=api("streaming/transcode/\(id)")
        let metadata=try await api("streaming/mediaInfos/\(id)")
        try Task.checkCancellation()
        guard let details=metadata["details"] as? [String:Any],
              let streams=details["audio"] as? [String:Any],streams.count==original.audio.count,
              streams.count<=64 else {throw RDResolverError.invalidTrack}
        let server=tracks(streams)
        guard CastQualityPolicy.remoteAudio(original.audio,key:audioKey,server:server) != nil else {throw RDResolverError.invalidTrack}
        let response=try await conversion
        try Task.checkCancellation()
        guard let variants=response["apple"] as? [String:Any] else {throw RDResolverError.invalidStream}
        let remote=RDPreparedMedia(audio:server,subtitles:[],defaultAudioKey:original.defaultAudioKey,directURL:original.directURL,
            directContentType:original.directContentType,directCompatible:false,videoDescription:original.videoDescription,
            duration:original.duration,requiresVideoConversion:true,variants:variants.compactMapValues{$0 as? String})
        // The labels are provider-defined, not guaranteed bitrates. Validate
        // the chosen manifest only; never fetch a segment or preflight every
        // audio track. A missing/bad compact rendition need not force a relay.
        let candidates:[RDQuality] = preferCompact ? [.medium,.high] : [.high,.medium]
        func mappedURLs(_ quality:RDQuality)throws -> [String:URL] {
            var urls=[String:URL]()
            for local in original.audio {
                guard let match=CastQualityPolicy.remoteAudio(original.audio,key:local.key,server:server) else{continue}
                urls[local.key]=try remote.streamURL(audio:match.key,quality:quality)
            }
            return urls
        }
        var incompatible:URL?
        for quality in candidates where remote.availableQualities.contains(quality) {
            try Task.checkCancellation()
            do {
                let urls=try mappedURLs(quality)
                guard let url=urls[audioKey] else{throw RDResolverError.invalidTrack}
                if url==incompatible {continue}
                guard try await validateRendition(url,receiver:receiver) else {incompatible=url;continue}
                try Task.checkCancellation()
                let other:RDQuality=quality == .medium ? .high:.medium
                let alternate=remote.availableQualities.contains(other) ? (try? mappedURLs(other)) : nil
                let plan=RemotePlan(id:id,input:original.directURL,account:account,audio:original.audio,urls:urls,
                                    created:ProcessInfo.processInfo.systemUptime,quality:quality,prefersCompact:preferCompact,
                                    alternateURLs:alternate ?? [:])
                return (url,plan)
            } catch RDResolverError.invalidStream {
                continue
            }
        }
        throw RDResolverError.invalidStream
    }
    private func validateRendition(_ url:URL,receiver:CastReceiverVideoProfile?) async throws -> Bool {
            // Validate this rendition before replacing the TV session. Never send the API bearer to the CDN.
            var request=URLRequest(url:url)
            request.timeoutInterval=10
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (bytes,response)=try await session.bytes(for:request)
            if let http=response as? HTTPURLResponse,http.statusCode==429 {
                let wait=min(3600,max(60,Int(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60))
                await RDRequestGate.shared.block(account,seconds:wait)
                throw RDResolverError.rateLimited(wait)
            }
            guard let http=response as? HTTPURLResponse,http.statusCode==200,
                  http.url?.scheme=="https",http.url?.host==url.host,http.url?.path==url.path,
                  http.expectedContentLength<=2_097_152 else{throw RDResolverError.invalidStream}
            var data=Data()
            for try await byte in bytes {
                guard data.count<2_097_152 else{throw RDResolverError.invalidStream}
                data.append(byte)
            }
            guard let playlist=String(data:data,encoding:.utf8), Self.hasPlayableEntries(playlist) else {
                throw RDResolverError.invalidStream
            }
            return receiver?.permitsHLSMaster(playlist) ?? true
    }

    // Detect HTML and truncated responses before replacing a playing TV
    // session. Do not fetch any of the advertised segments/child manifests.
    static func hasPlayableEntries(_ playlist:String) -> Bool {
        guard !playlist.contains("TYPE=AUDIO") else{return false}
        var header=false, needsURI=false, found=false
        for raw in playlist.split(whereSeparator:\.isNewline) {
            let line=raw.trimmingCharacters(in:.whitespaces)
            if !header {guard line=="#EXTM3U" else{return false};header=true;continue}
            if line.isEmpty {continue}
            if line.hasPrefix("#EXTINF:") || line.hasPrefix("#EXT-X-STREAM-INF:") {
                guard !needsURI else{return false}
                needsURI=true
            } else if line.hasPrefix("#") {
                // EXT-X-BYTERANGE, comments and other tags can precede a URI.
                if needsURI && line=="#EXT-X-ENDLIST" {return false}
            } else {
                guard needsURI,!line.hasPrefix("<"),!line.contains(where:\.isWhitespace) else{return false}
                found=true;needsURI=false
            }
        }
        return found && !needsURI
    }

    /// Legacy RD conversion metadata, retained for resolver regression coverage.
    func prepare(directLink: URL) async throws -> RDPreparedMedia {
        let file = try await originalFile(directLink:directLink)
        let download = file.download, id = file.id
        async let info = api("streaming/mediaInfos/\(id)")
        async let transcodes = try? api("streaming/transcode/\(id)")
        let (media, converted) = try await (info, transcodes)
        guard let details = media["details"] as? [String: Any] else { throw RDResolverError.invalidResponse }
        let appleValues = converted?["apple"] as? [String: Any] ?? [:]
        let apple = appleValues.compactMapValues { $0 as? String }
        let audio = tracks(details["audio"])
        guard !audio.isEmpty else { throw RDResolverError.invalidResponse }
        let preferredURL = apple["medium"] ?? apple["high"] ?? apple.values.first
        let preferredKey: String? = preferredURL.flatMap { raw in
            guard let url = URL(string: raw) else { return nil }
            let pieces = url.path.split(separator: "/")
            return pieces.count > 2 ? String(pieces[2]) : nil
        }
        let defaultAudioKey = audio.first(where: { $0.key == preferredKey })?.key ?? audio[0].key
        let videoContainer = details["video"] as? [String: Any] ?? [:]
        let video: [String: Any]
        if videoContainer["codec"] is String {
            video = videoContainer
        } else {
            let key = videoContainer.keys.sorted().first {
                $0.range(of: #"^[a-zA-Z]{2,3}[0-9]{1,3}$"#, options: .regularExpression) != nil &&
                (videoContainer[$0] as? [String: Any])?["codec"] is String
            }
            video = key.flatMap { videoContainer[$0] as? [String: Any] } ?? [:]
        }
        let codec = (video["codec"] as? String ?? "").lowercased()
        let audioCodec = audio.first(where: { $0.key == defaultAudioKey })?.codec.lowercased() ?? ""
        func number(_ value: Any?) -> Double? {
            let parsed: Double?
            if let n = value as? NSNumber { parsed = n.doubleValue }
            else if let s = value as? String {
                let parts = s.split(separator: "/")
                if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b != 0 { parsed = a / b }
                else { parsed = Double(s) }
            } else { parsed = nil }
            guard let parsed, parsed.isFinite, parsed > 0, parsed < 100_000 else { return nil }
            return parsed
        }
        let width = number(video["width"])
        let height = number(video["height"])
        let fpsValue = video["fps"] ?? video["frame_rate"]
        let fps = number(fpsValue)
        let ext = (file.filename as NSString).pathExtension.lowercased()
        let type = ext == "mkv" ? "video/x-matroska" : "video/mp4"
        let dimensionsOK = width.map { $0 > 0 && $0 <= 1920 } == true && height.map { $0 > 0 && $0 <= 1080 } == true
        let fpsOK = fps.map { $0 <= 60 } ?? (fpsValue == nil)
        let compatible = ["h264", "avc", "avc1"].contains(codec) && audio.count == 1 && audioCodec.contains("aac") && ["mkv", "mp4", "m4v"].contains(ext) && dimensionsOK && fpsOK
        let resolution = width.flatMap { w in height.map { h in "\(Int(w))×\(Int(h))" } }
        let description = (["Originale", codec.isEmpty ? nil : codec.uppercased(), resolution].compactMap { $0 }).joined(separator: " · ")
        let duration = number(media["duration"] ?? details["duration"] ?? video["duration"]) ?? 0
        let videoNeedsConversion = !["h264","avc","avc1"].contains(codec) || !dimensionsOK || !fpsOK
        return RDPreparedMedia(audio: audio, subtitles: tracks(details["subtitles"]), defaultAudioKey: defaultAudioKey, directURL: download, directContentType: type, directCompatible: compatible, videoDescription: description, duration: duration, requiresVideoConversion:videoNeedsConversion, variants: apple)
    }

    private func api(_ path: String, form: [String: String]? = nil, provisional:ContinuousClock.Instant?=nil) async throws -> [String: Any] {
        guard apiKey.range(of: #"^[A-Za-z0-9_-]{20,150}$"#, options: .regularExpression) != nil,
              path.range(of: #"^[A-Za-z0-9/_-]+$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://api.real-debrid.com/rest/1.0/" + path) else {
            throw RDResolverError.invalidConfiguration
        }
        try await RDRequestGate.shared.enter(account)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let form = form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var encoded = URLComponents()
            encoded.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
            // application/x-www-form-urlencoded treats a literal plus as a space.
            request.httpBody = encoded.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RDResolverError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let object = data.count <= 100_000 ? (try? JSONSerialization.jsonObject(with:data)) as? [String:Any] : nil
            let code = (object?["error_code"] as? NSNumber)?.intValue
            if http.statusCode == 429 || code == 34 || code == 5 {
                let wait = min(3600,max(60,Int(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60))
                await RDRequestGate.shared.block(account,seconds:wait)
                throw RDResolverError.rateLimited(wait)
            }
            if path.hasPrefix("torrents/info/"),SelectionPoll.deferGateway(status:http.statusCode,code:code,
                retryAfter:http.value(forHTTPHeaderField:"Retry-After"),until:provisional,now:.now) {
                throw SelectionPoll.Deferred.gateway
            }
            let stage = path.hasPrefix("torrents/add") ? "aggiunta torrent" : path.hasPrefix("torrents/select") ? "selezione file" : path.hasPrefix("torrents/info") ? "stato torrent" : path.hasPrefix("unrestrict/") ? "collegamento video" : path.hasPrefix("streaming/mediaInfos") ? "lettura tracce" : "conversione"
            throw RDResolverError.apiFailure(status:http.statusCode,code:code,stage:stage)
        }
        if http.statusCode == 204 { return [:] }
        guard data.count <= 2_000_000,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RDResolverError.invalidResponse
        }
        return object
    }

    private func tracks(_ value: Any?) -> [RDTrack] {
        guard let dictionary = value as? [String: Any] else { return [] }
        return dictionary.keys.sorted().filter {
            $0.range(of: #"^[a-zA-Z]{2,3}[0-9]{1,3}$"#, options: .regularExpression) != nil && dictionary[$0] is [String: Any]
        }.prefix(64).compactMap { key in
            guard let track = dictionary[key] as? [String: Any] else { return nil }
            let language = String((track["lang_iso"] as? String ?? "und").lowercased().prefix(8))
            let label = String((track["lang"] as? String ?? track["lang_iso"] as? String ?? "Sconosciuta").prefix(100))
            let codec = String((track["codec"] as? String ?? track["type"] as? String ?? "").prefix(30))
            return RDTrack(key: key, language: language, label: label, codec: codec)
        }
    }

    private func validID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil
    }

    private func basename(_ name: String) -> String {
        name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)?.precomposedStringWithCanonicalMapping.lowercased() ?? ""
    }

    private func isRealDebridLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else { return false }
        return host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+download\.real-debrid\.com$"#, options: .regularExpression) != nil ||
               (host == "real-debrid.com" && url.path.hasPrefix("/d/"))
    }
}

