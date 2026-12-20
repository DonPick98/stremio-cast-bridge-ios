import Foundation

/// Packages a selected Matroska text track alongside a single media reader.
/// Only finished video fragments with a corresponding immutable WebVTT segment
/// are advertised to the receiver.
@MainActor final class ProgressiveCaptionStream {
    private typealias Segment = CaptionPlaylistWindow.Segment
    private struct Published {
        let segment:Segment
        let text:String
        let bytes:Int
    }

    private let directory:URL
    private let server:CaptionHTTPServer
    private let track:CaptionTrack
    private let delay:Double
    private let offset:Double
    private let packetResume:PacketCopyResume?
    private var process:CaptionProcess?
    private var monitor:Task<Void,Never>?
    private var published:[Published] = []
    private var firstSequence = 0
    private var position = 0.0
    private var document = "WEBVTT\n\n"
    private var journalBytes = 0
    private var previousManifest = ""
    private var publishedEnd = 0.0
    private var cues:[WebVTTTimeline.SegmentCue] = []
    private var landing:[WebVTTTimeline.SegmentCue] = []
    private var source:URL?
    private var lastPlaylist = ""
    private var retainedBytes = 0
    private var tracksPublished = false
    private var publishedTarget:Int?
    var onFailure:(() -> Void)?

    init(localIP:String,peer:String,track:CaptionTrack,delay:Double,packetResume:PacketCopyResume?) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CastHLS-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        self.directory=directory; self.track=track; self.delay=delay; self.packetResume=packetResume
        offset=packetResume?.offset ?? 0
        server=CaptionHTTPServer(localIP:localIP,peer:peer,hlsDirectory:directory)
    }

    func start(input:URL,audioIndex:Int,copyAudio:Bool,hevc:Bool,bandwidth:Int,preceding:ProgressiveCaptionStream?=nil) async throws -> URL {
        guard input.isFileURL || (input.scheme == "https" && input.user == nil && input.password == nil) else { throw CaptionFailure.input }
        source=input
        if offset>0,let previous=preceding,previous.source==input,previous.track==track,previous.delay==delay {
            landing=WebVTTTimeline.landingCues(previous.cues,from:previous.offset,to:offset,delay:delay)
            cues=landing
        }
        let endpoint=try await server.start()
        let codec = track.isASS ? "ass":"webvtt"
        let journal = directory.appendingPathComponent("captions." + (track.isASS ? "ass":"vtt"))
        let video = directory.appendingPathComponent("video.m3u8")
        let outputs = "[select='v,a':f=hls:hls_time=1:hls_segment_type=fmp4:hls_list_size=60:master_pl_name=private.m3u8:hls_flags=temp_file]"+video.path
            + "|[select=s:f=\(codec):flush_packets=1]"+journal.path
        var args=["-hide_banner","-nostdin","-loglevel","error","-y","-re"]
        if let packetResume {args += packetResume.inputArguments}
        if !input.isFileURL {args += CaptionArguments.networkInputOptions}
        args += ["-i",input.isFileURL ? input.path:input.absoluteString]
        args += ["-map","0:v:0","-map","0:a:\(audioIndex)","-map","0:\(track.index)","-c:v","copy"]
        if hevc {args += ["-tag:v","hvc1"]}
        args += copyAudio ? ["-c:a","copy"]:["-c:a","aac","-ac","2","-b:a","192k"]
        if let packetResume {
            // Text journals are absolute within the new stream. Undo the
            // CLI seek adjustment once for both tee outputs.
            args += ["-output_ts_offset",String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),packetResume.timestampCorrection)]
        }
        args += ["-c:s",track.isASS ? "copy":"webvtt","-max_interleave_delta","250000","-flush_packets","1","-f","tee",outputs]
        let producer=try CaptionProcess(args)
        process=producer
        let started=ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime-started < 14 else { throw CaptionFailure.timeout }
            let finished=producer.finished
            if finished && !producer.successful {producer.recordFailure("caption_hls_start");throw CaptionFailure.process}
            if finished {try producer.checkDemux()}
            if try refresh(video:video,journal:journal,finished:finished) {break}
            guard !finished else {throw CaptionFailure.empty}
            try await Task.sleep(nanoseconds:150_000_000)
        }
        // Inspect only the first published fragment, before advertising the master.
        guard let first=published.first else {throw CaptionFailure.empty}
        let initialization=try Data(contentsOf:directory.appendingPathComponent("init.mp4"),options:.mappedIfSafe)
        var boxes=LocalMediaCanaryBoxes()
        boxes.consume(initialization)
        boxes.consume(try Data(contentsOf:directory.appendingPathComponent(first.segment.name),options:.mappedIfSafe))
        guard boxes.hasInit,!boxes.unknown,boxes.fragments>0 else {throw CaptionFailure.document}
        guard try PlayableStreamHeader.check(initialization,contentType:"video/mp4",expectsHEVC:hevc)
        else {throw CaptionFailure.document}
        let generated=try String(contentsOf:directory.appendingPathComponent("private.m3u8"),encoding:.utf8)
        let codecs=try CaptionPlaylistWindow.codecs(master:generated,hevc:hevc)
        PlaybackDiagnostics.record(.prepare,["phase":"hls_start","codec":hevc ? "hevc":"h264",
            "bytes":String(first.bytes),"seconds":PlaybackDiagnostics.number(first.segment.duration),
            "offset":PlaybackDiagnostics.number(offset),"total":String(published.count)])
        let language=SubtitleLanguage.code(track.language).filter {$0.isASCII && ($0.isLetter || $0 == "-")}
        let master="""
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="text",NAME="Sottotitoli integrati",LANGUAGE="\(language.isEmpty ? "und":language)",AUTOSELECT=YES,DEFAULT=YES,URI="text.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=\(max(1_000_000,bandwidth)),CODECS="\(codecs)",SUBTITLES="text"
        media.m3u8

        """
        try write(master,as:"master.m3u8")
        monitor=Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds:450_000_000)
                    guard let self,let process=self.process else {return}
                    let finished=process.finished
                    if finished && !process.successful {process.recordFailure("caption_hls_run");throw CaptionFailure.process}
                    if finished {try process.checkDemux()}
                    _ = try self.refresh(video:video,journal:journal,finished:finished)
                    if finished {return}
                }
            } catch is CancellationError {} catch {
                guard let self else {return}
                self.onFailure?()
            }
        }
        return endpoint.deletingLastPathComponent().appendingPathComponent("master.m3u8")
    }

    func update(position:Double) { if position.isFinite,position>=0 {self.position=max(self.position,position)} }

    func phrases() throws -> [SubtitleCue] {
        try WebVTTTimeline.phrases(document).map { SubtitleCue(id:$0.id,start:$0.start+offset,end:$0.end+offset,text:$0.text) }
    }

    func stop() {
        monitor?.cancel();monitor=nil;server.stop();onFailure=nil
        let directory=self.directory
        if let process {process.stop(afterRelease:{try? FileManager.default.removeItem(at:directory)})}
        else {try? FileManager.default.removeItem(at:directory)}
        process=nil
    }

    private func refresh(video:URL,journal:URL,finished:Bool) throws -> Bool {
        let journalLimit=1_048_576
        if let size=try? journal.resourceValues(forKeys:[.fileSizeKey]).fileSize {
            guard size<=journalLimit else {throw CaptionFailure.limit}
            if size != journalBytes {
                let bytes=try Data(contentsOf:journal)
                guard bytes.count <= journalLimit else { throw CaptionFailure.limit }
                let complete=bytes.lastIndex(of:10).map {Data(bytes[...$0])} ?? Data()
                if track.isASS {
                    if String(decoding:complete,as:UTF8.self).contains("\nDialogue:"),let normalized=try? SubtitleDocument.embeddedASS(complete) {
                        document=normalized.text
                    }
                } else if complete.starts(with:Data("WEBVTT".utf8)) {
                    document=String(decoding:complete,as:UTF8.self)
                }
                let journalCues=try WebVTTTimeline.segmentCues(document,delay:delay)
                cues=WebVTTTimeline.withLandingCues(landing,journal:journalCues)
                journalBytes=bytes.count
                for item in published where render(item.segment) != item.text {throw CaptionFailure.document}
            }
        }
        guard let playlist=try? String(contentsOf:video,encoding:.utf8) else {return false}
        guard playlist.utf8.count<=1_048_576 else {throw CaptionFailure.limit}
        if !finished && playlist == previousManifest { return tracksPublished }
        previousManifest=playlist
        let next=firstSequence+published.count
        let (target,segments)=try CaptionPlaylistWindow.parse(playlist,next:next,publishedEnd:publishedEnd,delay:delay,finished:finished)
        // Long GOPs would exceed the startup deadline at real-time input speed.
        // Leave those sources on buffered copy. Keep TARGETDURATION stable.
        let ceiling=publishedTarget ?? target
        guard target<=3,segments.allSatisfy({$0.duration.rounded()<=Double(ceiling)}) else {throw CaptionFailure.timeout}
        let ready=segments.count
        if ready>0 {
            for relative in 0..<ready {
                let index=next+relative
                let segment=segments[relative]
                let text=render(segment)
                let size=try directory.appendingPathComponent(segment.name).resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard (1...32*1024*1024).contains(size) else {throw CaptionFailure.limit}
                try write(text,as:"cue\(index).vtt")
                published.append(Published(segment:segment,text:text,bytes:size));retainedBytes += size
                publishedEnd=segment.end
            }
        }
        // App seeks rebuild from the original source. Leave older fragments
        // available long enough for a receiver request already in flight.
        let history=CaptionPlaylistWindow.historySeconds(bytes:retainedBytes)
        let remove=published.prefix(while:{$0.segment.end < position-history}).count
        if remove>0 {
            for (index,item) in published.prefix(remove).enumerated() {
                retainedBytes -= item.bytes
                try? FileManager.default.removeItem(at:directory.appendingPathComponent(item.segment.name))
                try? FileManager.default.removeItem(at:directory.appendingPathComponent("cue\(firstSequence+index).vtt"))
            }
            published.removeFirst(remove);firstSequence += remove
        }
        guard retainedBytes <= 256*1024*1024 else {throw CaptionFailure.limit}
        guard !published.isEmpty else {return false}
        let span=(published.last?.segment.end ?? 0)-(published.first?.segment.start ?? 0)
        tracksPublished = tracksPublished || finished || span >= Double(3*target)-0.02 && published.count>=3
        guard tracksPublished else {return false}
        publishedTarget=ceiling
        let key="\(firstSequence):\(published.count):\(target):\(finished)"
        if key != lastPlaylist {
            let prefix="#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(ceiling)\n#EXT-X-MEDIA-SEQUENCE:\(firstSequence)\n"
            let suffix=finished ? "#EXT-X-ENDLIST\n":""
            let media=published.map {"#EXTINF:\($0.segment.duration),\n\($0.segment.name)\n"}.joined()
            let text=published.enumerated().map {"#EXTINF:\($0.element.segment.duration),\ncue\(firstSequence+$0.offset).vtt\n"}.joined()
            try write(prefix+text+suffix,as:"text.m3u8")
            try write(prefix+"#EXT-X-MAP:URI=\"init.mp4\"\n"+media+suffix,as:"media.m3u8")
            lastPlaylist=key
        }
        return true
    }

    private func render(_ segment:Segment) -> String {
        let text=cues.filter {$0.start<segment.end && $0.end>segment.start}.map(\.block).joined(separator:"\n\n")
        return "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0\n\n"+text+"\n\n"
    }

    private func write(_ value:String,as name:String) throws {
        try Data(value.utf8).write(to:directory.appendingPathComponent(name),options:.atomic)
    }
}
