import Foundation
import Network
import Darwin

enum LocalStreamError: Error { case address, listener, request, upstream, initialization, header, endOfStream, unsupported, limit, network, timeout }

struct LocalTransferMetrics:Sendable {
    let bytes:Int
    let upstreamWait:TimeInterval
    let downstreamWait:TimeInterval
    let receiverNetworkErrorAt:TimeInterval?
    var mediaWrites:Int = 0
    let canary: LocalMediaCanarySample
}

struct LocalMediaCanarySample: Sendable, Equatable {
    var count = 0
    var firstFour = [String]()
    var none = 0
    var zero = 0
    var other = 0
    var initResponses = 0
    var maxCompletedFragmentsOnOneResponse = 0
    var unknownResponses = 0
}

/// Observer only: no retained payload, Range change or HTTP behavior change.
struct LocalMediaCanaryBoxes {
    private var header = [UInt8]()
    private var remaining: UInt64 = 0
    private var kind: UInt32 = 0
    private var sawFileType = false
    private var sawMoov = false
    private var needsMdat = false
    private(set) var fragments = 0
    private(set) var unknown = false
    var hasInit: Bool { sawFileType && sawMoov }
    mutating func markUnknown() { unknown = true; header.removeAll() }
    mutating func consume(_ data: Data) {
        var i = data.startIndex
        while i < data.endIndex && !unknown {
            if remaining != 0 {
                let step = Int(min(remaining, UInt64(data.endIndex-i)))
                i += step; remaining -= UInt64(step)
                if remaining == 0 { complete() }
                continue
            }
            header.append(data[i]); i += 1
            if header.count < 8 { continue }
            let small = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let width = small == 1 ? 16 : 8
            if header.count < width { continue }
            let size = width == 16 ? header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } : small
            guard size >= UInt64(width) else { markUnknown(); return }
            kind = header[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            header.removeAll(keepingCapacity:true)
            remaining = size - UInt64(width)
            if remaining == 0 { complete() }
        }
    }
    private mutating func complete() {
        switch kind {
        case 0x66747970: sawFileType = true // ftyp
        case 0x6d6f6f76: sawMoov = true // moov
        case 0x6d6f6f66:
            guard hasInit, !needsMdat else {markUnknown();return}
            needsMdat = true // moof
        case 0x6d646174:
            guard needsMdat else { markUnknown(); return }
            needsMdat = false; fragments = min(fragments+1, 1_000_000) // mdat
        default: break
        }
    }
}

/// An anonymous socket pair retains every encoder packet. Unlike VLC's live
/// HTTP circular buffer, it cannot skip an initial GOP or overwrite a slow reader.
final class MediaOutputChannel: @unchecked Sendable {
    private let queue = DispatchQueue(label:"app.castbridge.media-output")
    private let reader:Int32
    private(set) var writer:Int32
    private var listener:NWListener?
    private var client:NWConnection?
    private var source:DispatchSourceRead?
    private var suspended = false
    private var stopped = false
    private var lastOutput = Date()
    private var opening:CheckedContinuation<Void,Error>?
    init() throws {
        var pair:[Int32] = [-1,-1]
        guard Darwin.socketpair(AF_UNIX,SOCK_STREAM,0,&pair) == 0 else { throw LocalStreamError.listener }
        reader = pair[0]; writer = pair[1]
        _ = fcntl(reader,F_SETFL,O_NONBLOCK)
        var flag:Int32 = 1
        _ = setsockopt(writer,SOL_SOCKET,SO_NOSIGPIPE,&flag,socklen_t(MemoryLayout<Int32>.size))
    }
    deinit { if writer >= 0 { Darwin.close(writer) } }
    func start(port:UInt16,path:String,type:String) async throws {
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
            queue.async {
                self.opening = c
                do {
                    let params = NWParameters.tcp
                    params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:port)!)
                    let listener = try NWListener(using:params); self.listener = listener
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self, !self.stopped else { return }
                        if case .ready = state { let c = self.opening; self.opening = nil; c?.resume() }
                        else if case .failed = state { self.finish() }
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        guard let self, !self.stopped, self.client == nil else { connection.cancel(); return }
                        self.client = connection
                        connection.stateUpdateHandler = { [weak self] state in if case .failed = state { self?.finish() } }
                        connection.start(queue:self.queue)
                        self.request(connection,path:path,type:type,buffer:Data())
                    }
                    listener.start(queue:self.queue)
                    self.queue.asyncAfter(deadline:.now()+8) { if self.opening != nil { self.finish() } }
                } catch { self.finish() }
            }
        }
    }
    private func request(_ client:NWConnection,path:String,type:String,buffer:Data) {
        client.receive(minimumIncompleteLength:1,maximumLength:4096) { [weak self] data,_,complete,error in
            guard let self, !self.stopped else { return }
            var buffer = buffer; if let data { buffer.append(data) }
            do {
                if let method = try LocalStreamProxy.method(buffer,path:path), method == "GET" {
                    let header = Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nConnection: close\r\n\r\n".utf8)
                    client.send(content:header,completion:.contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        if error != nil { self.finish(); return }
                        let source = DispatchSource.makeReadSource(fileDescriptor:self.reader,queue:self.queue)
                        self.source = source
                        source.setEventHandler { [weak self] in self?.pump() }
                        let fd = self.reader; source.setCancelHandler { Darwin.close(fd) }
                        source.resume()
                    })
                } else if complete || error != nil { self.finish() }
                else { self.request(client,path:path,type:type,buffer:buffer) }
            } catch { self.finish() }
        }
    }
    private func pump() {
        guard !stopped, !suspended, let source, let client else { return }
        source.suspend(); suspended = true
        var bytes = [UInt8](repeating:0,count:16_384)
        let count = Darwin.read(reader,&bytes,16_384)
        if count > 0 {
            lastOutput = Date()
            client.send(content:Data(bytes.prefix(count)),completion:.contentProcessed { [weak self] error in
                guard let self, !self.stopped else { return }
                if error != nil { self.finish() }
                else { self.suspended = false; self.source?.resume() }
            })
        } else if count == 0 {
            client.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { [weak self] _ in self?.finish() })
        } else if errno == EAGAIN || errno == EINTR { suspended = false; source.resume() }
        else { finish() }
    }
    // Close only our descriptor. VLC's duplicate must remain writable until
    // the muxer has flushed its last fragment and closed that duplicate.
    func endWriting() { queue.async { if self.writer >= 0 { Darwin.close(self.writer); self.writer = -1 } } }
    /// END_S precedes VLC's mux cleanup. Do not interrupt a blocked writer or
    /// a Network.framework send when asking VLC to release the final muxer.
    func waitForDrain() async -> Bool {
        while !Task.isCancelled {
            let state:(Bool,Bool) = await withCheckedContinuation { c in queue.async {
                guard !self.stopped else { c.resume(returning:(true,false)); return }
                var byte:UInt8 = 0
                let count = Darwin.recv(self.reader,&byte,1,MSG_PEEK)
                let empty = count == 0 || (count < 0 && errno == EAGAIN)
                c.resume(returning:(self.stopped,!self.suspended && empty && Date().timeIntervalSince(self.lastOutput) >= 1))
            } }
            if state.0 { return false }
            if state.1 { return true }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        return false
    }
    func stop() { queue.async { self.finish() } }
    private func finish() {
        guard !stopped else { return }; stopped = true
        let c = opening; opening = nil; c?.resume(throwing:LocalStreamError.listener)
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil; listener?.cancel(); listener = nil
        client?.stateUpdateHandler = nil; client?.cancel(); client = nil
        // Shutdown also unblocks VLC's duplicated writer before it is released.
        _ = Darwin.shutdown(reader,SHUT_RDWR)
        if let source { if suspended { suspended = false; source.resume() }; source.cancel(); self.source = nil }
        else { Darwin.close(reader) }
        if writer >= 0 { _ = Darwin.shutdown(writer,SHUT_RDWR) }
    }
}

/// Exact-token, selected-device-only HTTP bridge. It adds the CORS headers Cast
/// needs for external subtitles and applies TCP backpressure to the local encoder.
final class LocalStreamProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label:"app.castbridge.local-stream")
    let token = UUID().uuidString.replacingOccurrences(of:"-",with:"")
    private let localIP: String
    private let peer: String
    private let producerPort: UInt16
    private let contentType: String
    private let expectsHEVC:Bool
    private var captions: [Int:Data]
    private var captionRenderers: [Int:@Sendable () throws -> Data] = [:]
    private var reservedCaptions = Set<Int>()
    private var deliveredText = Set<Int>()
    func deliveredCaption(_ key:Int) -> Bool { queue.sync { deliveredText.contains(key) } }
    private var mediaRequested = false
    private var listener: NWListener?
    private var opening: CheckedContinuation<URL,Error>?
    private var pairs: [UUID:Pair] = [:]
    private var stopped = false
    private var producerEnded = false
    private var paused = false
    private var deliveredBytes = 0
    private var mediaWrites = 0
    private let largeVideo:Bool
    private var upstreamWait:TimeInterval = 0
    private var downstreamWait:TimeInterval = 0
    private var receiverNetworkErrorAt:TimeInterval?
    private var localMediaCanary = LocalMediaCanarySample()
    private func trace(_ message:String) {
#if CAST_ENGINE_TESTING
        FileHandle.standardOutput.write(Data("Cast proxy \(Date().timeIntervalSince1970): \(message)\n".utf8))
#endif
    }
    private var preparing: CheckedContinuation<Void,Error>?
    private var warm: Warm?
    private final class Warm {
        let connection: NWConnection
        var header = Data()
        var body = Data()
        var complete = false
        var ready = false
        init(_ connection:NWConnection) { self.connection = connection }
    }
    private final class Pair {
        let client: NWConnection
        var producer: NWConnection?
        var waiting = false
        var sending = false
        var streaming = false
        var lastData = Date()
        var method:String?
        var sentBytes=0
        var replied=false
        var mediaBoxes = LocalMediaCanaryBoxes()
        var observeMediaBoxes = false
        init(_ client: NWConnection) { self.client = client }
    }
    init(localIP:String, peer:String, producerPort:UInt16, contentType:String = "video/mp4", captions:[Int:Data] = [:], expectsHEVC:Bool = false,largeVideo:Bool=false) {
        self.largeVideo=largeVideo && expectsHEVC
        self.localIP = localIP; self.peer = peer; self.producerPort = producerPort; self.contentType = contentType; self.captions = captions; self.expectsHEVC = expectsHEVC
    }
    var path: String { "/\(token)/stream.mp4" }
    func start() async throws -> URL {
        guard (CastWire.localIPv4(localIP) && CastWire.localIPv4(peer)) || (localIP == "127.0.0.1" && peer == "127.0.0.1") else { throw LocalStreamError.address }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.stopped else { continuation.resume(throwing:CancellationError()); return }
                self.opening = continuation
                do {
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(self.localIP),port:.any)
                    let listener = try NWListener(using:parameters)
                    self.listener = listener
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        if case .ready = state, let port = listener.port,
                           let url = URL(string:"http://\(self.localIP):\(port.rawValue)\(self.path)") {
                            let c = self.opening; self.opening = nil; c?.resume(returning:url)
                        } else if case .failed = state { self.finish() }
                    }
                    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                    listener.start(queue:self.queue)
                    self.queue.asyncAfter(deadline:.now()+8) { if self.opening != nil { self.finish() } }
                } catch { self.opening = nil; continuation.resume(throwing:LocalStreamError.listener) }
            }
        }
    }
    /// Called only before publishing the candidate URL to the receiver. The
    /// short queue barrier changes the manifest atomically without touching
    /// the warmed producer connection or permitting late stream reuse.
    func installCaptionsBeforePlayback(_ documents:[Int:Data]) -> Bool {
        queue.sync {
            guard !stopped, !mediaRequested, listener != nil else { return false }
            captions.merge(documents) { _,new in new }
            return true
        }
    }
    func reserveCaptions(_ ids:Set<Int>) -> Bool {
        queue.sync {
            guard !stopped, !mediaRequested, listener != nil else { return false }
            reservedCaptions.formUnion(ids)
            return true
        }
    }
    func installCaptionRenderers(_ renderers:[Int:@Sendable () throws -> Data], reservedOnly:Bool) -> Bool {
        queue.sync {
            guard !stopped,listener != nil else { return false }
            let ids = Set(renderers.keys)
            if reservedOnly {
                guard ids.isSubset(of:reservedCaptions), ids.isDisjoint(with:captionRenderers.keys),
                      ids.isDisjoint(with:captions.keys) else { return false }
            } else {
                guard !mediaRequested else { return false }
            }
            captionRenderers.merge(renderers) { _,new in new }
            return true
        }
    }
    func stop() { queue.async { self.finish() } }
    func setPaused(_ paused:Bool) {
        queue.async {
            self.paused = paused
            if !paused {
                for (id,pair) in self.pairs where pair.streaming && !pair.waiting && !pair.sending { self.pipe(id) }
            }
        }
    }
    func transferMetrics() async -> LocalTransferMetrics {
        await withCheckedContinuation { c in queue.async {
            c.resume(returning:LocalTransferMetrics(bytes:self.deliveredBytes,upstreamWait:self.upstreamWait,downstreamWait:self.downstreamWait,receiverNetworkErrorAt:self.receiverNetworkErrorAt,mediaWrites:self.mediaWrites,canary:self.localMediaCanary))
        } }
    }
#if CAST_ENGINE_TESTING
    func testingDeliveredBytes() async -> Int { await withCheckedContinuation { c in queue.async { c.resume(returning:self.deliveredBytes) } } }
    func testingPauseDrained() async -> Bool { await withCheckedContinuation { c in queue.async { c.resume(returning:self.paused && !self.pairs.isEmpty && self.pairs.values.allSatisfy{ !$0.waiting && !$0.sending }) } } }
#endif
    /// Keep the validated initialization and first media bytes on the very
    /// connection that the receiver will consume, rather than probing and
    /// discarding the beginning of a short video.
    func prepare(onHeaders: (@Sendable () -> Void)? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
            queue.async {
                guard !self.stopped, self.warm == nil, let port = NWEndpoint.Port(rawValue:self.producerPort) else { continuation.resume(throwing:LocalStreamError.upstream); return }
                self.preparing = continuation
                let stream = Warm(NWConnection(host:"127.0.0.1",port:port,using:.tcp))
                self.warm = stream
                stream.connection.stateUpdateHandler = { [weak self] state in
                    guard let self, self.warm === stream else { return }
                    if case .ready = state {
                        let request = "GET \(self.path) HTTP/1.1\r\nHost: 127.0.0.1:\(self.producerPort)\r\nConnection: close\r\n\r\n"
                        stream.connection.send(content:Data(request.utf8),completion:.contentProcessed { error in
                            if error != nil { self.failPreparation() } else { self.readWarmHeader(stream,buffer:Data(),onHeaders:onHeaders) }
                        })
                    } else if case .failed = state { self.failPreparation(error:.upstream) }
                }
                stream.connection.start(queue:self.queue)
                self.queue.asyncAfter(deadline:.now()+15) { if self.preparing != nil { self.failPreparation(error:.timeout) } }
            }
        }
    }
    private func failPreparation(error:LocalStreamError = .initialization) {
        if preparing != nil {
            let bytes=warm?.body.count ?? 0
            Task { @MainActor in PlaybackDiagnostics.record(.error,["phase":"proxy_prepare","code":String(describing:error),"bytes":String(bytes)]) }
        }
        warm?.connection.stateUpdateHandler = nil; warm?.connection.cancel(); warm = nil
        let c = preparing; preparing = nil; c?.resume(throwing:error)
    }
    private func readWarmHeader(_ stream:Warm,buffer:Data,onHeaders:(@Sendable () -> Void)?) {
        stream.connection.receive(minimumIncompleteLength:1,maximumLength:65_536) { [weak self] data,_,complete,error in
            guard let self, self.warm === stream, self.preparing != nil else { return }
            var received = buffer; if let data { received.append(data) }
            do {
                if let (header,body) = try Self.responseHeader(received,contentType:self.contentType) {
                    stream.header = header; stream.body = body; stream.complete = complete
                    onHeaders?()
                    self.validateWarm(stream)
                } else if complete || error != nil { self.failPreparation(error:error != nil ? .network:.endOfStream) }
                else { self.readWarmHeader(stream,buffer:received,onHeaders:onHeaders) }
            } catch { self.failPreparation(error:.header) }
        }
    }
    private func validateWarm(_ stream:Warm) {
        do {
            if try PlayableStreamHeader.check(stream.body,contentType:contentType,expectsHEVC:expectsHEVC) {
                stream.ready = true
                let c = preparing; preparing = nil; c?.resume(); return
            }
            guard !stream.complete, stream.body.count < 1_048_576 else { failPreparation(error:stream.complete ? .endOfStream:.limit); return }
            stream.connection.receive(minimumIncompleteLength:1,maximumLength:min(65_536,1_048_576-stream.body.count)) { [weak self] data,_,complete,error in
                guard let self, self.warm === stream, self.preparing != nil else { return }
                if let data { stream.body.append(data) }; stream.complete = complete
                if error != nil { self.failPreparation(error:.network) } else { self.validateWarm(stream) }
            }
        } catch StreamHeaderError.rejected(let reason) {
            let bytes=stream.body.count
            Task { @MainActor in PlaybackDiagnostics.record(.error,["phase":"header_validation","code":reason.rawValue,"bytes":String(bytes)]) }
            failPreparation(error:.unsupported)
        } catch StreamHeaderError.unsupported { failPreparation(error:.unsupported) }
        catch StreamHeaderError.tooLarge { failPreparation(error:.limit) }
        catch { failPreparation(error:.header) }
    }
    func producerDidEnd() { queue.async { self.producerEnded = true; self.finishDrainedStreams() } }
    private func finishDrainedStreams() {
        guard producerEnded, !stopped else { return }
        for (id,pair) in pairs where pair.producer != nil && pair.waiting && !pair.sending && Date().timeIntervalSince(pair.lastData) > 1 {
            pair.waiting = false
            pair.client.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { [weak self] _ in self?.close(id) })
        }
        queue.asyncAfter(deadline:.now()+0.5) { [weak self] in self?.finishDrainedStreams() }
    }
    private func finish() {
        stopped = true
        failPreparation()
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        let c = opening; opening = nil; c?.resume(throwing:LocalStreamError.listener)
        for id in Array(pairs.keys) { close(id,reason:"stop") }
    }
    private func close(_ id: UUID,reason:String="interrupted") {
        guard let pair = pairs.removeValue(forKey:id) else { return }
        if let method=pair.method {
            let fields=["phase":"proxy_close","kind":method,"request":String(id.uuidString.prefix(8)),
                        "result":reason,"bytes":String(pair.sentBytes),"status":pair.replied ? "200":"0",
                        "fragmentsSentMax":String(pair.mediaBoxes.fragments)]
            Task { @MainActor in PlaybackDiagnostics.record(.load,fields) }
        }
        pair.client.stateUpdateHandler = nil; pair.producer?.stateUpdateHandler = nil
        pair.client.cancel(); pair.producer?.cancel()
    }
    static func receiverNetworkError(_ error: NWError) -> Bool {
        guard case let .posix(code) = error else { return false }
        // An ordinary Cast stop, pause, or socket reset is not proof of bad Wi-Fi.
        return [.ETIMEDOUT, .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH].contains(code)
    }
    private func observeReceiverError(_ error: NWError?) {
        guard let error, Self.receiverNetworkError(error) else { return }
        receiverNetworkErrorAt = ProcessInfo.processInfo.systemUptime
    }
    private func accept(_ client: NWConnection) {
        trace("accept \(client.endpoint)")
        guard !stopped, pairs.count < 8, case .hostPort(let host,_) = client.endpoint,
              String(describing:host).components(separatedBy:"%")[0] == peer else { client.cancel(); return }
        let id = UUID(); pairs[id] = Pair(client)
        client.stateUpdateHandler = { [weak self] state in
            guard let self, case let .failed(error) = state else { return }
            if self.pairs[id]?.streaming == true { self.observeReceiverError(error) }
            self.close(id,reason:"receiver_error")
        }
        client.start(queue:queue)
        request(id,buffer:Data())
        queue.asyncAfter(deadline:.now()+20) { [weak self] in
            if let pair = self?.pairs[id], pair.producer == nil { self?.close(id) }
        }
    }
    static func method(_ data: Data, path: String, additionalPaths:[String] = []) throws -> String? {
        guard data.count <= 8192 else { throw LocalStreamError.request }
        guard let range = data.range(of:Data("\r\n\r\n".utf8)) else { return nil }
        guard range.upperBound == data.endIndex,
              let header = String(data:data[..<range.lowerBound],encoding:.utf8),
              let line = header.components(separatedBy:"\r\n").first else { throw LocalStreamError.request }
        let parts = line.split(separator:" ",omittingEmptySubsequences:false)
        guard parts.count == 3, ["GET","HEAD","OPTIONS"].contains(String(parts[0])),
              ([path]+additionalPaths).contains(String(parts[1])), ["HTTP/1.0","HTTP/1.1"].contains(String(parts[2])) else { throw LocalStreamError.request }
        return String(parts[0])
    }
    static func canaryRangeKind(_ request:Data) -> String {
        // The parser already validated exact peer/path and a bounded header.
        guard let header=String(data:request,encoding:.utf8) else {return "other"}
        var values=[String]()
        for line in header.components(separatedBy:"\r\n").dropFirst() {
            if let colon=line.firstIndex(of:":"),
               line[..<colon].trimmingCharacters(in:.whitespaces).lowercased()=="range" {
                values.append(line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces).lowercased())
            }
        }
        if values.isEmpty {return "none"}
        return values==["bytes=0-"] ? "zero" : "other"
    }
    // Only numeric bounds from a single byte range may enter diagnostics.
    static func rangeBounds(_ request:Data) -> [String:String] {
        let lines=String(decoding:request,as:UTF8.self).components(separatedBy:"\r\n").dropFirst()
        let ranges=lines.compactMap { line -> String? in
            guard let colon=line.firstIndex(of:":"),
                  line[..<colon].trimmingCharacters(in:.whitespaces).lowercased()=="range" else {return nil}
            return line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces).lowercased()
        }
        guard ranges.count==1,ranges[0].hasPrefix("bytes=") else {return [:]}
        let parts=ranges[0].dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
        guard parts.count==2 else {return [:]}
        var fields=[String:String]()
        for (key,value) in zip(["rangeStart","rangeEnd"],parts) where !value.isEmpty {
            guard let number=UInt64(value) else {return [:]}
            fields[key]=String(number)
        }
        return fields
    }
    private func countMediaGET(_ request:Data) {
        let kind=Self.canaryRangeKind(request)
        guard localMediaCanary.count < 1_000_000 else {return}
        localMediaCanary.count += 1
        if localMediaCanary.firstFour.count<4 { localMediaCanary.firstFour.append(kind) }
        switch kind {case "none": localMediaCanary.none += 1
        case "zero": localMediaCanary.zero += 1
        default: localMediaCanary.other += 1}
    }
    private func noteSuccessfulMediaBody(_ body:Data, id:UUID, pair:Pair, header:Data?=nil) {
        pair.sentBytes += body.count
        if let header {
            pair.replied=true
            let count=body.count
            Task { @MainActor in PlaybackDiagnostics.record(.load,["phase":"proxy_response","request":String(id.uuidString.prefix(8)),"status":"200","bytes":String(count)]) }
            let utf8=String(data:header,encoding:.utf8)?.lowercased() ?? ""
            pair.observeMediaBoxes=contentType=="video/mp4" && !utf8.isEmpty &&
                !utf8.contains("\r\ntransfer-encoding:") && !utf8.contains("\r\ncontent-encoding:")
        }
        guard pair.observeMediaBoxes else {return}
        let alreadyInit=pair.mediaBoxes.hasInit, alreadyUnknown=pair.mediaBoxes.unknown
        pair.mediaBoxes.consume(body)
        if !alreadyInit,pair.mediaBoxes.hasInit {localMediaCanary.initResponses += 1}
        if alreadyUnknown != pair.mediaBoxes.unknown {localMediaCanary.unknownResponses += 1}
        localMediaCanary.maxCompletedFragmentsOnOneResponse=max(localMediaCanary.maxCompletedFragmentsOnOneResponse,pair.mediaBoxes.fragments)
    }
    private func request(_ id: UUID, buffer: Data) {
        guard let pair = pairs[id] else { return }
        pair.client.receive(minimumIncompleteLength:1,maximumLength:4096) { [weak self] data,_,complete,error in
            guard let self, let pair = self.pairs[id] else { return }
            var received = buffer; if let data { received.append(data) }
            do {
                let captionKeys = self.reservedCaptions.union(self.captions.keys).union(self.captionRenderers.keys)
                let captionPaths = captionKeys.map { "/\(self.token)/subtitle-\($0).vtt" }
                if let method = try Self.method(received,path:self.path,additionalPaths:captionPaths) {
                    self.trace("request \(method), warm=\(self.warm?.ready == true)")
                    if method == "OPTIONS" {
                        let reply = "HTTP/1.1 204 No Content\r\n\(CastWire.localMediaCORS)Content-Length: 0\r\nConnection: close\r\n\r\n"
                        pair.client.send(content:Data(reply.utf8),completion:.contentProcessed { _ in self.close(id) })
                    } else {
                        let firstLine = String(data:received,encoding:.utf8)?.components(separatedBy:"\r\n").first ?? ""
                        let parts = firstLine.split(separator:" ")
                        let requested = parts.count > 1 ? String(parts[1]) : ""
                        if let key = captionKeys.first(where:{requested == "/\(self.token)/subtitle-\($0).vtt"}) {
                            if let caption = self.captions[key] {
                                self.sendCaption(caption,head:method == "HEAD",id:id,key:key)
                            } else if let render = self.captionRenderers[key] {
                                DispatchQueue.global(qos:.utility).async {
                                    let caption = try? render()
                                    self.queue.async { self.sendCaption(caption,head:method == "HEAD",id:id,key:key) }
                                }
                            } else {
                                self.sendCaption(nil,head:method == "HEAD",id:id,key:key)
                            }
                        } else {
                            if method=="GET" { self.countMediaGET(received) }
                            pair.method=method
                            let range=Self.canaryRangeKind(received)
                            let fields=Self.rangeBounds(received).merging(["phase":"proxy_request",
                                "request":String(id.uuidString.prefix(8)),"kind":method,"mode":range]) { _,new in new }
                            Task { @MainActor in PlaybackDiagnostics.record(.load,fields) }
                            self.connectProducer(id,method:method)
                        }
                    }
                } else if complete || error != nil { self.close(id) }
                else { self.request(id,buffer:received) }
            } catch { self.close(id) }
        }
    }
    private func sendCaption(_ caption:Data?,head:Bool,id:UUID,key:Int) {
        guard let pair = pairs[id] else { return }
        let status = caption == nil ? "503 Service Unavailable" : "200 OK"
        let header = "HTTP/1.1 \(status)\r\n\(CastWire.localMediaCORS)Content-Type: text/vtt; charset=utf-8\r\nContent-Length: \(caption?.count ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let body = head ? Data() : (caption ?? Data())
        pair.client.send(content:Data(header.utf8)+body,isComplete:true,completion:.contentProcessed { error in
            if error == nil && !head && !body.isEmpty { self.deliveredText.insert(key) }
            self.close(id)
        })
    }
    static func responseHeader(_ data: Data, contentType: String = "video/mp4") throws -> (Data,Data)? {
        guard data.count <= 81_920 else { throw LocalStreamError.upstream }
        guard let range = data.range(of:Data("\r\n\r\n".utf8)) else {
            if data.count > 16_384 { throw LocalStreamError.upstream }
            return nil
        }
        guard range.lowerBound <= 16_384, let header = String(data:data[..<range.lowerBound],encoding:.utf8) else { throw LocalStreamError.upstream }
        var lines = header.components(separatedBy:"\r\n")
        guard let status = lines.first?.split(separator:" "), status.count >= 2, status[1] == "200" else { throw LocalStreamError.upstream }
        lines.removeFirst()
        let forbidden = ["content-type","connection","cache-control","access-control-allow-origin","accept-ranges","set-cookie"]
        lines = lines.filter { line in
            guard let colon = line.firstIndex(of:":") else { return false }
            return !forbidden.contains(line[..<colon].trimmingCharacters(in:.whitespaces).lowercased())
        }
        guard ["video/mp4","video/webm"].contains(contentType) else { throw LocalStreamError.upstream }
        let head = "HTTP/1.1 200 OK\r\n" + lines.map{$0+"\r\n"}.joined() + CastWire.localMediaCORS + "Content-Type: \(contentType)\r\nCache-Control: no-store\r\nAccept-Ranges: none\r\nConnection: close\r\n\r\n"
        return (Data(head.utf8),Data(data[range.upperBound...]))
    }
    private func connectProducer(_ id: UUID, method: String) {
        guard let pair = pairs[id], let port = NWEndpoint.Port(rawValue:producerPort) else { close(id); return }
        if method == "HEAD" {
            let header = Data("HTTP/1.1 200 OK\r\n\(CastWire.localMediaCORS)Content-Type: \(contentType)\r\nAccept-Ranges: none\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
            pair.client.send(content:header,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { [weak self] error in
                pair.replied=error==nil
                self?.close(id,reason:error==nil ? "complete":"receiver_error")
            })
            return
        }
        mediaRequested = true
        if let stream = warm, stream.ready {
            trace("warm transfer header=\(stream.header.count) body=\(stream.body.count)")
            if method == "HEAD" {
                pair.client.send(content:stream.header,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { [weak self] _ in self?.close(id) })
                return
            }
            warm = nil; stream.connection.stateUpdateHandler = nil
            pair.producer = stream.connection
            stream.connection.stateUpdateHandler = { [weak self] state in if case .failed = state { self?.close(id) } }
            pair.client.send(content:stream.header+stream.body,contentContext:stream.complete ? .finalMessage : .defaultMessage,isComplete:true,completion:.contentProcessed { [weak self] error in
                guard let self else { return }
                self.observeReceiverError(error)
                if error==nil,self.pairs[id] === pair {self.noteSuccessfulMediaBody(stream.body,id:id,pair:pair,header:stream.header)}
                self.trace("warm send done error=\(String(describing:error))")
                if error != nil || stream.complete { self.close(id,reason:error==nil ? "complete":"receiver_error") } else { self.pipe(id) }
            })
            return
        }
        let upstream = NWConnection(host:"127.0.0.1",port:port,using:.tcp)
        pair.producer = upstream
        var sent = false
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self, self.pairs[id] != nil else { return }
            if case .ready = state, !sent {
                sent = true
                let head = "\(method) \(self.path) HTTP/1.1\r\nHost: 127.0.0.1:\(self.producerPort)\r\nConnection: close\r\n\r\n"
                upstream.send(content:Data(head.utf8),completion:.contentProcessed { error in
                    if error != nil { self.close(id) } else { self.upstreamHeader(id,buffer:Data()) }
                })
            } else if case .failed = state { self.close(id) }
        }
        upstream.start(queue:queue)
    }
    private func upstreamHeader(_ id: UUID, buffer: Data) {
        guard let pair = pairs[id], let upstream = pair.producer else { return }
        upstream.receive(minimumIncompleteLength:1,maximumLength:65_536) { [weak self] data,_,complete,error in
            guard let self, let pair = self.pairs[id] else { return }
            var received = buffer; if let data { received.append(data) }
            do {
                if let (header,body) = try Self.responseHeader(received,contentType:self.contentType) {
                    pair.client.send(content:header+body,contentContext:complete ? .finalMessage : .defaultMessage,isComplete:complete,completion:.contentProcessed { error in
                        if error==nil,self.pairs[id] === pair {self.noteSuccessfulMediaBody(body,id:id,pair:pair,header:header)}
                        if error != nil { self.close(id,reason:"receiver_error") }
                        else if complete { self.close(id,reason:"complete") }
                        else { self.pipe(id) }
                    })
                } else if error != nil || complete { self.close(id) }
                else { self.upstreamHeader(id,buffer:received) }
            } catch { self.close(id) }
        }
    }
    private func pipe(_ id: UUID) {
        guard let pair = pairs[id], let upstream = pair.producer else { return }
        pair.streaming = true
        guard !paused else { return }
        pair.waiting = true
        let readBegan=Date()
        // Increase the ceiling only. Keep the one-byte minimum so a sparse
        // producer never waits to fill a batch. One send remains in flight.
        let limit = largeVideo && deliveredBytes>=2_097_152 ? 262_144:65_536
        upstream.receive(minimumIncompleteLength:1,maximumLength:limit) { [weak self] data,_,complete,error in
            guard let self, let pair = self.pairs[id] else { return }
            self.upstreamWait += Date().timeIntervalSince(readBegan)
            pair.waiting = false; pair.lastData = Date(); pair.sending = true
            if error != nil { self.close(id); return }
            let sendBegan=Date()
            pair.client.send(content:data,contentContext:complete ? .finalMessage : .defaultMessage,isComplete:complete,completion:.contentProcessed { error in
                self.downstreamWait += Date().timeIntervalSince(sendBegan)
                self.observeReceiverError(error)
                pair.sending = false
                if error == nil {
                    if let data,!data.isEmpty {self.mediaWrites += 1}
                    self.deliveredBytes += data?.count ?? 0
                    if let data,self.pairs[id] === pair {self.noteSuccessfulMediaBody(data,id:id,pair:pair)}
                }
                if error != nil || complete { self.close(id,reason:error==nil ? "complete":"receiver_error") } else { self.pipe(id) }
            })
        }
    }
}


