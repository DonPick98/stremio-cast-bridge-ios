import Foundation

@main struct PlaybackRegressions {
    static func checkDecoderOrigin() {
        do {
            let source=UUID(),stream=UUID(),choice=UUID(),session=NSObject()
            var r=PlaybackRecoveryState()
            func matches(_ requested:Double=2711.050,from origin:UUID=source,file:String="exact",
                         on peer:NSObject=session,at host:String="192.0.2.1",with audio:String="vlc_1",
                         generation:UUID=stream,choiceID:UUID=choice,mediaSession:Int=2)->Bool {
                r.sameHLSRetry(source:origin,id:file,audio:audio,session:peer,peer:host,stream:generation,choice:choiceID,target:requested,mediaSession:mediaSession)
            }
            r.startedRemote(source:source,id:"exact",audio:"vlc_1",session:session,peer:"192.0.2.1")
            r.rejectedRemote()
            precondition(r.request() && r.begin(connected:true,blocked:false))
            r.rememberHLS(stream:stream,choice:choice,target:2711.050,previous:1)
            precondition(!matches())
            precondition(r.request() && r.begin(connected:true,blocked:false))
            precondition(matches() && !matches(2707.622) && !matches(2711.051))
            precondition(!matches(mediaSession:1) && !matches(mediaSession:0))
            precondition(!matches(from:UUID()) && !matches(file:"new"))
            precondition(!matches(on:NSObject()) && !matches(at:"192.0.2.2"))
            precondition(!matches(with:"vlc_2") && !matches(generation:UUID()) && !matches(choiceID:UUID()))
            precondition(!r.request())
            r.reset()
            precondition(!matches())
        }
        for (requested,anchor) in [(9.112,8.008),(2711.050,2707.622),(80.981,76.001),(14.399,0.005)] {
            var t=PlaybackTimeline()
            t.begin(at:requested);t.dispatchedLoad(now:0)
            precondition(!t.observe(anchor,ready:false,localAnchor:anchor))
            precondition(t.target==requested)
            for raw in [anchor,anchor+0.01,anchor+124,Double.nan] {
                precondition(!t.observe(anchor+0.6,ready:true,localAnchor:anchor,requireMotion:true,
                    freshPlayingLoad:(raw,21)))
                precondition(t.target==requested)
            }
            precondition(!t.observe(anchor,ready:true,localAnchor:anchor,requireMotion:true))
            precondition(!t.observe(anchor,ready:true,localAnchor:.nan))
            precondition(!t.observe(anchor,ready:true,localAnchor:-1))
            precondition(!t.observe(requested,ready:true,requireMotion:true))
            precondition(t.target==requested)
            precondition(t.observe(anchor+0.6,ready:true,localAnchor:anchor,requireMotion:true,
                freshPlayingLoad:(anchor+0.6,21)))
            precondition(t.target==nil)
            t.begin(at:requested);t.dispatchedLoad(now:22)
            precondition(t.observe(anchor,ready:true,localAnchor:anchor)) // A deliberate paused LOAD.
            t.begin(at:requested);t.dispatchedLoad(now:23);t.queue(at:requested+10)
            precondition(!t.observe(anchor,ready:false,localAnchor:anchor))
            precondition(t.target==requested && t.consumeQueued()==requested+10)
            t.reset()
            precondition(t.target==nil && t.queuedTarget==nil)
        }
    }
    static func checkDetachedHLSError() {
        let session=NSObject(),client=NSObject()
        let buffer=NSObject(),idle=NSObject(),fresh=NSObject(),request=NSObject()
        func start()->PendingHLSError {
            PendingHLSError(source:UUID(),stream:UUID(),choice:UUID(),session:ObjectIdentifier(session),
                client:ObjectIdentifier(client),peer:"192.0.2.4",previous:1)
        }
        func ready()->PendingHLSError {
            var s=start()
            precondition(s.receive(buffer,id:2,ownedBuffering:true,detachedError:false) == .wait)
            precondition(s.receive(idle,id:2,ownedBuffering:false,detachedError:true) == .query)
            return s
        }
        var invalid=start()
        precondition(invalid.receive(idle,id:2,ownedBuffering:false,detachedError:true) == .discard)
        for id in [-1,0,1] {
            var reused=start()
            precondition(reused.receive(buffer,id:id,ownedBuffering:true,detachedError:false) == .discard)
        }
        for id in [0,1,3] {
            var wrong=start()
            precondition(wrong.receive(buffer,id:2,ownedBuffering:true,detachedError:false) == .wait)
            precondition(wrong.receive(idle,id:id,ownedBuffering:false,detachedError:true) == .discard)
        }
        var early=ready()
        precondition(early.receive(fresh,id:2,ownedBuffering:false,detachedError:true) == .discard)
        for ackFirst in [false,true] {
            var s=ready()
            s.sent(request)
            precondition(!s.acknowledge(NSObject()) && !s.confirmed(nil))
            if ackFirst {precondition(s.acknowledge(request))}
            precondition(s.receive(idle,id:2,ownedBuffering:false,detachedError:true) == .wait)
            precondition(!s.confirmed(idle),"A replayed callback must not move the watchdog")
            precondition(s.receive(fresh,id:2,ownedBuffering:false,detachedError:true) == .wait)
            if !ackFirst {precondition(!s.confirmed(fresh));precondition(s.acknowledge(request))}
            precondition(s.confirmed(fresh) && !s.confirmed(idle) && !s.confirmed(nil))
            precondition(s.receive(buffer,id:2,ownedBuffering:true,detachedError:false) == .discard)
        }
    }
    static func checkOriginalVideo() {
        let a=RDTrack(key:"vlc_2",language:"it",label:"IT",codec:"aac",channels:2)
        let b=RDTrack(key:"vlc_3",language:"en",label:"EN",codec:"opus",channels:2)
        let google=CastReceiverVideoProfile.googleTV
        let classic=CastReceiverVideoProfile(modelName:"Chromecast")
        precondition(classic == .classic && CastReceiverVideoProfile(modelName:nil) == .classic)
        precondition(classic.canCopy(VideoFormat(codec:"h264",width:1280,height:720,frameRate:60,profile:100,level:41)))
        precondition(!classic.canCopy(VideoFormat(codec:"h264",width:1920,height:720,frameRate:60,profile:100,level:41)))
        precondition(classic.canCopy(VideoFormat(codec:"h264",width:1920,height:1080,frameRate:30,profile:100,level:41)))
        let level42=VideoFormat(codec:"h264",width:1920,height:1080,frameRate:30,profile:100,level:42)
        precondition(!classic.canCopy(level42) && CastReceiverVideoProfile.thirdGeneration.canCopy(level42))
        func fixture(_ type:String,_ tracks:[RDTrack],_ codec:String)->RDPreparedMedia {
            var item=RDPreparedMedia.native(audio:tracks,subtitles:[RDTrack(key:"vlc_4",language:"it",label:"IT",codec:"subt")],
                defaultAudio:tracks[0].key,url:URL(string:"https://example.invalid/test")!,contentType:type,
                direct:false,videoConversion:false,description:"fixture",duration:300,
                video:VideoFormat(codec:codec,width:1920,height:1080,frameRate:24,profile:codec=="h264" ? 100:0,level:codec=="av01" ? 12:41))
            item.downloadID="fixture"
            return item
        }
        let single=fixture("video/mp4",[a],"h264")
        let multi=fixture("video/mp4",[a,b],"h264")
        precondition(google.supportsOriginal(single,audioKey:a.key,modelName:nil))
        precondition(classic.supportsOriginal(single,audioKey:a.key,modelName:"Chromecast"))
        let misleading=RDPreparedMedia.native(audio:[a],subtitles:[],defaultAudio:a.key,url:single.directURL,contentType:"video/mp4",direct:true,videoConversion:false,description:"level42",duration:300,video:level42)
        precondition(!classic.supportsOriginal(misleading,audioKey:a.key,modelName:"Chromecast"))
        precondition(!CastQualityPolicy.shouldTryRemote(media:single,audio:a.key,subtitle:"none",direct:true,alreadyAttempted:false))
        precondition(CastQualityPolicy.shouldTryRemote(media:multi,audio:b.key,subtitle:"vlc_4",direct:false,alreadyAttempted:false))
        precondition(!CastQualityPolicy.shouldTryRemote(media:multi,audio:b.key,subtitle:"vlc_4",direct:false,alreadyAttempted:true))
        precondition(!CastQualityPolicy.shouldTryRemote(media:multi,audio:b.key,subtitle:"vlc_404",direct:false,alreadyAttempted:false))
        var noRemote=multi
        noRemote.downloadID=nil
        precondition(!CastQualityPolicy.shouldTryRemote(media:noRemote,audio:a.key,subtitle:"none",direct:false,alreadyAttempted:false))
        precondition(!google.supportsOriginal(multi,audioKey:a.key,modelName:nil))
        precondition(!google.supportsOriginal(single,audioKey:b.key,modelName:nil))
        let web=fixture("video/webm",[b],"vp90")
        precondition(google.supportsOriginal(web,audioKey:b.key,modelName:"Google TV Streamer"))
        precondition(!CastReceiverVideoProfile.classic.supportsOriginal(web,audioKey:b.key,modelName:nil))
        let av1=fixture("video/mp4",[a],"av01")
        precondition(google.supportsOriginal(av1,audioKey:a.key,modelName:"Google TV Streamer (4K)"))
        precondition(!google.supportsOriginal(av1,audioKey:a.key,modelName:"Chromecast with Google TV"))
        precondition(CastQualityPolicy.canOfferRemote(media:single,audio:a.key,subtitle:"none"))
        precondition(CastQualityPolicy.canOfferRemote(media:multi,audio:a.key,subtitle:"none"))
        let ita=RDTrack(key:"ita1",language:"ita",label:"Italiano",codec:"ac3")
        let eng=RDTrack(key:"eng1",language:"eng",label:"English",codec:"aac")
        let second=RDTrack(key:"ita2",language:"it",label:"Commento",codec:"aac")
        let unknown=RDTrack(key:"vlc_7",language:"und",label:"?",codec:"aac")
        precondition(CastQualityPolicy.remoteAudio([a,b],key:a.key,server:[eng,ita])==ita)
        precondition(CastQualityPolicy.remoteAudio([a,b],key:b.key,server:[eng,ita])==eng)
        precondition(CastQualityPolicy.remoteAudio([a,b],key:a.key,server:[ita,second])==nil)
        precondition(CastQualityPolicy.remoteAudio([a,b],key:a.key,server:[eng])==nil)
        precondition(CastQualityPolicy.remoteAudio([a],key:a.key,server:[eng])==nil)
        precondition(CastQualityPolicy.uniqueAudio([a,second],key:a.key)==nil)
        precondition(CastQualityPolicy.uniqueAudio([unknown,b],key:unknown.key)==nil)
        for subtitle in ["vlc_4","external","embedded"] {
            precondition(CastQualityPolicy.canOfferRemote(media:single,audio:a.key,subtitle:subtitle))
            precondition(CastQualityPolicy.canOfferRemote(media:multi,audio:a.key,subtitle:subtitle))
            precondition(!CastQualityPolicy.canSendRemote(subtitle:subtitle,registeredID:nil,independent:false))
            precondition(CastQualityPolicy.canSendRemote(subtitle:subtitle,registeredID:2,independent:false) == (subtitle != "vlc_4"))
        }
        precondition(CastQualityPolicy.canSendRemote(subtitle:"none",registeredID:nil,independent:false))
        precondition(!CastQualityPolicy.canOfferRemote(media:single,audio:a.key,subtitle:"vlc_99"))
        let indexed=fixture("video/x-matroska",[a],"hevc")
        precondition(RemoteTextStartup.indexCandidate(indexed,key:"vlc_4"))
        for key in ["external","embedded","none","vlc_0"] {precondition(!RemoteTextStartup.indexCandidate(indexed,key:key))}
        precondition(!RemoteTextStartup.indexCandidate(single,key:"vlc_4"))
        precondition(RemoteTextStartup.remoteText(indexed,key:"vlc_4"))
        // A return to RD after a failed local seek has the same media
        // contract as the first automatic attempt. A prior *attempt* is not
        // permission to read the entire file; keep an existing issue intact.
        for mask in 0..<32 {
            let loaded=mask&1 != 0, embedded=mask&2 != 0, independent=mask&4 != 0
            let issue=mask&8 != 0, disabled=mask&16 != 0
            let mode=RemoteTextStartup.startMode(hasLoaded:loaded,embedded:embedded,
                independent:independent,knownIssue:issue,slotsDisabled:disabled)
            if loaded || independent || !embedded {precondition(mode == .existing)}
            else if issue {precondition(mode == .keepOff)}
            else if disabled {precondition(mode == .unavailable)}
            else {precondition(mode == .prepare)}
        }
        for codec in ["mov_text","tx3g","webvtt","ttml","pgs","dvd_subtitle"] {
            let t=RDTrack(key:"vlc_3",language:"it",label:"Italiano",codec:codec)
            let mp4=RDPreparedMedia.native(audio:[a],subtitles:[t],defaultAudio:a.key,url:single.directURL,
                contentType:"video/mp4",direct:false,videoConversion:false,description:"fixture",duration:300)
            precondition(!RemoteTextStartup.indexCandidate(mp4,key:t.key))
            precondition(RemoteTextStartup.remoteText(mp4,key:t.key)==t.isRemoteText)
            precondition(!RemoteTextStartup.remoteText(mp4,key:"external"))
        }
        let endpoint=URL(string:"http://example.invalid/slot.vtt")!
        precondition(RemoteTextStartup.registered(slots:[71001:endpoint],loaded:[71001:endpoint]))
        precondition(!RemoteTextStartup.registered(slots:[:],loaded:[:]))
        precondition(!RemoteTextStartup.registered(slots:[71001:endpoint],loaded:[71001:indexed.directURL]))
        precondition(!RemoteTextStartup.registered(slots:[2:endpoint],loaded:[2:endpoint]))
        let source=UUID(),stream=UUID(),choice=UUID(),receiver=NSObject(),other=NSObject()
        func context(_ s:UUID,_ g:UUID,_ c:UUID,_ r:NSObject,_ audio:String="a",_ sub:String="vlc_4") -> RemoteTextStartup.Context {
            .init(source:s,stream:g,choice:c,session:ObjectIdentifier(r),manifest:indexed.directURL,audio:audio,subtitle:sub)
        }
        let current=context(source,stream,choice,receiver)
        var late=RemoteTextStartup(context:current)
        precondition(late.decision(current:current,sessionID:3,ownsMedia:false,ready:false,busy:false,trackAlreadyActive:false) == .wait)
        precondition(late.decision(current:current,sessionID:4,ownsMedia:true,ready:true,busy:true,trackAlreadyActive:false) == .wait)
        precondition(late.decision(current:current,sessionID:4,ownsMedia:true,ready:true,busy:false,trackAlreadyActive:false) == .activate)
        for otherContext in [context(UUID(),stream,choice,receiver),context(source,UUID(),choice,receiver),
                             context(source,stream,UUID(),receiver),context(source,stream,choice,other),
                             context(source,stream,choice,receiver,"b"),context(source,stream,choice,receiver,"a","none")] {
            precondition(late.decision(current:otherContext,sessionID:4,ownsMedia:true,ready:true,busy:false,trackAlreadyActive:false) == .discard)
        }
        precondition(late.decision(current:current,sessionID:5,ownsMedia:true,ready:true,busy:false,trackAlreadyActive:false) == .discard)
        precondition(late.decision(current:current,sessionID:4,ownsMedia:true,ready:true,busy:false,trackAlreadyActive:true) == .discard)
        for raw in ["SSA ","ass","srt","subt","tx3g","wvtt","utf8","stpp"] {
            precondition(RDTrack(key:"vlc_1",language:"it",label:"test",codec:raw).isRemoteText)
        }
        for raw in ["bdpg","pgs","dvd_subtitle","dvbs","unknown"] {
            precondition(!RDTrack(key:"vlc_1",language:"it",label:"test",codec:raw).isRemoteText)
        }
        for copy in [true,false] { for burn in [true,false] { for failed in [true,false] {
            let mustAsk=CastQualityPolicy.requiresPermission(copyable:copy,burn:burn,failedCopy:failed,approved:false)
            precondition(mustAsk == (!copy || burn || failed))
            precondition(!CastQualityPolicy.requiresPermission(copyable:copy,burn:burn,failedCopy:failed,approved:true))
        }}}
    }
    static func main() {
        checkDetachedHLSError()
        checkDecoderOrigin()
        precondition(SystemCastControl.toggle(for:"PLAYING")=="PAUSE")
        precondition(SystemCastControl.toggle(for:"BUFFERING")=="PAUSE")
        precondition(SystemCastControl.toggle(for:"PAUSED")=="PLAY")
        precondition(SystemCastControl.toggle(for:nil)==nil)
        precondition(SystemCastControl.stopped([],session:1))
        let idle=[["mediaSessionId":1,"playerState":"IDLE"]] as [[String:Any]]
        precondition(SystemCastControl.stopped(idle,session:1))
        precondition(!SystemCastControl.stopped(idle,session:2))
        precondition(SystemCastControl.validContext(saved:"film",current:"film",age:3))
        precondition(!SystemCastControl.validContext(saved:"film",current:"other",age:3))
        precondition(!SystemCastControl.validContext(saved:"film",current:"film",age:86400))
        precondition(!SystemCastControl.validContext(saved:"film",current:"film",age:Double.nan))
        checkOriginalVideo()
        var buffering=BufferingConnectionAssessment()
        let stream=UUID(), replacement=UUID()
        func notice(_ t:Double,_ id:UUID,local:Bool=true,offline:Bool=false,fail:Double?=nil,active:Bool=true)->BufferingConnectionNotice? {
            buffering.update(active:active,stream:id,now:t,local:local,phoneOffline:offline,receiverFaultAt:fail)
        }
        precondition(notice(0,stream,fail:-15)==nil)
        precondition(notice(2.9,stream,offline:true)==nil,"Brief startup must not show a warning")
        precondition(notice(3,stream,offline:true) == .phoneOffline)
        precondition(notice(5,stream)==nil,"Current offline signal clears when the iPhone reconnects")
        precondition(notice(8,stream,fail:-15) == .undetermined,"A stale socket error does not explain buffering")
        precondition(notice(9,stream,fail:8.5) == .receiverTransport)
        precondition(notice(10,replacement,fail:3)==nil,"A new stream discards old network evidence")
        precondition(notice(18,replacement,local:false,offline:true,fail:17) == .undetermined,"Phone network is not the independent TV-to-origin route")
        precondition(notice(19,replacement,active:false)==nil && buffering.startedAt==nil)
        precondition(notice(20,replacement)==nil && notice(23,replacement,fail:19) == .receiverTransport)
        precondition(notice(24,replacement,active:false)==nil,"Resuming, pausing and seeking clear the notice")

        let legacy = CastReceiverVideoProfile(modelName:"Living Room")
        let modern = CastReceiverVideoProfile(modelName:"Chromecast Ultra")
        let third = CastReceiverVideoProfile(modelName:"Chromecast (3rd gen)")
        let hevc = VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:24000.0/1001,profile:1,level:120)
        let receiverFullHD60 = VideoFormat(codec:"h264",width:1920,height:1080,frameRate:60,profile:100,level:42)
        precondition(!legacy.canCopy(hevc) && modern.canCopy(hevc) && !third.canCopy(hevc))
        precondition(!legacy.canCopy(receiverFullHD60) && third.canCopy(receiverFullHD60))
        let surround = RDTrack(key:"aac",language:"eng",label:"5.1",codec:"aac",channels:6)
        let movie = RDPreparedMedia.native(audio:[surround],subtitles:[],defaultAudio:surround.key,url:URL(string:"https://example.test/movie")!,contentType:"video/mp4",direct:false,videoConversion:true,description:"HEVC",duration:1200,video:hevc)
        precondition(modern.canCopy(hevc) && !modern.canLoadDirect(movie,audioKey:surround.key))

        // Four real tap timings from build49: the old 150ms leading timer
        // launched at +60s. A trailing debounce must dispatch only +120s.
        var burst=PlaybackSeekIntent(),seekTimeline=PlaybackTimeline()
        let taps:[Double]=[0,0.168,0.354,0.535]
        var destination=2124.859
        var tokens:[UUID]=[]
        for time in taps {
            destination+=30;seekTimeline.queue(at:destination)
            burst.submit(now:time);tokens.append(burst.generation)
            precondition(abs((burst.delay(for:burst.generation,now:time) ?? -1)-0.3)<0.00001)
        }
        for obsolete in tokens.dropLast(){precondition(burst.delay(for:obsolete,now:1)==nil && !burst.accepts(obsolete))}
        let latest=tokens.last!
        precondition((burst.delay(for:latest,now:0.684) ?? 0)>0.14,"Do not launch from the first tap's deadline")
        precondition(burst.delay(for:latest,now:0.836)==0)
        let finalTarget=seekTimeline.consumeQueued()!
        precondition(abs(finalTarget-2244.859)<0.00001)
        burst.dispatched(latest);seekTimeline.begin(at:finalTarget)
        precondition(!burst.pending && burst.accepts(latest))

        // A fifth/back tap during prepare or LOAD supersedes the dispatched
        // operation. Its late acknowledgement cannot consume the newer intent.
        seekTimeline.queue(at:2214.859);burst.submit(now:1)
        let duringPrepare=burst.generation
        precondition(!burst.accepts(latest))
        burst.dispatched(latest)
        precondition(burst.pending,"An obsolete completion must not clear the new request")
        precondition(!seekTimeline.observe(0,ready:true))
        precondition(seekTimeline.queuedTarget==2214.859)
        seekTimeline.cancelActive()
        precondition(seekTimeline.consumeQueued()==2214.859)
        burst.dispatched(duringPrepare)
        seekTimeline.begin(at:2214.859)
        seekTimeline.queue(at:2274.859);burst.submit(now:2)
        precondition(!burst.accepts(duringPrepare))
        let beforeStop=burst.generation
        burst.cancel();seekTimeline.reset()
        precondition(!burst.accepts(beforeStop) && !burst.pending && seekTimeline.queuedTarget==nil)
        burst.submit(now:3);let newSource=burst.generation
        precondition(newSource != beforeStop && burst.delay(for:newSource,now:4)==0)

        var clock=ReceiverPlaybackClock()
        clock.load(offset:2184.859)
        precondition(abs(clock.capture(relative:4.255,loaded:true,suspended:false)!-2189.114)<0.00001)
        // The newest LOAD owns the mapping. Stop/release does not rewrite it.
        clock.load(offset:2244.859)
        precondition(clock.capture(relative:0.850,loaded:false,suspended:true)==nil)
        precondition(clock.capture(relative:0.850,loaded:false,suspended:false)==nil)
        precondition(clock.capture(relative:0.850,loaded:true,suspended:true)==nil)
        precondition(clock.offset==2244.859)
        precondition(clock.capture(relative:.nan,loaded:true,suspended:false)==nil)
        precondition(clock.capture(relative:-1,loaded:true,suspended:false)==nil)
        // Resume explicitly from the last confirmed original-media position.
        clock.load(offset:2123.731)
        precondition(abs(clock.capture(relative:0.850,loaded:true,suspended:false)!-2124.581)<0.00001)
        clock.load(offset:0)
        precondition(clock.capture(relative:2124.581,loaded:true,suspended:false)==2124.581)

        func probe(_ fields:String,codec:String="hevc",width:Int=1920,height:Int=1080)->VideoCadenceProbe? {
            VideoCadenceProbe.parse(Data(("{\"streams\":["+fields+"]}").utf8),codec:codec,width:width,height:height)
        }
        let fields=#""codec_type":"video","codec_name":"hevc","width":1920,"height":1080"#
        let exact=probe("{"+fields+",\"avg_frame_rate\":\"24000/1001\",\"r_frame_rate\":\"24000/1001\"}")!
        precondition(abs(exact.frameRate-24000.0/1001)<0.000001 && exact.fixedCadence)
        let unknown=probe("{"+fields+",\"avg_frame_rate\":\"0/0\",\"r_frame_rate\":\"24000/1001\"}")!
        precondition(!unknown.fixedCadence && unknown.frameRate==exact.frameRate)
        let variable=probe("{"+fields+",\"avg_frame_rate\":\"24/1\",\"r_frame_rate\":\"30/1\"}")!
        precondition(variable.frameRate==24 && !variable.fixedCadence)
        precondition(VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:variable.frameRate,fixedCadence:variable.fixedCadence).vlcFrameRate==nil)
        for bad in ["0/0","-24/1","24/0","24/-1","nan","inf","100001/1","24/1/1","/24","24/"] {
            precondition(probe("{"+fields+",\"avg_frame_rate\":\""+bad+"\"}")==nil)
        }
        precondition(probe("{"+fields+",\"avg_frame_rate\":\"24/1\"}",codec:"h264")==nil)
        precondition(probe("{"+fields+",\"avg_frame_rate\":\"24/1\"}",width:1280)==nil)
        let cover=#"{"codec_type":"video","codec_name":"mjpeg","disposition":{"attached_pic":1}},"#
        precondition(probe(cover+"{"+fields+",\"avg_frame_rate\":\"25/1\",\"r_frame_rate\":\"25/1\"}")?.frameRate==25)
        precondition(VideoCadenceProbe.parse(Data(repeating:32,count:65537),codec:"hevc",width:1920,height:1080)==nil)
        precondition(VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:24000.0/1001).conversionKeyframeInterval==48)
        precondition(VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:30000.0/1001).conversionKeyframeInterval==60)
        precondition(VideoFormat(codec:"hevc",width:1280,height:720,frameRate:60000.0/1001).conversionKeyframeInterval==120)
        precondition(VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:0).conversionKeyframeInterval==60)
        var publish=SystemMediaPublishPolicy()
        let origin=Date(timeIntervalSince1970:1_000)
        func accepts(_ t:Double,_ p:Double,playing:Bool=true,loading:Bool=false,foreground:Bool=false,step:Double=30)->Bool {
            publish.accept(title:"Synthetic video",device:"Synthetic receiver",position:p,duration:240,playing:playing,loading:loading,local:true,step:step,foreground:foreground,now:origin.addingTimeInterval(t))
        }
        var publishes=0
        for i in 0...60 {if accepts(Double(i),Double(i)){publishes+=1}}
        precondition(publishes==7,"A stable minute needs seven background publishes, not 61")
        precondition(accepts(60.1,60.1,playing:false),"Pause must publish immediately")
        precondition(!accepts(90,60.1,playing:false),"Paused clock must not cause writes")
        precondition(accepts(90.1,61,playing:false),"A small paused seek must publish immediately")
        precondition(accepts(90.2,61,playing:true),"Resume must publish immediately")
        precondition(accepts(90.3,91),"Seek must publish immediately")
        precondition(accepts(90.4,91.1,step:15),"Changed controls must publish immediately")
        precondition(accepts(90.5,91.2,foreground:true,step:15))
        precondition(!accepts(91,91.7,foreground:true,step:15))
        precondition(accepts(92.5,93.2,foreground:true,step:15))
        publish.reset();precondition(accepts(92.6,93.3,foreground:true,step:15),"Lifecycle recovery must refresh metadata")
        precondition(accepts(92.7,93.4,loading:true,foreground:true,step:15),"Buffering must freeze the system clock immediately")
        publish.reset();precondition(accepts(100,100,playing:false))
        publish.reset();precondition(accepts(100.01,100.01,playing:false),"An explicit tiny seek invalidates throttling")
        let ntsc=VideoFormat(codec:"h264",width:320,height:180,frameRate:29.9706288)
        precondition(ntsc.vlcFrameRate=="30000/1001")
        precondition(VideoFormat(codec:"h264",width:640,height:360,frameRate:24).vlcFrameRate=="24")
        precondition(VideoFormat(codec:"h264",width:640,height:360,frameRate:27.4).vlcFrameRate==nil)
        precondition(VideoFormat(codec:"h264",width:320,height:180,frameRate:25).vlcFrameRate=="25")
        precondition(VideoFormat(codec:"h264",width:1920,height:1080,frameRate:59.94).vlcFrameRate==nil)
        precondition(VideoFormat(codec:"h264",width:320,height:180,frameRate:0).vlcFrameRate==nil)
        var background=BackgroundPlaybackWork()
        precondition(!background.begin(duration:.nan,position:0))
        precondition(!background.begin(duration:100,position:100))
        precondition(!background.begin(duration:.infinity,position:0))
        precondition(!background.begin(duration:1e20,position:0))
        precondition(background.begin(duration:3113.556,position:695.930))
        precondition(!background.begin(duration:200,position:0),"Recovery must retain the foreground job")
        background.update(position:nil);background.update(position:.nan)
        precondition(background.completed==0,"No progress without a confirmed TV clock")
        background.update(position:709.989);let confirmed=background.completed
        precondition(confirmed>14000 && confirmed<14100)
        background.update(position:700);background.update(position:-1)
        precondition(background.completed==confirmed,"Backward seek cannot regress system progress")
        background.update(position:1e20)
        precondition(background.completed==background.total-1,"A seek cannot finish the job")
        background.finish();background.update(position:0)
        precondition(!background.active)
        precondition(background.begin(duration:100,position:0) && background.completed==0)
        let episode = PlaybackContent(type:"series",id:"tt1234567:1:1")
        // Actual build50 sequence. Replaying after a backward seek must keep
        // reporting real work instead of waiting to reach the old timestamp.
        var replayWork=BackgroundPlaybackWork()
        precondition(replayWork.begin(duration:2816.768,position:1952.945))
        replayWork.update(position:2061.340)
        let beforeRewind=replayWork.completed
        precondition(beforeRewind>108_000)
        replayWork.rebase(duration:2816.768,position:556.727)
        precondition(replayWork.completed==beforeRewind,"A seek is not completed work")
        precondition(replayWork.total>2_300_000,"Replaying expands the real remaining workload")
        replayWork.update(position:567.851)
        precondition(replayWork.completed>beforeRewind+11_000)
        let firstReplay=replayWork.completed
        for p in [583.108,596.148,612.039,624.104]{replayWork.update(position:p)}
        precondition(replayWork.completed>firstReplay+56_000,"Progress cannot freeze below the old start")
        let pausedWork=replayWork.completed
        replayWork.update(position:624.104);replayWork.update(position:nil)
        precondition(replayWork.completed==pausedWork,"No heartbeat while paused or unconfirmed")
        replayWork.rebase(duration:2816.768,position:2500)
        precondition(replayWork.completed==pausedWork)
        replayWork.update(position:2502)
        precondition(replayWork.completed>=pausedWork+1999)
        let atEnd=replayWork.completed
        replayWork.rebase(duration:2816.768,position:2000)
        replayWork.update(position:2001)
        precondition(replayWork.completed>=atEnd+999,"Track change/recovery starts a fresh confirmed segment")
        replayWork.rebase(duration:.nan,position:0)
        precondition(replayWork.active && replayWork.completed<replayWork.total)
        replayWork.finish();let endedWork=replayWork.completed
        replayWork.update(position:2800)
        precondition(!replayWork.active && replayWork.completed==endedWork)
        precondition(PlaybackResume.validated(4600.572,duration:2915) == 0)
        precondition(PlaybackResume.validated(2914,duration:2915) == 0)
        precondition(PlaybackResume.validated(422.058,duration:2915) == 422.058)
        precondition(PlaybackResume.validated(.nan,duration:2915) == 0)
        precondition(!PlaybackReadiness.progressed(actual:21.664,start:21.660,paused:false))
        precondition(!PlaybackReadiness.progressed(actual:.nan,start:21.660,paused:false))
        precondition(PlaybackReadiness.progressed(actual:22,start:21.660,paused:false))
        precondition(PlaybackReadiness.progressed(actual:21.660,start:21.660,paused:true))
        precondition(episode.positionKey == PlaybackContent(type:"series",id:"tt1234567:1:1").positionKey)
        precondition(episode.positionKey != PlaybackContent(type:"series",id:"tt1234567:1:2").positionKey)
        precondition(episode.positionKey != PlaybackContent(type:"movie",id:"tt1234567").positionKey)
        var requests = PlaybackRequestState()
        let first = requests.generation
        precondition(requests.accepts(first))
        requests.invalidate()
        precondition(!requests.accepts(first),"A late error from an old source must be ignored")
        precondition(requests.accepts(requests.generation))
        var intent = PlaybackIntent()
        intent.request(false); intent.request(true)
        precondition(!intent.accepts(false),"A late PAUSED must not replace the latest PLAY")
        precondition(intent.pending == true)
        precondition(intent.accepts(true) && intent.pending == nil)
        intent.request(false); precondition(!intent.accepts(true))
        precondition(intent.accepts(false))

        // The reported outage: failure while disconnected, repeated failure
        // callbacks, then reconnect. Only the real restart consumes a retry.
        var recovery=PlaybackRecoveryState()
        precondition(recovery.retrySameProducer(mode:"ffmpegH264",code:-542398533))
        precondition(!recovery.retrySameProducer(mode:"softwareVP8",code:-542398533))
        precondition(!recovery.retrySameProducer(mode:"ffmpegH264",code:-32))
        precondition(!recovery.retrySameProducer(mode:"ffmpegH264",code:nil))
        precondition(recovery.request())
        precondition(!recovery.retrySameProducer(mode:"ffmpegH264",code:-542398533))
        precondition(!recovery.begin(connected:false,blocked:false))
        precondition(recovery.request() && recovery.attempts == 0)
        precondition(!recovery.begin(connected:true,blocked:true))
        precondition(recovery.begin(connected:true,blocked:false))
        precondition(!recovery.pending && recovery.attempts == 1)
        precondition(!recovery.retrySameProducer(mode:"ffmpegH264",code:-542398533),"Same producer retry must be bounded")
        precondition(!recovery.begin(connected:true,blocked:false))
        precondition(recovery.request() && recovery.begin(connected:true,blocked:false))
        precondition(!recovery.request(),"A persistent failure must not loop forever")
        recovery.reset();precondition(recovery.request())

        // Fail RD before any real TV clock, then fail local copy. Resolve
        // once, with monotonic total AND final-attempt caps. No network here.
        let launch=ContinuousClock.now, sourceID=UUID(), receiver=NSObject(),otherTV=NSObject()
        func armed(_ markRejected:Bool=true)->PlaybackRecoveryState {
            var r=PlaybackRecoveryState()
            r.startedRemote(source:sourceID,id:"fixture",audio:"it",session:receiver,peer:"peer",now:launch)
            precondition(r.request())
            if markRejected {r.rejectedRemote()}
            precondition(r.begin(connected:true,blocked:false))
            return r
        }
        func claim(_ state:inout PlaybackRecoveryState,second:Int,source:UUID?=nil,file:String="fixture",
                   audio:String="it",session:NSObject?=nil,peer:String="peer")->ContinuousClock.Instant? {
            state.claimRemoteReturn(source:source ?? sourceID,id:file,audio:audio,session:session ?? receiver,
                peer:peer,now:launch.advanced(by:.seconds(second)))
        }
        var route=armed(false)
        precondition(claim(&route,second:20)==nil,"A disconnect alone must not retry a media route")
        route=armed()
        precondition(claim(&route,second:30)==launch.advanced(by:.seconds(36)))
        precondition(route.ignoreRetiredStatus(loaded:false,loadPending:false),"Old PAUSED/PLAYING during return or after timeout")
        precondition(!route.ignoreRetiredStatus(loaded:false,loadPending:true),"Permit ACK/progress for the new LOAD")
        precondition(!route.ignoreRetiredStatus(loaded:true,loadPending:false),"Never suppress an active session")
        func acceptsRecoveredClock(_ raw:Double,_ observed:Double,_ session:NSObject?=nil)->Bool {
            route.acceptsLateClock(source:sourceID,id:"fixture",audio:"it",session:session ?? receiver,
                peer:"peer",start:80.981,raw:raw,observed:observed,now:launch.advanced(by:.seconds(31)))
        }
        precondition(acceptsRecoveredClock(81.681,81.681))
        precondition(!acceptsRecoveredClock(80.981,81.9) && !acceptsRecoveredClock(81.681,80.981))
        precondition(!acceptsRecoveredClock(180,180) && !acceptsRecoveredClock(81.681,92))
        precondition(!acceptsRecoveredClock(81.681,81.681,otherTV))
        precondition(claim(&route,second:31)==nil && !route.request(),"Do not ping-pong")
        route=armed()
        route.startedRemote(source:sourceID,id:"fixture",audio:"it",session:receiver,peer:"peer",
                            now:launch.advanced(by:.seconds(40)))
        precondition(claim(&route,second:40)==launch.advanced(by:.seconds(42)))
        route=armed()
        precondition(claim(&route,second:42)==nil && !route.request(),"No dispatch at the deadline")
        route=armed();precondition(claim(&route,second:21,source:UUID())==nil)
        route=armed();precondition(claim(&route,second:21,file:"other")==nil)
        route=armed();precondition(claim(&route,second:21,audio:"en")==nil)
        route=armed();precondition(claim(&route,second:21,session:otherTV)==nil)
        route=armed();precondition(claim(&route,second:21,peer:"other")==nil)
        route=armed();route.reset()
        precondition(claim(&route,second:21)==nil && !route.remoteRejected && route.attempts==0)
        precondition(!route.ignoreRetiredStatus(loaded:false,loadPending:false))


        // A reconnect can precede the receiver's first media status. Keep
        // delivery through that gap and never reload over another program.
        var rejoin = CastRejoinStatus()
        rejoin.disconnected()
        precondition(rejoin.shouldRequest(now:100))
        precondition(!rejoin.shouldRequest(now:101))
        precondition(rejoin.observe(now:102,fresh:false,matches:true,hasMedia:true,idle:false,stopped:false) == .wait)
        precondition(rejoin.observe(now:103,fresh:true,matches:false,hasMedia:false,idle:true,stopped:false) == .wait)
        precondition(rejoin.observe(now:104,fresh:true,matches:true,hasMedia:true,idle:false,stopped:false) == .owned)
        rejoin.reset()
        precondition(!rejoin.pending && !rejoin.shouldRequest(now:105))
        rejoin.disconnected()
        precondition(rejoin.shouldRequest(now:110))
        precondition(rejoin.shouldRequest(now:115))
        precondition(rejoin.observe(now:115,fresh:false,matches:false,hasMedia:false,idle:true,stopped:false) == .wait)
        precondition(rejoin.observe(now:116,fresh:true,matches:false,hasMedia:false,idle:true,stopped:false) == .missing)
        precondition(rejoin.observe(now:116,fresh:true,matches:false,hasMedia:true,idle:false,stopped:false) == .otherMedia)
        precondition(rejoin.observe(now:116,fresh:true,matches:true,hasMedia:true,idle:true,stopped:true) == .stopped)
        precondition(rejoin.shouldRequest(now:120) && !rejoin.shouldRequest(now:125) && rejoin.shouldRequest(now:135))
        rejoin.disconnected()
        precondition(rejoin.shouldRequest(now:136))
        precondition(rejoin.observe(now:142,fresh:false,matches:false,hasMedia:false,idle:true,stopped:false) == .wait)

        // An empty status after a Cast reconnect must preserve both caption
        // overlay paths. A later real media failure can still fall back.
        precondition(CaptionRouteRecovery.forInterruption(transportOnly:true,normalized:false) == .preserve)
        precondition(CaptionRouteRecovery.forInterruption(transportOnly:true,normalized:true) == .preserve)
        precondition(CaptionRouteRecovery.forInterruption(transportOnly:false,normalized:false) == .tryNormalized)
        precondition(CaptionRouteRecovery.forInterruption(transportOnly:false,normalized:true) == .trySeparateText)

        var reconnect = CastReconnectSchedule()
        let initialDelays = (0..<5).map { _ in reconnect.delay(foreground:false) }
        precondition(initialDelays == [1,2,4,8,12])
        precondition((0..<3).allSatisfy { _ in reconnect.delay(foreground:false) == 60 })
        precondition(reconnect.delay(foreground:true) == 30)
        precondition(CastStatusCadence.interval(foreground:false,connected:false,deliveringLocally:true,starting:false,ownsPlayback:true) == nil)
        precondition(CastStatusCadence.interval(foreground:false,connected:true,deliveringLocally:false,starting:false,ownsPlayback:false) == nil)
        precondition(CastStatusCadence.interval(foreground:false,connected:true,deliveringLocally:false,starting:false,ownsPlayback:true) == 5)
        precondition(CastStatusCadence.interval(foreground:false,connected:true,deliveringLocally:true,starting:false,ownsPlayback:true) == 1)
        precondition(CastStatusCadence.interval(foreground:false,connected:true,deliveringLocally:false,starting:true,ownsPlayback:true) == 1)
        precondition(CastStatusCadence.interval(foreground:true,connected:true,deliveringLocally:false,starting:false,ownsPlayback:false) == 1)

        precondition(PlaybackCompletion.detachedEnd(finished:true,hasLoaded:true,pending:false,informationPresent:false,currentSession:12,lastSession:12))
        precondition(!PlaybackCompletion.detachedEnd(finished:true,hasLoaded:true,pending:false,informationPresent:false,currentSession:13,lastSession:12),"Another media session must not complete this episode")
        precondition(!PlaybackCompletion.detachedEnd(finished:true,hasLoaded:true,pending:true,informationPresent:false,currentSession:12,lastSession:12),"An old finish during replacement must be ignored")
        precondition(!PlaybackCompletion.detachedEnd(finished:true,hasLoaded:true,pending:false,informationPresent:true,currentSession:12,lastSession:12),"Known media still requires content ownership")
        precondition(!PlaybackCompletion.detachedEnd(finished:true,hasLoaded:true,pending:false,informationPresent:false,currentSession:0,lastSession:nil))

        // Transient PLAYING/BUFFERING acknowledgements without an advancing
        // receiver clock cannot conceal the second stall from the user log.
        var progress=PlaybackProgressMonitor()
        let start=Date(timeIntervalSince1970:1000)
        precondition(!progress.observe(position:2013.665,now:start,expectedToAdvance:true))
        for second in 1..<20 {
            precondition(!progress.observe(position:2013.665,now:start.addingTimeInterval(Double(second)),expectedToAdvance:true))
        }
        precondition(progress.observe(position:2013.665,now:start.addingTimeInterval(20),expectedToAdvance:true))
        precondition(!progress.observe(position:2013.665,now:start.addingTimeInterval(21),expectedToAdvance:false),"An intentional pause is not a stall")
        progress.reset()
        for second in 0...16 {
            precondition(!progress.observe(position:Double(second),now:start.addingTimeInterval(Double(second)),expectedToAdvance:true))
        }
        precondition(progress.stable,"Retry budget resets only after sustained real progress")
        precondition(!progress.observe(position:2,now:start.addingTimeInterval(17),expectedToAdvance:true),"A new backwards timeline restarts monitoring")
        precondition(!progress.stable)

        progress.reset()
        var probes=[Int]()
        for second in 0...120 {
            let stalled=progress.observe(position:130.307,now:start.addingTimeInterval(Double(second)),expectedToAdvance:true,fresh:second==0)
            precondition(!stalled,"Polling a cached Cast status must not trigger recovery")
            if progress.shouldProbe {probes.append(second)}
        }
        precondition(probes==[15,20],"Bound unanswered probes even if iOS keeps running")
        precondition(!progress.observe(position:130.307,now:start.addingTimeInterval(121),expectedToAdvance:true,fresh:true),"No stale recovery on wake")
        precondition(!progress.observe(position:252,now:start.addingTimeInterval(122),expectedToAdvance:true,fresh:true))
        precondition(!progress.shouldProbe && !progress.stable)
        progress.reset()
        for second in 0...21 {
            let fresh=[0,16,21].contains(second)
            let stalled=progress.observe(position:130.307,now:start.addingTimeInterval(Double(second)),expectedToAdvance:true,fresh:fresh)
            precondition(stalled==(second==21),"Fresh confirmations still identify a real frozen clock")
        }
        progress.reset()
        precondition(!progress.observe(position:5,now:start,expectedToAdvance:true))
        precondition(!progress.observe(position:5,now:start.addingTimeInterval(500),expectedToAdvance:false,fresh:false))
        precondition(!progress.shouldProbe,"An intentional pause needs no probes")

        var trackIntent = PlaybackTrackIntent.none
        precondition(!trackIntent.canStart(wantsPlayback:true,retryingFailure:true))
        trackIntent.enqueue()
        precondition(!trackIntent.canStart(wantsPlayback:true,retryingFailure:false))
        precondition(trackIntent.canStart(wantsPlayback:true,retryingFailure:true))
        trackIntent.enqueue(interruptedStartup:true)
        trackIntent.enqueue(); trackIntent.enqueue()
        precondition(trackIntent.canStart(wantsPlayback:true,retryingFailure:false),
                     "A newer track choice must retain the interrupted remote start")
        precondition(!trackIntent.canStart(wantsPlayback:false,retryingFailure:true),
                     "A delayed track request must never undo Stop")
        trackIntent = .none
        precondition(!trackIntent.canStart(wantsPlayback:true,retryingFailure:false))

        var wake = PlaybackTimeline()
        wake.begin(at:120); wake.dispatchedLoad(now:100)
        precondition(!wake.shouldProbeLoad(now:100.9))
        precondition(wake.shouldProbeLoad(now:101) && !wake.shouldProbeLoad(now:102))
        precondition(wake.shouldProbeLoad(now:103) && wake.shouldProbeLoad(now:107))
        precondition(wake.shouldProbeLoad(now:115) && !wake.shouldProbeLoad(now:170))
        precondition(!wake.observe(184,ready:true),"An approximate clock cannot confirm a suspended LOAD")
        precondition(!wake.observe(184,ready:false,freshPlayingLoad:(184,170)))
        precondition(!wake.observe(184,ready:true,freshPlayingLoad:(120,170)))
        precondition(!wake.observe(184,ready:true,freshPlayingLoad:(184,101)))
        precondition(!wake.observe(184,ready:true,freshPlayingLoad:(.nan,170)))
        precondition(!wake.observe(90,ready:true,freshPlayingLoad:(90,170)))
        wake.queue(at:300)
        precondition(wake.observe(184.1,ready:true,freshPlayingLoad:(184,170)))
        precondition(wake.target == nil && wake.consumeQueued()==300 && !wake.shouldProbeLoad(now:171))
        wake.begin(at:30)
        precondition(!wake.observe(185,ready:true,freshPlayingLoad:(185,400)),"Do not apply a prior LOAD allowance to a backward seek")
        wake.begin(at:0);wake.dispatchedLoad(now:200)
        precondition(wake.shouldProbeLoad(now:260) && !wake.shouldProbeLoad(now:260.1))
        precondition(wake.observe(57,ready:true,freshPlayingLoad:(57,260)) && !wake.shouldProbeLoad(now:300))

        var timeline = PlaybackTimeline()
        timeline.begin(at:600)
        precondition(!timeline.observe(0,ready:false))
        precondition(!timeline.observe(0,ready:true))
        precondition(!timeline.observe(93,ready:true))
        precondition(timeline.target == 600)
        precondition(timeline.observe(600.25,ready:true))
        precondition(timeline.target == nil)
        timeline.begin(at:90)
        precondition(!timeline.observe(601,ready:true),"A backward seek must not be replaced by the old position")
        precondition(timeline.observe(90.5,ready:true))
        timeline.begin(at:0)
        precondition(!timeline.observe(500,ready:true))
        precondition(timeline.observe(0,ready:true))
        timeline.begin(at:25); timeline.begin(at:.nan)
        precondition(timeline.target == 25)
        timeline.reset(); precondition(timeline.target == nil)
        timeline.begin(at:100); timeline.queue(at:200); timeline.queue(at:450)
        precondition(!timeline.observe(0,ready:true))
        precondition(timeline.target == 100 && timeline.queuedTarget == 450)
        precondition(timeline.observe(100,ready:true))
        precondition(timeline.consumeQueued() == 450)
        timeline.begin(at:450); precondition(!timeline.observe(100,ready:true))
        precondition(timeline.observe(450,ready:true))
        timeline.queue(at:30); timeline.reset(); precondition(timeline.queuedTarget == nil)

        var checkpoint=PlaybackTimeline()
        checkpoint.begin(at:600)
        var failedReplacement=checkpoint
        failedReplacement.queue(at:900)
        let restored=failedReplacement.restoring(checkpoint)
        precondition(restored.target == nil && restored.queuedTarget == 900)
        var accepted=restored
        precondition(accepted.observe(100,ready:true),"Failed seek rollback must accept the still-playing old timeline")
        precondition(accepted.consumeQueued() == 900,"A newer queued seek must survive rollback")

        for rate in [24000.0/1001,24,25,30000.0/1001,30] {
            let video = VideoFormat(codec:"h264",width:1920,height:1080,frameRate:rate,profile:100,level:41)
            precondition(!video.requiresConversion)
            precondition(video.conversionFrameRate == nil,"Compatible frame rates must not be forced to 30")
            precondition(video.conversionBitrate >= 10000)
        }
        let sixty = VideoFormat(codec:"h264",width:1280,height:720,frameRate:60000.0/1001)
        precondition(!sixty.requiresConversion && sixty.conversionFrameRate == nil)
        let fullHD60 = VideoFormat(codec:"h264",width:1920,height:1080,frameRate:60)
        precondition(fullHD60.requiresConversion && fullHD60.conversionFrameRate == 30)
        precondition(!VideoFormat(codec:"h264",width:1920,height:1080,frameRate:0).requiresConversion)
        precondition(VideoFormat(codec:"hevc",width:1920,height:1080,frameRate:25).requiresConversion)
        precondition(VideoFormat(codec:"h264",width:1920,height:1080,frameRate:24,profile:110).requiresConversion)
        precondition(VideoFormat(codec:"h264",width:1920,height:1080,frameRate:24000.0/1001).frameRateLabel == "23.976 fps")
        var live=LiveActivityUpdatePolicy()
        let base=Date(timeIntervalSince1970:1000)
        precondition(live.accept(title:"A",status:"Play",playing:true,position:0,duration:100,step:30,now:base))
        precondition(!live.accept(title:"A",status:"Play",playing:true,position:1,duration:100,step:30,now:base.addingTimeInterval(1)))
        precondition(live.accept(title:"A",status:"Play",playing:true,position:30,duration:100,step:30,now:base.addingTimeInterval(30)))
        precondition(live.accept(title:"A",status:"Play",playing:true,position:5,duration:100,step:30,now:base.addingTimeInterval(31)))
        precondition(live.accept(title:"A",status:"Pause",playing:false,position:5,duration:100,step:30,now:base.addingTimeInterval(32)))
        precondition(!live.accept(title:"A",status:"Pause",playing:false,position:5,duration:100,step:30,now:base.addingTimeInterval(33)))
        precondition(live.accept(title:"B",status:"Pause",playing:false,position:5,duration:100,step:30,now:base.addingTimeInterval(34)))
        precondition(live.accept(title:"B",status:"Pause",playing:false,position:5,duration:100,step:15,now:base.addingTimeInterval(35)))
        precondition(!live.accept(title:"B",status:"Pause",playing:false,position:.nan,duration:100,step:15,now:base.addingTimeInterval(36)))
        print("Playback generation, seek confirmation and original frame-rate regressions passed")
    }
}


