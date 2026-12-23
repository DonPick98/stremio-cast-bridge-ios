import Foundation
import Darwin
import MobileVLCKit
import AVFAudio

// The last native reference and its optional owner move together to a
// single release queue. The original process has already cleared its handle.
private struct CaptionRelease: @unchecked Sendable {
    let pointer:UnsafeMutableRawPointer
    let owner:AnyObject?
    func finish() {ffmpeg_kit_handle_release(pointer);withExtendedLifetime(owner){}}
}

@MainActor final class CaptionProcess {
    enum Kind { case ffmpeg,probe }
    private var handle:UnsafeMutableRawPointer?
    private let kind:Kind
    private static let initialized:Void = { ffmpeg_kit_initialize(); Darwin.signal(SIGPIPE,SIG_IGN) }()
    init(_ args:[String],kind:Kind = .ffmpeg) throws {
        _ = Self.initialized; self.kind = kind
        let strings = args.map{strdup($0)!}; defer { strings.forEach{free($0)} }
        var pointers = strings.map{UnsafePointer<CChar>($0) as UnsafePointer<CChar>?}
        handle = pointers.withUnsafeMutableBufferPointer { p in
            kind == .ffmpeg ? ffmpeg_kit_create_session_from_argv(Int32(args.count),p.baseAddress) : media_information_create_session_from_argv(Int32(args.count),p.baseAddress)
        }
        guard let handle else { throw CaptionFailure.process }
        if kind == .ffmpeg { ffmpeg_kit_session_execute_async(handle) }
        else { media_information_session_execute_async(handle,10000) }
    }
    var finished:Bool { guard let handle else { return true }; return [2,3].contains(Int(ffmpeg_kit_session_get_state(handle))) }
    var successful:Bool { guard let handle else { return false }; return ffmpeg_kit_session_get_state(handle) == 2 && ffmpeg_kit_session_get_return_code(handle) == 0 }
    func recordFailure(_ phase:String) {
        guard let handle else{return}
        if phase=="caption_extract_exit",let pointer=ffmpeg_kit_session_get_output(handle) {
            defer {ffmpeg_kit_free(pointer)}
            let log=String(decoding:Data(bytes:pointer,count:strnlen(pointer,65536)),as:UTF8.self).lowercased()
            let codes=[("403 forbidden","denied"),("429 too many","rate_limit"),("timed out","timeout"),("connection reset","reset"),
                       ("error opening input","open_input"),("error opening output","open_output"),
                       ("error during demuxing","demux"),("input/output error","io")]
            PlaybackDiagnostics.record(.error,["phase":"caption_io","kind":codes.first(where:{log.contains($0.0)})?.1 ?? "unknown"])
        }
        PlaybackDiagnostics.record(.error,["phase":phase,"code":String(ffmpeg_kit_session_get_return_code(handle)),
            "status":String(ffmpeg_kit_session_get_state(handle)),"kind":kind == .probe ? "probe":"ffmpeg"])
    }
    func information(seconds:Double) async throws -> Data {
        guard kind == .probe,seconds.isFinite,seconds>0 else{throw CaptionFailure.input}
        let deadline=ProcessInfo.processInfo.systemUptime+seconds
        var retry:TimeInterval=0.01
        while true {
            try Task.checkCancellation()
            guard let handle else{throw CancellationError()}
            let remaining=deadline-ProcessInfo.processInfo.systemUptime
            let state=Int(ffmpeg_kit_session_get_state(handle))
            let code=state==2 || state==3 ? ffmpeg_kit_session_get_return_code(handle):-1
            var delay:TimeInterval=0.05
            switch CaptionMetadataGate.action(state:state,code:code,remaining:remaining) {
            case .processFailed:recordFailure("caption_probe_exit");throw CaptionFailure.process
            case .parseFailed:recordFailure("caption_metadata_parse");throw CaptionFailure.metadataParse
            case .expired:recordFailure("caption_probe_timeout");throw CaptionFailure.timeout
            case .unavailable:recordFailure("caption_metadata_unavailable");throw CaptionFailure.metadataUnavailable
            case .wait:break
            case .read:
                // Same handle, same deadline, no second network request. The
                // C wrapper's get_output returns logs, not a pure JSON buffer.
                if let info=media_information_session_get_media_information(handle) {
                    defer {ffmpeg_kit_handle_release(info)}
                    guard let pointer=media_information_get_all_properties_json(info) else {
                        recordFailure("caption_probe_properties");throw CaptionFailure.metadataParse
                    }
                    defer {ffmpeg_kit_free(pointer)}
                    let count=strnlen(pointer,2_097_153)
                    guard count<=2_097_152 else{throw CaptionFailure.limit}
                    guard count>0,successful else{throw CaptionFailure.metadataParse}
                    try Task.checkCancellation()
                    guard ProcessInfo.processInfo.systemUptime<deadline else{throw CaptionFailure.metadataUnavailable}
                    if retry>0.01 {PlaybackDiagnostics.record(.tracks,["phase":"caption_metadata_ready_after_exit"])}
                    return Data(bytes:pointer,count:count)
                }
                delay=retry;retry=min(0.1,retry*2)
            }
            try await Task.sleep(nanoseconds:UInt64(min(delay,remaining)*1_000_000_000))
        }
    }
    func probeOutput() throws -> Data {
        guard let handle,successful,let pointer=ffmpeg_kit_session_get_output(handle) else{throw CaptionFailure.probe}
        defer {ffmpeg_kit_free(pointer)}
        let count=strnlen(pointer,65_537)
        guard count<=65_536 else{throw CaptionFailure.limit}
        return Data(bytes:pointer,count:count)
    }
    // A truncated Matroska stream can finish with exit code zero even with -xerror.
    // These jobs use -loglevel error. Do not retain or export the raw log.
    func checkDemux() throws {
        guard successful,let handle else {throw CaptionFailure.process}
        guard let pointer=ffmpeg_kit_session_get_output(handle) else{return}
        defer {ffmpeg_kit_free(pointer)}
        let count=strnlen(pointer,65537)
        guard count<=65536 else {throw CaptionFailure.limit}
        let log=String(decoding:Data(bytes:pointer,count:count),as:UTF8.self).lowercased()
        let failures=["ended prematurely","partial file","truncat","invalid data found","error during demuxing",
                      "error reading","input/output error","connection reset","connection timed out","packet corrupt"]
        if failures.contains(where:{log.contains($0)}) {
            PlaybackDiagnostics.record(.tracks,["phase":"caption_incomplete","result":"discarded"])
            throw CaptionFailure.document
        }
    }
    func wait(seconds:Double) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !finished {
            try Task.checkCancellation(); guard Date() < deadline else { throw CaptionFailure.timeout }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        guard successful else {recordFailure(kind == .probe ? "caption_probe_exit":"caption_process_exit");throw CaptionFailure.process}
    }
    func stop(keeping object:AnyObject? = nil,afterRelease:(@Sendable ()->Void)? = nil) {
        guard let handle else { return }; self.handle = nil
        if kind == .ffmpeg { ffmpeg_kit_session_cancel(handle) }
        else { ffprobe_kit_cancel_session(ffmpeg_kit_session_get_session_id(handle)) }
        let release=CaptionRelease(pointer:handle,owner:object)
        DispatchQueue.global(qos:.utility).async {release.finish();afterRelease?()}
    }
}

@MainActor final class CaptionExtractor {
    private var process:CaptionProcess?
    private var task:Task<Void,Never>?
    private var directory:URL?
    private var generation = UUID()
    static func packetCopyResume(input:URL,position:Double,sourceStartTime:Double?,forwardFrom:Double?=nil,duration:Double=0) async throws -> PacketCopyResume {
        guard position.isFinite,position>0,
              input.isFileURL || (input.scheme=="https" && input.user==nil && input.password==nil) else {throw CaptionFailure.input}
        let began=ProcessInfo.processInfo.systemUptime
        var origin=sourceStartTime ?? 0,point=position
        for attempt in 0...1 {
            try Task.checkCancellation()
            let absolute=point+origin
            guard absolute.isFinite,abs(absolute)<1_000_000_000 else{throw CaptionFailure.probe}
            let interval=String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),absolute)+"%+#48"
            var args=["-v","error","-probesize","786432","-analyzeduration","800000",
                      "-read_intervals",interval,"-show_packets","-show_format","-show_streams",
                      "-show_entries","packet=stream_index,pts_time,flags:format=start_time,format_name:stream=index,codec_type,has_b_frames:stream_tags=:format_tags=:stream_disposition=","-of","json"]
            if !input.isFileURL {args += ["-rw_timeout","4000000","-tls_verify","1"]}
            args += [input.isFileURL ? input.path:input.absoluteString]
            let remaining=4-(ProcessInfo.processInfo.systemUptime-began)
            guard remaining>0 else{throw CaptionFailure.timeout}
            let probe=try CaptionProcess(args,kind:.probe)
            defer{probe.stop()}
            try await probe.wait(seconds:remaining)
            try Task.checkCancellation()
            guard let resume=PacketCopyResume(try probe.probeOutput()) else{throw CaptionFailure.probe}
            // MPEG and some edited files start well after timestamp zero.
            // At most one corrected interval, within the same overall deadline.
            if attempt==0,abs(resume.origin-origin)>0.25 {origin=resume.origin;continue}
            guard resume.isNear(point) else {throw CaptionFailure.probe}
            if let current=forwardFrom,resume.offset<=current+0.25 {
                // Long GOP: +10 should not silently jump back to zero. At
                // most two one-packet probes total, including origin repair.
                guard attempt==0,let next=PacketCopyResume.forwardLimit(from:current,to:position,duration:duration) else {
                    throw CaptionFailure.probe
                }
                point=next;origin=resume.origin;continue
            }
            guard point==position || resume.offset<=point else{throw CaptionFailure.probe}
            return resume
        }
        throw CaptionFailure.probe
    }
    static func overlaySeekAnchor(input:URL,position:Double,sourceStartTime:Double?) async throws -> Double {
        // FFmpeg -ss is relative to the beginning of the file. FFprobe's
        // absolute interval must include the container's original start PTS.
        let absolutePosition=position+(sourceStartTime ?? 0)
        guard absolutePosition.isFinite else{throw CaptionFailure.probe}
        var args=["-v","error","-select_streams","v:0","-read_intervals","\(absolutePosition)%+#1",
                  "-show_packets","-show_format","-show_streams","-show_entries","packet=pts_time,flags:format=start_time:stream=codec_type","-of","json"]
        if !input.isFileURL{args += CaptionArguments.networkInputOptions}
        args += [input.isFileURL ? input.path:input.absoluteString]
        let probe=try CaptionProcess(args,kind:.probe)
        defer{probe.stop()}
        try await probe.wait(seconds:4)
        guard let anchor=OverlaySeekAnchor.parse(try probe.probeOutput(),requested:position) else{throw CaptionFailure.probe}
        return anchor
    }
    static func catalog(_ input:URL) async throws -> CaptionCatalog {
        guard input.isFileURL || (input.scheme == "https" && input.user == nil && input.password == nil) else { throw CaptionFailure.input }
        // MKV track headers identify subtitle streams without decoding/probing
        // the 4K video. Keep the analyzed probe as one bounded fallback.
        var lastError:Error=CaptionFailure.probe
        for headerOnly in [true,false] {
            try Task.checkCancellation()
            let process=try CaptionProcess(CaptionArguments.catalog(input:input,headerOnly:headerOnly),kind:.probe)
            defer{process.stop()}
            do {
                let metadata=try await process.information(seconds:12)
                let catalog=try CaptionCatalog.parse(metadata)
                if headerOnly && catalog.tracks.isEmpty{continue}
                PlaybackDiagnostics.record(.tracks,["phase":"caption_catalog","kind":headerOnly ? "header":"analyzed","tracks":String(catalog.tracks.count)])
                return catalog
            }catch is CancellationError{throw CancellationError()}
            catch{lastError=error;process.recordFailure("caption_catalog_failed")}
        }
        throw lastError
    }
    /// Optional Auto Sync reference: no linear demux fallback and no A/V decode.
    static func indexedAutoSyncReference(input:URL,ordinal:Int,track:RDTrack) async throws -> String {
        try await indexedDocument(input:input,ordinal:ordinal,track:track,autoSync:true)
    }
    /// Playback may explicitly select a forced track. Unlike Auto Sync, this
    /// is not a language reference, but it must still be a complete document.
    static func indexedStartupDocument(input:URL,ordinal:Int,track:RDTrack) async throws -> String {
        try await indexedDocument(input:input,ordinal:ordinal,track:track,autoSync:false)
    }
    private static func indexedDocument(input:URL,ordinal:Int,track:RDTrack,autoSync:Bool) async throws -> String {
        guard input.isFileURL || (input.scheme == "https" && input.user == nil && input.password == nil)
        else { throw CaptionFailure.input }
        // Matroska header-only probing does not expose format.start_time.
        // Use a small analyzed prefix so container time is actually verified.
        var args = CaptionArguments.catalog(input:input,headerOnly:false)
        if let index = args.firstIndex(of:"-probesize") { args[index+1] = "786432" }
        if let index = args.firstIndex(of:"-analyzeduration") { args[index+1] = "800000" }
        let probe = try CaptionProcess(args,kind:.probe)
        defer { probe.stop() }
        let metadata=try await probe.information(seconds:4)
        if !autoSync {
            guard let object=try JSONSerialization.jsonObject(with:metadata) as? [String:Any],
                  let format=object["format"] as? [String:Any],let name=format["format_name"] as? String,
                  name.split(separator:",").contains("matroska") else {throw CaptionFailure.unsupported}
        }
        let catalog = try CaptionCatalog.parse(metadata)
        let selected:CaptionTrack
        if autoSync {
            selected=try catalog.selected(ordinal:ordinal,vlcID:Int(track.key.dropFirst(4)),
                                          language:track.language,codec:track.codec)
        } else {
            selected=try catalog.startupTrack(ordinal:ordinal,track:track)
        }
        // The indexed reader exposes container time, not an arbitrary non-zero
        // origin. Leave the current playback untouched if it cannot be verified.
        guard let origin = selected.sourceStartTime, abs(origin)<0.05,
              ["subrip","ass","ssa"].contains(selected.codec),
              !autoSync || (!selected.isForced && SubtitleAutoSync.usableLabel(selected.title)) else { throw CaptionFailure.input }
        try Task.checkCancellation()
        let result:IndexedCaptionExtraction.Output
        do {
            result=try await IndexedCaptionExtraction.extract(input:input,ordinal:selected.ordinal,
                language:selected.language,format:selected.isASS ? "ass":"vtt",byteLimit:8_388_608,timeLimit:autoSync ? 8:12)
        } catch where IndexedCaptionExtraction.failureCode(error)=="track" {
            // The MKV index disagrees with the metadata. Scanning the movie
            // cannot prove that the selected language is the requested one.
            throw CaptionFailure.track
        }
        if !autoSync {
            PlaybackDiagnostics.record(.tracks,["phase":"caption_index_ready","bytes":String(result.bytes),
                                               "request":String(result.requests),"tracks":String(result.frames)])
        }
        let isASS = selected.isASS
        return try await Task.detached(priority:.utility) {
            let data = Data(result.text.utf8)
            return try isASS ? SubtitleDocument.embeddedASS(data).text : SubtitleDocument.normalize(data)
        }.value
    }

    /// Bounded metadata fallback for VLC parsers that expose a zero frame rate.
    /// No whole-file scan, subtitle extraction or guessed 24/30 fps default.
    static func videoCadence(input:URL,codec:String,width:Int,height:Int) async throws -> VideoCadenceProbe? {
        guard input.isFileURL || (input.scheme=="https" && input.user==nil && input.password==nil) else{throw CaptionFailure.input}
        var args=["-v","quiet","-probesize","8388608","-analyzeduration","3000000","-select_streams","V:0","-show_entries","stream=codec_type,codec_name,width,height,avg_frame_rate,r_frame_rate:stream_disposition=attached_pic","-print_format","json"]
        if !input.isFileURL {args += ["-rw_timeout","5000000","-tls_verify","1"]}
        args += [input.isFileURL ? input.path:input.absoluteString]
        let owner="cadence-"+UUID().uuidString
        CastAudioSession.shared.acquire(owner);defer{CastAudioSession.shared.release(owner)}
        let process=try CaptionProcess(args,kind:.probe);defer{process.stop()}
        let metadata=try await process.information(seconds:8)
        try Task.checkCancellation()
        return VideoCadenceProbe.parse(metadata,codec:codec,width:width,height:height)
    }
    /// A standard Cast text track must be a complete document. Never serve a
    /// ninety-second extraction window as if it covered the whole movie.
    static func fullDocument(input:URL,track:CaptionTrack,skipIndex:Bool=false,progress:((Double)->Void)?=nil) async throws -> String {
        // Matroska's indexed output uses container time. Read by FFmpeg when
        // a nonzero origin requires the relative-clock conversion below.
        if !skipIndex,!input.isFileURL,abs(track.sourceStartTime ?? 0)<0.05,track.isASS || track.codec == "subrip" {
            let started = Date()
            do {
                let output = try await IndexedCaptionExtraction.extract(input:input,ordinal:track.ordinal,language:track.language,format:track.isASS ? "ass" : "vtt")
                try Task.checkCancellation()
                let data = Data(output.text.utf8)
                let text = try await Task.detached(priority:.utility) {
                    if track.isASS { return try SubtitleDocument.embeddedASS(data).text }
                    return try SubtitleDocument.normalize(data)
                }.value
                try Task.checkCancellation()
                PlaybackDiagnostics.record(.tracks,["phase":"caption_index_ready","bytes":String(output.bytes),"tracks":String(output.frames),"request":String(output.requests),"seconds":PlaybackDiagnostics.number(Date().timeIntervalSince(started))])
                return text
            } catch {
                try Task.checkCancellation()
                PlaybackDiagnostics.record(.tracks,["phase":"caption_index_fallback","code":IndexedCaptionExtraction.failureCode(error),"seconds":PlaybackDiagnostics.number(Date().timeIntervalSince(started))])
            }
        }
        let result=try await fullDocuments(input:input,tracks:[track],progress:progress)
        guard let text=result[track.index] else{throw CaptionFailure.process};return text
    }
    /// One demux pass prepares the selected language and a few alternatives.
    /// Each output is complete and independently bounded; never publish partial files.
    static func fullDocuments(input:URL,tracks:[CaptionTrack],progress:((Double)->Void)? = nil) async throws -> [Int:String] {
        guard !tracks.isEmpty,tracks.count<=4,Set(tracks.map{$0.index}).count==tracks.count,tracks.allSatisfy({$0.isText}),input.isFileURL || (input.scheme == "https" && input.user == nil && input.password == nil) else{throw CaptionFailure.input}
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("CastFullCaption-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var cleanupWithProcess=false
        defer{if !cleanupWithProcess{try? FileManager.default.removeItem(at:directory)}}
        let files=tracks.map{directory.appendingPathComponent("\($0.index)."+($0.isASS ? "ass":"vtt"))}
        var args=["-hide_banner","-nostdin","-loglevel","error","-nostats","-y","-copyts","-start_at_zero"]
        if !input.isFileURL{args += CaptionArguments.networkInputOptions}
        args += ["-i",input.isFileURL ? input.path:input.absoluteString]
        // As in Jellyfin, preserve native ASS events during demux, then parse
        // and serialize text separately. FFmpeg VTT flattens drawings into text
        // and can preserve zero-duration/blank-line events as invalid WebVTT.
        for (track,file) in zip(tracks,files){args += ["-map","0:\(track.index)","-an","-vn","-dn","-c:s",track.isASS ? "copy":"webvtt","-fs","1048577","-f",track.isASS ? "ass":"webvtt",file.path]}
        let audioOwner="caption-"+UUID().uuidString
        CastAudioSession.shared.acquire(audioOwner)
        defer{CastAudioSession.shared.release(audioOwner)}
        let process=try CaptionProcess(args);cleanupWithProcess=true
        defer{process.stop(afterRelease:{try? FileManager.default.removeItem(at:directory)})}
        let started=Date(),deadline=Date().addingTimeInterval(120)
        var lastProgress = -1
        while !process.finished{
            try Task.checkCancellation()
            guard Date()<deadline else{throw CaptionFailure.timeout}
            if let size=try? files[0].resourceValues(forKeys:[.fileSizeKey]).fileSize,size>1_048_576{throw CaptionFailure.limit}
            let elapsed=Date().timeIntervalSince(started)
            if Int(elapsed) != lastProgress{lastProgress=Int(elapsed);progress?(elapsed)}
            try await Task.sleep(nanoseconds:elapsed < 2 ? 100_000_000 : 500_000_000)
        }
        try Task.checkCancellation();guard process.successful else{process.recordFailure("caption_extract_exit");throw CaptionFailure.process}
        try process.checkDemux()
        var results:[Int:String]=[:]
        for (track,file) in zip(tracks,files){
            guard let size=try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=1_048_576 else{
                if track.index==tracks[0].index{throw CaptionFailure.limit};continue
            }
            let data=try Data(contentsOf:file)
            do {
                guard !data.isEmpty else{throw CaptionFailure.empty}
                if track.isASS {
                    let converted=try SubtitleDocument.embeddedASS(data)
                    results[track.index]=converted.text
                    PlaybackDiagnostics.record(.tracks,["phase":"caption_converted","kind":"ass","bytes":String(data.count),"tracks":String(converted.events),"dropped":String(converted.skipped)])
                } else {results[track.index]=try SubtitleDocument.extractedWebVTT(data)}
            }catch {
                // No raw stderr, paths, subtitle text or stream URLs in logs.
                PlaybackDiagnostics.record(.tracks,["phase":data.isEmpty ? "caption_empty":"caption_document_invalid","kind":track.isASS ? "ass":"vtt","bytes":String(data.count)])
                if track.index==tracks[0].index{throw data.isEmpty ? CaptionFailure.empty:CaptionFailure.document}
            }
        }
        guard results[tracks[0].index] != nil else{throw CaptionFailure.process}
        return results
    }
    static func fonts(_ input:URL,catalog:CaptionCatalog) async throws -> [CaptionFontData] {
        guard !catalog.fonts.isEmpty else{return []}
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("CastFonts-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        var args=["-hide_banner","-nostdin","-loglevel","error","-y"]
        for font in catalog.fonts{args += ["-dump_attachment:\(font.index)",directory.appendingPathComponent("\(font.index).\(font.kind)").path]}
        if !input.isFileURL{args += ["-rw_timeout","5000000","-tls_verify","1"]}
        args += ["-i",input.isFileURL ? input.path:input.absoluteString,"-map","0:a:0","-vn","-sn","-dn","-c:a","copy","-frames:a","1","-f","null","/dev/null"]
        let process=try CaptionProcess(args);defer{process.stop()};try await process.wait(seconds:10)
        var result:[CaptionFontData]=[],total=0
        for font in catalog.fonts{
            let file=directory.appendingPathComponent("\(font.index).\(font.kind)")
            guard let size=try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size>0,size<=2_097_152,total+size<=12_582_912 else{continue}
            let data=try Data(contentsOf:file);total+=data.count;result.append(CaptionFontData(data:data,kind:font.kind))
        }
        return result
    }
    func start(input:URL,track:CaptionTrack,format:CaptionFormat,position:Double,duration:Double,onUpdate:@escaping (CaptionSnapshot)->Void,onFailure:@escaping (CaptionFailure)->Void) throws {
        stop(); guard track.isText else { throw CaptionFailure.unsupported }
        guard input.isFileURL || (input.scheme == "https" && input.user == nil && input.password == nil) else { throw CaptionFailure.input }
        let token = UUID(); generation = token
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CastCaption-"+token.uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true); self.directory = directory
        let file = directory.appendingPathComponent("text."+format.rawValue), window = CaptionWindow(position:position,duration:duration)
        let process = try CaptionProcess(CaptionArguments.extraction(input:input.isFileURL ? input.path : input.absoluteString,track:track.index,format:format,window:window,file:file.path))
        self.process = process
        task = Task {
            let deadline = Date().addingTimeInterval(25)
            var previous = Data(), previousCoverage:Double = -1, published = false
            do {
                while !Task.isCancelled && generation == token {
                    if Date() >= deadline { throw CaptionFailure.timeout }
                    let done = process.finished
                    if done && !process.successful { throw CaptionFailure.process }
                    let coverage = done ? window.end : window.start
                    if let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size > 2_097_152 { throw CaptionFailure.limit }
                    if done, let bytes = try? Data(contentsOf:file), let body = try CaptionDocument.completePrefix(format == .vtt ? bytes+Data([10]):bytes,format:format),
                       coverage >= min(window.end,position+1), body != previous || coverage-previousCoverage >= 5 || done {
                        previous = body; previousCoverage = coverage; published = true
                        onUpdate(CaptionSnapshot(data:body,format:format,start:window.start,coveredUntil:coverage,sourceComplete:done && duration > 0 && window.end >= duration-0.05,fonts:[]))
                    }
                    if done { if !published { throw CaptionFailure.process }; break }
                    try await Task.sleep(nanoseconds:150_000_000)
                }
            } catch is CancellationError { } catch {
                if !Task.isCancelled && generation == token { onFailure(error as? CaptionFailure ?? .process) }
            }
            if generation == token { self.process?.stop(); self.process = nil }
        }
    }
    func stop() {
        generation = UUID(); task?.cancel(); task = nil
        let directory=self.directory;self.directory=nil
        if let process {process.stop(afterRelease:{if let directory{try? FileManager.default.removeItem(at:directory)}})}
        else if let directory{try? FileManager.default.removeItem(at:directory)}
        process = nil
    }
}

