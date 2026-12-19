#if CAST_ENGINE_TESTING
import Foundation
import MobileVLCKit
import UIKit
import MediaPlayer
import AVFAudio
import Darwin
import GoogleCast
import ObjectiveC

/// Exercises the actual iOS binary on synthetic fixtures in CI, without accounts or Cast devices.
@MainActor enum NativeEngineValidation {
    /// Simulators do not reliably authorize ActivityKit. Drive only that
    /// boundary; metadata, commands and the shared audio session remain real.
    @MainActor private final class ValidationPanel: CastPlaybackPanelPresenting {
        var onUnavailable:(()->Void)?
        var available=false
        var ended=false
        func publish(title:String,device:String,position:Double,duration:Double,playing:Bool,loading:Bool,step:Int) -> Bool {
            available
        }
        func end() { ended=true }
    }

    static func trace(_ text:String) { FileHandle.standardOutput.write(Data("Engine validation: \(text)\n".utf8)) }
    static func log(_ player:VLCMediaPlayer,to url:URL) {
        FileManager.default.createFile(atPath:url.path,contents:nil)
        guard let handle = try? FileHandle(forWritingTo:url) else { return }
        let logger = VLCFileLogger(fileHandle:handle); logger.level = .debug
        player.libraryInstance.loggers = [logger]
    }
    private static func rangeRecovery(documents:URL,port:UInt16) async {
        var rows:[[String:Any]]=[]
        for name in ["clean","fault"] {
            let repair=AudioRepairPipe()
            repair.testingAllowLoopbackSource=true
            defer { repair.stop() }
            do {
                guard let url=URL(string:"http://127.0.0.1:\(port)/native-\(name).mkv") else {throw EmbeddedMediaError.encoder}
                let output=try await repair.start(input:url,position:0,audioIndex:0,subtitleIndex:0,copyAudio:true)
                let config=URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest=20;config.timeoutIntervalForResource=40
                let session=URLSession(configuration:config)
                defer {session.invalidateAndCancel()}
                let (body,response)=try await session.data(from:output)
                try body.write(to:documents.appendingPathComponent("repair-range-\(name).mkv"),options:.atomic)
                let until=ProcessInfo.processInfo.systemUptime+3
                while !repair.finished && ProcessInfo.processInfo.systemUptime<until {try await Task.sleep(nanoseconds:50_000_000)}
                let ok=(response as? HTTPURLResponse)?.statusCode==200 && body.count>10_000_000 && repair.exitCode==0 && !repair.failed
                rows.append(["name":name,"passed":ok,"bytes":body.count,"exit":Int(repair.exitCode ?? -1)])
            } catch {
                rows.append(["name":name,"passed":false,"error":String(describing:type(of:error))])
            }
        }
        let file=documents.appendingPathComponent("repair-range-report.json")
        if let data=try? JSONSerialization.data(withJSONObject:rows){try? data.write(to:file,options:.atomic)}
    }

    private static func failedProducerCompletion(documents:URL) async -> Bool {
        let repair=AudioRepairPipe()
        defer { repair.stop() }
        let missing=documents.appendingPathComponent("missing-input-\(UUID().uuidString).mkv")
        repair.testingOutput=documents.appendingPathComponent("repair-expected-failure.mkv")
        var completions=0
        repair.onFinish={ failed,code in
            if failed,let code,code != 0 {completions+=1}
        }
        do {
            _=try await repair.start(input:missing,position:0,audioIndex:0,subtitleIndex:nil)
            for _ in 0..<50 {
                if repair.finished {break}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            return repair.finished && repair.failed && completions==1
        } catch {return false}
    }

    private static func stoppedProducerDoesNotNotify(documents:URL) async -> Bool {
        let repair=AudioRepairPipe()
        defer { repair.stop() }
        repair.testingOutput=documents.appendingPathComponent("cancelled-producer.mkv")
        var completions=0
        repair.onFinish={ _,_ in completions+=1 }
        do {
            _=try await repair.start(input:documents.appendingPathComponent("CodecSamples/truehd.mkv"),
                                     position:0,audioIndex:0,subtitleIndex:nil)
            repair.stop()
            let completionsAtStop=completions
            try await Task.sleep(nanoseconds:500_000_000)
            return completions==completionsAtStop
        } catch {return false}
    }

    static func run() async {
        let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        if let value=ProcessInfo.processInfo.environment["CAST_ENGINE_RANGE_PORT"], let port=UInt16(value), port>0 {
            await rangeRecovery(documents:documents,port:port)
        }
        if ProcessInfo.processInfo.environment["CAST_ENGINE_SEEKTEST"]=="1" {
            await seekTrials(documents:documents);return
        }
        let report = documents.appendingPathComponent("engine-validation.json")
        let input = documents.appendingPathComponent("h264-ac3.mkv")
        let output = documents.appendingPathComponent("converted.mp4")
        var result: [String:Any] = ["passed":false]
        // Google Cast imports both the generic GCKSession and GCKCastSession
        // callbacks under the same Swift name. An untyped protocol #selector
        // chooses the Cast-only overload, which this controller does not use.
        // Validate the generic selector against the SDK protocol at runtime.
        let suspendSelector=NSSelectorFromString("sessionManager:didSuspendSession:withReason:")
        let advertised=NSProtocolFromString("GCKSessionManagerListener").map {
            protocol_getMethodDescription($0,suspendSelector,false,true).name != nil
        } ?? false
        let suspensionDelegate=advertised && CastController.instancesRespond(to:suspendSelector)
        result["castSuspendProtocol"]=advertised
        result["castSuspendDelegate"]=suspensionDelegate
        result["castSuspendSelector"]=NSStringFromSelector(suspendSelector)
        let panel = ValidationPanel()
        let controls = LockScreenPlayback(panel:panel)
        controls.update(title:"Playback validation",device:"Synthetic receiver",position:42,duration:240,playing:true,loading:false,local:true)
        let metadata = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let nonMixable = AVAudioSession.sharedInstance().category == .playback && !AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers)
        let mediaControls = nonMixable && (metadata[MPMediaItemPropertyPlaybackDuration] as? Double) == 240 && (metadata[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double) == 42 && MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled
        result["systemMediaControls"] = mediaControls
        result["systemMediaSessionNonMixable"] = nonMixable
        CastAudioSession.shared.acquire("validation-preparation")
        panel.available=true
        controls.update(title:"Playback validation",device:"Synthetic receiver",position:43,duration:240,playing:true,loading:false,local:true)
        let panelOnly = controls.active && MPNowPlayingInfoCenter.default().nowPlayingInfo == nil &&
            !MPRemoteCommandCenter.shared().playCommand.isEnabled &&
            !MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled &&
            AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers)
        panel.available=false
        panel.onUnavailable?()
        let fallbackRearmed = MPRemoteCommandCenter.shared().playCommand.isEnabled &&
            (MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? 0) >= 43
        controls.clear()
        let preparationMixes=AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers)
        result["preparationAudioMixesAfterClear"] = preparationMixes
        let exclusiveControls = panelOnly && fallbackRearmed && panel.ended && !controls.active &&
            MPNowPlayingInfoCenter.default().nowPlayingInfo == nil
        result["exclusiveLockScreenControls"] = exclusiveControls
        CastAudioSession.shared.release("validation-preparation")
        do {
            let cadenceInput=documents.appendingPathComponent("CodecSamples/caption-hevc-eac3.mkv")
            let cadence=try? await CaptionExtractor.videoCadence(input:cadenceInput,codec:"hevc",width:1920,height:1080)
            let cadencePassed=cadence.map{abs($0.frameRate-24000.0/1001)<0.00001 && $0.fixedCadence} ?? false
            result["sourceCadenceProbe"]=["passed":cadencePassed,"fps":cadence?.frameRate ?? 0,"fixed":cadence?.fixedCadence ?? false]
            result["decoderTrial"]=await decoderTrial(documents:documents)
            trace("decoder")
            let repair = AudioRepairPipe()
            let repairedFile = documents.appendingPathComponent("repair-direct.mkv")
            repair.testingOutput = repairedFile
            var successfulCompletions=0
            repair.onFinish={ failed,code in
                if !failed && code==0 { successfulCompletions+=1 }
            }
            do {
                _ = try await repair.start(input:documents.appendingPathComponent("CodecSamples/truehd.mkv"),position:0,audioIndex:0,subtitleIndex:nil)
                for _ in 0..<300 { if repair.finished { break }; try await Task.sleep(nanoseconds:100_000_000) }
                let checked = try await EmbeddedMediaEngine.inspect(repairedFile)
                let metrics=repair.productionMetrics() ?? [:]
                let measured=(Double(metrics["mediaSeconds"] ?? "") ?? 0)>0 && (Double(metrics["wallSeconds"] ?? "") ?? 0)>0 && (Int(metrics["bytes"] ?? "") ?? 0)>0
                result["decoder"] = ["passed":!repair.failed && repair.finished && measured && successfulCompletions==1,"audio":checked.audioCodecsDescription,"video":checked.videoDescription,"metrics":metrics,"successCallbacks":successfulCompletions]
                trace("producer statistics \(measured ? "passed":"failed")")
            } catch { result["decoder"] = ["passed":false,"error":error.localizedDescription] }
            repair.stop()
            let completionFailure=await failedProducerCompletion(documents:documents)
            result["failedProducerCompletion"]=completionFailure
            let stoppedProducerQuiet=await stoppedProducerDoesNotNotify(documents:documents)
            result["stoppedProducerQuiet"]=stoppedProducerQuiet
            trace("core conversion")
            let source = VLCMedia(url:input)
            source.addOption(":sout=#transcode{acodec=mp4a,ab=192,channels=2}:std{access=file,mux=avformat{mux=mp4,options={movflags=frag_keyframe+empty_moov+default_base_moof}},dst=\(output.path)}")
            source.addOption(":no-sout-all")
            let player = VLCMediaPlayer(options:["--quiet","--no-video-title-show"])
            player.media = source
            player.play()
            for i in 0..<200 {
                try await Task.sleep(nanoseconds:100_000_000)
                if player.state == .error { throw NSError(domain:"NativeEngine",code:1,userInfo:[NSLocalizedDescriptionKey:"Conversion failed"]) }
                if i > 5 && (player.state == .ended || player.state == .stopped) { break }
            }
            player.stop()
            let media = VLCMedia(url:output)
            media.parse(options:VLCMediaParsingOptions(rawValue:0))
            for _ in 0..<100 {
                if media.parsedStatus == .done { break }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            let tracks = (media.tracksInformation as? [[String:Any]] ?? []).map { track -> [String:Any] in
                let code = (track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value ?? 0
                let codec = String(bytes:(0..<4).map { UInt8((code >> ($0*8)) & 255) },encoding:.ascii) ?? ""
                return ["type":track[VLCMediaTracksInformationType] as? String ?? "", "codec":codec,
                        "channels":(track[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue ?? 0]
            }
            result["tracks"] = tracks
            result["bytes"] = (try FileManager.default.attributesOfItem(atPath:output.path)[.size] as? NSNumber)?.intValue ?? 0
            let decoderPassed=(result["decoder"] as? [String:Any])?["passed"] as? Bool == true
            result["passed"] = decoderPassed && completionFailure && stoppedProducerQuiet && suspensionDelegate && mediaControls && exclusiveControls && preparationMixes && cadencePassed && tracks.contains { ($0["codec"] as? String) == "h264" } && tracks.contains { ($0["codec"] as? String) == "mp4a" && ($0["channels"] as? Int) == 2 }
            let inspected = try await EmbeddedMediaEngine.inspect(input)
            result["inputAudio"] = inspected.audioCodecsDescription
            result["inputVideoConversion"] = inspected.requiresVideoConversion
            var gatewayResults: [[String:Any]] = []
            let scenarios: [(EmbeddedMediaEngine.VideoMode,Bool,Bool)] = [(.copy,false,false),(.hardwareH264,false,false),(.softwareVP8,false,false),(.copy,true,false),(.copy,true,true)]
            for (mode,repairAudio,httpsInput) in scenarios {
                trace("gateway \(gatewayResults.count) begin")
                let engine = EmbeddedMediaEngine()
                do {
                    let began = Date()
                    let fixture = URL(string:"https://raw.githubusercontent.com/DonPick98/stremio-cast-bridge-ios/f14b900daaeae97a4970eea66b804ded21d9a82a/Tests/CodecSamples/h264-ac3.mkv")!
                    let source = httpsInput ? fixture : repairAudio ? documents.appendingPathComponent("CodecSamples/truehd.mkv") : input
                    let url = try await engine.start(input:source,deviceIP:"127.0.0.1",start:0,videoMode:mode,audioID:nil,subtitleID:nil,style:SubtitleAppearance(),repairAudio:repairAudio,selfTest:true)
                    trace("gateway \(gatewayResults.count) ready")
                    let capture = NativeStreamCapture()
                    let (body,cors,eof) = try await capture.read(url)
                    let suffix = mode == .softwareVP8 ? "webm" : "mp4"
                    let file = documents.appendingPathComponent("gateway-\(gatewayResults.count).\(suffix)")
                    try body.write(to:file)
                    let checked = try await EmbeddedMediaEngine.inspect(file)
                    gatewayResults.append(["mode":String(describing:mode),"audioRepair":repairAudio,"httpsInput":httpsInput,"bytes":body.count,"cors":cors,"eof":eof,"seconds":Date().timeIntervalSince(began),"description":checked.videoDescription,"audio":checked.audioCodecsDescription,"passed":cors && eof && !checked.audio.isEmpty])
                } catch {
                    gatewayResults.append(["mode":String(describing:mode),"passed":false,"error":error.localizedDescription])
                }
                engine.stop()
                trace("gateway \(gatewayResults.count) complete")
            }
            result["gateway"] = gatewayResults
            result["passed"] = (result["passed"] as? Bool == true) && gatewayResults.allSatisfy{$0["passed"] as? Bool == true}
            let captionSync = try await captionProbe(documents:documents,input:input)
            let textOverlay=try await textOverlayProbe(documents:documents)
            result["textOverlay"]=textOverlay
            let textOverlayVP8=try await textOverlayProbe(documents:documents,mode:.softwareVP8)
            result["textOverlayVP8"]=textOverlayVP8
            result["passed"]=(result["passed"] as? Bool == true) && (textOverlayVP8["passed"] as? Bool == true)
            result["passed"]=(result["passed"] as? Bool == true) && (textOverlay["passed"] as? Bool == true)
            result["captionSync"] = captionSync
            result["passed"] = (result["passed"] as? Bool == true) && (captionSync["passed"] as? Bool == true)
            let independent = try await CaptionIntegrationValidation.run(documents:documents)
            result["independentCaptions"] = independent
            result["passed"] = (result["passed"] as? Bool == true) && (independent["passed"] as? Bool == true)
            trace("quality and seek regressions")
            let quality = await qualityProbe(documents:documents)
            result["quality"] = quality
            result["passed"] = (result["passed"] as? Bool == true) && quality.count == 10 && quality.allSatisfy{$0["passed"] as? Bool == true}
            trace("codec matrix")
            let matrix = await NativeCodecMatrixValidation.run(documents:documents)
            if !matrix.isEmpty {
                result["matrix"] = matrix
                result["passed"] = (result["passed"] as? Bool == true) && matrix.count == 35 && matrix.allSatisfy { $0["passed"] as? Bool == true }
                trace("background conversion")
                let background = try await backgroundProbe(documents:documents)
                result["background"] = background
                result["passed"] = (result["passed"] as? Bool == true) && (background["passed"] as? Bool == true)
            }
        } catch { result["passed"] = false; result["error"] = "Native codec probe failed: \(error.localizedDescription)" }
        if let data = try? JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]) { try? data.write(to:report,options:.atomic) }
    }
    private static func captionProbe(documents:URL,input:URL) async throws -> [String:Any] {
        let engine = EmbeddedMediaEngine(); defer { engine.stop() }
        let caption = "WEBVTT\n\n00:00:04.000 --> 00:00:06.000\nCaption sync sample\n\n"
        let stream = try await engine.start(input:input,deviceIP:"127.0.0.1",start:1.25,videoMode:.copy,audioID:nil,subtitleID:nil,style:SubtitleAppearance(),captions:[1:caption],subtitleDelay:30,selfTest:true)
        let attached=try engine.attachCaptionsBeforeLoad([2:caption],delay:30)
        guard attached,let embeddedID=engine.captionID(kind:2,delay:30.5),let embeddedURL=engine.captionURLs[embeddedID] else { throw EmbeddedMediaError.encoder }
        let (embeddedData,embeddedResponse)=try await URLSession.shared.data(from:embeddedURL)
        let firstAttached=try WebVTTTimeline.phrases(String(decoding:embeddedData,as:UTF8.self)).first?.start
        let attachedPassed=abs((firstAttached ?? -1)+engine.offset-34.5)<0.001 && (embeddedResponse as? HTTPURLResponse)?.statusCode==200 && engine.streamURL==stream && (0...1.50).contains(engine.offset)
        var checks:[[String:Any]] = []
        for delay in [30.0,30.5,29.5] {
            guard let id = engine.captionID(kind:1,delay:delay), let url = engine.captionURLs[id] else { throw EmbeddedMediaError.encoder }
            let (data,response) = try await URLSession.shared.data(from:url)
            let text = String(decoding:data,as:UTF8.self)
            let actual=try WebVTTTimeline.phrases(text).first?.start
            checks.append(["delay":delay,"id":id,"passed":(response as? HTTPURLResponse)?.statusCode == 200 && abs((actual ?? -1)+engine.offset-4-delay)<0.001 && text.contains("Caption sync sample")])
        }
        let (body,_,eof) = try await NativeStreamCapture().read(stream)
        let lateRejected = !(try engine.attachCaptionsBeforeLoad([2:caption],delay:30))
        engine.stop()
        let stoppedRejected = !(try engine.attachCaptionsBeforeLoad([2:caption],delay:30))
        let passed = engine.captionURLs.count == 42 && checks.allSatisfy{$0["passed"] as? Bool == true} && eof && body.count > 4096 && attachedPassed && lateRejected && stoppedRejected
        return ["passed":passed,"variants":engine.captionURLs.count,"checks":checks,"videoPreserved":eof && body.count > 4096,"beforeFirstLoad":attachedPassed,"consumedRejected":lateRejected,"stoppedRejected":stoppedRejected]
    }
    private static func qualityProbe(documents:URL) async -> [[String:Any]] {
        let cases:[(String,String,EmbeddedMediaEngine.VideoMode,Double,Int)] = [
            ("copy1080","1080-23976",.copy,0,0),("h2641080","1080-23976",.hardwareH264,0,0),
            ("h26425","25",.hardwareH264,0,0),("h2642997","2997",.hardwareH264,0,0),
            ("vp82997","2997",.softwareVP8,0,0),("h26472060","720-60",.hardwareH264,0,0),
            ("seekTrueHD","seek",.copy,5.5,0),("seekAAC","seek",.copy,5.5,1),
            ("legacyASP","legacy-asp",.ffmpegH264,0,0),("legacyASPSeek","legacy-asp",.ffmpegH264,3.25,1)
        ]
        var rows:[[String:Any]] = []
        for (name,fixture,mode,offset,audioIndex) in cases {
            let engine = EmbeddedMediaEngine(); defer { engine.stop() }
            do {
                let input = documents.appendingPathComponent("CodecSamples/quality-\(fixture).mkv")
                let original = try await EmbeddedMediaEngine.inspect(input)
                let audio = original.audio[audioIndex], repair = AudioRepairPipe.required(audio.codec)
                let id = Int(audio.key.dropFirst(4))
                let copyAudio = audio.codec == "aac" && (audio.channels ?? 0) <= 2
                let url = try await engine.start(input:input,deviceIP:"127.0.0.1",start:offset,videoMode:mode,audioID:id,subtitleID:nil,style:SubtitleAppearance(),copyAudio:copyAudio,repairAudio:repair,audioIndex:audioIndex,video:original.video,selfTest:true)
                let capture = NativeStreamCapture()
                let (body,_,eof) = try await capture.read(url)
                let suffix = mode == .softwareVP8 ? "webm" : "mp4"
                let file = "quality-output-\(name).\(suffix)"
                try body.write(to:documents.appendingPathComponent(file))
                let source = "quality-input-\(fixture).mkv"
                if !FileManager.default.fileExists(atPath:documents.appendingPathComponent(source).path) { try FileManager.default.copyItem(at:input,to:documents.appendingPathComponent(source)) }
                let positionOK = mode == .copy ? (engine.offset<=offset+0.25 && offset-engine.offset<=30) : (engine.offset==offset)
                rows.append(["name":name,"file":file,"source":source,"offset":engine.offset,"requestedOffset":offset,"copyVideo":mode == .copy,"tone":audioIndex == 1 ? 440 : 880,"duration":max(0,original.duration-engine.offset),"passed":positionOK && eof && body.count > 4096,"bytes":body.count,"eof":eof,"transportError":capture.errorCode])
            } catch { rows.append(["name":name,"passed":false,"error":error.localizedDescription]) }
        }
        return rows
    }
    private static func textOverlayProbe(documents:URL,mode:EmbeddedMediaEngine.VideoMode = .ffmpegH264) async throws -> [String:Any] {
        let input=documents.appendingPathComponent("CodecSamples/caption-hevc-eac3.mkv")
        let source=try await EmbeddedMediaEngine.inspect(input)
        guard source.audio.count>1,let subtitle=source.subtitles.first else{throw EmbeddedMediaError.metadata}
        let engine=EmbeddedMediaEngine();defer{engine.stop()}
        let url=try await engine.start(input:input,deviceIP:"127.0.0.1",start:3.25,videoMode:mode,audioID:Int(source.audio[1].key.dropFirst(4)),subtitleID:Int(subtitle.key.dropFirst(4)),style:SubtitleAppearance(),audioIndex:1,subtitleIndex:0,subtitleDelay:0.5,video:source.video,selfTest:true,audioCodec:source.audio[1].codec,subtitleTrack:subtitle)
        let directory=engine.testingRenderDirectory
        let audioEncoder=engine.testingSoftwareAudioEncoder ?? "aac"
        let (body,_,eof)=try await NativeStreamCapture().read(url)
        try body.write(to:documents.appendingPathComponent(mode == .softwareVP8 ? "text-overlay-delay.webm":"text-overlay-delay.mp4"))
        engine.stop()
        for _ in 0..<100 {
            if engine.testingStopCompleted {break}
            try await Task.sleep(nanoseconds:50_000_000)
        }
        let cleaned=directory.map{!FileManager.default.fileExists(atPath:$0.path)} ?? false
        return ["passed":eof && cleaned && engine.testingStopCompleted,"cleanup":cleaned,"delay":0.5,"position":3.25,"audioEncoder":audioEncoder]
    }

    /// Isolate decoder preroll from encoder time-base rounding. Production
    /// flags remain unchanged; the independent frame gate evaluates each file.
    private static func seekTrials(documents:URL) async {
        let input=documents.appendingPathComponent("CodecSamples/caption-hevc-eac3.mkv")
        var rows:[[String:Any]]=[]
        for encoder in ["ffv1","rawvideo"] {
        for (variant,software,clock) in [("baseline",false,false),("software",true,false),("clock",false,true),("software-clock",true,true)] {
            let engine=EmbeddedMediaEngine()
            let name=encoder+"-"+variant
            engine.testingFFV1=encoder=="ffv1"
            engine.testingSoftwareDecoder=software;engine.testingFineEncoderClock=clock
            var row:[String:Any]=["name":name,"softwareDecoder":software,"fineClock":clock]
            do {
                let source=try await EmbeddedMediaEngine.inspect(input)
                guard source.audio.count>1,let subtitle=source.subtitles.first else {throw EmbeddedMediaError.metadata}
                let audio=source.audio[1]
                let url=try await engine.start(input:input,deviceIP:"127.0.0.1",start:3.25,videoMode:.hardwareH264,audioID:Int(audio.key.dropFirst(4)),subtitleID:Int(subtitle.key.dropFirst(4)),style:SubtitleAppearance(),copyAudio:false,audioIndex:1,subtitleIndex:0,video:source.video,selfTest:true,audioCodec:audio.codec,subtitleTrack:subtitle)
                guard engine.usesPreciseOverlay else {throw EmbeddedMediaError.metadata}
                let (body,_,eof)=try await NativeStreamCapture().read(url)
                try body.write(to:documents.appendingPathComponent("seek-trial-"+name+".mp4"))
                row["captured"]=eof;row["bytes"]=body.count
            } catch {row["captured"]=false;row["code"]="conversion"}
            engine.stop();rows.append(row)
            let report:[String:Any]=["preciseOverlay":true,"position":3.25,"trials":rows]
            if let data=try? JSONSerialization.data(withJSONObject:report,options:.prettyPrinted) {
                try? data.write(to:documents.appendingPathComponent("seek-trials.json"),options:.atomic)
            }
        }
        }
        let pipe=AudioRepairPipe()
        let output=documents.appendingPathComponent("seek-trial-libass.mp4")
        pipe.testingOutput=output;pipe.testingASSInput=input
        var row:[String:Any]=["name":"libass","localSyntheticOnly":true]
        do {
            let source=try await EmbeddedMediaEngine.inspect(input)
            _=try await pipe.start(input:input,position:3.25,audioIndex:1,subtitleIndex:nil,transcodeVideo:source.video)
            for _ in 0..<600 {
                if pipe.finished {break}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            row["captured"]=pipe.finished && !pipe.failed
            row["exitCode"]=pipe.exitCode ?? -1
        } catch {row["captured"]=false;row["code"]="conversion"}
        pipe.stop();rows.append(row)
        let report:[String:Any]=["preciseOverlay":true,"position":3.25,"trials":rows]
        if let data=try? JSONSerialization.data(withJSONObject:report,options:.prettyPrinted) {
            try? data.write(to:documents.appendingPathComponent("seek-trials.json"),options:.atomic)
        }
    }

    /// Four-second synthetic A/B. These CPU figures describe this process in
    /// the simulator, not phone battery life or proof of hardware use.
    private static func decoderTrial(documents:URL) async -> [String:Any] {
        func cpu()->Double? {
            var usage=rusage()
            guard getrusage(RUSAGE_SELF,&usage)==0 else{return nil}
            return Double(usage.ru_utime.tv_sec+usage.ru_stime.tv_sec)+Double(usage.ru_utime.tv_usec+usage.ru_stime.tv_usec)/1_000_000
        }
        let input=documents.appendingPathComponent("CodecSamples/caption-hevc-eac3.mkv")
        let format=VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:24000.0/1001)
        var trials:[[String:Any]]=[]
        for requested in [false,true] {
            let name=requested ? "videotoolbox":"baseline"
            let pipe=AudioRepairPipe()
            pipe.testingOutput=documents.appendingPathComponent("decoder-trial-"+name+".mkv")
            pipe.testingVideoToolboxDecoder=requested;pipe.testingDuration=4
            let began=Date(),before=cpu()
            var item:[String:Any]=["name":name,"requestedVideoToolbox":requested]
            do {
                _=try await pipe.start(input:input,position:0,audioIndex:1,subtitleIndex:nil,transcodeVideo:format)
                for _ in 0..<600 {
                    if pipe.finished {break}
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                item["status"]=pipe.finished && !pipe.failed ? "success":"unavailable"
                item["exitCode"]=pipe.exitCode ?? -1
                item["metrics"]=pipe.productionMetrics() ?? [:]
            } catch {
                item["status"]="unavailable"
                item["code"]=(error as? EmbeddedMediaError).map{String(describing:$0)} ?? "other"
            }
            if let before,let after=cpu() {item["cpuSeconds"]=max(0,after-before)}
            item["wallSeconds"]=Date().timeIntervalSince(began)
            pipe.stop();trials.append(item)
            let report:[String:Any]=["productionDecoderUnchanged":true,"seconds":4,"trials":trials]
            if let data=try? JSONSerialization.data(withJSONObject:report,options:.prettyPrinted) {
                try? data.write(to:documents.appendingPathComponent("decoder-trial.json"),options:.atomic)
            }
        }
        return ["productionDecoderUnchanged":true,"seconds":4,"trials":trials]
    }

    private static func backgroundProbe(documents:URL) async throws -> [String:Any] {
        let engine = EmbeddedMediaEngine(); defer { engine.stop() }
        let input = documents.appendingPathComponent("CodecSamples/background-probe.mkv")
        let format=try await EmbeddedMediaEngine.inspect(input).video
        let url = try await engine.start(input:input,deviceIP:"127.0.0.1",start:0,videoMode:.ffmpegH264,audioID:nil,subtitleID:nil,style:SubtitleAppearance(),video:format,selfTest:true)
        let pauseTest = Task { @MainActor in
            try? await Task.sleep(nanoseconds:12_000_000_000)
            guard !Task.isCancelled else { return (false,false) }
            engine.setReceiverPaused(true)
            // A TCP send already in flight can complete after pause. Wait for
            // that actual operation to drain before measuring the plateau.
            var drained = false
            for _ in 0..<100 {
                if await engine.testingPauseDrained() { drained = true; break }
                try? await Task.sleep(nanoseconds:100_000_000)
            }
            let settled = await engine.testingDeliveredBytes()
            try? await Task.sleep(nanoseconds:500_000_000)
            let paused = await engine.testingDeliveredBytes() == settled && drained
            engine.setReceiverPaused(false)
            var resumed = false
            for _ in 0..<40 {
                if await engine.testingDeliveredBytes() > settled { resumed = true; break }
                try? await Task.sleep(nanoseconds:100_000_000)
            }
            // Reproduce a resume arriving before the asynchronous pause is applied.
            engine.setReceiverPaused(true)
            engine.setReceiverPaused(false)
            try? await Task.sleep(nanoseconds:2_000_000_000)
            return (paused,resumed)
        }
        defer { pauseTest.cancel() }
        let ready = try JSONSerialization.data(withJSONObject:["url":url.absoluteString])
        try ready.write(to:documents.appendingPathComponent("background-ready.json"),options:.atomic)
        let network = documents.appendingPathComponent("background-network.json")
        for _ in 0..<1800 {
            if FileManager.default.fileExists(atPath:network.path) { break }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        let data = try Data(contentsOf:network)
        let metrics = try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]
        let offscreen = UIApplication.shared.applicationState == .background
        let helper = engine.testingBackgroundHelperPlaying
        let bytes = metrics["bytes"] as? Int ?? 0
        let seconds = metrics["seconds"] as? Double ?? 0
        let span = metrics["dataSpan"] as? Double ?? 0
        let lateBytes = metrics["lateBytes"] as? Int ?? 0
        let producerState = engine.testingProducerState
        let pauseResult = await pauseTest.value
        let pauseResume = pauseResult.0 && pauseResult.1
        engine.stop()
        for _ in 0..<50 { if engine.testingStopCompleted { break }; try await Task.sleep(nanoseconds:100_000_000) }
        let stopped = engine.testingStopCompleted
        return ["mode":"ffmpegH264","passed":offscreen && helper && stopped && pauseResume && bytes > 4096 && seconds >= 60 && span >= 55 && lateBytes > 4096,"offscreen":offscreen,"audioHelperPlaying":helper,"producerState":producerState,"pauseResume":pauseResume,"pauseAcknowledged":pauseResult.0,"resumeAcknowledged":pauseResult.1,"stoppedCleanly":stopped,"bytesReadExternally":bytes,"seconds":seconds,"dataSpan":span,"lateBytes":lateBytes,"network":metrics]
    }
}

final class NativeStreamCapture: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private(set) var errorCode = 0
    private var continuation: CheckedContinuation<(Data,Bool,Bool),Error>?
    private var body = Data()
    private var cors = false
    private var session: URLSession?
    func read(_ url: URL) async throws -> (Data,Bool,Bool) {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 40; config.timeoutIntervalForRequest = 20
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration:config,delegate:self,delegateQueue:queue)
            self.session = session
            session.dataTask(with:url).resume()
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        cors = http?.statusCode == 200 && http?.value(forHTTPHeaderField:"Access-Control-Allow-Origin") == "*"
        completionHandler(cors ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.append(data.prefix(max(0,33_554_432-body.count)))
        if body.count >= 33_554_432 { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        errorCode = (error as NSError?)?.code ?? 0
        let c = continuation; continuation = nil
        if body.count > 4096 { c?.resume(returning:(body,cors,error == nil)) }
        else { c?.resume(throwing:EmbeddedMediaError.encoder) }
        session.finishTasksAndInvalidate(); self.session = nil
    }
}
#endif



