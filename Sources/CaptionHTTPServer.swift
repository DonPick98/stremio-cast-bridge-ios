import Foundation
import Network

/// Captions only. Every endpoint is scoped to a random token and the selected
/// receiver address. No movie links, filenames or credentials are served.
final class CaptionHTTPServer: @unchecked Sendable {
    private let queue = DispatchQueue(label:"app.castbridge.caption-http")
    private let localIP:String, peer:String
    private let hlsDirectory:URL?
    private let token = UUID().uuidString.replacingOccurrences(of:"-",with:"")
    private var listener:NWListener?
    private var opening:CheckedContinuation<URL,Error>?
    private var connections:[UUID:NWConnection] = [:]
    private var assets:[String:(Data,String)] = [:]
    private var order:[String] = []
    private var requestedAssets=Set<String>()
    func receivedGET(for path:String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning:self.requestedAssets.contains(path)) }
        }
    }
    private var state = Data("{}".utf8)
    private var stateEpoch = ""
    private var port:UInt16 = 0
    var onPosition:(@Sendable (String,Double,Bool)->Void)?
    init(localIP:String,peer:String,hlsDirectory:URL?=nil){self.localIP=localIP;self.peer=peer;self.hlsDirectory=hlsDirectory}
    var prefix:String { "/captions/\(token)/" }
    func start() async throws -> URL {
        guard (CastWire.localIPv4(localIP) && CastWire.localIPv4(peer)) || (localIP == "127.0.0.1" && peer == "127.0.0.1") else { throw CaptionFailure.network }
        return try await withCheckedThrowingContinuation { c in
            queue.async {
                do {
                    self.opening=c
                    let parameters=NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(self.localIP),port:.any)
                    let listener=try NWListener(using:parameters);self.listener=listener
                    listener.stateUpdateHandler = { state in
                        if case .ready = state, let port=listener.port?.rawValue {
                            self.port=port;let ready=self.opening;self.opening=nil
                            ready?.resume(returning:URL(string:"http://\(self.localIP):\(port)\(self.prefix)state")!)
                        } else if case .failed = state { self.finish() }
                    }
                    listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                    listener.start(queue:self.queue)
                    self.queue.asyncAfter(deadline:.now()+5){if self.opening != nil {self.finish()}}
                }catch{self.opening=nil;c.resume(throwing:CaptionFailure.network)}
            }
        }
    }
    func setState(epoch:String,data:Data){queue.async { if data.count <= 16384 {self.stateEpoch=epoch;self.state=data} }}
    func clearAssets(){queue.async{self.assets.removeAll();self.order.removeAll();self.requestedAssets.removeAll()}}
    func publish(_ data:Data,format:CaptionFormat) async throws -> URL {
        try await publish(data,extension:format.rawValue,type:format == .vtt ? "text/vtt; charset=utf-8":"text/plain; charset=utf-8",font:false)
    }
    func publishFont(_ font:CaptionFontData) async throws -> URL {
        guard ["ttf","otf","woff","woff2"].contains(font.kind) else{throw CaptionFailure.input}
        return try await publish(font.data,extension:font.kind,type:"font/"+font.kind,font:true)
    }
    private func publish(_ data:Data,extension ext:String,type:String,font:Bool) async throws -> URL {
        guard data.count <= 2_097_152 else {throw CaptionFailure.limit}
        return try await withCheckedThrowingContinuation { c in queue.async {
            guard self.port > 0 else {c.resume(throwing:CaptionFailure.network);return}
            let path=self.prefix+UUID().uuidString+"."+ext
            self.assets[path]=(data,type);if !font{self.order.append(path)}
            while !self.order.isEmpty && (self.order.count > 24 || self.assets.values.reduce(0,{$0+$1.0.count}) > 33_554_432) {
                let old=self.order.removeFirst();self.assets.removeValue(forKey:old);self.requestedAssets.remove(old)
            }
            c.resume(returning:URL(string:"http://\(self.localIP):\(self.port)\(path)")!)
        }}
    }
    // Never change a URL that a receiver might already have cached.
    func bindUnused(_ data:Data,to candidates:[URL]) async -> URL? {
        await withCheckedContinuation { result in
            queue.async {
                let empty=Data("WEBVTT\n\n".utf8)
                guard self.port>0,data.count<=2_097_152,
                      let url=candidates.first(where:{ !self.requestedAssets.contains($0.path) &&
                          self.assets[$0.path]?.0==empty }) else{result.resume(returning:nil);return}
                self.assets[url.path]=(data,"text/vtt; charset=utf-8")
                result.resume(returning:url)
            }
        }
    }
    private func accept(_ connection:NWConnection){
        guard connections.count < 8, case .hostPort(let host,_) = connection.endpoint, String(describing:host).replacingOccurrences(of:"::ffff:",with:"") == peer else {connection.cancel();return}
        let id=UUID();connections[id]=connection;connection.start(queue:queue)
        read(connection,id:id,buffer:Data())
        queue.asyncAfter(deadline:.now()+8){self.close(id)}
    }
    private func read(_ connection:NWConnection,id:UUID,buffer:Data){
        connection.receive(minimumIncompleteLength:1,maximumLength:4096){data,_,done,error in
            var buffer=buffer;if let data{buffer.append(data)}
            guard buffer.count <= 8192 else {self.reply(id,status:400);return}
            if buffer.range(of:Data("\r\n\r\n".utf8)) != nil {
                guard let text=String(data:buffer,encoding:.utf8),let line=text.components(separatedBy:"\r\n").first else {self.reply(id,status:400);return}
                let parts=line.split(separator:" ");guard parts.count == 3, ["GET","HEAD","OPTIONS"].contains(String(parts[0])),parts[1].hasPrefix(self.prefix),
                    let url=URLComponents(string:"http://local"+parts[1]) else {self.reply(id,status:404);return}
                if parts[0] == "OPTIONS" {self.reply(id,status:204);return}
                if let directory=self.hlsDirectory {
                    let name=String(url.path.dropFirst(self.prefix.count))
                    self.serveHLS(id,directory:directory,name:name,head:parts[0] == "HEAD");return
                }
                if url.path == self.prefix+"state" {
                    let values=Dictionary(url.queryItems?.map{($0.name,$0.value ?? "")} ?? [],uniquingKeysWith:{_,last in last})
                    guard values["epoch"] == self.stateEpoch else {self.reply(id,status:410);return}
                    if let raw=values["position"],let position=Double(raw),position.isFinite,position>=0,position<1e8 {
                        self.onPosition?(self.stateEpoch,position,values["paused"] == "1")
                    }
                    self.reply(id,status:200,type:"application/json",body:self.state,head:parts[0] == "HEAD");return
                }
                guard let asset=self.assets[url.path] else {self.reply(id,status:410);return}
                if parts[0]=="GET",url.path.hasSuffix(".vtt") {self.requestedAssets.insert(url.path)}
                self.reply(id,status:200,type:asset.1,body:asset.0,head:parts[0] == "HEAD")
            }else if done || error != nil{self.close(id)}else{self.read(connection,id:id,buffer:buffer)}
        }
    }
    private func serveHLS(_ id:UUID,directory:URL,name:String,head:Bool) {
        guard name.range(of:#"^(master|media|text)\.m3u8$|^init\.mp4$|^video[0-9]+\.m4s$|^cue[0-9]+\.vtt$"#,options:.regularExpression) != nil else {
            reply(id,status:404);return
        }
        let url=directory.appendingPathComponent(name)
        guard let size=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=32*1024*1024,
              let data=try? Data(contentsOf:url,options:.mappedIfSafe) else {reply(id,status:404);return}
        let type=name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl":name.hasSuffix(".vtt") ? "text/vtt; charset=utf-8":"video/mp4"
        reply(id,status:200,type:type,body:data,head:head)
    }
    private func reply(_ id:UUID,status:Int,type:String="text/plain",body:Data=Data(),head:Bool=false){
        guard let connection=connections[id] else{return}
        var data=Data("HTTP/1.1 \(status) Response\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n\(CastWire.localMediaCORS)Connection: close\r\n\r\n".utf8)
        if !head{data.append(body)}
        connection.send(content:data,completion:.contentProcessed{_ in self.close(id)})
    }
    private func close(_ id:UUID){connections.removeValue(forKey:id)?.cancel()}
    private func finish(){let c=opening;opening=nil;c?.resume(throwing:CaptionFailure.network);listener?.cancel();listener=nil;for id in Array(connections.keys){close(id)};assets.removeAll();order.removeAll();port=0}
    func stop(){queue.async{self.finish()}}
}

/// The receiver only accepts tracks announced in LOAD. Each reserved URL
/// becomes immutable on its first assignment or GET, including speculative GETs.
@MainActor final class RemoteCaptionSlots {
    private var server:CaptionHTTPServer?
    private var peer=""
    private var address=""
    private var generation=UUID()
    private(set) var urls:[Int:URL]=[:]
    private var bound=[RemoteCaptionKey:Int]()
    func open(peer:String,localIP:String) async {
        if server != nil,self.peer==peer,address==localIP {return}
        stop()
        let token=generation
        let host=CaptionHTTPServer(localIP:localIP,peer:peer)
        var adopted=false
        defer {if !adopted {host.stop()}}
        do {
            _ = try await host.start()
            var reserved=[Int:URL]()
            for id in RemoteCaptionKey.reserved {
                try Task.checkCancellation()
                reserved[id]=try await host.publish(Data("WEBVTT\n\n".utf8),format:.vtt)
            }
            guard token==generation,!Task.isCancelled else{return}
            server=host;self.peer=peer;address=localIP;urls=reserved;adopted=true
        } catch {return}
    }
    func id(_ key:RemoteCaptionKey,peer:String?)->Int? {
        guard peer==self.peer else{return nil}
        return bound[key]
    }
    // An audio replacement already requires a LOAD. If the receiver fetched
    // *all* six empty placeholders on the first LOAD, give that new LOAD
    // fresh addresses, never rewrite a previously fetched URL. Only inspect
    // this server's receipt map; do not make a probe or start a listener.
    func renewExhausted(peer:String,current:@MainActor ()->Bool) async {
        guard let server,peer==self.peer,bound.isEmpty,urls.count==RemoteCaptionKey.reserved.count else{return}
        let before=urls
        for url in before.values {
            guard await server.receivedGET(for:url.path) else{return}
        }
        var fresh=[Int:URL]()
        for id in RemoteCaptionKey.reserved {
            guard !Task.isCancelled,self.server===server,urls==before,bound.isEmpty,current(),
                  let url=try? await server.publish(Data("WEBVTT\n\n".utf8),format:.vtt) else{return}
            fresh[id]=url
        }
        guard !Task.isCancelled,self.server===server,urls==before,bound.isEmpty,current() else{return}
        urls=fresh
    }
    func bind(_ key:RemoteCaptionKey,text:String,eligible:Set<Int>?=nil) async -> Int? {
        if let existing=bound[key] {return eligible?.contains(existing) == false ? nil:existing}
        guard let server else{return nil}
        let options=urls.filter{eligible?.contains($0.key) != false && !bound.values.contains($0.key)}.map{$0.value}
        guard !options.isEmpty else{return nil}
        let data=await Task.detached(priority:.userInitiated) {
            try? WebVTTTimeline.rebased(text,offset:0,delay:key.delay,timeScale:key.scale)
        }.value
        guard let data,!Task.isCancelled,self.server===server,
              let url=await server.bindUnused(data,to:options),self.server===server,
              let id=urls.first(where:{$0.value==url})?.key else{return nil}
        bound[key]=id
        return id
    }
    func received(_ url:URL) async ->Bool {await server?.receivedGET(for:url.path) ?? false}
    func stop(){generation=UUID();server?.stop();server=nil;urls=[:];bound=[:];peer="";address=""}
}

/// Standard receiver text service. It never reads or relays video bytes.
@MainActor final class StandardCaptionHost {
    private var server:CaptionHTTPServer?
    private var previous:CaptionHTTPServer?
    private var revision=UUID()
    private var scale=1.0
    private(set) var urls:[Int:URL]=[:]
    private(set) var identity=""
    private(set) var peer=""
    private(set) var window=SubtitleWindow(center:0)
    struct ExternalKey:Equatable {
        let source:UUID,movie:URL,download:String?,url:URL,language:String,digest:String
    }
    var externalKey:ExternalKey?
    func agrees(with language:String?)->Bool {
        guard let key=externalKey,let language else{return true}
        let code=SubtitleLanguage.code(language)
        return ["","und","unk","xxx"].contains(code) || code==key.language
    }
    func reuseExternal(_ key:ExternalKey,as chosen:String)->Bool {
        guard let original=externalKey,server != nil else{return false}
        guard original==key else {
            // Some providers reuse a row id for a refreshed document.
            // Retire that id without stopping already published URLs.
            if identity==chosen {identity="";externalKey=nil}
            return false
        }
        identity=chosen
        return true
    }
    func identifier(kind:Int,delay:Double,timeScale:Double=1)->Int?{
        guard scale==timeScale,let id=window.identifier(kind:kind,delay:delay),urls[id] != nil else{return nil};return id
    }
    typealias PlainWindow=WebVTTTimeline.PlainWindow

    func prepare(text:String,kind:Int,identity:String,delay:Double,peer:String,localIP:String,timeScale:Double=1) async throws {
        let token=UUID();revision=token
        let candidate=CaptionHTTPServer(localIP:localIP,peer:peer)
        var installed=false;defer{if !installed{candidate.stop()}}
        _ = try await candidate.start()
        let nextWindow=SubtitleWindow(center:delay)
        var next:[Int:URL]=[:]
        let plain=PlainWindow(text,scale:timeScale)
        for variant in nextWindow.variants(kind:kind){
            try Task.checkCancellation();guard revision==token else{throw CancellationError()}
            let data=try plain?.rendered(delay:variant.delay) ??
                WebVTTTimeline.rebased(text,offset:0,delay:variant.delay,timeScale:timeScale)
            next[variant.id]=try await candidate.publish(data,format:.vtt)
        }
        try Task.checkCancellation();guard revision==token else{throw CancellationError()}
        // Keep the previous URLs alive until the replacement LOAD is acknowledged.
        previous?.stop();previous=server;server=candidate;installed=true
        urls=next;window=nextWindow;scale=timeScale;externalKey=nil;self.identity=identity;self.peer=peer
    }
    func receivedRequest(for url:URL) async -> Bool {
        guard let server,url.path.hasPrefix(server.prefix) else {return false}
        return await server.receivedGET(for:url.path)
    }
    func acknowledge(){previous?.stop();previous=nil}
    func cancelPreparation(){revision=UUID()}
    func stop(){revision=UUID();server?.stop();previous?.stop();server=nil;previous=nil;urls=[:];externalKey=nil;identity="";peer=""}
    static func supportsDirectMedia(_ url:URL) async -> Bool {
        (try? await probeDirectMedia(url,distinguishTemporaryFailure:false)) ?? false
    }
    static func probeDirectMedia(_ url:URL,distinguishTemporaryFailure:Bool) async throws -> Bool {
        guard url.scheme=="https",url.user==nil,url.password==nil else{return false}
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=4;config.timeoutIntervalForResource=6
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        func headers(_ request:URLRequest) async throws -> HTTPURLResponse{
            let session=URLSession(configuration:config);defer{session.invalidateAndCancel()}
            let (_,response)=try await session.bytes(for:request)
            guard let response=response as? HTTPURLResponse,response.url?.scheme=="https" else{throw CaptionFailure.network}
            // A retryable HTTP result does not tell us what this source
            // allows. Keep the existing policy for other callers.
            if distinguishTemporaryFailure,[408,425,429,500,502,503,504].contains(response.statusCode) {
                throw CaptionFailure.network
            }
            return response
        }
        do{
            // Read headers only, even if a server ignores Range and returns a movie.
            var request=URLRequest(url:url);request.setValue("https://www.gstatic.com",forHTTPHeaderField:"Origin")
            request.setValue("bytes=0-0",forHTTPHeaderField:"Range")
            let response=try await headers(request)
            guard DirectCaptionPolicy.allows(response:response,preflight:false) else{return false}
            try Task.checkCancellation()
            request.httpMethod="OPTIONS";request.setValue(nil,forHTTPHeaderField:"Range")
            request.setValue("GET",forHTTPHeaderField:"Access-Control-Request-Method")
            request.setValue("range, content-type, accept-encoding",forHTTPHeaderField:"Access-Control-Request-Headers")
            let preflight=try await headers(request)
            return DirectCaptionPolicy.allows(response:preflight,preflight:true)
        }catch{
            if distinguishTemporaryFailure {throw error}
            return false
        }
    }
}
