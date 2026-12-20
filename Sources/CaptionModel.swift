import Foundation
import CryptoKit

/// Complete documents only; filenames contain digests, never source URLs or titles.
/// Access dates implement LRU across launches. No cache entry is trusted after expiry.
final class CaptionDocumentCache {
    private let directory:URL
    private let budget:Int, countLimit:Int, lifetime:TimeInterval
    private let clock:()->Date
    init(directory:URL = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("CastBridge/CompleteCaptions-v1"),budget:Int = 12_582_912,countLimit:Int = 24,lifetime:TimeInterval = 604800,clock:@escaping ()->Date = Date.init){
        self.directory=directory;self.budget=budget;self.countLimit=countLimit;self.lifetime=lifetime;self.clock=clock
        try? FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var excluded=directory;var values=URLResourceValues();values.isExcludedFromBackup=true;try? excluded.setResourceValues(values)
        prune()
    }
    static func key(input:URL,track:String)->String{
        SHA256.hash(data:Data(("v4\n"+input.absoluteString+"\n"+track).utf8)).map{String(format:"%02x",$0)}.joined()
    }
    // Older, manually selected documents may have matched by VLC id alone.
    // Only verified startup tracks can populate this source/track-specific namespace.
    static func startupKey(input:URL,downloadID:String?,ordinal:Int,track:RDTrack)->String {
        let fields=["indexed5",downloadID ?? "",String(ordinal),track.key,track.language.lowercased(),
                    CaptionTrack.canonicalCodec(track.codec),track.label]
        return key(input:input,track:fields.joined(separator:"\n"))
    }
    // A header-only catalog cannot prove the time origin for automatic reuse.
    static func scanKey(_ startupKey:String)->String {
        SHA256.hash(data:Data(("manual-scan-v1:"+startupKey).utf8)).map{String(format:"%02x",$0)}.joined()
    }
    private func file(_ key:String)->URL?{
        guard key.count==64,key.allSatisfy({$0.isHexDigit}) else{return nil}
        return directory.appendingPathComponent(key+".vtt")
    }
    func get(_ key:String)->String?{
        guard let file=file(key),let values=try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              let size=values.fileSize,size<=1_048_576,let date=values.contentModificationDate,clock().timeIntervalSince(date)<=lifetime,
              let data=try? Data(contentsOf:file) else{return nil}
        guard let text=String(data:data,encoding:.utf8),text.hasPrefix("WEBVTT"),
              let complete=try? SubtitleDocument.normalize(data) else{try? FileManager.default.removeItem(at:file);return nil}
        try? FileManager.default.setAttributes([.modificationDate:clock()],ofItemAtPath:file.path)
        return complete
    }
    func put(_ text:String,key:String){
        guard let file=file(key),text.hasPrefix("WEBVTT"),text.utf8.count<=min(budget,1_048_576),
              (try? SubtitleDocument.normalize(Data(text.utf8))) != nil else{return}
        do{try Data(text.utf8).write(to:file,options:.atomic);try FileManager.default.setAttributes([.modificationDate:clock()],ofItemAtPath:file.path)}catch{return}
        prune()
    }
    func diskBytes()->Int {
        let files=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey])) ?? []
        return files.filter{$0.pathExtension=="vtt"}.reduce(0){sum,file in
            guard let values=try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),values.isRegularFile==true else{return sum}
            return sum+max(0,values.fileSize ?? 0)
        }
    }
    @discardableResult func clear()->Bool {
        let files:[URL]
        do {files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey])}
        catch{return false}
        var success=true
        for file in files where file.pathExtension=="vtt" && file.deletingPathExtension().lastPathComponent.count==64 && file.deletingPathExtension().lastPathComponent.allSatisfy({$0.isHexDigit}) {
            guard (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true else{continue}
            do {try FileManager.default.removeItem(at:file)}catch{success=false}
        }
        return success
    }
    private func prune(){
        let files=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey,.isRegularFileKey])) ?? []
        var entries:[(URL,Int,Date)]=[]
        for file in files where file.pathExtension=="vtt"{
            guard let values=try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]),values.isRegularFile==true else{continue}
            let date=values.contentModificationDate ?? .distantPast,size=values.fileSize ?? 0
            if clock().timeIntervalSince(date)>lifetime || size>1_048_576{try? FileManager.default.removeItem(at:file)}else{entries.append((file,size,date))}
        }
        entries.sort{$0.2<$1.2};var bytes=entries.reduce(0){$0+$1.1}
        while entries.count>countLimit || bytes>budget{
            let old=entries.removeFirst();bytes-=old.1;try? FileManager.default.removeItem(at:old.0)
        }
    }
}

enum DirectCaptionPolicy {
    static func needsMediaProxy(force:Bool,compatible:Bool,audioChanged:Bool,burn:Bool,textSelected:Bool,corsAllowed:Bool?)->Bool{
        force || !compatible || audioChanged || burn || (textSelected && corsAllowed == false)
    }
    // A wildcard is independent of receiver version/origin; otherwise be conservative.
    static func allows(response:HTTPURLResponse,preflight:Bool)->Bool{
        guard (200..<300).contains(response.statusCode),response.value(forHTTPHeaderField:"Access-Control-Allow-Origin")?.trimmingCharacters(in:.whitespacesAndNewlines)=="*" else{return false}
        if !preflight{return true}
        let methods=Set((response.value(forHTTPHeaderField:"Access-Control-Allow-Methods") ?? "").lowercased().split(separator:",").map{$0.trimmingCharacters(in:.whitespaces)})
        let headers=Set((response.value(forHTTPHeaderField:"Access-Control-Allow-Headers") ?? "").lowercased().split(separator:",").map{$0.trimmingCharacters(in:.whitespaces)})
        return (methods.contains("get") || methods.contains("*")) && (headers.contains("*") || Set(["range","content-type","accept-encoding"]).isSubset(of:headers))
    }
}

enum CaptionPlaylistWindow {
    // Only copy the codec identifiers from the private FFmpeg master.
    static func codecs(master:String,hevc:Bool) throws -> String {
        guard master.utf8.count<=16384,
              let variant=master.components(separatedBy:"\n").first(where:{$0.hasPrefix("#EXT-X-STREAM-INF:")}),
              let field=variant.range(of:#"(?:,|:)CODECS="[^"]+""#,options:.regularExpression)
        else {throw CaptionFailure.document}
        let value=String(variant[field].dropFirst(9).dropLast())
        let parts=value.split(separator:",",omittingEmptySubsequences:false).map(String.init)
        let video=hevc ? #"^hvc1\.[A-Za-z0-9.]{3,80}$"# : #"^avc1\.[0-9A-Fa-f]{6}$"#
        guard parts.count==2,parts.contains(where:{$0.range(of:video,options:.regularExpression) != nil}),
              parts.contains(where:{$0.range(of:#"^mp4a\.40\.[0-9]{1,2}$"#,options:.regularExpression) != nil})
        else {throw CaptionFailure.document}
        return value
    }

    // At 70 Mbit/s, thirty seconds of video alone exceed 250 MiB.
    // Shrink only history. Never delete buffered video ahead of the TV.
    static func historySeconds(bytes:Int) -> Double {
        bytes >= 192*1024*1024 ? 8 : 30
    }
    struct Segment {
        let name:String
        let duration:Double
        let start:Double
        var end:Double { start + duration }
    }

    static func parse(_ playlist:String,next:Int,publishedEnd:Double,delay:Double,finished:Bool) throws -> (target:Int,segments:[Segment]) {
        guard next>=0, next<10_000_000, publishedEnd.isFinite, publishedEnd>=0,
              delay.isFinite, playlist.utf8.count<=1_048_576 else {throw CaptionFailure.document}
        let lines=playlist.components(separatedBy:"\n")
        guard let durationLine=lines.first(where:{$0.hasPrefix("#EXT-X-TARGETDURATION:")}),
              let target=Int(durationLine.dropFirst("#EXT-X-TARGETDURATION:".count)), target>0 else {throw CaptionFailure.document}
        // The private FFmpeg list slides independently of the TV window.
        // Its first entry is not necessarily the start of the movie.
        guard let sequenceLine=lines.first(where:{$0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:")}),
              let base=Int(sequenceLine.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)),
              base>=0,base<=next else {throw CaptionFailure.document}
        var sequence=base
        var segments:[Segment]=[]
        var start=publishedEnd
        for index in lines.indices.dropLast() where lines[index].hasPrefix("#EXTINF:") {
            defer { sequence += 1 }
            guard sequence >= next else { continue }
            let name=lines[index+1]
            guard name=="video\(sequence).m4s",
                  let field=lines[index].dropFirst(8).split(separator:",",maxSplits:1).first,
                  let duration=Double(field),duration.isFinite,duration>0,duration<=3600 else {throw CaptionFailure.document}
            segments.append(Segment(name:name,duration:duration,start:start));start += duration
        }
        // Keep a complete fragment ahead of the published caption track. A
        // negative adjustment also needs to read future cues before publishing.
        let ready=finished ? segments.count:segments.dropLast().prefix(while:{$0.end + max(0,-delay) <= start}).count
        guard sequence>=next else {throw CaptionFailure.document}
        return (target,Array(segments.prefix(ready)))
    }
}

enum CaptionFailure:Error {
    case input,probe,track,unsupported,limit,timeout,process,empty,document,network,cancelled
    case metadataParse,metadataUnavailable
}
/// Retry is explicit. Never turn a metadata race, wrong track or unknown
/// timeline into a linear demux; offer that cost only for a missing index.
enum CaptionStartupIssue:String {
    enum Retry {case bounded,manualScan,unavailable}
    case metadata,track,timing,index,format,receiver,interrupted
    init(_ failure:CaptionFailure?) {
        switch failure {
        case .metadataParse,.metadataUnavailable,.probe,.timeout,.process:self = .metadata
        case .track:self = .track
        case .input:self = .timing
        case .unsupported:self = .format
        case .network:self = .receiver
        default:self = .index
        }
    }
    var retry:Retry {
        switch self {
        case .metadata,.interrupted:return .bounded
        case .index,.format:return .manualScan
        case .track,.timing,.receiver:return .unavailable
        }
    }
    var message:String {
        switch self {
        case .metadata:return "Non ho potuto leggere i dati della traccia. Riprova: controllerò solo i metadati e l’indice."
        case .interrupted:return "Preparazione dei sottotitoli interrotta. Riprova: controllerò solo i metadati e l’indice."
        case .track:return "Non posso confermare la lingua o la traccia completa. Scegli un altro sottotitolo."
        case .timing:return "Non posso verificare i tempi di questa traccia. Scegli un altro sottotitolo."
        case .index:return "L’indice non basta per i sottotitoli. Con Riprova posso leggere il file intero e preparare fino a quattro tracce. Il consumo di dati può aumentare."
        case .format:return "Questa traccia non supporta la lettura rapida. Con Riprova posso leggere il file intero e preparare fino a quattro tracce. Il consumo di dati può aumentare."
        case .receiver:return "Il cambio rapido sulla TV non è disponibile. Scegli un’altra traccia."
        }
    }
}

/// FFmpegKit v0.11.2 posts state 2 and return code 0 *before* parsing
/// and publishing media information. A parser error can then leave state
/// 3 and the previous 0 return code. This gate is only for metadata jobs;
/// packet-only probes have their own bounded, unparsed output.
enum CaptionMetadataGate {
    enum Action:Equatable {case wait,read,parseFailed,processFailed,expired,unavailable}
    static func action(state:Int,code:Int64,remaining:TimeInterval)->Action {
        if state==3 {return code==0 ? .parseFailed:.processFailed}
        if state==2,code != 0 {return .processFailed}
        guard remaining.isFinite,remaining>0 else{return state==2 ? .unavailable:.expired}
        return state==2 ? .read:.wait
    }
}
enum CaptionFormat:String,Codable { case vtt,ass }
struct CaptionTrack:Equatable {
    let index:Int
    let ordinal:Int
    let codec:String
    let language:String
    let title:String
    let sourceStartTime:Double?
    var isForced:Bool = false
    var isText:Bool { Self.isTextCodec(codec) }
    var isASS:Bool { ["ass","ssa"].contains(codec) }
    static func canonicalCodec(_ value:String)->String {
        let codec=value.lowercased().trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
        return ["subt":"subrip","srt":"subrip","ssa":"ass","utf8":"subrip","tx3g":"mov_text","webv":"webvtt","wvtt":"webvtt","stpp":"ttml"][codec] ?? codec
    }
    static func isTextCodec(_ value:String)->Bool {
        ["subrip","ass","webvtt","mov_text","text","ttml"].contains(canonicalCodec(value))
    }
}
struct CaptionFont:Equatable { let index:Int; let kind:String }
struct CaptionFontData {let data:Data;let kind:String}
struct CaptionCatalog {
    let tracks:[CaptionTrack]
    let fonts:[CaptionFont]
    static func parse(_ data:Data) throws -> Self {
        guard data.count <= 2_097_152, let doc = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let streams = doc["streams"] as? [[String:Any]], streams.count <= 256 else { throw CaptionFailure.probe }
        let reference=(doc["format"] as? [String:Any])?["start_time"] as? String
        let sourceStart=reference.flatMap(Double.init).flatMap{$0.isFinite ? $0:nil}
        var tracks:[CaptionTrack] = [], fonts:[CaptionFont] = []
        for stream in streams {
            guard let index = stream["index"] as? Int, index >= 0 else { continue }
            let codec = (stream["codec_name"] as? String ?? "unknown").lowercased()
            let tags = stream["tags"] as? [String:String] ?? [:]
            if stream["codec_type"] as? String == "subtitle" {
                tracks.append(CaptionTrack(index:index,ordinal:tracks.count,codec:codec,language:tags["language"] ?? "und",title:String((tags["title"] ?? "").prefix(160)),sourceStartTime:sourceStart,
                                           isForced:(stream["disposition"] as? [String:NSNumber])?["forced"]?.intValue == 1))
            } else if stream["codec_type"] as? String == "attachment", fonts.count < 8 {
                let ext = ((tags["filename"] ?? "") as NSString).pathExtension.lowercased()
                if ["ttf","otf","woff","woff2"].contains(ext) { fonts.append(CaptionFont(index:index,kind:ext)) }
            }
        }
        return Self(tracks:tracks,fonts:fonts)
    }
    /// An automatic choice must not move to a similarly named track or treat
    /// unknown language as a match. VLC ids are not FFmpeg stream indices.
    func startupTrack(ordinal:Int,track:RDTrack) throws -> CaptionTrack {
        guard tracks.indices.contains(ordinal),let wanted=CastQualityPolicy.languageID(track.language)
        else {throw CaptionFailure.track}
        let actual=tracks[ordinal]
        guard actual.ordinal==ordinal,CastQualityPolicy.languageID(actual.language)==wanted,
              actual.isText,CaptionTrack.canonicalCodec(actual.codec)==CaptionTrack.canonicalCodec(track.codec),
              !SubtitleAutoSync.usableLabel(track.label) || (!actual.isForced && SubtitleAutoSync.usableLabel(actual.title))
        else {throw CaptionFailure.track}
        return actual
    }
    // A user-requested demux may also prepare strictly matched alternatives.
    // Keep the requested track first: fullDocuments treats only it as mandatory.
    func scanGroup(selected:CaptionTrack,choices:[RDTrack]) -> [CaptionTrack] {
        var group=[selected]
        for (ordinal,choice) in choices.enumerated() {
            if group.count==4 {break}
            guard choice.key.hasPrefix("vlc_"),
                  let candidate=try? startupTrack(ordinal:ordinal,track:choice),
                  !group.contains(where:{$0.index==candidate.index}),
                  ["subrip","ass","webvtt","mov_text"].contains(CaptionTrack.canonicalCodec(candidate.codec))
            else {continue}
            group.append(candidate)
        }
        return group
    }
    func selected(ordinal:Int,vlcID:Int?,language:String,codec:String) throws -> CaptionTrack {
        // A VLC ID can collide with an unrelated FFmpeg stream index.
        // The subtitle ordinal disambiguates same-language tracks in order.
        let expected = CaptionTrack.canonicalCodec(codec)
        let wantedLanguage = PlaybackPreferences.language(language)
        func matches(_ t:CaptionTrack) -> Bool {
            let actualLanguage=PlaybackPreferences.language(t.language)
            let sameLanguage=actualLanguage==wantedLanguage || wantedLanguage=="und" || actualLanguage=="und"
            return sameLanguage && CaptionTrack.canonicalCodec(t.codec)==expected
        }
        if tracks.indices.contains(ordinal),matches(tracks[ordinal]) {return tracks[ordinal]}
        if tracks.indices.contains(ordinal),tracks[ordinal].index==vlcID {throw CaptionFailure.track}
        let candidates=tracks.filter(matches)
        guard candidates.count==1,let track=candidates.first else {throw CaptionFailure.track}
        if wantedLanguage=="und" || PlaybackPreferences.language(track.language)=="und" {
            guard track.index==vlcID else{throw CaptionFailure.track}
        }
        return track
    }
}

/// A packet-copy stream must begin on a decodable source frame. Its timeline
/// and text tracks belong to that frame, not to the requested point in a GOP.
struct PacketCopyResume {
    var resumeAudioFilter:String? {
        guard offset > 0 else {return nil}
        // Input -ss subtracts absoluteSeek from both tracks. Keep their shared clock.
        let boundary = String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),-timestampCorrection)
        return "atrim=start=\(boundary)"
    }
    let audioPTS:[Double?]
    let offset:Double
    let origin:Double
    let absoluteSeek:Double
    let timestampCorrection:Double
    var inputArguments:[String] {
        ["-seek_timestamp","1","-ss",String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),absoluteSeek),"-noaccurate_seek"]
    }
    static let fragmentArguments=["-movflags","frag_keyframe+delay_moov+default_base_moof","-frag_duration","1000000"]
    init?(_ data:Data) {
        struct Probe:Decodable {
            struct Packet:Decodable {let stream_index:Int?;let pts_time:String?;let flags:String?}
            struct Format:Decodable {let start_time:String?;let format_name:String?}
            struct Stream:Decodable {let index:Int?;let codec_type:String?;let has_b_frames:Int?}
            let packets:[Packet],format:Format,streams:[Stream]
        }
        guard let probe=try? JSONDecoder().decode(Probe.self,from:data),
              let video=probe.streams.first(where:{$0.codec_type=="video"}) ?? probe.streams.first(where:{$0.codec_type==nil}),
              let packet=probe.packets.first(where:{$0.stream_index==video.index}),packet.flags?.hasPrefix("K")==true,
              let stamp=packet.pts_time.flatMap(Double.init),stamp.isFinite,
              let start=probe.format.start_time.flatMap(Double.init),start.isFinite,
              let name=probe.format.format_name,!name.isEmpty,
              let delay=video.has_b_frames,delay>=0,
              stamp-start >= -0.25,abs(stamp)<1_000_000_000 else{return nil}
        audioPTS=probe.streams.filter{$0.codec_type=="audio"}.map { stream -> Double? in
            guard let index=stream.index,
                  let point=probe.packets.first(where:{$0.stream_index==index})?.pts_time.flatMap(Double.init),
                  point.isFinite else{return nil}
            return point
        }
        origin=start;offset=max(0,stamp-start)
        // ffmpeg_demux.c subtracts 3*AV_TIME_BASE/23 when B frames are
        // present and the demuxer does not use AVFMT_SEEK_TO_PTS. MOV does
        // use PTS. Seek just inside the verified keyframe, not one GOP back.
        let isMOV=name.split(separator:",").contains("mov")
        timestampCorrection=0.002 + (delay>0 && !isMOV ? 0.130434:0)
        absoluteSeek=stamp+timestampCorrection
    }
    func isNear(_ requested:Double) -> Bool {
        requested.isFinite && requested>=0 && offset<=requested+0.25 && requested-offset<=30
    }
    /// Only explicit forward jumps can look just past the target. A normal
    /// resume, a backward seek or an audio change must never skip content.
    static func forwardLimit(from current:Double,to requested:Double,duration:Double) -> Double? {
        guard current.isFinite,current>=0,requested.isFinite,requested>current+0.25 else{return nil}
        let upper=requested + min(3,(requested-current)/2)
        let limit=duration.isFinite && duration>0 ? min(upper,duration-1):upper
        return limit>requested ? limit:nil
    }
    static func adjustment(target:Double,actual:Double) -> String {
        let delta=actual-target
        guard delta.isFinite,abs(delta)>1.5,abs(delta)<60 else{return ""}
        return " · ripresa dal fotogramma disponibile (\(delta>0 ? "+":"−")\(Int(abs(delta).rounded())) s)"
    }
}

enum OverlaySeekAnchor {
    static func parse(_ data:Data,requested:Double)->Double? {
        struct Probe: Decodable {
            struct Packet: Decodable {let pts_time:String?;let flags:String?}
            struct Format: Decodable {let start_time:String?}
            let packets:[Packet]
            let format:Format?
        }
        guard requested.isFinite,requested>=0,let probe=try? JSONDecoder().decode(Probe.self,from:data),
              let packet=probe.packets.first,packet.flags?.hasPrefix("K")==true,
              let timestamp=packet.pts_time.flatMap(Double.init),timestamp.isFinite else{return nil}
        let origin=probe.format?.start_time.flatMap(Double.init) ?? 0
        let result=timestamp-origin
        guard result.isFinite,result>=(-0.25),result<=requested+0.25,requested-result<=30 else{return nil}
        return max(0,result)
    }
}
struct CaptionWindow:Equatable {
    let start:Double
    let end:Double
    init(position:Double,duration:Double) {
        let position = position.isFinite ? max(0,position) : 0
        start = max(0,(position-15).rounded(.down))
        end = duration.isFinite && duration > 0 ? min(duration,start+90) : start+90
    }
    func covers(_ position:Double) -> Bool { position >= start && position < end-1 }
}
struct CaptionSnapshot {
    let data:Data
    let format:CaptionFormat
    let start:Double
    let coveredUntil:Double
    let sourceComplete:Bool
    let fonts:[CaptionFontData]
}
enum CaptionDocument {
    // FFmpeg owns parsing and conversion. Publish only completed writes; an
    // empty but covered interval is valid and must not be called a failure.
    static func completePrefix(_ data:Data,format:CaptionFormat) throws -> Data? {
        guard data.count <= 2_097_152 else { throw CaptionFailure.limit }
        guard let last = data.lastIndex(of:10) else { return nil }
        var bytes = data.prefix(through:last)
        guard let text = String(data:bytes,encoding:.utf8) else { return nil }
        if format == .ass { guard text.contains("[Events]"), text.contains("Format:") else { return nil }; return Data(bytes) }
        guard text.hasPrefix("WEBVTT") else { return nil }
        if text.trimmingCharacters(in:.whitespacesAndNewlines) == "WEBVTT"{return Data("WEBVTT\n\n".utf8)}
        if let boundary = text.range(of:"\n\n",options:.backwards) {
            bytes = Data(text[..<boundary.upperBound].utf8)[...]
            return Data(bytes)
        }
        return nil
    }
}
enum CaptionArguments {
    // A finite media file can resume only at its previous byte offset.
    // Never re-open a non-seekable stream at zero or reconnect at clean EOF.
    static let seekableMediaRetryOptions=["-reconnect","1","-reconnect_on_network_error","1",
        "-reconnect_on_http_error","408,500,502,503,504","-reconnect_delay_max","2"]

    // Caption lookup has an independent process deadline and its existing
    // support for streamed inputs is intentionally unchanged.
    static let networkInputOptions=["-rw_timeout","5000000","-tls_verify","1"]
        + seekableMediaRetryOptions + ["-reconnect_streamed","1"]
    static func catalog(input:URL,headerOnly:Bool)->[String] {
        var args=["-v","quiet","-probesize","8388608","-analyzeduration","3000000","-print_format","json","-show_streams","-show_format"]
        if headerOnly{args.append("-nofind_stream_info")}
        if !input.isFileURL{args += networkInputOptions}
        args.append(input.isFileURL ? input.path:input.absoluteString)
        return args
    }
    static func extraction(input:String,track:Int,format:CaptionFormat,window:CaptionWindow,file:String) -> [String] {
        var args = ["-hide_banner","-nostdin","-loglevel","error","-nostats","-y"]
        if window.start > 0 { args += ["-ss",String(window.start)] }
        // Keep source-relative timestamps even when the input demuxer seeks.
        args += ["-copyts","-start_at_zero"]
        if input.hasPrefix("https:") { args += ["-rw_timeout","5000000","-tls_verify","1"] }
        args += ["-i",input,"-map","0:\(track)","-an","-vn","-dn","-c:s",format == .ass ? "ass" : "webvtt","-t",String(window.end),"-flush_packets","1","-f",format == .ass ? "ass" : "webvtt",file]
        // A bounded copy/discard output walks sparse subtitle intervals to their
        // end. Publish coverage only after the whole bounded job succeeds.
        args += ["-map","0:a:0","-vn","-sn","-dn","-c:a","copy","-t",String(window.end),"-f","null","/dev/null"]
        return args
    }
}
