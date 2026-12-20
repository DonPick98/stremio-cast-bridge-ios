import Foundation

/// Local, bounded breadcrumbs. Callers pass codes and measurements, never URLs,
/// titles, server responses, credentials or raw third-party error descriptions.
@MainActor final class DiagnosticRecorder {
    enum Event:String, Codable { case app, cast, source, metadata, prepare, producer, load, tracks, seek, command, recovery, error, snapshot }
    struct Entry:Codable {
        let time:Date
        let event:Event
        let fields:[String:String]
    }
    private let retention:TimeInterval
    private let limit:Int
    private let clock:() -> Date
    private let file:URL?
    private var entries:[Entry] = []
    private var flushTask:Task<Void,Never>?
    private var dirty=false
    private let flushDelayNanoseconds:UInt64
    private(set) var persistenceWrites=0
    private var changes:[String:String] = [:]
    private static let allowed:Set<String> = ["phase","kind","mode","codec","audio","subtitle","width","height","fps","position","reported","raw","duration","paused","local","connected","generation","code","status","attempt","bytes","seconds","result","burn","copyAudio","offset","target","foreground","tracks","idle","owned","pending","version","build","domain","request","action","confirmed","battery","thermal","lowPower","power","rate","upstreamWait","downstreamWait","session","previousSession","channels","requestGeneration","frames","mediaSeconds","wallSeconds","speed","duplicate","dropped","writes","completed","total","overlayOriginal","overlayNormalized","get","getOrder","rangeStart","rangeEnd","rangeNone","rangeZero","rangeOther","initSent","fragmentsSentMax","shapeUnknown"]

    init(retention:TimeInterval = 120,limit:Int = 400,file:URL? = nil,flushDelayNanoseconds:UInt64=2_000_000_000,clock:@escaping () -> Date = Date.init) {
        self.retention = retention; self.limit = limit; self.file = file; self.clock = clock
        self.flushDelayNanoseconds=flushDelayNanoseconds
        if let file, let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 262144,
           let data = try? Data(contentsOf:file), let saved = try? JSONDecoder().decode([Entry].self,from:data) {
            entries = saved.map { Entry(time:$0.time,event:$0.event,fields:Self.safe($0.fields)) }
        }
        prune()
    }
    private static func safe(_ fields:[String:String]) -> [String:String] {
        fields.reduce(into:[:]) { result,pair in
            guard allowed.contains(pair.key) else { return }
            let value = String(pair.value.prefix(100))
            // Strict allow-list also blocks embedded URL queries and paths.
            guard !value.lowercased().contains("http"), value.range(of:"^[A-Za-z0-9_. +:-]{1,100}$",options:.regularExpression) != nil else { return }
            result[pair.key] = value
        }
    }
    private func prune() {
        let now = clock(),before=entries.count
        entries.removeAll { now.timeIntervalSince($0.time) > retention || $0.time > now.addingTimeInterval(1) }
        if entries.count > limit { entries.removeFirst(entries.count-limit) }
        if before != entries.count {dirty=true}
    }
    func record(_ event:Event,_ fields:[String:String] = [:]) {
        entries.append(Entry(time:clock(),event:event,fields:Self.safe(fields)));dirty=true; prune()
        // Keep failure/recovery evidence durable immediately. Ordinary bursts
        // share one write; lifecycle/report callers explicitly force a flush.
        if event == .error || event == .recovery || fields["result"] == "error" ||
           (event == .app && ["memory_warning","audio_interruption","audio_reset"].contains(fields["phase"] ?? "")) ||
           (event == .producer && fields["phase"] == "ffmpeg_exit" && fields["code"] != "0") {flush();return}
        guard file != nil, flushTask == nil else { return }
        let delay=flushDelayNanoseconds
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds:delay)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil; self.flush()
        }
    }
    func changed(_ key:String,event:Event,_ fields:[String:String]) {
        let safe = Self.safe(fields), signature = safe.sorted{$0.key < $1.key}.map{"\($0.key)=\($0.value)"}.joined(separator:" ")
        guard changes[key] != signature else { return }
        changes[key] = signature; record(event,safe)
    }
    func flush() {
        flushTask?.cancel();flushTask=nil
        prune()
        guard dirty,let file,let data=try? JSONEncoder().encode(entries) else{return}
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:file,options:.atomic)
            dirty=false;persistenceWrites+=1
        } catch { /* Retain dirty data for the next explicit or scheduled flush. */ }
    }
    func report() -> String {
        prune(); flush()
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "dev"
        return "Cast Bridge \(version) (\(build)) - diagnostica locale, ultimi \(max(1,Int(retention/60))) minuti\nSistema: \(ProcessInfo.processInfo.operatingSystemVersionString)\nNessun invio automatico. Link, credenziali e titoli esclusi.\n\n" + entries.map {
            formatter.string(from:$0.time) + " " + $0.event.rawValue + " " + $0.fields.sorted{$0.key < $1.key}.map{"\($0.key)=\($0.value)"}.joined(separator:" ")
        }.joined(separator:"\n")
    }
}

/// Summary outlives the short detailed log. Timing and byte counts are sampled.
struct PlaybackEnergySummary {
    private var previous:(time:TimeInterval,mode:String,thermal:Int,bufferKind:String?)?
    private var routeSeconds:[String:Double] = [:]
    private var thermalSeconds:[Int:Double] = [:]
    private var bufferingSeconds:[String:Double] = [:]
    private var byteHighWater:[UUID:Int] = [:]
    private var firstBattery:Float?
    private var lastBattery:Float?
    private var powerStates=Set<Int>()
    private(set) var active=false
    private(set) var loads=0
    private(set) var videoEncoderAttempts=0
    private(set) var recoveries=0

    mutating func begin() {
        guard !active else { return }
        self = Self()
        active = true
    }
    mutating func sample(time:TimeInterval,mode:String,thermal:Int,battery:Float,power:Int,buffering:Bool,bufferKind:String="playback") {
        guard active,time.isFinite else { return }
        if let old=previous,time>=old.time {
            let elapsed=time-old.time
            routeSeconds[old.mode,default:0] += elapsed
            thermalSeconds[old.thermal,default:0] += elapsed
            if let kind=old.bufferKind { bufferingSeconds[kind,default:0] += elapsed }
        }
        previous=(time,mode,thermal,buffering ? bufferKind:nil)
        if battery>=0 { if firstBattery == nil {firstBattery=battery}; lastBattery=battery }
        powerStates.insert(power)
    }
    mutating func addLoad() { if active { loads += 1 } }
    mutating func addEncoderAttempt() { if active { videoEncoderAttempts += 1 } }
    mutating func addRecovery() { if active { recoveries += 1 } }
    mutating func observeBytes(_ bytes:Int,generation:UUID) {
        guard active else { return }
        byteHighWater[generation]=max(byteHighWater[generation] ?? 0,bytes)
    }
    mutating func end() { active=false;previous=nil }
    var report:String? {
        guard previous != nil || loads>0 || videoEncoderAttempts>0 else { return nil }
        func seconds(_ value:Double) -> String { String(format:"%.0f",value) }
        func buffered(_ key:String) -> String {
            String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),bufferingSeconds[key] ?? 0)
        }
        func battery(_ value:Float?) -> String { value.map{String(format:"%.0f%%",Double($0)*100)} ?? "n/d" }
        let routes=routeSeconds.sorted{$0.key<$1.key}.map{"\($0.key)=\(seconds($0.value)) s"}.joined(separator:", ")
        let thermal=thermalSeconds.sorted{$0.key<$1.key}.map{"\($0.key)=\(seconds($0.value)) s"}.joined(separator:", ")
        let bytes=byteHighWater.isEmpty ? "n/d" : String(byteHighWater.values.reduce(0,+))
        return """
        Riepilogo energetico della sessione (campioni)
        Batteria \(battery(firstBattery)) → \(battery(lastBattery)) · Alimentazione \(powerStates.sorted())
        Percorsi \(routes) · Stati termici iOS \(thermal)
        Caricamenti TV \(loads) · Tentativi di codifica video \(videoEncoderAttempts) · Recuperi \(recoveries)
        Buffering segnalato dalla TV: avvio/caricamento \(buffered("load")) s · spostamento \(buffered("seek")) s · riproduzione \(buffered("playback")) s
        Byte video locali osservati \(bytes)
        """
    }
}

@MainActor enum PlaybackDiagnostics {
    static let shared = DiagnosticRecorder(file:FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?.appendingPathComponent("CastBridge/playback-diagnostics.json"))
    static func record(_ event:DiagnosticRecorder.Event,_ fields:[String:String] = [:]) { shared.record(event,fields) }
    static func number(_ value:Double) -> String { value.isFinite ? String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),value) : "unknown" }
    static func errorFields(_ error:Error,phase:String) -> [String:String] {
        let error = error as NSError
        // Never log localizedDescription, userInfo or arbitrary vendor domains.
        let known = ["NSURLErrorDomain","NSOSStatusErrorDomain","AVFoundationErrorDomain","NSCocoaErrorDomain","com.google.cast.GCKError"]
        return ["phase":phase,"domain":known.contains(error.domain) ? error.domain:"other","code":String(error.code)]
    }
}


