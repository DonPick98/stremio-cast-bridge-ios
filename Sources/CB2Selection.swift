// R5 private intake. No network, profile lookup, conversion, auth token,
// URL import path or general-purpose opt-out. Consume only observations that
// the authorized native collector already holds, not partial Scriptable logs.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CryptoKit

@MainActor final class CB2Selection {
    // A reference, not the row label, defines a visit. Even A→B→A and a
    // failed attempt to select B retire A before any asynchronous work.
    // The old handoff v1 names a row. A newly fetched response can have
    // lost A and retained only sibling B with the very same filename. Even
    // a valid grant for B cannot prove what was picked originally. Demand
    // an independent receipt of that prior choice, including the batch file.
    // No endpoint, local issuer or reconstruction from the current list.
    // A native owner starts a new epoch BEFORE the source gesture. It is
    // impossible to reconstruct this from an inbound link or a fresh list.
    // The account epoch and issuer are supplied independently of the movie.
    // No endpoint or signing authority is assumed to implement this protocol.
    // Owned by the signed-in account, NEVER by an offer or a payload.
    // The collector must call replace on logout, refresh or replacement,
    // even if the next revision happens to have exactly the same bytes.
    // Losing the owner is also revocation. No account data goes on the wire.
    @MainActor final class AccountEpoch {
        fileprivate(set) var slot = UUID()
        fileprivate(set) var revision: String?
        init(_ value: String?) { revision = value }
        func replace(_ value: String?) {
            slot = UUID()
            revision = value
        }
    }
    final class Attempt {
        let nonce = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        let accountRevision: String
        fileprivate let issuer: Data
        fileprivate let start = Date().timeIntervalSince1970
        fileprivate let mono = ProcessInfo.processInfo.systemUptime
        private weak var epoch: AccountEpoch?
        private let slot: UUID
        @MainActor fileprivate init(_ account:String,_ issuer:Data,epoch:AccountEpoch) {
            accountRevision = account; self.issuer = issuer
            self.epoch = epoch; slot = epoch.slot
        }
        @MainActor fileprivate var live:Bool {
            guard let epoch, epoch.slot == slot, epoch.revision == accountRevision else { return false }
            let time = Date().timeIntervalSince1970 - start
            let age = ProcessInfo.processInfo.systemUptime - mono
            return time >= 0 && age >= 0 && time < 300 && age < 300
        }
    }
    struct Origin {
        let source: String
        let fileIndex: Int
        let pathSHA256: String
        let issuedAt, expiresAt: Int
        let signature: Data
    }
    fileprivate final class Visit {
        let origin: Origin
        let issuer: Data
        let attempt:Attempt
        init(_ value: Origin,_ expected:Attempt) {
            origin = value; attempt = expected; issuer = expected.issuer
        }
    }
    struct Pick {
        fileprivate let visit: Visit
        let row: UUID
        let source: String
        fileprivate let release: String
        fileprivate let name: String
        fileprivate let size: Int64
        fileprivate let videoHash: String
    }
    struct Original {
        // Observations from the SAME handoff + originalFile + inspect. The
        // collector must not repurpose the 120s URL cache or a recent file.
        let row: UUID
        let release, filename: String
        let fileIndex: Int
        let pathSHA256: String
        let bytes: Int64
        let videoHash: String
        let download: URL
        let downloadID: String
        let accountRevision, objectRevision: String
    }
    // An exact link compares the already inspected master, never an
    // account/API credential or media manifest. It is not authority.
    // The old application ticket is not part of the signed revision;
    // a name, ticket, copy of the report or near match is not sufficient.
    struct ReturnReference {
        let requestID: UUID
        private let digest: Data
        @MainActor init(requestID:UUID, original:Original) throws {
            let url = original.download
            guard CB2Selection.locator(url,mpd:false), !url.path.isEmpty, url.path != "/",
                  url.baseURL == nil, !url.absoluteString.contains("\\") else { throw CB2Failure.invalid }
            self.requestID = requestID
            digest = Data(SHA256.hash(data:Data(url.absoluteString.utf8)))
        }
        func matches(_ values:[String], for id:UUID) -> Bool {
            // Compare UTF-8 bytes before URL parsing, case folding,
            // unescaping or whitespace trim; never keep the pasted string.
            guard id == requestID, values.count == 1, let raw=values.first,
                  raw.utf8.count <= 2048 else { return false }
            return Data(SHA256.hash(data:Data(raw.utf8))) == digest
        }
    }

    struct Program {
        // Original language established independently for THIS episode, and
        // the program track matched by key in both verified catalogues.
        // The signed receipt covers the selected local and server records.
        let originalLanguage: String
        let localKey, serverKey: String
        let serverTracks: [RDTrack]
    }
    struct Choice {
        fileprivate let visit: Visit
        let source, revision, audio, language: String
        let durationMs: Int
        let subtitle: CB2CaptionTransfer.Selection
    }
    enum TextRecord {
        case sidecar(Data,CB2CaptionEvidence.Manifest,Data)
        case embedded(Data,CB2CaptionEvidence.EmbeddedSelection)
    }
    struct Prepared {
        // An out-of-band, issuer-authenticated sighting of this exact
        // rendition and its initialization bytes. Only hashes go over Cast.
        let manifest: URL
        let mpdHash, vInitHash, aInitHash: String
        let vRep, aRep: String
        let issuedAt, openUntil, mediaUntil: Int
    }
    private var awaiting: Attempt?
    func arm(accountRevision:String, epoch:AccountEpoch, trustedIssuer:P256.Signing.PublicKey) throws -> Attempt {
        invalidate()
        guard CB2Wire.opaque(accountRevision), epoch.revision == accountRevision else { throw CB2Failure.invalid }
        let attempt = Attempt(accountRevision,trustedIssuer.x963Representation,epoch:epoch)
        awaiting = attempt
        return attempt
    }
    func awaitingGesture(_ attempt:Attempt) -> Bool { awaiting === attempt }

    private var active: Visit?
    private var choice: Choice?
    private var evidence: CB2CaptionEvidence?
    private var offerIssued = false
    private(set) var offerID: UUID?

    func invalidate() {
        awaiting = nil
        active = nil
        offerID = nil
        choice = nil
        evidence?.revokeEmbedded()
        evidence = nil
        offerIssued = false
    }
    func current(_ pick: Pick) -> Bool { active === pick.visit && pick.visit.attempt.live }
    func current(_ c: Choice) -> Bool { active === c.visit && choice?.visit === c.visit && c.visit.attempt.live }

    private static func fields(_ parts:[String]) -> Data {
        // Raw UTF-8 bytes, not localized descriptions, JSON or a pipe-join.
        Data(parts.map { String($0.utf8.count)+":"+$0 }.joined().utf8)
    }
    private static func hash(_ parts:[String]) -> String {
        CB2Wire.hex(SHA256.hash(data:fields(parts)))
    }
    private static func key(_ parts:[String]) -> String { String(hash(parts).prefix(32)) }
    private static func equal(_ a:String, _ b:String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    private static func valid(_ value:String, count:Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func token(_ value:String) -> Bool {
        !value.isEmpty && value.utf8.count <= 81 &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                                  (97...122).contains($0) || [45,46,95].contains($0) } &&
        value.first != "."
    }
    private static func locator(_ value:URL, mpd:Bool) -> Bool {
        guard value.user == nil, value.password == nil, value.port == nil,
              value.query == nil, value.fragment == nil, value.scheme == "https",
              let domain = value.host, value.absoluteString.utf8.count <= 2048 else { return false }
        let pattern = mpd
            ? #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)?stream\.real-debrid\.com$"#
            : #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+download\.real-debrid\.com$"#
        guard domain.range(of:pattern,options:.regularExpression) != nil else { return false }
        if !mpd { return true } // this local URL is never sent or opened here
        let a = value.absoluteString
        return a.range(of:#"^https://[a-z0-9.-]+/[a-zA-Z0-9_.~/-]+$"#,options:.regularExpression) != nil
            && a.range(of:#"/(?:\.{1,2}|api|rest|oauth|auth|token|key|credentials)(?:/|$)"#,
                       options:[.regularExpression,.caseInsensitive]) == nil
    }
    private static func tracks(_ rows:[RDTrack]) -> String {
        hash(["CB2-TRACKS",String(rows.count)] + rows.flatMap { row -> [String] in
            [row.key,row.language,row.label,row.codec,String(row.channels ?? -1)]
        })
    }

    // Generated from the strict receiver set; no locale fallback or case folding.
    static func programLanguage(_ value:String) -> String? {
        guard (2...3).contains(value.utf8.count), value.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        let table = [
        "chi":"zho",
        "de":"deu",
        "deu":"deu",
        "en":"eng",
        "eng":"eng",
        "es":"spa",
        "fr":"fra",
        "fra":"fra",
        "fre":"fra",
        "ger":"deu",
        "it":"ita",
        "ita":"ita",
        "ja":"jpn",
        "jpn":"jpn",
        "ko":"kor",
        "kor":"kor",
        "por":"por",
        "pt":"por",
        "ru":"rus",
        "rus":"rus",
        "spa":"spa",
        "zh":"zho",
        "zho":"zho"
        ]
        return table[value]
    }
    // Only the pre-filter, pre-pagination response. When the Stremio name
    // has twins a deliberate choice can select a row from this same response.
    func select(handoff h:BridgeHandoff, unfiltered response:AddonResponse,
                manualRow:UUID? = nil, expected:Attempt, origin:Origin,
                trustedIssuer:P256.Signing.PublicKey) throws -> Pick {
        // A late collector cannot retire a different, newer offer.
        guard awaiting === expected else { throw CB2Failure.changed }
        invalidate()
        guard expected.live, expected.issuer == trustedIssuer.x963Representation
        else { throw CB2Failure.changed }
        guard h.version == 1, h.status == "ready", ["movie","series"].contains(h.type),
              ["torrentio","comet"].contains(h.provider), !h.id.isEmpty, h.id.count <= 300,
              h.externalSubtitleURL == nil,
              h.subtitleLanguage == nil || Self.programLanguage(h.subtitleLanguage ?? "") == "eng"
        else { throw CB2Failure.invalid }
        let rows = response.streams
        let chosen: AddonStream
        if let manualRow {
            let hits = rows.filter { $0.rowID == manualRow }
            guard hits.count == 1, let row = hits.first,
                  h.selection == nil || h.selection == "" || h.selection == row.identity
            else { throw CB2Failure.changed }
            chosen = row
        } else {
            guard let row = h.matchedSource(in:rows) else { throw CB2Failure.changed }
            chosen = row
        }
        guard let filename = chosen.filename, !filename.isEmpty, filename.utf8.count <= 1024,
              let locator = URL(string:chosen.url), !chosen.url.isEmpty, chosen.url.utf8.count <= 8192, locator.scheme == "https",
              locator.host != nil, locator.user == nil, locator.password == nil,
              chosen.behaviorHints?.proxyHeaders?.request?.isEmpty != false,
              let size = chosen.behaviorHints?.videoSize, size > 0,
              let release = chosen.torrentHash, Self.valid(release,count:40)
        else { throw CB2Failure.unavailable }
        let hints = [chosen.infoHash,chosen.behaviorHints?.bingeGroup?.components(separatedBy:"|").last]
        let claims = hints.compactMap { $0?.lowercased() } + locator.pathComponents.map { $0.lowercased() }
        guard chosen.infoHash == nil || chosen.infoHash?.lowercased() == release,
              claims.filter({ Self.valid($0,count:40) }).allSatisfy({ $0 == release })
        else { throw CB2Failure.changed }
        let videoHash = chosen.behaviorHints?.videoHash ?? ""
        let source = Self.key(["CB2-SOURCE-1",h.provider,h.type,h.id,release,filename,
                              String(size),videoHash,Self.hash([chosen.url])])
        let now = Int(Date().timeIntervalSince1970)
        guard origin.source == source, (0...1_000_000).contains(origin.fileIndex),
              Self.valid(origin.pathSHA256,count:64), origin.issuedAt <= now,
              origin.issuedAt >= now - 300, origin.issuedAt >= Int(expected.start), origin.expiresAt > now,
              origin.expiresAt <= origin.issuedAt + 300, (8...72).contains(origin.signature.count)
        else { throw CB2Failure.changed }
        let commitment = Self.fields(["CB2-STREMIO-PICK-2",expected.nonce,expected.accountRevision,
            source,String(origin.fileIndex),
            origin.pathSHA256,String(origin.issuedAt),String(origin.expiresAt)])
        guard let original = try? P256.Signing.ECDSASignature(derRepresentation:origin.signature),
              trustedIssuer.isValidSignature(original,for:commitment) else { throw CB2Failure.rejected }
        let visit = Visit(origin,expected)
        active = visit
        return Pick(visit:visit,row:chosen.rowID,source:source,release:release,
                    name:filename,size:size,videoHash:videoHash)
    }

    // Called after existing inspection, never a request to perform one.
    // Unknown language, conflicting order, multiple matching tracks, a local
    // preference or an unlabelled first track cannot attest a program.
    func identify(_ pick:Pick, original f:Original, inspection m:RDPreparedMedia,
                  program p:Program, captionTrack:String) throws -> Choice {
        guard current(pick), choice == nil, !offerIssued, f.row == pick.row,
              pick.visit.attempt.accountRevision == f.accountRevision,
              pick.visit.origin.fileIndex == f.fileIndex, pick.visit.origin.pathSHA256 == f.pathSHA256,
              pick.visit.origin.expiresAt > Int(Date().timeIntervalSince1970),
              f.release == pick.release, Self.equal(f.filename,pick.name),
              f.bytes == pick.size, Self.equal(f.videoHash,pick.videoHash),
              CB2Wire.opaque(f.accountRevision), CB2Wire.opaque(f.objectRevision),
              Self.locator(f.download,mpd:false), Self.token(f.downloadID),
              Self.equal(m.directURL.absoluteString,f.download.absoluteString), m.downloadID == f.downloadID,
              let v = m.video, v.isHEVC, v.width >= 1920, v.height >= 1080,
              m.duration.isFinite, (0.001...43200.0).contains(m.duration),
              CB2Wire.opaque(captionTrack)
        else { throw CB2Failure.changed }
        guard let lang = Self.programLanguage(p.originalLanguage),
              let language = CastQualityPolicy.languageID(lang),
              Set(m.audio.map(\.key)).count == m.audio.count,
              Set(p.serverTracks.map(\.key)).count == p.serverTracks.count,
              let local = CastQualityPolicy.uniqueAudio(m.audio,key:p.localKey),
              let remote = CastQualityPolicy.remoteAudio(m.audio,key:p.localKey,server:p.serverTracks),
              !local.key.isEmpty, !remote.key.isEmpty, remote.key == p.serverKey,
              Self.programLanguage(local.language) == lang,
              Self.programLanguage(remote.language) == lang,
              CastQualityPolicy.languageID(local.language) == language,
              CastQualityPolicy.languageID(remote.language) == language,
              p.serverTracks.filter({ CastQualityPolicy.languageID($0.language) == language }).count == 1
        else { throw CB2Failure.unavailable }
        // Never promote obviously contradictory commentary or description.
        // The trusted native sighting, not this supplementary veto, supplies
        // the positive original program/representation link.
        let descriptive = #"comment|descript|deskrip|commento|soundtrack|isolated|karaoke|解説|副音声|コメンタリー|音声ガイド"#
        guard [local,remote].allSatisfy({
            $0.label.range(of:descriptive,options:[.regularExpression,.caseInsensitive]) == nil
        }) else { throw CB2Failure.changed }
        let ms = Int((m.duration * 1000).rounded())
        let source = pick.source
        let revision = Self.key(["CB2-REVISION-1",source,String(f.fileIndex),f.pathSHA256,f.accountRevision,f.objectRevision,f.downloadID,
             Self.hash([f.download.absoluteString]),v.codec,String(v.width),String(v.height),String(ms),
             Self.tracks(m.audio),Self.tracks(m.subtitles),Self.tracks(p.serverTracks)])
        let audio = Self.key(["CB2-PROGRAM-1",source,revision,lang,local.key,remote.key])
        let c = Choice(visit:pick.visit,source:source,revision:revision,audio:audio,
                       language:lang,durationMs:ms,subtitle:.init(source:source,revision:revision,
                        track:captionTrack,lang:"en",role:"full"))
        choice = c
        return c
    }

    // Signatures are supplied by a trusted preexisting collector, never by
    // in-band metadata or a key included with a movie. No such issuer is
    // assumed to exist for a live provider. This trial can run without one
    // only in the separate synthetic test fixture, never in the app target.
    static func declaration(_ c:Choice, material g:Prepared, textHash:String) -> Data {
        fields(["CB2-EXACT-DASH-2",c.visit.attempt.nonce,c.source,c.revision,c.audio,c.language,"original-program",
                c.subtitle.track,"en","full",textHash,String(c.durationMs),
                hash([g.manifest.absoluteString]),g.mpdHash,g.vInitHash,g.aInitHash,g.vRep,g.aRep,
                String(g.issuedAt),String(g.openUntil),String(g.mediaUntil)])
    }
    func prepare(_ c:Choice, text:CB2CaptionEvidence, material g:Prepared, signature:Data,
                 trustedIssuer:P256.Signing.PublicKey, positionMs:Int=0, paused:Bool=false) throws -> CB2Request {
        guard current(c), !offerIssued, text.selection == c.subtitle,
              c.visit.issuer == trustedIssuer.x963Representation,
              g.openUntil <= c.visit.origin.expiresAt,
              text.receipt.complete, text.receipt.track == c.subtitle.track,
              text.receipt.source == c.source, text.receipt.revision == c.revision,
              text.receipt.lang == "en", text.receipt.role == "full",
              Self.locator(g.manifest,mpd:true), Self.token(g.vRep), Self.token(g.aRep),
              g.vRep != g.aRep, g.vInitHash != g.aInitHash,
              [g.mpdHash,g.vInitHash,g.aInitHash,text.receipt.sha256].allSatisfy({ Self.valid($0,count:64) }),
              (0..<c.durationMs).contains(positionMs)
        else { throw CB2Failure.changed }
        let wall = Date().timeIntervalSince1970, mono = ProcessInfo.processInfo.systemUptime
        let now = Int(wall)
        guard g.issuedAt <= now, g.issuedAt >= now - 300, g.openUntil > now,
              g.openUntil <= g.issuedAt + 300, g.mediaUntil >= g.openUntil,
              g.mediaUntil <= g.issuedAt + 86_400, text.expiresAt > now
        else { throw CB2Failure.expired }
        let data = Self.declaration(c, material:g, textHash:text.receipt.sha256)
        guard let sig = try? P256.Signing.ECDSASignature(derRepresentation:signature),
              trustedIssuer.isValidSignature(sig,for:data) else { throw CB2Failure.rejected }
        let result = CB2Request(c:c,text:text,material:g,positionMs:positionMs,
                                paused:paused,wall:wall,mono:mono) { [weak self] in
            self?.current(c) == true
        }
        try result.validate()
        evidence = text
        offerID = result.id
        offerIssued = true
        return result
    }
}

@MainActor final class CB2Request {
    let source, revision, audio: String
    let text: CB2CaptionEvidence
    let id = UUID()
    private let wall, mono, end: TimeInterval
    private let isStillApproved: @MainActor () -> Bool
    private let mediaUntil, remainingMs: Int
    private var target: (@MainActor () -> Bool)?
    private var spent = false
    private var valid = true
    let loadBody: [String:Any]

    fileprivate init(c:CB2Selection.Choice, text:CB2CaptionEvidence, material g:CB2Selection.Prepared,
                     positionMs:Int, paused:Bool, wall:TimeInterval, mono:TimeInterval,
                     current:@escaping @MainActor () -> Bool) {
        source=c.source; revision=c.revision; audio=c.audio
        self.text=text; isStillApproved=current
        self.wall=wall; self.mono=mono
        end=Double(min(text.expiresAt,g.openUntil))
        mediaUntil=g.mediaUntil; remainingMs=c.durationMs-positionMs
        loadBody=["route":"dash","audio":c.audio,"url":g.manifest.absoluteString,
            "language":c.language,"positionMs":positionMs,"paused":paused,
            "durationMs":c.durationMs,"mpdHash":g.mpdHash,"vInitHash":g.vInitHash,"aInitHash":g.aInitHash,
            "vRep":g.vRep,"aRep":g.aRep,"textHash":text.receipt.sha256,
            "openUntil":g.openUntil,"mediaUntil":g.mediaUntil]
    }
    func bindTarget(_ check:@escaping @MainActor () -> Bool) throws {
        guard target == nil, !spent, check() else { throw CB2Failure.changed }
        target = check
        try validate()
    }
    func validate() throws {
        let t = Date().timeIntervalSince1970, u = ProcessInfo.processInfo.systemUptime
        guard valid, target?() != false, isStillApproved(), t >= wall, u >= mono, t < end,
              u - mono < end - wall, Double(text.expiresAt) > t,
              Double(mediaUntil) - t >= ceil(Double(remainingMs)/1000) + 120, !Task.isCancelled
        else { valid=false; throw CB2Failure.changed }
    }
    func begin() throws {
        guard target != nil else { throw CB2Failure.changed }
        try validate()
        guard !spent else { throw CB2Failure.busy }
        spent = true
    }
    func withdraw() { valid=false; text.revokeEmbedded() }
}
#endif
