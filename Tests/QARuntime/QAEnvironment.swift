// Temporary test target only. The generated simulator app cannot build for a device.
#if !targetEnvironment(simulator) || !CAST_RUNTIME_TESTING
#error("Do not link QA transport with a device or production product")
#endif
import Foundation
import GoogleCast

enum QALab {
    static let mode:String = {
        guard let s=ProcessInfo.processInfo.environment["CAST_QA_CASE"],["classic","classicOff","metered","meteredOff","controls","stalled","stalledOff","exhausted","exhaustedOff"].contains(s) else {
            preconditionFailure("An isolated lab scenario is required")
        }
        return s
    }()
    static var mutedText:Bool {mode.hasSuffix("Off")}
    static var family:String {mutedText ? String(mode.dropLast(3)):mode}
    static var legacy:Bool {family=="classic" || family=="metered"}
    static var hevc:Bool {mode != "frozen"}
    static var nominal:Double { hevc ? 80.981 : 0 }
    static let root=URL(string:"http://127.0.0.1:__QA_PORT__")!
    static let http:URLSession = {
        let c=URLSessionConfiguration.ephemeral
        c.httpCookieStorage=nil; c.urlCredentialStorage=nil; c.urlCache=nil
        c.timeoutIntervalForRequest=3;c.timeoutIntervalForResource=8
        c.httpMaximumConnectionsPerHost=2
        return URLSession(configuration:c)
    }()
    static var fallbackRequested:Bool {family=="stalled" || family=="exhausted"}
    // Never log a media URL, status body, token, error text or title.
    private static let events=DispatchQueue(label:"QA.sanitized.events")
    static func event(_ name:String,_ position:Double=0,_ seq:Int=0,_ value:Int=0){
        guard position.isFinite,position >= -1,position <= 1000 else{return}
        let data:[String:Any]=["kind":name,"at":ProcessInfo.processInfo.systemUptime,
                               "p":position,"load":seq,"v":value]
        var r=URLRequest(url:root.appendingPathComponent("event").appendingPathComponent(mode))
        r.httpMethod="POST"
        r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        r.httpBody=try? JSONSerialization.data(withJSONObject:data)
        // URLProtocol callbacks cannot synchronously re-enter the session queue.
        let copy=r
        events.async { http.dataTask(with:copy).resume() }
    }
    private static let anchorLock=NSLock()
    private static var _lastAnchor:Double?
    static var lastAnchor:Double? {
        anchorLock.lock()
        defer{anchorLock.unlock()}
        return _lastAnchor
    }
    static func observeProxy(_ data:Data,method:String,warm:Bool){
        // Called only for a validated, non-caption request. Keep no URL or header value.
        let range=String(decoding:data,as:UTF8.self).lowercased()
            .components(separatedBy:"\r\n").first(where:{$0.hasPrefix("range:")})?
            .replacingOccurrences(of:" ",with:"").replacingOccurrences(of:"\t",with:"")
        let kind=range==nil ? "proxyPlain":range=="range:bytes=0-1" ? "proxyProbe":range=="range:bytes=0-" ? "proxyOpen":"proxyOther"
        event(method=="HEAD" ? "proxyHead":kind,0,0,warm ? 1:0)
    }
    static func observe(_ fields:[String:String]){
        guard let phase=fields["phase"] else{return}
        switch phase {
        case "copy_keyframe":
            guard let offset=Double(fields["offset"] ?? ""),offset.isFinite,offset>=0,offset<=132 else{return}
            anchorLock.lock();_lastAnchor=offset;anchorLock.unlock()
            event("copyAnchor",offset)
            if let target=Double(fields["target"] ?? "") {event("copyTarget",target)}
        case "clock_stalled":
            event("clock_stalled",Double(fields["position"] ?? "") ?? -1)
        case "start" where fields["mode"]=="copy":
            event("engineCopy",Double(fields["offset"] ?? "") ?? -1)
        case "full_caption_request","caption_index_fallback","remote_text_start","remote_text_deferred","remote_text_wait_user","remote_text_at_load","remote_text_no_reload","remote_text_cache","restart","remote_return","remote_alive","exhausted","copy_seek_anchor","attempt","route_plan":
            let n=fields["subtitle"].flatMap{$0.hasPrefix("vlc_") ? Int($0.dropFirst(4)):nil} ?? 0
            event(phase,0,0,n)
        default: break
        }
    }
    static func defaults(){
        let d=UserDefaults.standard
        d.set(false,forKey:"cast.updates.automatic")
        d.set(false,forKey:"cast.stremio.enabled")
        d.set(false,forKey:"cast.stremio.resume")
        d.set("it",forKey:"cast.preferred.audio")
        d.set(mutedText ? "none":"it",forKey:"cast.preferred.subtitle")
        d.set("internal",forKey:"cast.preferred.subtitleSource")
        d.set(10,forKey:"cast.controls.seekStep")
        d.set(nominal,forKey:PlaybackContent(type:"movie",id:"qa-"+family).positionKey)
    }
    static func fixture(_ name:String)->URL? {
        Bundle.main.url(forResource:name,withExtension:"mkv")
    }
    static let disposable = FileManager.default.temporaryDirectory.appendingPathComponent("cb-lab-"+UUID().uuidString+".mkv")
    static func isolateSyntheticOriginal(){
        guard fallbackRequested,disposable.isFileURL,disposable.lastPathComponent.hasPrefix("cb-lab-") else{return}
        do {
            // Fault at the input boundary only. It simulates an inaccessible upstream,
            // not the specific timeout duration or provider from a real session.
            try FileManager.default.moveItem(at:disposable,to:disposable.appendingPathExtension("offline"))
            event("offline")
        } catch {event("faultError")}
    }
}

// Real ticket parsing, handoff validation, source decoding, ranking and selection run unchanged.
// Only this specific URLSession is intercepted. Any unexpected request fails closed.
final class QABridgeProtocol:URLProtocol {
    static func makeSession()->URLSession {
        let c=URLSessionConfiguration.ephemeral
        c.protocolClasses=[QABridgeProtocol.self];c.httpCookieStorage=nil;c.urlCredentialStorage=nil;c.urlCache=nil
        return URLSession(configuration:c)
    }
    override class func canInit(with request:URLRequest)->Bool {true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest {request}
    override func stopLoading(){}
    override func startLoading(){
        guard let u=request.url else{client?.urlProtocol(self,didFailWithError:URLError(.badURL));return}
        let response:[String:Any]
        let code:Int
        if request.httpMethod=="POST",u.path=="/api/bridge/native" {
            QALab.defaults();QALab.event("handoff")
            response=["version":1,"status":"ready","provider":"torrentio","type":"movie","id":"qa-"+QALab.family,"subtitleLanguage":"it"]
            code=200
        } else if request.httpMethod=="GET",u.host=="lab.invalid",u.path=="/stream/movie/qa-"+QALab.family+".json" {
            QALab.event("sourceList")
            let track=QALab.hevc ? "2160p HEVC EAC3":"720p AVC AC3"
            response=["streams":[["name":"QA","url":"https://real-debrid.com/d/CBQASYNTHETIC",
                                 "description":"QA test pattern • "+track,
                                 "behaviorHints":["filename":"CBQA."+track+".mkv"]]]]
            code=200
        } else {
            QALab.event("denied");response=[:];code=400
        }
        let http=HTTPURLResponse(url:u,statusCode:code,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:http,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:(try? JSONSerialization.data(withJSONObject:response)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}
enum QALabConfig {
    static func load(provider:String)throws->AddonConfiguration? {
        guard provider=="torrentio" else{throw BridgeError.cannotResolve}
        return AddonConfiguration(provider:provider,manifest:URL(string:"https://lab.invalid/manifest.json")!,realDebridKey:"local-synthetic-only")
    }
}
struct QARDNativeResolver {
    typealias RemotePlan=RDNativeResolver.RemotePlan
    init(apiKey:String,session:URLSession){precondition(apiKey=="local-synthetic-only")}
    func resolveTorrentLink(torrentHash:String,filename:String,videoSize:Int64?=nil,onProgress:@escaping @Sendable(String,Int?) async->Void) async throws->URL {
        QALab.event("denied");throw BridgeError.cannotResolve
    }
    func originalFile(directLink:URL) async throws ->(download:URL,filename:String,id:String?){
        guard directLink.absoluteString=="https://real-debrid.com/d/CBQASYNTHETIC",
              let file=QALab.fixture(QALab.hevc ? "qa-hevc":"qa-h264") else {throw BridgeError.cannotResolve}
        let input:URL
        if QALab.fallbackRequested {
            if !FileManager.default.fileExists(atPath:QALab.disposable.path) {
                try FileManager.default.copyItem(at:file,to:QALab.disposable)
            }
            input=QALab.disposable
        } else {input=file}
        QALab.event("source")
        return (input,file.lastPathComponent,QALab.mode=="frozen" ? nil : "synthetic-"+QALab.family)
    }
    func remoteSelection(id:String,original:RDPreparedMedia,audioKey:String,cached:RemotePlan?,preferCompact:Bool=false,receiver:CastReceiverVideoProfile?=nil) async throws -> (url:URL,plan:RemotePlan){
        let number=Int(audioKey.dropFirst(4)) ?? -1
        QALab.event("manifestRequest",0,0,number)
        if let receiver {
            guard receiver == (QALab.legacy ? .classic:.googleTV) else {QALab.event("faultError");throw BridgeError.cannotResolve}
            QALab.event("checkedProfile",0,0,receiver == .classic ? 1:2)
        }
        guard id=="synthetic-"+QALab.family,original.directURL.isFileURL,
              audioKey=="vlc_1" || audioKey=="vlc_2",
              QALab.mode != "frozen" else{throw BridgeError.cannotResolve}
        if QALab.fallbackRequested && FileManager.default.fileExists(atPath:QALab.disposable.path) { QALab.isolateSyntheticOriginal() }
        try await Task.sleep(nanoseconds:140_000_000)
        try Task.checkCancellation()
        let playlist=audioKey=="vlc_2" ? "eng.m3u8":"ita.m3u8"
        let url=QALab.root.appendingPathComponent("video").appendingPathComponent(QALab.mode).appendingPathComponent(playlist)
        let plan=RemotePlan(id:id,input:original.directURL,account:"fixture",audio:original.audio,urls:[audioKey:url],
                           created:ProcessInfo.processInfo.systemUptime,quality:preferCompact ? .medium:.high,prefersCompact:preferCompact__QA_PLAN_ARGUMENTS__)
        QALab.event("manifest",0,0,preferCompact ? 1:0)
        return(url,plan)
    }
}
enum QACastDirectControl {
    static var hasSavedSession:Bool {false}
    static func clear(){}
    static func capture(host:String,contentDigest:String) async throws {
        guard host=="127.0.0.1" else{QALab.event("denied");throw URLError(.unsupportedURL)}
    }
    static func perform(_ command:String,offset:Double=0,originalDuration:Double?=nil,onStatus:((Double,Double,Bool)->Void)?=nil) async->Bool {
        QALab.event("unsupportedDirect");return false
    }
}
