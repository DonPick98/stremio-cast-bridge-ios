// The private preview deliberately has no retail URL registration. This
// intake can use the exact media URL copied from the original Stremio pick,
// not a title, an expiring handoff v1 ticket or a replacement catalogue row.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CoreFoundation
import CryptoKit

@MainActor protocol CB2PlayableRequest: AnyObject {
    var source: String { get }
    var revision: String { get }
    var audio: String { get }
    var sourceProof: String { get }
    var openingText: CB2CaptionEvidence? { get }
    var loadBody: [String:Any] { get }
    func validate() throws
    func begin() throws
}
extension CB2Request: CB2PlayableRequest {
    var sourceProof: String { "mpd256" }
    var openingText: CB2CaptionEvidence? { text }
}

enum CB2R8IntakeFailure: Error {
    case pick, account, gateway, shape, association, format, variant, resource, timeout
}

#if CAST_R8_INPLACE
// BEGIN R8 FIRST-PLAY REPORT
// Fixed local vocabulary: no API/provider text, resource names, URLs,
// identifiers, signatures, media timestamps, credentials or receiver names.
struct CB2R8FirstPlayReport: Encodable {
    static let version="r8-first-play.1"
    enum Point: String,Codable {
        case pick, downloads, metadata, sourceMatched, conversion, manifest,
             initPair, requestReady, castRequested, channelReady, receiverStatus,
             videoClockObserved
    }
    enum Result: String,Codable {
        case progress, network, timeout, responseRefused, notMatched,
             unsupported, invalid, notConfirmed, cancelled
    }
    struct Event:Codable { let point:Point; let result:Result; let elapsedMs:Int }
    let format=CB2R8FirstPlayReport.version
    private(set) var events=[Event]()
    private var start:Double?
    private enum CodingKeys:String,CodingKey { case format,events }
    mutating func record(_ point:Point,_ result:Result,at now:Double) {
        guard now.isFinite,now>=0,events.count<32 else { return }
        if events.contains(where: { $0.point==point && $0.result==result }) { return }
        if start==nil { start=now }
        guard let start,now>=start else { return }
        let elapsed=Int(min(3_600_000,((now-start)*10).rounded(.down)*100))
        let ms=max(events.last?.elapsedMs ?? 0,elapsed)
        events.append(Event(point:point,result:result,elapsedMs:ms))
    }
    func encoded()->String? {
        guard !events.isEmpty else { return nil }
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys]
        return (try? encoder.encode(self)).flatMap{ String(data:$0,encoding:.utf8) }
    }
}
// END R8 FIRST-PLAY REPORT

// Only called on a user-initiated Verify/Prepare, never on a view update or
// network error. If both entries are configured for different accounts, no
// invisible preference is chosen and neither token is tried automatically.
enum CB2R8SavedAccount {
    static func unique(_ a:String?,_ b:String?) -> String? {
        switch (a,b) {
        case (let value?,nil),(nil,let value?):
            return CB2R8Policy.credential(value) ? value : nil
        case (let left?,let right?):
            return CB2R8Policy.identical(left,right) && CB2R8Policy.credential(left) ? left : nil
        default:return nil
        }
    }
    static func load() throws -> String {
        let a=try AddonConfigStore.load(provider:"torrentio")?.realDebridKey
        let b=try AddonConfigStore.load(provider:"comet")?.realDebridKey
        guard let v=unique(a,b) else { throw CB2R8IntakeFailure.account }
        return v
    }
}
#endif

enum CB2R8Policy {
    enum Route: String, Equatable { case direct, remux, original, high, unsupported }

    // R8 admits a bounded 1920-wide output, not "1920×1080" by letterboxing
    // or an upgrade of a lower-resolution source. The aspect must agree
    // with even-pixel rounding of this exact source's declared geometry.
    static func route(codec:String,width:Int,height:Int,direct:Bool,remux:Bool)->Route {
        if codec == "avc" { return direct ? .direct : remux ? .remux : .unsupported }
        guard codec == "hevc", (1920...8192).contains(width), (100...8192).contains(height)
        else { return .unsupported }
        let h = 2*((960*height + width/2)/width)
        guard (360...1080).contains(h), abs(width*h - 1920*height)<=width else { return .unsupported }
        return width == 1920 && height <= 1080 ? .original : .high
    }
    static func identical(_ a:String,_ b:String)->Bool { a.utf8.elementsEqual(b.utf8) }
    static func id(_ value:String)->Bool {
        value.range(of:#"^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}$"#,options:.regularExpression) != nil
    }
    static func credential(_ value:String)->Bool {
        value.range(of:#"^[A-Za-z0-9_=-]{16,256}$"#,options:.regularExpression) != nil
    }
    static func locator(_ value:String, stream:Bool)->URL? {
        guard value.utf8.count <= 2048,
              let url = URL(string:value), identical(url.absoluteString,value), url.baseURL == nil,
              url.scheme == "https", let host = url.host, url.user == nil,
              url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              value.hasPrefix("https://"+host+"/"), !value.contains("\\"),
              !value.contains(where: { $0.isWhitespace || $0.isNewline }),
              !url.path.isEmpty, url.path != "/",
              url.path.range(of:#"(?:/)(?:\.{1,2}|api|rest|oauth|auth|token|key|credentials)(?:/|$)|[?&#@=]"#,options:[.regularExpression,.caseInsensitive]) == nil
        else { return nil }
        let hostSyntax = stream
          ? #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)?stream\.real-debrid\.com$"#
          : #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+download\.real-debrid\.com$"#
        guard host.range(of:hostSyntax,options:.regularExpression) != nil else { return nil }
        if stream {
            guard value.range(of:#"^https://[a-z0-9.-]+/[A-Za-z0-9_.~/-]+$"#,options:.regularExpression) != nil
            else { return nil }
        }
        return url
    }
    static func initLocator(_ raw:String, below base:URL, manifest:URL)->URL? {
        guard !raw.isEmpty, !raw.contains("%"), !raw.contains("\\"), !raw.contains("$"),
              !raw.hasPrefix("//"), !raw.split(separator:"/").contains(".."),
              !raw.split(separator:"/").contains("."),
              let resolved = URL(string:raw,relativeTo:base)?.absoluteURL,
              let value = locator(resolved.absoluteString, stream:true), value.host == manifest.host
        else { return nil }
        return value
    }
    static func unsigned(_ value:Any?, upper:Int64)->Int64? {
        if let n=value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           let i=Int64(n.stringValue), (0...upper).contains(i) { return i }
        if let s=value as? String, s.range(of:#"^(?:0|[1-9][0-9]{0,17})$"#,options:.regularExpression) != nil,
           let i=Int64(s), (0...upper).contains(i) { return i }
        return nil
    }
    static func metadataVideo(_ info:[String:Any])->(codec:String,width:Int,height:Int)? {
        let pattern = #"^[A-Za-z]{2,3}[0-9]{1,3}$"#
        guard let details=info["details"] as? [String:Any], var video=details["video"] as? [String:Any] else { return nil }
        if video["codec"] != nil {
            guard !video.contains(where: { name,part in name != "codec" &&
                  (name.range(of:pattern,options:.regularExpression) != nil ||
                   (part as? [String:Any])?["codec"] != nil) }) else { return nil }
        } else {
            guard video.count==1, let row=video.first, row.key.range(of:pattern,options:.regularExpression) != nil,
                  let record=row.value as? [String:Any] else { return nil }
            video=record
        }
        guard let value=video["codec"] as? String, value.utf8.count<=84,
              let w=unsigned(video["width"],upper:8192), let h=unsigned(video["height"],upper:8192),
              w>0,h>0 else { return nil }
        let media=value.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let hevc = #"^(?:hevc|h265|h\.265|hvc1|hev1|(?:hvc1|hev1)\.[abc]?(?:[1-9]|[12][0-9]|3[01])\.[0-9a-f]{1,8}\.[lh](?:30|60|63|90|93|120|123|150|153|156|180|183|186)(?:\.[0-9a-f]{2}){0,6})$"#
        let avc = #"^(?:avc|h264|h\.264|avc[13](?:\.[a-f0-9]{6})?)$"#
        let codec = media.range(of:hevc,options:.regularExpression) != nil ? "hevc"
                  : media.range(of:avc,options:.regularExpression) != nil ? "avc":"unknown"
        return (codec,Int(w),Int(h))
    }

    // The response can enumerate other qualities; none of their locators
    // can ever become a request unless that quality is the routed one.
    static func rendition(_ payload:[String:Any], route:Route)->URL? {
        guard route == .original || route == .high, let dash=payload["dash"] as? [String:Any] else { return nil }
        let options=dash.filter { $0.key.lowercased()==route.rawValue }
        guard options.count==1, let value=options.first?.value as? String,
              let url=locator(value,stream:true),
              url.pathExtension.lowercased()=="mpd" || (url.path.hasPrefix("/t/") && url.pathExtension.isEmpty)
        else { return nil }
        return url
    }
}

final class CB2R8NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
}

@MainActor struct CB2R8Intake {
    struct Choice {
        let route:CB2R8Policy.Route
        let width,height:Int
        // Kept in this foreground visit in RAM only; never written or sent to CAF.
        fileprivate let catalogID:String
        fileprivate let accountBinding:Data
    }
    private let session:URLSession
    private let ownsSession:Bool
#if CAST_R8_INPLACE
    private var step:(CB2R8FirstPlayReport.Point)->Void={ _ in }
    init(step:@escaping (CB2R8FirstPlayReport.Point)->Void) {
        self.init()
        self.step=step
    }
#endif
    private let api=URL(string:"https://api.real-debrid.com/rest/1.0/")!
    init(session:URLSession?=nil) {
        if let session { self.session=session; ownsSession=false;return }
        ownsSession=true
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage=nil; config.httpShouldSetCookies=false; config.urlCredentialStorage=nil
        config.timeoutIntervalForRequest=30; config.timeoutIntervalForResource=45
        self.session = URLSession(configuration:config,delegate:CB2R8NoRedirect(),delegateQueue:nil)
    }
    private func live(_ current:@MainActor ()->Bool)throws {
        try Task.checkCancellation()
        guard current() else { throw CB2Failure.changed }
    }
    private func get(_ url:URL,bearer:String?,max:Int,until:TimeInterval,current:@MainActor ()->Bool) async throws -> Data {
        try live(current)
        let remaining=until-ProcessInfo.processInfo.systemUptime
        guard remaining>=0.25 else { throw CB2R8IntakeFailure.timeout }
        if bearer != nil {
            guard url.host=="api.real-debrid.com",url.scheme=="https",url.path.hasPrefix("/rest/1.0/")
            else { throw CB2R8IntakeFailure.gateway }
        } else {
            guard CB2R8Policy.locator(url.absoluteString,stream:true) != nil else { throw CB2R8IntakeFailure.resource }
        }
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:min(30,remaining))
        request.httpMethod="GET"
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        if let bearer { request.setValue("Bearer "+bearer,forHTTPHeaderField:"Authorization") }
        let (bytes,response)=try await session.bytes(for:request)
        try live(current)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,
              let landed=http.url,CB2R8Policy.identical(landed.absoluteString,url.absoluteString),
              http.value(forHTTPHeaderField:"Content-Range") == nil,
              response.expectedContentLength<=Int64(max) else {
            bytes.task.cancel(); throw CB2R8IntakeFailure.gateway
        }
        if bearer==nil {
            guard http.value(forHTTPHeaderField:"Access-Control-Allow-Origin")=="*",
                  [nil,"identity"].contains(http.value(forHTTPHeaderField:"Content-Encoding")?.lowercased())
            else { bytes.task.cancel(); throw CB2R8IntakeFailure.resource }
        }
        var data=Data()
        if response.expectedContentLength>0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            if data.count%4096==0 {
                do {
                    try live(current)
                    guard ProcessInfo.processInfo.systemUptime<until else { throw CB2R8IntakeFailure.timeout }
                } catch {
                    bytes.task.cancel(); throw error
                }
            }
            guard data.count<max else { bytes.task.cancel(); throw CB2R8IntakeFailure.resource }
            data.append(byte)
        }
        try live(current)
        guard ProcessInfo.processInfo.systemUptime<until,!data.isEmpty,
              response.expectedContentLength<=0 || Int64(data.count)==response.expectedContentLength ||
              (bearer != nil && http.value(forHTTPHeaderField:"Content-Encoding") != nil)
        else { throw CB2R8IntakeFailure.resource }
        return data
    }
    private func endpoint(_ path:String)->URL? { URL(string:path,relativeTo:api)?.absoluteURL }
    func select(master:String,key:String,current:@MainActor ()->Bool) async throws -> Choice {
        defer { if ownsSession { session.invalidateAndCancel() } }
        guard CB2R8Policy.locator(master,stream:false) != nil else { throw CB2R8IntakeFailure.pick }
        guard CB2R8Policy.credential(key),let catalogue=endpoint("downloads?limit=100&page=1") else { throw CB2R8IntakeFailure.account }
        let until=ProcessInfo.processInfo.systemUptime+35
#if CAST_R8_INPLACE
        step(.downloads)
#endif
        let list=try await get(catalogue,bearer:key,max:1_000_000,until:until,current:current)
        guard let files=try JSONSerialization.jsonObject(with:list) as? [[String:Any]],files.count<=100 else { throw CB2R8IntakeFailure.shape }
        let matches=files.filter { if let download=$0["download"] as? String { return CB2R8Policy.identical(download,master) };return false }
        guard matches.count==1,let file=matches.first,let id=file["id"] as? String,CB2R8Policy.id(id),
              files.filter({ ($0["id"] as? String)==id }).count==1,
              let metadata=endpoint("streaming/mediaInfos/"+id) else { throw CB2R8IntakeFailure.association }
#if CAST_R8_INPLACE
        step(.metadata)
#endif
        let raw=try await get(metadata,bearer:key,max:1_000_000,until:until,current:current)
        guard let info=try JSONSerialization.jsonObject(with:raw) as? [String:Any],
              let geometry=CB2R8Policy.metadataVideo(info) else { throw CB2R8IntakeFailure.format }
        // mediaInfos.filename is cleaned and its id is not a documented echo.
        // Match the request to the exact downloads row, and reject conflicts
        // in documented byte counts where known. Neither is proof of naming.
        if let v=info["id"] { guard let match=v as? String,CB2R8Policy.identical(match,id) else { throw CB2R8IntakeFailure.association } }
        if let size=info["size"] {
            guard let reported=CB2R8Policy.unsigned(size,upper:9_007_199_254_740_991)
            else { throw CB2R8IntakeFailure.association }
            if let listed=CB2R8Policy.unsigned(file["filesize"],upper:9_007_199_254_740_991),listed>0,reported>0,listed != reported {
                throw CB2R8IntakeFailure.association
            }
        }
        // No proof of original H264 packet compatibility is manufactured here.
        let route=CB2R8Policy.route(codec:geometry.codec,width:geometry.width,height:geometry.height,direct:false,remux:false)
        guard route == .original || route == .high else { throw CB2R8IntakeFailure.format }
        try live(current)
        return Choice(route:route,width:geometry.width,height:geometry.height,catalogID:id,
                      accountBinding:Data(SHA256.hash(data:Data(key.utf8))))
    }

    // Exactly one conversion for a still-current explicit offer. An error
    // or timeout is not permission to probe Original or a second profile.
    func prepare(_ choice:Choice,key:String,approval:CB2CaptionEvidence.TextAdmission,
                 current:@escaping @MainActor ()->Bool) async throws->CB2R8Request {
        defer { if ownsSession { session.invalidateAndCancel() } }
        guard approval.state == .previewWithoutText,approval.permitsOpening(now:Int(Date().timeIntervalSince1970)),
              CB2R8Policy.credential(key), choice.accountBinding==Data(SHA256.hash(data:Data(key.utf8))),
              let conversion=endpoint("streaming/transcode/"+choice.catalogID) else { throw CB2R8IntakeFailure.account }
        let until=ProcessInfo.processInfo.systemUptime+75
#if CAST_R8_INPLACE
        step(.conversion)
#endif
        let raw=try await get(conversion,bearer:key,max:1_000_000,until:until,current:current)
        guard let response=try JSONSerialization.jsonObject(with:raw) as? [String:Any],
              let mpd=CB2R8Policy.rendition(response,route:choice.route) else { throw CB2R8IntakeFailure.variant }
#if CAST_R8_INPLACE
        step(.manifest)
#endif
        let manifest=try await get(mpd,bearer:nil,max:2_000_000,until:until,current:current)
        let plan=try CB2R8MPD.parse(manifest,origin:mpd)
        // These bounded reads attach the exact future media inputs to the
        // selected delivery. Codec/geometry/timing are validated from byte
        // structure at the receiver before a media fragment is accepted.
#if CAST_R8_INPLACE
        step(.initPair)
#endif
        async let v=get(plan.video.initialization,bearer:nil,max:1_048_576,until:until,current:current)
        async let a=get(plan.audio.initialization,bearer:nil,max:1_048_576,until:until,current:current)
        let (video,audio)=try await (v,a)
        try live(current)
        return try CB2R8Request(mpd:mpd,manifest:manifest,videoInit:video,audioInit:audio,
                                plan:plan,choice:choice,approval:approval,current:current)
    }
}


// Narrow, bounded preflight for the static one-period SegmentTemplate DASH
// selected in this preview. This is URL/track binding, never media admission.
enum CB2R8MPD {
    struct Track {
        let id:String
        let initialization:URL
    }
    struct Plan {
        let durationMs:Int
        let video,audio:Track
    }
    private final class Node {
        let name:String, attributes:[String:String]
        var children=[Node](), text=""
        init(_ name:String,_ attributes:[String:String]) { self.name=name;self.attributes=attributes }
        func list(_ name:String)->[Node] { children.filter { $0.name==name } }
        func single(_ name:String)throws->Node? {
            let hits=list(name)
            guard hits.count<=1 else { throw CB2R8IntakeFailure.shape }
            return hits.first
        }
    }
    private final class Read: NSObject, XMLParserDelegate {
        var root:Node?,stack=[Node](),count=0,bad=false
        func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,
                    qualifiedName:String?,attributes attributeDict:[String:String]) {
            count+=1
            guard count<=20_000,stack.count<16,attributeDict.count<=64,
                  namespaceURI==nil || namespaceURI=="" || namespaceURI=="urn:mpeg:dash:schema:mpd:2011",
                  attributeDict.keys.allSatisfy({ !$0.contains(":") || ["xsi:schemaLocation","xmlns:xsi","xml:lang"].contains($0) }),
                  !["ContentProtection","SegmentBase","SegmentList","Location","PatchLocation"].contains(elementName)
            else { bad=true;parser.abortParsing();return }
            let node=Node(elementName,attributeDict)
            if let parent=stack.last { parent.children.append(node) }
            else if root==nil { root=node }
            else { bad=true;parser.abortParsing();return }
            stack.append(node)
        }
        func parser(_ parser:XMLParser,foundCharacters string:String) {
            guard let node=stack.last,node.name=="BaseURL" else { return }
            if node.text.utf8.count+string.utf8.count>2048 { bad=true;parser.abortParsing();return }
            node.text+=string
        }
        func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
            if stack.popLast()?.name != elementName { bad=true;parser.abortParsing() }
        }
        func parser(_ parser:XMLParser,foundCDATA CDATABlock:Data) {
            bad=true;parser.abortParsing()
        }
    }
    private static func milliseconds(_ raw:String)->Int? {
        let re=try! NSRegularExpression(pattern:#"^PT(?:([0-9]{1,2})H)?(?:([0-9]{1,2})M)?(?:([0-9]{1,5}(?:\.[0-9]{1,8})?)S)?$"#)
        guard raw.count>2,let m=re.firstMatch(in:raw,range:NSRange(raw.startIndex...,in:raw)) else { return nil }
        let parts=(1...3).map { i in Range(m.range(at:i),in:raw).flatMap { Double(raw[$0]) } ?? 0 }
        let total=(parts[0]*3600+parts[1]*60+parts[2])*1000
        guard total.isFinite,(10_000...43_200_000).contains(total) else { return nil }
        return Int(total.rounded())
    }
    private static func track(root:Node,period:Node,kind:String,origin:URL)throws->Track {
        var rows=[(Node,Node)]()
        for set in period.list("AdaptationSet") {
            for rep in set.list("Representation") {
                func attr(_ key:String)->String? { rep.attributes[key] ?? set.attributes[key] }
                let codec=attr("codecs")?.lowercased() ?? ""
                if attr("contentType")==kind || attr("mimeType")?.hasPrefix(kind+"/")==true ||
                    (kind=="video" && codec.hasPrefix("avc")) || (kind=="audio" && codec.hasPrefix("mp4a")) {
                    rows.append((set,rep))
                }
            }
        }
        guard rows.count==1,let (set,rep)=rows.first,
              let id=rep.attributes["id"],CB2R8Policy.id(id) else { throw CB2R8IntakeFailure.shape }
        let codec=(rep.attributes["codecs"] ?? set.attributes["codecs"] ?? "").lowercased()
        let mime=rep.attributes["mimeType"] ?? set.attributes["mimeType"]
        guard (mime==nil || mime==kind+"/mp4"),
              (kind=="video" ? codec.range(of:#"^avc1(?:\.[0-9a-f]{6})?$"#,options:.regularExpression) != nil
                             : codec=="mp4a.40.2") else { throw CB2R8IntakeFailure.format }
        var base=origin, initTemplate:String?
        for node in [root,period,set,rep] {
            if let b=try node.single("BaseURL") {
                guard b.children.isEmpty,
                      let address=CB2R8Policy.initLocator(b.text.trimmingCharacters(in:.whitespacesAndNewlines),below:base,manifest:origin)
                else { throw CB2R8IntakeFailure.resource }
                base=address
            }
            if let template=try node.single("SegmentTemplate"), let value=template.attributes["initialization"] { initTemplate=value }
        }
        guard var raw=initTemplate,raw.utf8.count<=1024 else { throw CB2R8IntakeFailure.shape }
        raw=raw.replacingOccurrences(of:"$RepresentationID$",with:id)
        if raw.contains("$Bandwidth$") {
            guard let bandwidth=rep.attributes["bandwidth"],
                  bandwidth.range(of:#"^[0-9]{1,10}$"#,options:.regularExpression) != nil
            else { throw CB2R8IntakeFailure.shape }
            raw=raw.replacingOccurrences(of:"$Bandwidth$",with:bandwidth)
        }
        guard let initialization=CB2R8Policy.initLocator(raw,below:base,manifest:origin),
              !CB2R8Policy.identical(initialization.absoluteString,origin.absoluteString)
        else { throw CB2R8IntakeFailure.resource }
        return Track(id:id,initialization:initialization)
    }
    static func parse(_ bytes:Data,origin:URL)throws->Plan {
        guard bytes.count<=2_000_000,let utf8=String(data:bytes,encoding:.utf8),
              !utf8.utf8.contains(0),utf8.range(of:#"<!\s*(?:DOCTYPE|ENTITY)"#,options:[.regularExpression,.caseInsensitive])==nil
        else { throw CB2R8IntakeFailure.shape }
        let delegate=Read(),parser=XMLParser(data:bytes)
        parser.shouldProcessNamespaces=true;parser.shouldResolveExternalEntities=false;parser.delegate=delegate
        guard parser.parse(),!delegate.bad,delegate.stack.isEmpty,let root=delegate.root,root.name=="MPD",
              [nil,"static"].contains(root.attributes["type"]),let period=try root.single("Period"),
              [nil,"PT0S","PT0.0S"].contains(period.attributes["start"]),
              let duration=milliseconds(root.attributes["mediaPresentationDuration"] ?? period.attributes["duration"] ?? "")
        else { throw CB2R8IntakeFailure.shape }
        let v=try track(root:root,period:period,kind:"video",origin:origin)
        let a=try track(root:root,period:period,kind:"audio",origin:origin)
        guard v.id != a.id, v.initialization != a.initialization else { throw CB2R8IntakeFailure.shape }
        return Plan(durationMs:duration,video:v,audio:a)
    }
}

@MainActor final class CB2R8Request: CB2PlayableRequest {
    let source,revision,audio:String
    let sourceProof="r8mpd1"
    let openingText:CB2CaptionEvidence?=nil
    let loadBody:[String:Any]
    private let wall=Date().timeIntervalSince1970
    private let mono=ProcessInfo.processInfo.systemUptime
    private let openUntil:Int
    private let approval:CB2CaptionEvidence.TextAdmission
    private let current:@MainActor ()->Bool
    private var target:(@MainActor ()->Bool)?
    private var spent=false,revoked=false

    init(mpd:URL,manifest:Data,videoInit:Data,audioInit:Data,plan:CB2R8MPD.Plan,
         choice:CB2R8Intake.Choice,approval:CB2CaptionEvidence.TextAdmission,
         current:@escaping @MainActor ()->Bool)throws {
        source=try CB2Wire.nonce();revision=try CB2Wire.nonce();audio=try CB2Wire.nonce()
        self.current=current;self.approval=approval
        let now=Int(Date().timeIntervalSince1970), expiry=now+80
        openUntil=expiry
        let vhash=CB2Wire.hex(SHA256.hash(data:videoInit)),ahash=CB2Wire.hex(SHA256.hash(data:audioInit))
        guard vhash != ahash else { throw CB2R8IntakeFailure.shape }
        // A local expiry ceiling, NOT a provider promise or a URL refresh.
        let mediaUntil=now+Int(ceil(Double(plan.durationMs)/1000))+180
        loadBody=["route":"dash","url":mpd.absoluteString,"language":"und","audio":audio,
                 "positionMs":0,"paused":false,"durationMs":plan.durationMs,
                 "mpdHash":CB2Wire.hex(SHA256.hash(data:manifest)),"vInitHash":vhash,"aInitHash":ahash,
                 "vRep":plan.video.id,"aRep":plan.audio.id,"openUntil":expiry,"mediaUntil":mediaUntil,
                 "sourceShape":"\(choice.route.rawValue):\(choice.width)x\(choice.height)"]
        try validate()
    }
    func bindTarget(_ check:@escaping @MainActor ()->Bool)throws {
        guard target==nil,!spent,check() else { throw CB2Failure.changed }
        target=check;try validate()
    }
    func validate()throws {
        let t=Date().timeIntervalSince1970,u=ProcessInfo.processInfo.systemUptime
        guard !revoked,current(),target?() != false,t>=wall,u>=mono,t<Double(openUntil),
              u-mono<Double(openUntil)-wall,!Task.isCancelled,
              approval.state == .previewWithoutText,approval.permitsOpening(now:Int(t))
        else { throw CB2Failure.changed }
    }
    func begin()throws {
        try validate()
        guard target != nil,!spent else { throw CB2Failure.busy }
        spent=true
    }
    func withdraw(){ revoked=true }
}
#endif
