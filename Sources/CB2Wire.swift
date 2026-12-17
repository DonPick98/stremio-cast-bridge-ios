// Private Cast v2 preview. The release build keeps the original receiver.
// No API token, media query, legacy control channel or logging in this file.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CoreFoundation
import CryptoKit
import Security

enum CB2Failure: Error {
    case unavailable, rejected, invalid, expired, changed, busy, uncertain, closed(String)
}

enum CB2Wire {
    static let namespace = "urn:x-cast:app.castbridge.playback"
    static let maxBytes = 12288
    static let maxInt = 9_007_199_254_740_991
    static let keys = Set(["v","type","request","ok","lease","serial","delivery","generation","choice",
                           "challenge","routes","captions","proof","source","status","code","op","id","next","ready",
                           "accepted","level","discarded","closed","summary"])
    // Exact numeric projection only. Never copy a reply envelope, a string
    // supplied by the receiver, a label, owner, lease, URL, or credentials.
    static let fieldKeys: Set<String> = [
        "format","resolveMs","manifestMs","firstBothMs","textReadyMs",
        "audioReadyMs","firstPresentedMs","firstRVFCMs","advanceMs","playMs",
        "wallMs","intentionalWaitMs","autonomousWatchMs","observedStallPpm","maxFrameGapMs","lastFrameAgeMs","autonomousWallMs","disconnects",
        "restores","bufferMinMs","bufferMeanMs","bufferMaxMs","bufferSamples",
        "missingSamples","maxSampleGapMs","stalls","stallMs","longestStallMs",
        "loads","unplannedReloads","seeks","requests","bytes",
        "retries","dropped","totalFrames","presented","rvfcAccepted",
        "qualityAccepted","minDecodedWidth","minDecodedHeight"
    ]
    private static let commands = Set(["bind","restore","select","discard","text","off","load","play","pause",
                                       "seek","volume","status","stop"])

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
    static func nonce() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let rc = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let p = raw.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, raw.count, p)
        }
        guard rc == errSecSuccess else { throw CB2Failure.unavailable }
        return hex(bytes)
    }
    static func opaque(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func data(_ object: [String:Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw CB2Failure.invalid }
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        guard bytes.count <= maxBytes else { throw CB2Failure.invalid }
        return bytes
    }
    // Same typed, length-prefixed UTF-8 fields as bridge-wire.mjs. In
    // particular, bool is not the integer 0/1 despite NSNumber bridging.
    private static func field(_ value: Any) throws -> String {
        let type: String, raw: String
        if let s = value as? String {
            guard s.utf8.count <= 11776, !s.utf8.contains(where: { $0 < 32 || $0 == 127 }) else {
                throw CB2Failure.invalid
            }
            type = "s"; raw = s
        } else if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                type = "b"; raw = n.boolValue ? "1" : "0"
            } else {
                guard !["f","d"].contains(String(cString:n.objCType)),
                      let i = Int(n.stringValue), (0...maxInt).contains(i) else { throw CB2Failure.invalid }
                type = "i"; raw = String(i)
            }
        } else { throw CB2Failure.invalid }
        return type + String(raw.utf8.count) + ":" + raw
    }
    static func transcript(type: String, request: String, owner: CB2Owner, choice: String,
                           lease: String, serial: Int, body: [String:Any]) throws -> Data {
        guard commands.contains(type), [request,owner.delivery,choice,lease].allSatisfy(opaque),
              (1...maxInt).contains(owner.generation), (1...maxInt).contains(serial),
              body.count <= 15 else { throw CB2Failure.invalid }
        var values: [Any] = [namespace,2,type,request,owner.delivery,owner.generation,choice,lease,serial]
        for name in body.keys.sorted() {
            guard name.range(of:"^[a-z][A-Za-z0-9]{0,31}$",options:.regularExpression) != nil,
                  let value = body[name] else { throw CB2Failure.invalid }
            values.append(name); values.append(value)
        }
        return Data(try values.map(field).joined().utf8)
    }
    static func signed(type: String, request: String, owner: CB2Owner, choice: String,
                       lease: String, serial: Int, body: [String:Any]) throws -> Data {
        let bytes = try transcript(type:type, request:request, owner:owner, choice:choice,
                                   lease:lease, serial:serial, body:body)
        let signature = try owner.signingKey().signature(for:bytes).rawRepresentation
        return try data(["v":2,"type":type,"request":request,"delivery":owner.delivery,
                         "generation":owner.generation,"choice":choice,"lease":lease,
                         "serial":serial,"body":body,"sig":hex(signature)])
    }

    // Reject duplicate object members, aliases, escaped keys, floats and
    // exponents before decoding. Replies contain only protocol literals, not
    // diagnostics, arbitrary strings or content. Routes is the only array.
    private struct Shape {
        let b: [UInt8]
        var i = 0
        var top = Set<String>()
        mutating func spaces() { while i < b.count && [9,10,13,32].contains(b[i]) { i += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            spaces()
            guard i < b.count, b[i] == byte else { return false }
            i += 1; return true
        }
        mutating func atom() throws -> String {
            guard take(34) else { throw CB2Failure.invalid }
            let start = i
            while i < b.count, b[i] != 34 {
                let x = b[i]
                guard (48...57).contains(x) || (65...90).contains(x) || (97...122).contains(x)
                        || x == 45 || x == 95, i - start < 128 else { throw CB2Failure.invalid }
                i += 1
            }
            guard i > start, i < b.count else { throw CB2Failure.invalid }
            let value = String(decoding:b[start..<i],as:UTF8.self); i += 1
            return value
        }
        mutating func object(_ nested: Bool, report: Bool = false) throws {
            guard take(123) else { throw CB2Failure.invalid }
            var names = Set<String>()
            repeat {
                let name = try atom()
                guard names.insert(name).inserted, take(58),
                      (report ? CB2Wire.fieldKeys : (nested ? CB2Status.r8Keys : CB2Wire.keys)).contains(name) else { throw CB2Failure.invalid }
                spaces()
                guard i < b.count else { throw CB2Failure.invalid }
                if !nested && name == "status" { try object(true) }
                else if !nested && name == "summary" { try object(true,report:true) }
                else if !nested && name == "routes" {
                    guard take(91) else { throw CB2Failure.invalid }
                    var routes = Set<String>()
                    repeat {
                        let route = try atom()
                        guard ["dash","direct","remux"].contains(route), routes.insert(route).inserted
                            else { throw CB2Failure.invalid }
                    } while take(44)
                    guard take(93) else { throw CB2Failure.invalid }
                } else if !report && b[i] == 34 { _ = try atom() }
                else {
                    let start = i
                    while i < b.count && ![9,10,13,32,44,125].contains(b[i]) { i += 1 }
                    let word = String(decoding:b[start..<i],as:UTF8.self)
                    if nested && !report && name == "durationPending" {
                        guard word == "true" else { throw CB2Failure.invalid }
                    } else if word != "null" && (report || !["true","false"].contains(word)) {
                        guard let n = Int(word), (0...CB2Wire.maxInt).contains(n), String(n) == word
                            else { throw CB2Failure.invalid }
                    }
                }
            } while take(44)
            guard take(125), !nested || (report ? names == CB2Wire.fieldKeys :
                  (names == CB2Status.keys || names == CB2Status.r8Keys)) else { throw CB2Failure.invalid }
            if !nested { top = names }
        }
        mutating func validate() throws {
            try object(false); spaces()
            guard i == b.count else { throw CB2Failure.invalid }
        }
    }

    struct Reply: Decodable {
        let v: Int, type: String, request: String, ok: Bool
        let challenge, captions, proof, source: String?
        let routes: [String]?
        let delivery, choice, lease: String?
        let generation, serial: Int?
        let status: CB2Status?
        let summary: [String:Int?]?
        let accepted, discarded, closed: Bool?
        let level: Int?
        let op, id: String?
        let next: Int?
        let ready: Bool?
        func acknowledgment() throws -> Data {
            guard ok, let op, let id, let next, let ready else { throw CB2Failure.invalid }
            return try CB2Wire.data(["ok":true,"op":op,"id":id,"next":next,"ready":ready])
        }
    }
    static func decode(_ message: String) throws -> Reply {
        guard message.utf8.count <= maxBytes else { throw CB2Failure.invalid }
        var shape = Shape(b:Array(message.utf8)); try shape.validate()
        let r = try JSONDecoder().decode(Reply.self,from:Data(message.utf8))
        guard r.v == 2, r.type == "reply", opaque(r.request) else { throw CB2Failure.invalid }
        let common = Set(["v","type","request","ok"])
        let command = common.union(["delivery","generation","choice","lease","serial"])
        let hello = common.union(["challenge","routes","captions","proof"])
        let pair = common.union(["delivery","generation","choice","lease","status"])
        let retired = common.union(["delivery","generation","closed"])
        let variants: [Set<String>] = [
            hello,hello.union(["source"]),pair,retired,command,command.union(["op","id","next","ready"]),
            command.union(["discarded"]),command.union(["status"]),command.union(["summary"]),
            command.union(["accepted"]),command.union(["level"]),command.union(["ready"])
        ]
        let failures = [common.union(["code"]),command.union(["code"])]
        guard (r.ok ? variants : failures).contains(shape.top) else { throw CB2Failure.invalid }
        return r
    }
}

struct CB2Status: Decodable {
    static let keys = Set(["state","confirmed","positionMs","durationMs","observation","clock","choice",
                           "text","pending","volume","route","audio","commandError"])
    static let r8Keys = keys.union(["durationPending"])
    let state, clock, choice, text: String
    let route, audio, commandError: String?
    let confirmed, pending: Bool
    let durationPending: Bool?
    let positionMs, durationMs, volume: Int?
    let observation: Int
    // A media command can fail while the old picture remains readable.
    // Do not mistake a failed seek for loss of authority to query or stop.
    var validObservation: Bool {
        guard confirmed, route != nil, audio != nil,
              text == "ready" || text == "off", let p = positionMs, (0..<172_800_000).contains(p)
        else { return false }
        if durationPending == true {
            guard route == "dash", durationMs == nil else { return false }
        } else {
            guard durationPending == nil, let d=durationMs, d>p,d<=172_800_000 else { return false }
        }
        return (state == "playing" && observation > 0 && ["presented","quality"].contains(clock)) ||
               (state == "paused" && clock == "paused")
    }
    var proven: Bool { validObservation && commandError == nil }
    // A definite refusal has not moved the old picture. It is not seek
    // success, but does not deprive that same DASH owner of play/pause.
    var controlsProven: Bool { proven || (route=="dash" && commandError=="notMoved" && validObservation) }
}

// One ephemeral key per delivery. Scope is a digest of the *selected*
// app/device/session tuple; the values themselves are never persisted.
// The lifetime is bounded. No locator, token, movie title or document here.
struct CB2Owner: Codable {
    let scope, delivery, audio, source, revision: String
    let generation, expires: Int
    var choice: String
    var loadIssued: Bool
    let secret: Data
    func signingKey() throws -> P256.Signing.PrivateKey { try .init(rawRepresentation:secret) }
    func matches(_ scope: String) -> Bool {
        self.scope == scope && [delivery,audio,source,revision,choice].allSatisfy(CB2Wire.opaque) &&
        generation > 0 && generation <= CB2Wire.maxInt && expires > Int(Date().timeIntervalSince1970)
    }
}

@MainActor enum CB2Vault {
    private static func query(_ scope: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"app.castbridge.playback.private.v2",
         kSecAttrAccount as String:scope,kSecAttrSynchronizable as String:false]
    }
    static func read(_ scope: String) throws -> CB2Owner? {
        var q = query(scope); q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let rc = SecItemCopyMatching(q as CFDictionary,&item)
        if rc == errSecItemNotFound { return nil }
        guard rc == errSecSuccess, let d = item as? Data,
              let owner = try? JSONDecoder().decode(CB2Owner.self,from:d) else { throw CB2Failure.unavailable }
        guard owner.matches(scope) else { try clear(scope); return nil }
        return owner
    }
    static func write(_ o: CB2Owner) throws {
        guard o.matches(o.scope) else { throw CB2Failure.expired }
        let q = query(o.scope)
        let fields: [String:Any] = [kSecValueData as String:try JSONEncoder().encode(o),
            kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let inserted = SecItemAdd(q.merging(fields) { _,r in r } as CFDictionary,nil)
        if inserted == errSecSuccess { return }
        guard inserted == errSecDuplicateItem, let existing = try read(o.scope), existing.delivery == o.delivery,
              existing.secret == o.secret, !existing.loadIssued || o.loadIssued,
              SecItemUpdate(q as CFDictionary,fields as CFDictionary) == errSecSuccess else {
            throw CB2Failure.unavailable
        }
    }
#if CAST_R8_INPLACE
    // Separate durable advisory entry, no URL, account, device, owner,
    // session, signing material or copy of the playback record.
    private static var r8HintQuery:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"app.castbridge.playback.private.v2.r8-resume-hint",
         kSecAttrAccount as String:"expiry",kSecAttrSynchronizable as String:false]
    }
    private static func storedR8Hint() throws -> Int? {
        var query=r8HintQuery;query[kSecReturnData as String]=true
        var item:CFTypeRef?
        let rc=SecItemCopyMatching(query as CFDictionary,&item)
        if rc==errSecItemNotFound { return nil }
        guard rc==errSecSuccess, let d=item as? Data, d.count<=20,
              let s=String(data:d,encoding:.utf8), let expires=Int(s), expires>0
        else { throw CB2Failure.unavailable }
        return expires
    }
    private static func validR8Hint(_ expires:Int,_ now:Int) -> Bool {
        let (remaining,overflow)=expires.subtractingReportingOverflow(now)
        return !overflow && remaining>0 && remaining<=86_400
    }
    static func r8ResumeHint() throws -> Int? {
        guard let expires=try storedR8Hint(),
              validR8Hint(expires,Int(Date().timeIntervalSince1970)) else { return nil }
        return expires
    }
    static func r8ResumeHintIsAbsent() throws -> Bool {
        try storedR8Hint()==nil
    }
    static func r8ResumeHintAllowsNewPlayback() throws -> Bool {
        guard let expires = try storedR8Hint() else { return true }
        return expires <= Int(Date().timeIntervalSince1970)
    }
    static func reserveR8Hint(expires:Int) throws {
        let now=Int(Date().timeIntervalSince1970)
        guard validR8Hint(expires,now) else { throw CB2Failure.expired }
        if let old=try storedR8Hint() {
            guard old<=now else { throw CB2Failure.busy }
            try clearR8Hint(expires:old)
        }
        let fields:[String:Any]=[kSecValueData as String:Data(String(expires).utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        guard SecItemAdd(r8HintQuery.merging(fields){_,r in r} as CFDictionary,nil)==errSecSuccess
        else { throw CB2Failure.unavailable }
    }
    static func clearR8Hint(expires:Int) throws {
        guard try storedR8Hint()==expires else { return }
        let rc=SecItemDelete(r8HintQuery as CFDictionary)
        guard rc==errSecSuccess || rc==errSecItemNotFound else { throw CB2Failure.unavailable }
    }
#endif
    static func clear(_ scope: String) throws {
        let rc = SecItemDelete(query(scope) as CFDictionary)
        guard rc == errSecSuccess || rc == errSecItemNotFound else { throw CB2Failure.unavailable }
    }
}
#endif
