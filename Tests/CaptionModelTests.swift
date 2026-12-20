import Foundation
@main struct CaptionModelTests{
    static func checkStartupIdentity()throws{
        for label in ["Italiano · SDH","Italiano [Forced]","FORZATI","forzato","forzate","sign","signs",
                      "Cartelli","Songs","Commentary","Commento","Consign","significato"] {
            precondition(PlaybackPreferences.partialSubtitle(label) == !SubtitleAutoSync.usableLabel(label))
        }
        func vlc(_ language:String="it",_ label:String="Italiano") -> RDTrack {
            RDTrack(key:"vlc_5",language:language,label:label,codec:"subt")
        }
        func track(_ language:String="ita",_ codec:String="subrip",ordinal:Int=0,forced:Bool=false)->CaptionTrack {
            CaptionTrack(index:ordinal+3,ordinal:ordinal,codec:codec,language:language,title:"",sourceStartTime:0,isForced:forced)
        }
        func match(_ tracks:[CaptionTrack],_ requested:RDTrack=vlc())->CaptionTrack? {
            try? CaptionCatalog(tracks:tracks,fonts:[]).startupTrack(ordinal:0,track:requested)
        }
        let manifest = #"#EXT-X-STREAM-INF:BANDWIDTH=400000,CODECS="hvc1.1.4.L60.B01,mp4a.40.2""#
        let codecs=try CaptionPlaylistWindow.codecs(master:manifest,hevc:true)
        precondition(codecs=="hvc1.1.4.L60.B01,mp4a.40.2")
        precondition((try? CaptionPlaylistWindow.codecs(master:manifest,hevc:false))==nil)
        precondition((try? CaptionPlaylistWindow.codecs(master:"#EXTM3U",hevc:true))==nil)
        let items=[track(),track("eng",ordinal:1),track("ita","hdmv_pgs_subtitle",ordinal:2),
                   track(ordinal:3),track(ordinal:4),track(ordinal:5),track(ordinal:6)]
        let choices=items.map { RDTrack(key:"vlc_\($0.index)",language:"ita",label:"Italiano",codec:$0.codec) }
        let group=CaptionCatalog(tracks:items,fonts:[]).scanGroup(selected:items[5],choices:choices)
        precondition(group.map{$0.ordinal} == [5,0,3,4])
        precondition(CaptionDocumentCache.scanKey("key") != "key")
        precondition(match([track()])==track())
        precondition(match([track("eng"),track(ordinal:1)])==nil)
        precondition(match([track(ordinal:1)])==nil && match([track("ita","ass")])==nil)
        precondition(match([track(forced:true)])==nil)
        precondition(match([track(forced:true)],vlc("it","Forced")) != nil)
        for language in ["","und","zxx","mul","mis","unknown","-","en","off","unk","xxx"] {
            precondition(match([track(language)])==nil && match([track()],vlc(language))==nil)
            precondition(language=="en" || match([track(language)],vlc(language))==nil)
        }
        let a=URL(string:"https://example.invalid/a.mkv")!,b=URL(string:"https://example.invalid/b.mkv")!
        let key=CaptionDocumentCache.startupKey(input:a,downloadID:"a",ordinal:0,track:vlc())
        precondition(key != CaptionDocumentCache.key(input:a,track:vlc().key))
        precondition(key != CaptionDocumentCache.startupKey(input:a,downloadID:"b",ordinal:0,track:vlc()))
        precondition(key != CaptionDocumentCache.startupKey(input:b,downloadID:"a",ordinal:0,track:vlc()))
        precondition(key != CaptionDocumentCache.startupKey(input:a,downloadID:"a",ordinal:1,track:vlc()))
        precondition(key != CaptionDocumentCache.startupKey(input:a,downloadID:"a",ordinal:0,track:vlc("en")))
    }
    static func checkMetadataGate(){
        precondition(CaptionStartupIssue.interrupted.retry == .bounded)
        for error in [CaptionFailure.metadataParse,.metadataUnavailable,.probe,.process,.timeout] {
            let issue=CaptionStartupIssue(error)
            precondition(issue.retry == .bounded && !issue.message.contains("file intero"))
        }
        for error in [CaptionFailure.track,.input,.network] {
            precondition(CaptionStartupIssue(error).retry == .unavailable)
        }
        for error in [CaptionFailure.document,.unsupported,.limit] {
            let issue=CaptionStartupIssue(error)
            precondition(issue.retry == .manualScan && issue.message.contains("file intero"))
        }
        // Native completion may precede media-info publication. Re-read only
        // the same completed session; a parser failure is terminal even with 0.
        let gate=CaptionMetadataGate.action
        precondition(gate(0,-1,4) == .wait && gate(1,-1,1) == .wait)
        precondition(gate(2,0,1) == .read && gate(2,0,0.01) == .read)
        precondition(gate(2,0,0) == .unavailable && gate(2,0,-0.01) == .unavailable)
        precondition(gate(3,0,3) == .parseFailed && gate(3,-1,3) == .processFailed)
        precondition(gate(2,1,1) == .processFailed && gate(1,-1,0) == .expired)
        precondition(gate(2,0,.nan) == .unavailable)
    }
    static func checkLandingCues()throws{
        let prior="""
        WEBVTT

        00:00:00.500 --> 00:00:01.100
        Old

        01
        00:00:01.605 --> 00:00:02.405 align:start
        <i>Testo</i>

        00:00:02.600 --> 00:00:03.100
        Next

        00:00:07.705 --> 00:00:08.505
        Altro

        """
        let cues=try WebVTTTimeline.segmentCues(prior,delay:0)
        let first=WebVTTTimeline.landingCues(cues,from:0,to:2.007,delay:0)
        precondition(first.count==1 && first[0].start==0 && abs(first[0].end-0.398)<0.001)
        precondition(first[0].block.contains("align:start\n<i>Testo</i>"))
        let second=WebVTTTimeline.landingCues(cues,from:5.32,to:13.333,delay:0)
        precondition(second.count==1 && second[0].start==0 && abs(second[0].end-0.492)<0.001)
        precondition(WebVTTTimeline.landingCues(cues,from:5.32,to:2.007,delay:0).isEmpty)
        precondition(WebVTTTimeline.landingCues(cues,from:0,to:2.405,delay:0).isEmpty)
        let fresh=try WebVTTTimeline.segmentCues("WEBVTT\n\n00:00:00.000 --> 00:00:00.400\n<i>Testo</i>\n\n00:00:00.000 --> 00:00:00.400\nVoce diversa\n\n00:00:00.593 --> 00:00:01.093\nNext\n",delay:0)
        let merged=WebVTTTimeline.withLandingCues(first,journal:fresh)
        precondition(merged.count==3 && merged[0].block==first[0].block && merged[1].block.contains("Voce diversa"))
        let delayed=try WebVTTTimeline.segmentCues(prior,delay:0.6)
        let shifted=WebVTTTimeline.landingCues(delayed,from:0,to:2.007,delay:0.6)
        precondition(shifted.count==1 && abs(shifted[0].start-0.198)<0.001 && abs(shifted[0].end-0.998)<0.001)
        let early=try WebVTTTimeline.segmentCues(prior,delay:-0.6)
        precondition(WebVTTTimeline.landingCues(early,from:0,to:2.007,delay:-0.6).isEmpty)
    }
    static func main()throws{
        let atSeek = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nold\n\n00:36:59.000 --> 00:37:02.000\nactive\n\n00:37:03.000 --> 00:37:04.000\nnext\n\n"
        let seekOutput = String(decoding:try WebVTTTimeline.rebased(atSeek,offset:2220.083),as:UTF8.self)
        precondition(!seekOutput.contains("old"))
        precondition(seekOutput.contains("00:00:00.000 --> 00:00:01.917\nactive"))
        precondition(seekOutput.contains("00:00:02.917 --> 00:00:03.917\nnext"))
        try checkStartupIdentity()
        checkMetadataGate()
        try checkLandingCues()
        precondition(CaptionTrack.canonicalCodec("SSA ") == "ass")
        precondition(CaptionTrack.canonicalCodec("srt\0") == "subrip")
        precondition(CaptionTrack.canonicalCodec("WEBV") == "webvtt")
        precondition(!CaptionTrack.isTextCodec("bdpg"))
        precondition(CaptionPlaylistWindow.historySeconds(bytes:128*1024*1024)==30)
        precondition(CaptionPlaylistWindow.historySeconds(bytes:200*1024*1024)==8)
        for delay in [-3.0,-1.0,0.0,1.5,3.0] {
            var next=0,end=0.0
            for n in 1...130 {
                let base=max(0,n-60)
                let rows=(base..<n).map { "#EXTINF:1.000000,\nvideo\($0).m4s\n" }.joined()
                let manifest="#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXT-X-MEDIA-SEQUENCE:\(base)\n"+rows
                let result=try CaptionPlaylistWindow.parse(manifest,next:next,publishedEnd:end,delay:delay,finished:n==130)
                for fragment in result.segments {
                    precondition(fragment.name=="video\(next).m4s" && fragment.start==Double(next))
                    end=fragment.end; next+=1
                }
                if n<130 { precondition(next<=max(0,n-max(1,Int(-delay)))) }
            }
            precondition(next==130 && end==130)
        }
        let gap="#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXT-X-MEDIA-SEQUENCE:4\n#EXTINF:1,\nvideo4.m4s\n"
        do { _=try CaptionPlaylistWindow.parse(gap,next:2,publishedEnd:2,delay:0,finished:false)
            preconditionFailure("Missing video segment accepted")
        } catch CaptionFailure.document {}
        let preferences=UserDefaults(suiteName:"caption-full-"+UUID().uuidString)!
        let choices=[RDTrack(key:"forced",language:"eng",label:"English Signs & Songs",codec:"ssa"),RDTrack(key:"full",language:"eng",label:"English Full",codec:"ssa")]
        precondition(PlaybackPreferences.subtitle(choices,external:false,handoff:"en",defaults:preferences)=="full")
        precondition(PlaybackPreferences.subtitleDetail(choices[0])=="English Signs & Songs")
        precondition(PlaybackPreferences.subtitle([choices[0]],external:false,handoff:"en",defaults:preferences)=="forced")
        // The old direct FFmpeg VTT path includes a zero-duration cue, a
        // blank paragraph and drawing coordinates for this valid ASS script.
        let fixture=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/captions-degenerate.ass")
        let converted=try SubtitleDocument.embeddedASS(Data(contentsOf:fixture))
        precondition(converted.events==8 && converted.skipped==3)
        precondition(converted.text.components(separatedBy:"-->").count==6)
        precondition(converted.text.contains("Valid\nSecond line") && converted.text.contains("Spoken text"))
        precondition(converted.text.contains("00:00:09.990 --> 00:00:12.000"))
        precondition(converted.text.contains("Overlap, with comma &amp; &lt;literal&gt;"))
        precondition(!converted.text.contains("m 0 0") && !converted.text.contains("Zero") && !converted.text.contains("Hidden comment"))
        // Higher-precision imported ASS is handled by our parser, but stays
        // outside the native mux fixture (ASS packets use centiseconds).
        let rounding=try SubtitleDocument.embeddedASS(Data("[Events]\nDialogue: 0,0:00:09.9999,0:00:12.00,Default,,0,0,0,,Rounding".utf8))
        precondition(rounding.text.contains("00:00:10.000 --> 00:00:12.000"))
        let original=try SubtitleDocument.normalize(Data(contentsOf:fixture))
        precondition(original==converted.text)
        let shift=try WebVTTTimeline.rebased(converted.text,offset:7,delay:0)
        precondition(String(decoding:shift,as:UTF8.self).contains("00:00:00.000 --> 00:00:02.000"))
        for invalid in ["[Events]\nDialogue: 0,0:00:01.00,0:00:01.00,Default,,0,0,0,,zero", "[Events]\nComment: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,hidden"] {
            do{_=try SubtitleDocument.embeddedASS(Data(invalid.utf8));preconditionFailure("Unusable ASS accepted")}catch{}
        }
        let data=Data(#"{"streams":[{"index":0,"codec_type":"video","codec_name":"hevc"},{"index":4,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle","tags":{"language":"eng"}},{"index":7,"codec_type":"subtitle","codec_name":"ass","tags":{"language":"ita"}},{"index":12,"codec_type":"attachment","tags":{"filename":"../untrusted/font.ttf"}}]}"#.utf8)
        let catalog=try CaptionCatalog.parse(data)
        precondition(catalog.tracks.count==2&&catalog.fonts.first?.index==12)
        let shifted=try CaptionCatalog.parse(Data(#"{"format":{"start_time":"8.000"},"streams":[{"index":2,"codec_type":"subtitle","codec_name":"mov_text"}]}"#.utf8))
        precondition(shifted.tracks.first?.sourceStartTime==8)
        let selected=try catalog.selected(ordinal:1,vlcID:7,language:"it",codec:"ssa")
        precondition(selected.index==7)
        let header=CaptionArguments.catalog(input:URL(fileURLWithPath:"/tmp/synthetic.mkv"),headerOnly:true)
        precondition(header.contains("-nofind_stream_info") && header.contains("-show_format") && header.contains("-show_streams"))
        precondition(!CaptionArguments.catalog(input:URL(fileURLWithPath:"/tmp/synthetic.mkv"),headerOnly:false).contains("-nofind_stream_info"))
        let mediaRetry=CaptionArguments.seekableMediaRetryOptions
        precondition(mediaRetry.contains("-reconnect") && mediaRetry.contains("-reconnect_on_network_error"))
        precondition(!mediaRetry.contains("-reconnect_streamed") && !mediaRetry.contains("-reconnect_at_eof"))
        precondition(mediaRetry[mediaRetry.firstIndex(of:"-reconnect_delay_max")!+1] == "2")
        let retry=CaptionArguments.networkInputOptions
        precondition(!retry.contains("-reconnect_at_eof"),"Clean EOF must stay finite")
        let statuses=retry[retry.firstIndex(of:"-reconnect_on_http_error")!+1].split(separator:",")
        precondition(!statuses.contains("401") && !statuses.contains("403") && !statuses.contains("429"))
        let many:[String:Any]=["streams":(0..<16).map{["index":$0,"codec_type":"subtitle","codec_name":"ass","tags":["language":$0==1 ? "ita":"eng"]] as [String:Any]}]
        let all=try CaptionCatalog.parse(JSONSerialization.data(withJSONObject:many))
        precondition(all.tracks.count==16 && all.tracks.allSatisfy(\.isText))
        let exactASS=try all.selected(ordinal:1,vlcID:1,language:"ita",codec:"ssa")
        precondition(exactASS.index==1)
        let collision=try all.selected(ordinal:7,vlcID:6,language:"en-US",codec:"ssa")
        precondition(collision.index==7)
        let anchorData=Data(#"{"packets":[{"pts_time":"536.500","flags":"K__"}],"format":{"start_time":"-0.005"}}"#.utf8)
        precondition(abs((OverlaySeekAnchor.parse(anchorData,requested:539.325) ?? -1)-536.505)<0.00001)
        precondition(OverlaySeekAnchor.parse(anchorData,requested:530)==nil)
        precondition(OverlaySeekAnchor.parse(anchorData,requested:580)==nil)
        precondition(OverlaySeekAnchor.parse(Data(#"{"packets":[{"pts_time":"536.500","flags":"___"}]}"#.utf8),requested:539.325)==nil)
        func resume(_ stamp:String,_ origin:String,_ name:String,_ delay:Int,_ flags:String="K__") -> PacketCopyResume? {
            let payload:[String:Any]=["packets":[["pts_time":stamp,"flags":flags]],"streams":[["has_b_frames":delay]],
                                      "format":["start_time":origin,"format_name":name]]
            return PacketCopyResume(try! JSONSerialization.data(withJSONObject:payload))
        }
        let mkv=resume("8.008","-0.005","matroska,webm",2)!
        precondition(abs(mkv.offset-8.013)<0.00001 && mkv.isNear(8.225))
        precondition(mkv.inputArguments==["-seek_timestamp","1","-ss","8.140434","-noaccurate_seek"])
        precondition(!mkv.isNear(5) && !mkv.isNear(40) && !mkv.isNear(.nan))
        precondition(PacketCopyResume.forwardLimit(from:0,to:10,duration:120)==13)
        precondition(PacketCopyResume.forwardLimit(from:9,to:10,duration:120)==10.5)
        precondition(PacketCopyResume.forwardLimit(from:2,to:12,duration:14)==13)
        precondition(PacketCopyResume.forwardLimit(from:2,to:13,duration:14)==nil)
        precondition(PacketCopyResume.forwardLimit(from:3,to:2,duration:120)==nil)
        precondition(PacketCopyResume.forwardLimit(from:.nan,to:10,duration:120)==nil)
        precondition(PacketCopyResume.adjustment(target:10,actual:12.017).contains("+2 s"))
        precondition(PacketCopyResume.adjustment(target:10,actual:7.9).contains("−2 s"))
        precondition(PacketCopyResume.adjustment(target:10,actual:9.9).isEmpty)
        let mov=resume("13.258","5.228","mov,mp4,m4a,3gp,3g2,mj2",2)!
        precondition(abs(mov.offset-8.030)<0.00001 && mov.inputArguments[3]=="13.260000")
        precondition(resume("8.008","0","matroska",0)?.inputArguments[3]=="8.010000")
        precondition(resume("8.008","0","matroska",2,"___")==nil)
        precondition(resume("nan","0","matroska",2)==nil && resume("1","nan","matroska",2)==nil)
        precondition(resume("3.000","6","matroska",2)==nil)
        precondition(PacketCopyResume.fragmentArguments==["-movflags","frag_keyframe+delay_moov+default_base_moof","-frag_duration","1000000"])
        do{_=try catalog.selected(ordinal:0,vlcID:4,language:"ita",codec:"ssa");preconditionFailure("Wrong track accepted")}catch{}
        let window=CaptionWindow(position:100,duration:150)
        precondition(window.start==85&&window.end==150)
        let args=CaptionArguments.extraction(input:"https://example.test/private",track:7,format:.ass,window:window,file:"/tmp/owned.ass")
        precondition(args.contains("-copyts")&&args.contains("0:7")&&args.contains("0:a:0"))
        precondition(args.firstIndex(of:"-t")! > args.firstIndex(of:"-i")!)
        precondition(args.filter{$0=="-t"}.count==2)
        precondition(args.filter{$0=="-i"}.count==1)
        let silence=try CaptionDocument.completePrefix(Data("WEBVTT\n".utf8),format:.vtt)
        let prefix=try CaptionDocument.completePrefix(Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\ncomplete\n\n00:00:03.000 -->".utf8),format:.vtt)
        precondition(silence==Data("WEBVTT\n\n".utf8))
        precondition(prefix==Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\ncomplete\n\n".utf8))
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        var now=Date()
        let cache=CaptionDocumentCache(directory:root,budget:300,countLimit:2,lifetime:60,clock:{now})
        let input=URL(string:"https://example.test/private?token=secret")!
        let keys=(1...3).map{CaptionDocumentCache.key(input:input,track:String($0))}
        precondition(Set(keys).count==3 && keys.allSatisfy{$0.count==64 && !$0.contains("secret")})
        func document(_ value:String)->String {"WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n"+value}
        cache.put(document("A"),key:keys[0]);now+=1
        cache.put(document("B"),key:keys[1]);now+=1
        precondition(cache.get(keys[0]) != nil);now+=1
        cache.put(document("C"),key:keys[2])
        precondition(cache.get(keys[1])==nil && cache.get(keys[0]) != nil && cache.get(keys[2]) != nil)
        let reopened=CaptionDocumentCache(directory:root,budget:300,countLimit:2,lifetime:60,clock:{now})
        precondition(reopened.get(keys[0]) != nil)
        cache.put("not complete",key:keys[0]);precondition(cache.get(keys[0])==document("A"))
        now+=61;precondition(cache.get(keys[0])==nil)
        let budgetRoot=root.appendingPathComponent("budget")
        let bounded=CaptionDocumentCache(directory:budgetRoot,budget:80,countLimit:20,clock:{now})
        bounded.put(document("12345678"),key:keys[0]);now+=1
        bounded.put(document("abcdefgh"),key:keys[1])
        precondition(bounded.get(keys[0])==nil && bounded.get(keys[1]) != nil)
        let legacyRoot=root.appendingPathComponent("legacy")
        let legacy=CaptionDocumentCache(directory:legacyRoot,clock:{now})
        let invalidFile=legacyRoot.appendingPathComponent(keys[0]+".vtt")
        try Data("WEBVTT\n\n".utf8).write(to:invalidFile)
        precondition(legacy.get(keys[0])==nil && !FileManager.default.fileExists(atPath:invalidFile.path))
        legacy.put(document("Working"),key:keys[0])
        legacy.put("WEBVTT\n\n",key:keys[0])
        precondition(legacy.get(keys[0])==document("Working"))
        let keep=legacyRoot.appendingPathComponent("unrelated.json")
        try Data("keep".utf8).write(to:keep)
        precondition(legacy.diskBytes()>0)
        precondition(legacy.clear() && legacy.get(keys[0])==nil)
        precondition(FileManager.default.fileExists(atPath:keep.path) && legacy.diskBytes()==0)
        precondition(!DirectCaptionPolicy.needsMediaProxy(force:false,compatible:true,audioChanged:false,burn:false,textSelected:true,corsAllowed:true))
        precondition(!DirectCaptionPolicy.needsMediaProxy(force:false,compatible:true,audioChanged:false,burn:false,textSelected:true,corsAllowed:nil))
        precondition(DirectCaptionPolicy.needsMediaProxy(force:false,compatible:true,audioChanged:false,burn:false,textSelected:true,corsAllowed:false))
        precondition(DirectCaptionPolicy.needsMediaProxy(force:false,compatible:true,audioChanged:true,burn:false,textSelected:true,corsAllowed:true))
        precondition(DirectCaptionPolicy.needsMediaProxy(force:false,compatible:true,audioChanged:false,burn:true,textSelected:false,corsAllowed:true))
        let headers=["Access-Control-Allow-Origin":"*","Access-Control-Allow-Methods":"GET, HEAD, OPTIONS","Access-Control-Allow-Headers":"Range, Content-Type, Accept-Encoding"]
        let response=HTTPURLResponse(url:input,statusCode:206,httpVersion:nil,headerFields:headers)!
        precondition(DirectCaptionPolicy.allows(response:response,preflight:true))
        precondition(!DirectCaptionPolicy.allows(response:HTTPURLResponse(url:input,statusCode:200,httpVersion:nil,headerFields:[:])!,preflight:false))
        precondition(!DirectCaptionPolicy.allows(response:HTTPURLResponse(url:input,statusCode:204,httpVersion:nil,headerFields:["Access-Control-Allow-Origin":"*"])!,preflight:true))
        print("Direct caption routing/CORS and persistent bounded LRU: passed")
        print("Caption model passed: exact stream mapping, bitmap exclusion, bounded windows, original timestamps, independent coverage heartbeat and complete cue publication")
    }
}

