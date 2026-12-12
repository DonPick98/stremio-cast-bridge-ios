import Foundation

final class StubProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: Any]))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, object) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let playlist=object["mockPlaylist"] as? String {
                client?.urlProtocol(self,didLoad:Data(playlist.utf8))
            } else {
                client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: object))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

actor ProgressLog {
    var states: [String] = []
    func append(_ state: String) { states.append(state) }
}
@main struct ResolverTests {
    static func testLegacyMasters() {
        func master(_ attributes:[String]) -> String {
            "#EXTM3U\r\n"+attributes.map{"#EXT-X-STREAM-INF:BANDWIDTH=2200000,"+$0+"\r\nchild.m3u8\r\n"}.joined()
        }
        let classic=CastReceiverVideoProfile(modelName:nil),third=CastReceiverVideoProfile.thirdGeneration
        let valid="CODECS=\"mp4a.40.2,avc1.4D401F\",RESOLUTION=1280x720,FRAME-RATE=59.94"
        let hevc="CODECS=\"hvc1.1.6.L93.B0,mp4a.40.2\",RESOLUTION=1280x720"
        let high="CODECS=\"avc3.64002A,mp4a.40.2\",RESOLUTION=1920x1080,FRAME-RATE=59.940"
        for impossible in [hevc,"CODECS=\"hev1.2.4.L153.B0\"","CODECS=\"vp09.00.10.08\"",
                           "CODECS=\"av01.0.08M.08\"","CODECS=\"dvhe.05.06\"",
                           "CODECS=\"avc1.6E0028\"","CODECS=\"avc1.640032\"","RESOLUTION=3840x2160",
                           "FRAME-RATE=120.0","RESOLUTION=1280x720,FRAME-RATE=61",
                           "CODECS=\"vp8\",RESOLUTION=1920x1080,FRAME-RATE=60",
                           "CODECS=\"avc1\",RESOLUTION=3840x2160"] {
            let item=master([hevc,impossible])
            precondition(RDNativeResolver.hasPlayableEntries(item))
            precondition(!classic.permitsHLSMaster(item) && !third.permitsHLSMaster(item))
            precondition(CastReceiverVideoProfile.ultra.permitsHLSMaster(item))
            precondition(CastReceiverVideoProfile.googleTV.permitsHLSMaster(item))
            precondition(classic.permitsHLSMaster(master([impossible,valid])))
            precondition(classic.permitsHLSMaster(master([valid,impossible])))
        }
        for thirdOnly in [high,"CODECS=\"avc1.64002a\"","FRAME-RATE=50.00,RESOLUTION=1920x1080",
                          "RESOLUTION=1280x800,FRAME-RATE=59.94","CODECS=\"mp4a.40.2, avc3.64002A\""] {
            let item=master([thirdOnly])
            precondition(!classic.permitsHLSMaster(item) && third.permitsHLSMaster(item))
        }
        for possible in [valid,"RESOLUTION=1920x1080,FRAME-RATE=29.970,CODECS=\"avc1.640029\"","FRAME-RATE=59.94",
                         "AVERAGE-BANDWIDTH=900000","CODECS=\"mp4a.40.2\"","CODECS=\"hvc1,avc1.640029\"",
                         "CODECS=\"unrecognized\"","CODECS=\"avc1.zzzzzz\"","CODECS=\"avc1.6400FF\"",
                         "VIDEO=\"CODECS=hvc1,FRAME-RATE=120,RESOLUTION=3840x2160\"",
                         "SUPPLEMENTAL-CODECS=\"dvh1.08.06\",CODECS=\"avc1.640029,mp4a.40.2\"",
                         "CODECS=\"hvc1\",CODECS=\"avc1.640029\"","CODECS=\"hvc1","RESOLUTION=0x2160",
                         "RESOLUTION=bogus,FRAME-RATE=60","FRAME-RATE=1e2","FRAME-RATE=NaN","CODECS=hev1"] {
            precondition(classic.permitsHLSMaster(master([hevc,possible])),"Fail open: \(possible)")
        }
        let vp8="CODECS=\"vp08.00.10.08\",RESOLUTION=1280x720,FRAME-RATE=60"
        precondition(classic.permitsHLSMaster(master([vp8])) && third.permitsHLSMaster(master([vp8])))
        precondition(!third.permitsHLSMaster(master(Array(repeating:hevc,count:128))))
        precondition(third.permitsHLSMaster(master(Array(repeating:hevc,count:129))))
        precondition(classic.permitsHLSMaster("#EXTM3U\n#EXTINF:4,\nclip.ts\n"))
    }

    static func main() async throws {
        testLegacyMasters()
        // Source-list hints must never force or promise a playback route.
        func likely(_ source:String,_ model:String?=nil)->Bool {
            SourceVideoCompatibility.hint(source)?.mayCopy(on:model) == true
        }
        let classic="Chromecast"
        let third="Chromecast (3rd gen)"
        let ultra="Chromecast Ultra"
        let streamer="Google TV Streamer (4K)"
        let hd="Chromecast with Google TV (HD)"
        precondition(likely("Test.1080p.x264.EAC3.mkv",classic))
        precondition(likely("Test.720p60.H.264.mp4"))
        precondition(!likely("Test.1080p60.H.264.mp4",classic))
        precondition(likely("Test.1080p60.H.264.mp4",third))
        precondition(likely("Test.1920x1080.avc1.23.976fps"))
        precondition(!likely("Test.1080p.x265",classic))
        precondition(likely("Test.1080p.x265.Main10",ultra))
        precondition(likely("Test.2160p60.x265.10bit",streamer))
        precondition(!likely("Test.2160p60.x265.10bit",hd))
        precondition(!likely("Test.2160p60.x265.10bit","Unknown receiver"))
        for uncertain in ["Test.1080p","Test.x264","Test.1080p.x264.x265","Test.1080p.x264.AV1",
                          "Test.1080p.x264.Hi10P","Test.1080p.x264.10-bit","Test.1080p.x264.4:2:2",
                          "Test.1080p.x265.DV","Test.2160p.x265.4096x2160",
                          "Test.720p.1080p.x264","Test.1080p.4K.x264","Test.1080p30.x264.25fps",
                          "Test.4320p.x265","Test.1080p.x264.HDR"] {
            precondition(!likely(uncertain,streamer),"Misleading source badge: \(uncertain)")
        }
        print("Source video badges: conservative metadata, classic / 3rd-gen / Ultra / Google TV and ambiguous hints passed")
        precondition(CastContentIdentity.matches(expected:"https://example.test/movie",contentURL:"https://example.test/movie",contentID:"receiver-generated-id"))
        precondition(CastContentIdentity.matches(expected:"https://example.test/movie",contentURL:nil,contentID:"https://example.test/movie"))
        precondition(!CastContentIdentity.matches(expected:"https://example.test/movie",contentURL:"https://example.test/other",contentID:"unrelated"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let resolver = RDNativeResolver(apiKey: String(repeating: "a", count: 30), session: URLSession(configuration: config))
        let subtitleCodec = "ass"
        var unavailable = false
        var responseHost = "1.download.real-debrid.com"
        var expectedAudio="eng1"
        var allowMedium=false,mediumInvalid=false,highInvalid=false,mediumOnly=false
        var manifestRequests=[String]()
        var overrides=[String:String]()
        var cachedOnly=false
        var mockPlaylist="#EXTM3U\n#EXTINF:6,\npart.ts"
        var audioDetails = ["jpn1":["lang_iso":"jpn","codec":"aac"]]
        StubProtocol.handler = { request in
            if request.url?.host=="stream.real-debrid.com" {
                precondition(request.value(forHTTPHeaderField:"Authorization")==nil)
                let filename=request.url?.lastPathComponent ?? ""
                precondition(filename=="high.m3u8" || (allowMedium && filename=="medium.m3u8"))
                precondition(request.url?.path=="/t/test/\(expectedAudio)/none/aac/\(filename)")
                manifestRequests.append(filename)
                if mediumInvalid && filename=="medium.m3u8" { return (200,["mockPlaylist":"<html>not HLS</html>"]) }
                if highInvalid && filename=="high.m3u8" { return (200,["mockPlaylist":"#EXTM3U\n#EXTINF:6,\n"]) }
                return (200,["mockPlaylist":overrides[filename] ?? mockPlaylist])
            }
            precondition(!cachedOnly,"Unexpected metadata request on a warm language switch")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + String(repeating: "a", count: 30))
            switch request.url!.lastPathComponent {
            case "link":
                return (200, ["id": "test", "download": "https://\(responseHost)/file/test.mkv", "filename": "test.mkv"])
            case "test":
                if request.url!.path.contains("mediaInfos") {
                    return (200, ["details": ["video": ["codec": "h264", "width": 1920, "height": 1080, "fps": "24000/1001"], "audio": audioDetails, "subtitles": ["eng1": ["lang_iso": "eng", "codec": subtitleCodec]]]])
                }
                if unavailable { return (503, [:]) }
                if mediumOnly {return (200,["apple":["medium":"https://stream.real-debrid.com/t/test/jpn1/none/aac/medium.m3u8"]])}
                return (200, ["apple": ["high": "https://stream.real-debrid.com/t/test/jpn1/none/aac/high.m3u8", "medium": "https://stream.real-debrid.com/t/test/jpn1/none/aac/medium.m3u8"]])
            default: fatalError("Unexpected API request")
            }
        }
        let link = URL(string: "https://real-debrid.com/d/test")!
        let media = try await resolver.prepare(directLink: link)
        precondition(media.directCompatible)
        precondition(media.directAudioNotice == nil && media.audioCodecsDescription == "AAC")
        precondition(media.directContentType == "video/x-matroska")
        precondition(media.videoDescription.contains("1920×1080"))
        precondition(media.availableQualities.contains(.high))
        let converted = try media.streamURL(audio: "jpn1", subtitle: "eng1", quality: .high)
        precondition(converted.path == "/t/test/jpn1/eng1/aac/high.m3u8")
        do { _ = try media.streamURL(audio: "eng99"); fatalError("Invalid audio accepted") } catch RDResolverError.invalidTrack {}
        do { _ = try media.streamURL(audio: "jpn1", quality: .original); fatalError("Missing quality silently downgraded") } catch RDResolverError.invalidStream {}
        unavailable = true
        let directOnly = try await resolver.prepare(directLink: link)
        precondition(directOnly.availableQualities.isEmpty && directOnly.directCompatible)
        audioDetails = ["jpn1":["lang_iso":"jpn","codec":"ac3"]]
        let dolby = try await resolver.prepare(directLink:link)
        precondition(!dolby.directCompatible && dolby.audioCodecsDescription == "AC3" && dolby.directAudioNotice?.contains("Dolby") == true)
        audioDetails = ["jpn1":["lang_iso":"jpn","codec":"aac"],"eng1":["lang_iso":"eng","codec":"aac"]]
        let multiple = try await resolver.prepare(directLink:link)
        precondition(!multiple.directCompatible && multiple.directAudioNotice?.contains("sceglie l’audio del file") == true)
        unavailable=false
        var multi=multiple
        multi.downloadID="test"
        let remote=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"eng1",cached:nil)
        precondition(remote.url.path=="/t/test/eng1/none/aac/high.m3u8")
        let plan=remote.plan
        precondition(!plan.usable(id:"other",media:multi,account:plan.account,now:plan.created))
        precondition(!plan.usable(id:"test",media:multi,account:"different",now:plan.created))
        precondition(!plan.usable(id:"test",media:multi,account:plan.account,now:plan.created+601))
        expectedAudio="jpn1";cachedOnly=true
        let changed=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:plan)
        precondition(changed.url.path=="/t/test/jpn1/none/aac/high.m3u8")
        expectedAudio="eng1";cachedOnly=false
        allowMedium=true
        manifestRequests=[]
        let compact=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"eng1",cached:plan,preferCompact:true)
        precondition(compact.plan.quality == .medium && compact.url.lastPathComponent=="medium.m3u8" && manifestRequests==["medium.m3u8"])
        expectedAudio="jpn1";cachedOnly=true
        let switched=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:compact.plan,preferCompact:true)
        precondition(switched.url.path=="/t/test/jpn1/none/aac/medium.m3u8")
        cachedOnly=false;mediumInvalid=true;manifestRequests=[]
        let backup=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,preferCompact:true)
        precondition(backup.plan.quality == .high && manifestRequests==["medium.m3u8","high.m3u8"])
        mediumInvalid=false;highInvalid=true;manifestRequests=[]
        let smaller=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil)
        precondition(smaller.plan.quality == .medium && manifestRequests==["high.m3u8","medium.m3u8"])
        precondition(RDNativeResolver.hasPlayableEntries("#EXTM3U\r\n#EXTINF:6,\r\n#EXT-X-BYTERANGE:500@0\r\npart.ts\r\n"))
        precondition(RDNativeResolver.hasPlayableEntries("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2200000\nv.m3u8\n"))
        for bad in ["#EXTINF:6,\n","#EXT-X-STREAM-INF:BANDWIDTH=2200000\n","#EXTINF:6,\n#EXT-X-ENDLIST\n",
                    "#EXTINF:6,\npart.ts\n#EXTINF:6,\n","#EXTINF:6,\n#EXTINF:6,\npart.ts","\npart.ts"] {
            precondition(!RDNativeResolver.hasPlayableEntries("#EXTM3U\n"+bad))
        }
        highInvalid=false
        let avc="#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1500000,CODECS=\"mp4a.40.2,avc1.4d401f\"\nchild.m3u8\n"
        let hevc="#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000,CODECS=\"hvc1.1.6.L93.B0,mp4a.40.2\"\nchild.m3u8\n"
        let level42="#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000,CODECS=\"avc1.64002A\"\nchild.m3u8\n"
        overrides=["medium.m3u8":hevc,"high.m3u8":avc]
        manifestRequests=[]
        let classicFallback=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,preferCompact:true,receiver:.classic)
        precondition(classicFallback.plan.quality == .high && manifestRequests==["medium.m3u8","high.m3u8"])
        // A warm plan built before learning the receiver still revalidates
        // only the chosen audio. No account refresh, child or media request.
        cachedOnly=true;manifestRequests=[]
        let warmFallback=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:compact.plan,preferCompact:true,receiver:.classic)
        precondition(warmFallback.plan.quality == .high && manifestRequests==["medium.m3u8","high.m3u8"])
        precondition(warmFallback.plan.created==compact.plan.created && warmFallback.url.path=="/t/test/jpn1/none/aac/high.m3u8")
        expectedAudio="eng1";manifestRequests=[]
        let retained=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"eng1",cached:warmFallback.plan,preferCompact:true,receiver:.classic)
        precondition(retained.url.path=="/t/test/eng1/none/aac/high.m3u8" && manifestRequests==["high.m3u8"])
        expectedAudio="jpn1";overrides["high.m3u8"]=level42
        for warmed in [true,false] {
            cachedOnly=warmed;manifestRequests=[]
            do {
                _=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:warmed ? compact.plan:nil,
                    preferCompact:true,receiver:.classic)
                fatalError("Both legacy variants impossible")
            } catch RDResolverError.invalidStream {}
            precondition(manifestRequests==["medium.m3u8","high.m3u8"])
        }
        cachedOnly=false;manifestRequests=[]
        let thirdFallback=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,preferCompact:true,receiver:.thirdGeneration)
        precondition(thirdFallback.plan.quality == .high && manifestRequests==["medium.m3u8","high.m3u8"])
        manifestRequests=[]
        let modern=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,preferCompact:true,receiver:.googleTV)
        precondition(modern.plan.quality == .medium && manifestRequests==["medium.m3u8"])
        overrides["medium.m3u8"]=hevc+avc.dropFirst(8);manifestRequests=[]
        let mixed=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,preferCompact:true,receiver:.classic)
        precondition(mixed.plan.quality == .medium && manifestRequests==["medium.m3u8"])
        overrides["medium.m3u8"]=avc;manifestRequests=[]
        let fromHigh=try await resolver.remoteSelection(id:"test",original:multi,audioKey:"jpn1",cached:nil,receiver:.classic)
        precondition(fromHigh.plan.quality == .medium && manifestRequests==["high.m3u8","medium.m3u8"])
        overrides=[:]
        print("Legacy HLS: receiver boundaries, ambiguous masters, preserved audio, cold/warm fallback with no child probes")
        mediumOnly=true;manifestRequests=[]
        audioDetails = ["jpn1":["lang_iso":"jpn","codec":"aac"]]
        var single=media;single.downloadID="test"
        let singleURL=try await resolver.remoteCompatibilityURL(id:"test",original:single,audioKey:"jpn1")
        precondition(singleURL.lastPathComponent=="medium.m3u8" && manifestRequests==["medium.m3u8"])
        mediumOnly=false;allowMedium=true
        mockPlaylist="<html>expired</html>"
        do { _ = try await resolver.remoteCompatibilityURL(id:"test",original:single,audioKey:"jpn1"); fatalError("Single audio accepted invalid playlist") } catch RDResolverError.invalidStream {}
        audioDetails = ["jpn1":["lang_iso":"jpn","codec":"aac"],"eng1":["lang_iso":"eng","codec":"aac"]]
        expectedAudio="eng1"
        do { _ = try await resolver.remoteCompatibilityURL(id:"test",original:multi,audioKey:"eng1"); fatalError("Invalid playlist accepted") } catch RDResolverError.invalidStream {}
        print("Remote HLS: bounded single-track validation, compact selection, high fallback, warm audio switch and no video segments fetched")
        audioDetails = ["jpn1":["lang_iso":"jpn","codec":"aac"]]
        responseHost = "example.com"
        do { _ = try await resolver.prepare(directLink: link); fatalError("Untrusted download accepted") } catch RDResolverError.invalidStream {}
        do { _ = try await resolver.prepare(directLink: URL(string: "https://example.com/file.mkv")!); fatalError("Untrusted input accepted") } catch RDResolverError.invalidStream {}
        unavailable = false; responseHost = "1.download.real-debrid.com"
        let normal = StubProtocol.handler!
        var additions = 0, infoCalls = 0, alwaysPending = false
        StubProtocol.handler = { request in
            let path = request.url!.path
            if path.contains("torrents/addMagnet") { additions += 1; return (201,["id":"fixture-torrent"]) }
            if path.contains("torrents/selectFiles") { return (204,[:]) }
            if path.contains("torrents/info") {
                infoCalls += 1
                if !alwaysPending && infoCalls == 1 { return (200,["status":"magnet_conversion","files":[],"progress":0]) }
                let status = alwaysPending ? "downloading" : infoCalls == 2 ? "waiting_files_selection" : infoCalls == 3 ? "downloading" : "downloaded"
                return (200,["status":status,"progress":alwaysPending ? 42 : status == "downloaded" ? 100 : 25,
                             "files":[["id":1,"path":"/test.mkv","bytes":100,"selected":status == "waiting_files_selection" ? 0 : 1]],"links":["https://real-debrid.com/d/test"]])
            }
            return try normal(request)
        }
        let progress = ProgressLog()
        let preparing = RDNativeResolver(apiKey:String(repeating:"a",count:30),session:URLSession(configuration:config),pollDelay:0,maxPreparationChecks:8)
        let ready = try await preparing.prepare(torrentHash:String(repeating:"b",count:40),filename:"test.mkv",onProgress:{state,_ in await progress.append(state)})
        precondition(ready.directCompatible && additions == 1 && infoCalls == 4)
        let states = await progress.states
        precondition(states == ["magnet_conversion","waiting_files_selection","downloading","downloaded","reading_metadata"])
        alwaysPending = true; additions = 0
        let pending = RDNativeResolver(apiKey:String(repeating:"a",count:30),session:URLSession(configuration:config),pollDelay:0,maxPreparationChecks:2)
        for _ in 0..<2 {
            do { _ = try await pending.prepare(torrentHash:String(repeating:"c",count:40),filename:"test.mkv"); fatalError("Pending source marked ready") }
            catch RDResolverError.fileNotReady(let state, let percent) { precondition(state == "downloading" && percent == 42) }
        }
        precondition(additions == 1,"Pending torrent was added more than once")
        for (status,code) in [(451,35),(451,36),(403,8)] {
            StubProtocol.handler = { _ in (status,["error_code":code,"error":"not displayed verbatim"]) }
            do { _ = try await resolver.prepare(directLink:link); fatalError("RD failure swallowed") }
            catch RDResolverError.apiFailure(let actualStatus,let actualCode,let stage) { precondition(actualStatus == status && actualCode == code && stage == "collegamento video") }
        }
        var rateRequests = 0
        StubProtocol.handler = { _ in rateRequests += 1; return (429,["error_code":34]) }
        for _ in 0..<2 {
            do { _ = try await resolver.prepare(directLink:link); fatalError("Rate limit ignored") }
            catch RDResolverError.rateLimited(let wait) { precondition(wait > 0) }
        }
        precondition(rateRequests == 1,"Cooldown sent another network request")
        print("Resolver tests passed: direct playback, automatic readiness, progress, pending reuse, RD codes and rate-limit cooldown")
    }
}
