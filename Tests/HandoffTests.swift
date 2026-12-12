import Foundation

final class HandoffStub: URLProtocol {
    static var status = 200
    static var method="POST"
    static var requests=0
    static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.httpMethod == Self.method)
        Self.requests += 1
        if Self.method=="GET" {precondition(request.url?.host=="v3-cinemeta.strem.io" && request.url?.path=="/meta/series/tt1234567.json")}
        precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
        let response = HTTPURLResponse(url:request.url!,statusCode:Self.status,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct HandoffTests {
    static func checkSelectionIdentity() throws {
        func handoff(_ selection: String?) -> BridgeHandoff {
            BridgeHandoff(version: 1, status: "ready", provider: "torrentio", type: "movie",
                          id: "tt1234567", selection: selection, subtitleLanguage: "ita", externalSubtitleURL: nil)
        }
        func row(hash: String = "a", bytes: Int = 1, language: String = "it",
                 path: String = "first", filename: String? = "Example.mkv") throws -> AddonStream {
            var hints: [String: Any] = ["videoSize": bytes]
            if let filename { hints["filename"] = filename }
            let raw: [String: Any] = ["url": "https://example.invalid/" + path,
                "name": "Example", "description": "HD", "infoHash": String(repeating: hash, count: 40),
                "behaviorHints": hints, "subtitles": [["url": "https://example.invalid/sub", "lang": language]]]
            return try JSONDecoder().decode(AddonStream.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let a = try row(), clone = try row(), other = try row(filename: "Other.mkv")
        let file = handoff(a.identity)
        precondition(file.matchedSource(in: [other, a])?.rowID == a.rowID)
        precondition(file.matchedSource(in: [other, clone, a])?.rowID == clone.rowID)
        precondition(file.matchedSource(in: [other]) == nil)
        precondition(handoff(nil).matchedSource(in: [a]) == nil)
        for alternative in try [row(hash: "b"), row(bytes: 2), row(language: "fr"),
                                row(path: "second"), row(filename: "Example.MKV")] {
            precondition(a.identity == alternative.identity && !a.sameChoice(as: alternative))
            precondition(file.matchedSource(in: [a, clone, alternative]) == nil)
            precondition(file.matchedSource(in: [alternative, a]) == nil)
        }
        let t1 = try row(filename: nil), t2 = try row(hash: "b", filename: nil)
        precondition(handoff(t1.identity).matchedSource(in: [t1])?.rowID == t1.rowID)
        precondition(handoff(t1.identity).matchedSource(in: [t1, t2]) == nil)
        print("Handoff identity passed: unique and exact clones, no automatic choice for ambiguous matches")
    }

    static func main() async throws {
        try checkSelectionIdentity()
        let sourcePayload=Data(#"{"url":"https://example.test/stream","description":"1080p x264","behaviorHints":{"filename":"Test.1080p.x265.mkv"}}"#.utf8)
        let hintedSource=try JSONDecoder().decode(AddonStream.self,from:sourcePayload)
        precondition(hintedSource.videoCompatibilityHint?.mayCopy(on:"Chromecast") == false)
        precondition(hintedSource.videoCompatibilityHint?.mayCopy(on:"Google TV Streamer") == true)
        let descriptionPayload=Data(#"{"url":"https://example.test/stream","description":"1080p x264"}"#.utf8)
        let describedSource=try JSONDecoder().decode(AddonStream.self,from:descriptionPayload)
        precondition(describedSource.videoCompatibilityHint?.mayCopy(on:nil) == true)
        func source(_ label:String,_ bytes:Int64?=nil) throws -> AddonStream {
            var json:[String:Any]=["url":"https://example.test/stream","description":label]
            if let bytes {json["behaviorHints"]=["videoSize":bytes]}
            return try JSONDecoder().decode(AddonStream.self,from:JSONSerialization.data(withJSONObject:json))
        }
        let suite="bridge-ranking-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite)}
        let rows=try [source("2160p x264",8_000_000_000),source("1080p60 H264",400_000_000),
                      source("1080p24 x264 2,7 GB"),source("1080p x265",300_000_000),
                      source("720p x264 650 MB"),source("1080p H.264"),source("720p x264 650 MB alternate")]
        func order(_ receiver:CastReceiverVideoProfile?,constrained:Bool=false)->[String] {
            BridgeClient.orderedSources(rows,receiver:receiver,constrained:constrained,defaults:defaults).map(\.descriptionText)
        }
        let labels=rows.map(\.descriptionText)
        let twins=try [source("1080p x264"),source("1080p x264")]
        precondition(twins[0].rowID != twins[1].rowID)
        precondition(BridgeClient.orderedSources(twins,receiver:.classic,defaults:defaults).map(\.rowID)==twins.map(\.rowID))
        precondition(order(nil)==labels && order(.googleTV)==labels)
        precondition(order(nil,constrained:true)==order(.classic,constrained:true))
        precondition(order(.classic)==[4,6,2,5,3,1,0].map{labels[$0]})
        precondition(order(.thirdGeneration).first==labels[1])
        precondition(order(.googleTV,constrained:true).first==labels[3])
        precondition(order(.classic).count==rows.count && HandoffStub.requests==0)
        defaults.set("addon",forKey:"cast.sources.order")
        precondition(order(.classic)==labels && order(.classic,constrained:true)==labels)
        defaults.set(1080,forKey:"cast.sources.resolution")
        precondition(order(.classic)==[1,2,3,5,4,6,0].map{labels[$0]})
        defaults.removeObject(forKey:"cast.sources.resolution")
        defaults.set("auto",forKey:"cast.sources.order")
        precondition(order(.classic).first==labels[4])
        defaults.set("large",forKey:"cast.sources.order")
        precondition(order(.classic).first==labels[0])
        defaults.set("small",forKey:"cast.sources.order")
        defaults.set(720,forKey:"cast.sources.resolution")
        precondition(order(.classic).first==labels[4])
        print("Metadata-only ranking: legacy cadence, HD before unsupported 4K, stable ties, no size cap or hidden sources, preferences preserved")
        let key=String(repeating:"A",count:32)
        let torrentio="https://torrentio.strem.fun/language=english%7Crealdebrid=\(key)/manifest.json"
        let parsed=try AddonConfigStore.parse(torrentio,provider:"torrentio")
        precondition(parsed.realDebridKey==key)
        let lite=try AddonConfigStore.parse("stremio://torrentio.strem.fun/lite/realdebrid=\(key)/manifest.json",provider:"torrentio")
        precondition(lite.realDebridKey==key && lite.manifest.scheme=="https")
        func comet(_ object:[String:Any],urlSafe:Bool=false)throws->String {
            var encoded=try JSONSerialization.data(withJSONObject:object).base64EncodedString()
            if urlSafe {encoded=encoded.replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")}
            return "https://comet.elfhosted.com/"+encoded+"/manifest.json"
        }
        let legacy:[String:Any]=["debridService":"realdebrid","debridApiKey":key]
        let modern:[String:Any]=["debridServices":[["service":"torbox","apiKey":"other-service"],["service":"realdebrid","apiKey":key]]]
        var empty=legacy;empty["debridServices"]=[]
        for object in [legacy,modern,empty] {
            for safe in [false,true] {
                let result=try AddonConfigStore.parse(comet(object,urlSafe:safe),provider:"comet")
                precondition(result.realDebridKey==key)
            }
        }
        var overrides=legacy;overrides["debridServices"]=[["service":"torbox","apiKey":"other-service"]]
        var malformed=legacy;malformed["debridServices"]="invalid"
        for input in [try comet(overrides),try comet(malformed),try comet([:]),try comet(["debridService":"realdebrid","debridApiKey":"short"]),"https://comet.elfhosted.com/manifest.json"] {
            do {_ = try AddonConfigStore.parse(input,provider:"comet");fatalError("Unconfigured or overridden RD accepted")}
            catch AddonConfigError.missingRealDebrid {}
        }
        do {_ = try AddonConfigStore.parse(torrentio.replacingOccurrences(of:"torrentio.strem.fun",with:"untrusted.example"),provider:"torrentio");fatalError("Unknown host accepted")}
        catch AddonConfigError.invalidManifest {}
        print("Addon configuration tests passed: Torrentio/lite, Comet legacy/modern, precedence, URL-safe base64 and rejection")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HandoffStub.self]
        let client = BridgeClient(session:URLSession(configuration:config))
        HandoffStub.body = Data(#"{"version":1,"status":"ready","provider":"torrentio","type":"series","id":"tt1234567:1:1","selection":null,"subtitleLanguage":"eng"}"#.utf8)
        let ready = try await client.handoff(ticket:"test-only-ticket")
        precondition(ready.status == "ready")
        for status in [400,403,404,429,503] {
            HandoffStub.status = status
            do { _ = try await client.handoff(ticket:"test-only-ticket"); fatalError("Service error ignored") }
            catch BridgeError.handoffHTTP(let actual) { precondition(actual == status) }
        }
        HandoffStub.status = 410
        do { _ = try await client.handoff(ticket:"test-only-ticket"); fatalError("Expired accepted") } catch BridgeError.expired {}
        HandoffStub.status = 200; HandoffStub.body = Data("<html>Service unavailable</html>".utf8)
        do { _ = try await client.handoff(ticket:"test-only-ticket"); fatalError("HTML accepted") } catch BridgeError.invalidHandoffResponse {}
        HandoffStub.method="GET"
        HandoffStub.body=Data(#"{"meta":{"id":"tt1234567","videos":[{"id":"tt1234567:1:1","title":"Pilot","season":1,"episode":1}]}}"#.utf8)
        let videos=try await client.episodes(videoID:"tt1234567:1:1")
        precondition(videos.count==1 && videos[0].episode==1)
        let before=HandoffStub.requests
        do {_ = try await client.episodes(videoID:"https://private.example/key");fatalError("Unsafe ID accepted")} catch BridgeError.invalidLink {}
        precondition(HandoffStub.requests==before)
        HandoffStub.body=Data(#"{"meta":{"id":"tt999","videos":[]}}"#.utf8)
        do {_ = try await client.episodes(videoID:"tt1234567:1:1");fatalError("Wrong series accepted")} catch BridgeError.invalidHandoffResponse {}
        HandoffStub.status=503
        do {_ = try await client.episodes(videoID:"tt1234567:1:1");fatalError("Failed catalogue accepted")} catch BridgeError.network {}
        HandoffStub.status=200;HandoffStub.body=Data(repeating:32,count:2_000_001)
        do {_ = try await client.episodes(videoID:"tt1234567:1:1");fatalError("Oversize catalogue accepted")} catch BridgeError.network {}
        print("Handoff tests passed: ready, real expiry, service failures and invalid response")
    }
}



