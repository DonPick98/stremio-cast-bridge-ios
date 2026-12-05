#if CAST_ENGINE_TESTING
import Foundation
@MainActor enum CaptionIntegrationValidation{
    static func run(documents:URL)async throws->[String:Any]{
        let root=documents.appendingPathComponent("CodecSamples"),input=root.appendingPathComponent("caption-hevc-eac3.mkv")
        let catalog=try await CaptionExtractor.catalog(input)
        guard catalog.tracks.count==13,catalog.tracks[0].isASS else{throw CaptionFailure.probe}
        let fonts=try await CaptionExtractor.fonts(input,catalog:catalog)
        let expectedFont=try Data(contentsOf:root.appendingPathComponent("caption-font.ttf"))
        let fontPassed=fonts.count==1 && fonts[0].data==expectedFont
        let complete=try await CaptionExtractor.fullDocument(input:input,track:catalog.tracks[0])
        let sparseFile=root.appendingPathComponent("caption-late.mkv")
        let sparseCatalog=try await CaptionExtractor.catalog(sparseFile)
        let sparse=try await CaptionExtractor.fullDocument(input:sparseFile,track:sparseCatalog.tracks[0])
        let fullPassed=complete.contains("EMBEDDED CAPTION AFTER SEEK") && sparse.contains("01:40") && sparse.contains("LATE CAPTION")
        let batch=try await CaptionExtractor.fullDocuments(input:input,tracks:Array(catalog.tracks.prefix(4)))
        let batchPassed=batch.count==4 && batch[catalog.tracks[0].index]==complete
        // Match the reported layout: sixteen SSA tracks before video and two
        // audio streams. Exercise the actual bundled probe and text encoder.
        let multi=root.appendingPathComponent("caption-sixteen.mkv")
        var remux=["-hide_banner","-nostdin","-loglevel","error","-y","-i",input.path]
        for _ in 0..<16{remux += ["-map","0:s:0"]}
        remux += ["-map","0:v:0","-map","0:a:0","-map","0:a:0","-c","copy",multi.path]
        let maker=try CaptionProcess(remux);defer{maker.stop();try? FileManager.default.removeItem(at:multi)}
        try await maker.wait(seconds:20)
        let multiCatalog=try await CaptionExtractor.catalog(multi)
        let chosen=try multiCatalog.selected(ordinal:1,vlcID:1,language:"und",codec:"ssa")
        let singleDocument=try await CaptionExtractor.fullDocument(input:multi,track:chosen)
        func content(_ document:String)->[String]{document.components(separatedBy:"\n").filter{!$0.contains("-->")}}
        let multiPassed=multiCatalog.tracks.count==16 && chosen.index==1 && content(singleDocument)==content(complete)
        // A real demux/convert regression, not a parser-only fixture: FFmpeg
        // emits invalid VTT for zero-duration and blank-paragraph ASS events.
        let problematic=root.appendingPathComponent("caption-degenerate.ass")
        let problematicMKV=root.appendingPathComponent("caption-degenerate.mkv")
        let mux=try CaptionProcess(["-hide_banner","-nostdin","-loglevel","error","-y","-i",input.path,"-i",problematic.path,"-map","1:0","-map","0:v:0","-c","copy","-metadata:s:s:0","NUMBER_OF_FRAMES=6",problematicMKV.path])
        defer{mux.stop();try? FileManager.default.removeItem(at:problematicMKV)}
        try await mux.wait(seconds:20)
        let degenerateCatalog=try await CaptionExtractor.catalog(problematicMKV)
        let repaired=try await CaptionExtractor.fullDocument(input:problematicMKV,track:degenerateCatalog.tracks[0])
        let nativeFixture=documents.appendingPathComponent("indexed-native-source.mkv")
        try? FileManager.default.removeItem(at:nativeFixture)
        try FileManager.default.copyItem(at:problematicMKV,to:nativeFixture)
        let degeneratePassed=repaired.components(separatedBy:"-->").count==6 && repaired.contains("Valid\nSecond line") && repaired.contains("Spoken text") && repaired.contains("Overlap, with comma &amp; &lt;literal&gt;") && !repaired.contains("m 0 0") && !repaired.contains("Zero")
        let indexedPassed:Bool
        let degenerateUsedFallback:Bool
        do {
            let indexed=try await IndexedCaptionExtraction.extract(input:problematicMKV,ordinal:0,language:"und")
            let indexedDocument=try SubtitleDocument.embeddedASS(Data(indexed.text.utf8)).text
            indexedPassed=content(indexedDocument)==content(repaired)
            degenerateUsedFallback=false
        } catch where IndexedCaptionExtraction.failureCode(error)=="coverage" {
            // Some Matroska muxers omit BlockDuration for zero-length ASS
            // events. That is ambiguous for the indexed reader, so the
            // production path must use the FFmpeg document verified above.
            indexedPassed=false
            degenerateUsedFallback=true
        }
        let standard=StandardCaptionHost();defer{standard.stop()}
        try await standard.prepare(text:sparse,kind:2,identity:"late",delay:0,peer:"127.0.0.1",localIP:"127.0.0.1")
        let standardURLs=standard.urls
        guard standardURLs.count==21,let normal=standard.identifier(kind:2,delay:0),let delayed=standard.identifier(kind:2,delay:2),let normalURL=standardURLs[normal],let delayedURL=standardURLs[delayed] else{throw CaptionFailure.process}
        let(normalData,_)=try await URLSession.shared.data(from:normalURL)
        let(delayedData,delayedResponse)=try await URLSession.shared.data(from:delayedURL)
        let standardPassed=String(decoding:normalData,as:UTF8.self).contains("00:01:40.") && String(decoding:delayedData,as:UTF8.self).contains("00:01:42.") && standard.urls==standardURLs && (delayedResponse as? HTTPURLResponse)?.value(forHTTPHeaderField:"Access-Control-Allow-Origin")=="*"
        let progressive=try await progressiveHLS(input:input)
        let streamingOverlay=await streamingTextOverlay(root:root,documents:documents)
        var results:[[String:Any]]=[]
        let cases:[(String,URL,Int,CaptionFormat,Double,Double)]=[
            ("ass-zero",input,0,.ass,0,12.05),("ass-seek",input,0,.ass,7,12.05),
            ("vtt-zero",input,0,.vtt,0,12.05),("vtt-seek",input,0,.vtt,7,12.05),
            ("late-cue",root.appendingPathComponent("caption-late.mkv"),0,.vtt,102,150),
            ("silence",root.appendingPathComponent("caption-late.mkv"),0,.vtt,0,150)
        ]
        for (name,file,index,format,position,duration) in cases{
            let probe=try await CaptionExtractor.catalog(file),extractor=CaptionExtractor()
            var snapshot:CaptionSnapshot?,failure:CaptionFailure?
            try extractor.start(input:file,track:probe.tracks[index],format:format,position:position,duration:duration,onUpdate:{snapshot=$0},onFailure:{failure=$0})
            let deadline=Date().addingTimeInterval(27)
            while failure==nil && Date()<deadline {
                if let snapshot,snapshot.coveredUntil>=min(duration,CaptionWindow(position:position,duration:duration).end)-0.05{break}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            extractor.stop();guard failure==nil,let snapshot else{throw failure ?? CaptionFailure.timeout}
            let text=String(decoding:snapshot.data,as:UTF8.self)
            let passed:Bool
            if name=="silence"{passed=text.trimmingCharacters(in:.whitespacesAndNewlines)=="WEBVTT" && snapshot.coveredUntil>=89 && !snapshot.sourceComplete}
            else if name=="late-cue"{passed=text.contains("01:40") && !text.contains("00:15.000")}
            else{passed=text.contains("EMBEDDED CAPTION AFTER SEEK") && (format == .ass ? text.contains("[V4+ Styles]"):text.contains("00:06"))}
            try snapshot.data.write(to:documents.appendingPathComponent("caption-window-\(name).\(format.rawValue)"))
            results.append(["name":name,"passed":passed,"coveredUntil":snapshot.coveredUntil,"sourceComplete":snapshot.sourceComplete,"bytes":snapshot.data.count])
        }
        let cancelled=CaptionExtractor();var callbacks=0
        try cancelled.start(input:input,track:catalog.tracks[0],format:.ass,position:0,duration:12,onUpdate:{_ in callbacks+=1},onFailure:{_ in callbacks+=1})
        cancelled.stop();try await Task.sleep(nanoseconds:250_000_000)
        let server=CaptionHTTPServer(localIP:"127.0.0.1",peer:"127.0.0.1")
        let stateURL=try await server.start();defer{server.stop()}
        server.setState(epoch:"epoch-test",data:Data(#"{"version":1,"type":"clear"}"#.utf8))
        let asset=try await server.publish(Data("WEBVTT\n\n".utf8),format:.vtt)
        let(body,response)=try await URLSession.shared.data(from:asset)
        var bad=URLComponents(url:stateURL,resolvingAgainstBaseURL:false)!;bad.queryItems=[URLQueryItem(name:"epoch",value:"wrong")]
        let(_,denied)=try await URLSession.shared.data(from:bad.url!)
        let gateway=(response as? HTTPURLResponse)?.statusCode==200 && body==Data("WEBVTT\n\n".utf8) && (response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Access-Control-Allow-Origin")=="*" && (denied as? HTTPURLResponse)?.statusCode==410
        let windowsPassed = results.count == cases.count && results.allSatisfy { $0["passed"] as? Bool == true }
        let extractionPassed = fontPassed && fullPassed && batchPassed && multiPassed && degeneratePassed && (indexedPassed || degenerateUsedFallback)
        let progressiveResult: [String:Any] = ["passed":progressive.passed,"firstSegmentSeconds":progressive.firstSegmentSeconds]
        return [
            "passed":windowsPassed && callbacks == 0 && gateway && standardPassed && extractionPassed && progressive.passed && streamingOverlay.allSatisfy{$0["passed"] as? Bool == true},
            "windows":results,"cancelledCleanly":callbacks == 0,"gateway":gateway,"fontPreserved":fontPassed,
            "fullDocuments":fullPassed,"batchDocuments":batchPassed,"standardDirectText":standardPassed,
            "sixteenSSA":multiPassed,"degenerateASS":degeneratePassed,"indexedASS":indexedPassed,
            "degenerateUsedFallback":degenerateUsedFallback,"progressiveHLS":progressiveResult,"streamingTextOverlay":streamingOverlay
        ]
    }

    static func runLinkTrials(documents:URL) async {
        let input=documents.appendingPathComponent("link-fixture.mkv")
        var rows:[[String:Any]]=[]
        func report(_ value:Any,_ file:String) throws {
            try JSONSerialization.data(withJSONObject:value).write(to:documents.appendingPathComponent(file),options:.atomic)
        }
        for name in ["control","stalled"] {
            let engine=EmbeddedMediaEngine()
            defer { engine.stop() }
            do {
                let info=try await EmbeddedMediaEngine.inspect(input)
                let catalog=try await CaptionExtractor.catalog(input)
                guard let audio=info.audio.first, let subtitle=info.subtitles.first, let caption=catalog.tracks.first else {throw CaptionFailure.probe}
                let url=try await engine.start(input:input,deviceIP:"127.0.0.1",start:0,videoMode:.hardwareH264,
                    audioID:Int(audio.key.dropFirst(4)),subtitleID:Int(subtitle.key.dropFirst(4)),
                    style:SubtitleAppearance(scale:1.75,color:"yellow",background:0,outline:false,font:"sans"),
                    audioIndex:0,subtitleIndex:0,subtitleDelay:1.5,video:info.video,selfTest:true,
                    audioCodec:audio.codec,subtitleTrack:subtitle,normalizeOverlayInput:true,resolvedCaption:caption)
                try report(["url":url.absoluteString],"link-\(name)-ready.json")
                let finished=documents.appendingPathComponent("link-\(name)-done.json")
                let deadline=ProcessInfo.processInfo.systemUptime+240
                while !FileManager.default.fileExists(atPath:finished.path) && ProcessInfo.processInfo.systemUptime<deadline {
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                let transfer=await engine.transferMetrics()
                let ended=engine.testingProducerState
                let diagnosis=engine.testingLinkState
                engine.stop()
                let cleanupDeadline=ProcessInfo.processInfo.systemUptime+8
                while !engine.testingStopCompleted && ProcessInfo.processInfo.systemUptime<cleanupDeadline {
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                rows.append(["name":name,"failed":engine.failed,"done":FileManager.default.fileExists(atPath:finished.path),
                    "producerState":ended,"waitUpstream":transfer?.upstreamWait ?? -1,"waitDownstream":transfer?.downstreamWait ?? -1,
                    "cleanup":engine.testingStopCompleted,"diagnosis":diagnosis])
            } catch {
                rows.append(["name":name,"error":String(describing:type(of:error))])
            }
        }
        try? report(rows,"link-app-report.json")
    }

    static func runTailTrials(documents:URL) async {
        let root=documents.appendingPathComponent("CodecSamples")
        let rows=await streamingTextOverlay(root:root,documents:documents,tailTrials:8)
        let report=documents.appendingPathComponent("caption-tail-trials.json")
        if let data=try? JSONSerialization.data(withJSONObject:rows){try? data.write(to:report,options:.atomic)}
    }

    private static func streamingTextOverlay(root:URL,documents:URL,tailTrials:Int=0) async -> [[String:Any]] {
        var rows:[[String:Any]]=[]
        let small=SubtitleAppearance(scale:0.6,color:"yellow",background:0,outline:false,font:"sans")
        let large=SubtitleAppearance(scale:1.75,color:"cyan",background:0.85,outline:true,font:"mono")
        let ordinary:[(String,Bool,SubtitleAppearance,Double)]=[("srt",false,small,0),("srt",true,small,0),("srt",true,large,0),
            ("ass",true,small,0),("ass",true,large,0),("srt",true,small,1.5),("hevc",true,small,0),("mov-text",true,small,0)]
        let cases=tailTrials>0 ? Array(repeating:("srt",true,small,1.5),count:tailTrials):ordinary
        for (trial,test) in cases.enumerated() {
            let (codec,normalized,appearance,delay)=test
            let began=Date()
            let input=root.appendingPathComponent("caption-streaming-\(codec).\(codec=="mov-text" ? "mp4":"mkv")")
            let requested=codec=="hevc" ? 5.75:3.25
            let engine=EmbeddedMediaEngine()
            defer {engine.stop()}
            do {
                let source=try await EmbeddedMediaEngine.inspect(input)
                guard source.audio.count==2,source.subtitles.count==2 else {throw CaptionFailure.probe}
                let audio=source.audio[1], subtitle=source.subtitles[1]
                let catalog=try await CaptionExtractor.catalog(input)
                let resolved=try catalog.selected(ordinal:1,vlcID:Int(subtitle.key.dropFirst(4)),language:subtitle.language,codec:subtitle.codec)
                let url=try await engine.start(input:input,deviceIP:"127.0.0.1",start:requested,videoMode:.hardwareH264,
                    audioID:Int(audio.key.dropFirst(4)),subtitleID:Int(subtitle.key.dropFirst(4)),style:appearance,
                    audioIndex:1,subtitleIndex:1,subtitleDelay:delay,video:source.video,selfTest:true,audioCodec:audio.codec,subtitleTrack:subtitle,normalizeOverlayInput:normalized,resolvedCaption:resolved)
                let capture=NativeStreamCapture()
                let (body,cors,eof)=try await capture.read(url)
                let name=tailTrials>0 ? "tail-trial-\(trial)":"\(codec)-\(normalized ? "normalized":"original")-\(appearance.color)\(delay == 0 ? "":"-delayed")"
                try body.write(to:documents.appendingPathComponent("text-overlay-streaming-\(name).mp4"))
                let expectedAnchor=normalized ? (codec=="hevc" ? 5.005:2.002):requested
                rows.append(["codec":codec,"normalized":normalized,"color":appearance.color,"delay":delay,"offset":engine.offset,"trial":trial,"bytes":body.count,"eof":eof,"cors":cors,"transportError":capture.errorCode,"producerState":engine.testingProducerState,"seconds":Date().timeIntervalSince(began),"passed":eof && body.count>4096 && engine.testingRenderDirectory==nil && engine.usesNormalizedOverlayInput==normalized && abs(engine.offset-expectedAnchor)<0.15])
            } catch {rows.append(["codec":codec,"normalized":normalized,"color":appearance.color,"delay":delay,"passed":false,"error":error.localizedDescription])}
        }
        return rows
    }

    /// Fetches the actual production playlists and subtitle fragments from the
    /// iOS LAN server while the linked FFmpeg is still processing the fixture.
    private static func progressiveHLS(input:URL) async throws -> (passed:Bool,firstSegmentSeconds:Double) {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("CastHLSValidation-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let fixtureText=directory.appendingPathComponent("captions.srt")
        let fixture=directory.appendingPathComponent("fixture.mkv")
        try Data("1\n00:00:00,500 --> 00:00:01,600\nEARLY\n\n2\n00:00:09,000 --> 00:00:10,300\nLATE\n".utf8).write(to:fixtureText)
        let mux=try CaptionProcess(["-hide_banner","-nostdin","-loglevel","error","-y","-i",input.path,"-i",fixtureText.path,
                                    "-map","0:v:0","-map","0:a:2","-map","1:s:0","-c:v","copy","-c:a","copy","-c:s","ass",fixture.path])
        defer { mux.stop() }
        try await mux.wait(seconds:15)
        let media=try await EmbeddedMediaEngine.inspect(fixture)
        let catalog=try await CaptionExtractor.catalog(fixture)
        guard let video=media.video,let track=catalog.tracks.first else {throw CaptionFailure.probe}
        let engine=EmbeddedMediaEngine()
        defer {engine.stop()}
        let start=ProcessInfo.processInfo.systemUptime
        let master=try await engine.startProgressiveCaptions(input:fixture,deviceIP:"127.0.0.1",start:0,video:video,audioIndex:0,copyAudio:true,track:track,delay:0,selfTest:true)
        let base=master.deletingLastPathComponent()
        func read(_ name:String) async throws -> String {
            let (bytes,response)=try await URLSession.shared.data(from:base.appendingPathComponent(name))
            guard let http=response as? HTTPURLResponse,http.statusCode==200,
                  http.value(forHTTPHeaderField:"Access-Control-Allow-Origin")=="*" else {throw CaptionFailure.network}
            return String(decoding:bytes,as:UTF8.self)
        }
        let startSeconds=ProcessInfo.processInfo.systemUptime-start
        let masterText=try await read("master.m3u8")
        let earlyVideo=try await read("media.m3u8")
        let earlyCaption=try await read("cue0.vtt")
        let ready=masterText.contains("TYPE=SUBTITLES") && !earlyVideo.contains("#EXT-X-ENDLIST") && earlyCaption.contains("\nEARLY\n")
        while ProcessInfo.processInfo.systemUptime-start<22 {
            try Task.checkCancellation()
            if engine.failed {throw CaptionFailure.process}
            let text=try await read("text.m3u8")
            if text.contains("#EXT-X-ENDLIST") {
                let phrases=try engine.progressiveCaptions?.phrases() ?? []
                let silent=try await read("cue6.vtt")
                return (ready && !silent.contains("-->") && phrases.contains{$0.text=="LATE" && abs($0.start-9)<0.2},startSeconds)
            }
            try await Task.sleep(nanoseconds:250_000_000)
        }
        throw CaptionFailure.timeout
    }
}
#endif
