import Foundation
#if CAST_R8_INPLACE
import CoreFoundation
#endif

enum PlaybackPreferences {
    static let appSettingKeys = ["cast.background.extended","cast.series.autoplay","cast.series.autoplayDelay","cast.series.matchSource","cast.series.specials","cast.series.webFallback","cast.series.autoReturn","cast.series.sourceAttempts","cast.preferred.audio","cast.preferred.subtitle","cast.preferred.subtitleSource"]
    static func resetAppSettings(defaults:UserDefaults = .standard) {
        for key in appSettingKeys { defaults.removeObject(forKey:key) }
    }
    static let autoplayDelays = [0,5,10,15]
    static func autoplayDelay(defaults:UserDefaults = .standard)->Int {
        guard let number=defaults.object(forKey:"cast.series.autoplayDelay") as? NSNumber else{return 0}
        let seconds=number.doubleValue
        return seconds.isFinite && autoplayDelays.contains(where:{Double($0)==seconds}) ? Int(seconds):0
    }
    static func sourceAttempts(defaults:UserDefaults = .standard)->Int {
        let n=(defaults.object(forKey:"cast.series.sourceAttempts") as? NSNumber)?.intValue ?? 3
        return (1...3).contains(n) ? n:3
    }
    static let controlSettingKeys=["cast.controls.panel","cast.background.extended","cast.activity.enabled","cast.controls.seekStep"]
    static let seekSteps:[Double]=[10,15,30,60]
    static func seekStep(defaults:UserDefaults = .standard)->Double {
        let value=defaults.object(forKey:"cast.controls.seekStep") as? NSNumber
        let seconds=value?.doubleValue ?? 30
        return seconds.isFinite && seekSteps.contains(seconds) ? seconds:30
    }
    static func resetControls(defaults:UserDefaults = .standard) {
        for key in controlSettingKeys{defaults.removeObject(forKey:key)}
    }
    static func language(_ value:String) -> String {
        let code = value.lowercased().split(separator:"-").first.map(String.init) ?? value.lowercased()
        return ["eng":"en","ita":"it","fra":"fr","fre":"fr","deu":"de","ger":"de","spa":"es","jpn":"ja","kor":"ko","por":"pt","zho":"zh","chi":"zh","rus":"ru","ukr":"uk","ara":"ar","heb":"he","hin":"hi","pol":"pl","nld":"nl","dut":"nl","tur":"tr" ][code] ?? code
    }
    static func audio(_ tracks:[RDTrack],fallback:String,defaults:UserDefaults = .standard) -> String {
        guard let wanted = defaults.string(forKey:"cast.preferred.audio"), wanted != "auto" else { return fallback }
        return tracks.first(where:{language($0.language) == wanted})?.key ?? fallback
    }
    static func remember(audio:RDTrack?,subtitle:String?,defaults:UserDefaults = .standard) {
        if let audio, language(audio.language) != "und" { defaults.set(language(audio.language),forKey:"cast.preferred.audio") }
        if let subtitle, language(subtitle) != "und" { defaults.set(subtitle == "none" ? "none" : language(subtitle),forKey:"cast.preferred.subtitle") }
    }
    static func subtitlesRequested(handoff:String?,defaults:UserDefaults = .standard) -> Bool {
        let saved=defaults.string(forKey:"cast.preferred.subtitle")
        if saved=="none" {return false}
        if saved==nil || saved=="auto" {return handoff != "off"}
        return true
    }
    static func subtitleLanguage(handoff:String?,defaults:UserDefaults = .standard) -> String {
        let saved=defaults.string(forKey:"cast.preferred.subtitle")
        if let saved, !["auto","none"].contains(saved) {return language(saved)}
        return language(handoff=="off" ? "en":handoff ?? "en")
    }
    static func partialSubtitle(_ label:String)->Bool {
        // Same word boundaries and labels as SubtitleAutoSync.usableLabel.
        // These files also build in separate host targets; parity is tested.
        let words=label.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted)
        return words.contains { ["forced","forzati","forzato","forzate","sign","signs",
                                  "cartelli","songs","commentary","commento"].contains($0) }
    }
    static func subtitleDetail(_ track:RDTrack)->String? {
        let text=String(track.label.trimmingCharacters(in:.whitespacesAndNewlines).prefix(160))
        let code=language(track.language)
        let generic=[track.language,code,"und",Locale(identifier:"en").localizedString(forLanguageCode:code) ?? "",Locale(identifier:"it").localizedString(forLanguageCode:code) ?? ""]
        return text.isEmpty || generic.contains(where:{$0.caseInsensitiveCompare(text) == .orderedSame}) ? nil:text
    }
    // A v1 handoff has a language hint, not proof of a tap. Honor a
    // remembered explicit setting first, then the hint. The automatic
    // default with neither is not a requirement, and a hint is not a waiver.
    static func explicitInitialEnglish(handoff:String?,defaults:UserDefaults = .standard) -> Bool {
        let saved=defaults.string(forKey:"cast.preferred.subtitle").map(language)
        let requested=saved.flatMap { $0=="auto" || $0.isEmpty ? nil : $0 } ?? handoff.map(language)
        return requested=="en"
    }
    static func firstEnglishLoadAllowed(required:Bool,selection:String,deferred:Bool,retainingVideoOnly:Bool,
                                        registeredText:Bool,builtInText:Bool) -> Bool {
        !required || (selection != "none" && !deferred && !retainingVideoOnly &&
                      (registeredText || builtInText))
    }
    static func subtitle(_ tracks:[RDTrack],external:Bool,handoff:String?,externalLanguage:String? = nil,fixedInitialEnglish:Bool=false,defaults:UserDefaults = .standard) -> String {
        let raw = defaults.string(forKey:"cast.preferred.subtitle")
        let saved = raw == "auto" ? nil : raw
        if !fixedInitialEnglish && (saved=="none" || (saved==nil && handoff=="off")) { return "none" }
        let wanted=fixedInitialEnglish ? "en":language(saved ?? handoff ?? "en")
        let rawSource=defaults.string(forKey:"cast.preferred.subtitleSource") ?? "internal"
        let source=["internal","external","externalOnly"].contains(rawSource) ? rawSource:"internal"
        let matchingExternal=external && wanted == language(externalLanguage ?? handoff ?? "en")
        if source != "internal",matchingExternal{return "external"}
        if source=="externalOnly"{return "none"}
        let candidates=tracks.filter{language($0.language)==wanted}
        let complete=candidates.first{!partialSubtitle($0.label)}
        if let track=complete ?? (fixedInitialEnglish ? nil:candidates.first){return track.key}
        return matchingExternal ? "external":"none"
    }
}

/// Presentation only. Showing the remote must never trigger a second LOAD.
/// A restored session can be controlled even before metadata or the SDK
/// connection is back (the controller may have a direct control channel).
struct CastDashboard {
    enum Primary: Equatable { case none, connect, play, remote }
    let primary: Primary
    let duration: Double
    let position: Double

    init(prepared: Bool, connected: Bool, loaded: Bool, playing: Bool,
         loading: Bool, choosingQuality: Bool, preparing: Bool, hasAudio: Bool,
         position: Double, duration: Double) {
        self.duration = Self.cleanTime(duration)
        let elapsed = Self.cleanTime(position)
        self.position = self.duration > 0 ? min(elapsed, self.duration) : elapsed
        if loaded || playing || loading {
            primary = .remote
        } else if !prepared || choosingQuality || preparing {
            primary = .none
        } else if !connected {
            primary = .connect
        } else {
            primary = hasAudio ? .play : .none
        }
    }

    /// The clock formatter uses integer seconds. Reject malformed receiver
    /// timestamps rather than putting an infinite value into a Slider range.
    static func cleanTime(_ value: Double) -> Double {
        value.isFinite && value >= 0 && value <= Double(Int32.max) ? value : 0
    }

    /// Compare with the current source array, not its index at sheet creation.
    /// The provider list may be reordered when a TV connects. A stale selection
    /// must never replace a new episode; tapping the active file is a no-op.
    static func alternative<Value>(requested: Value, selected: Value?, choices: [Value],
                                   revision: UUID, currentRevision: UUID,
                                   id: (Value) -> String) -> Value? {
        guard revision == currentRevision, let selected else { return nil }
        let key = id(requested)
        guard key != id(selected) else { return nil }
        return choices.first { id($0) == key }
    }
}

/// Keep tentative slider values local to the view. A drag interrupted by
/// backgrounding or a source switch cannot alter the saved Cast position.
struct CastControlDrag {
    private var revision: UUID?
    private(set) var value: Double?
    var active: Bool { revision != nil }

    mutating func begin(revision: UUID) {
        self.revision = revision
        value = nil
    }
    mutating func change(_ value: Double, limit: Double) {
        guard active, value.isFinite, limit.isFinite, limit > 0 else { return }
        self.value = min(max(0, value), limit)
    }
    mutating func finish(revision: UUID, limit: Double) -> Double? {
        defer { self = Self() }
        guard self.revision == revision, let value, limit.isFinite, limit > 0 else { return nil }
        return min(value, limit)
    }
}

enum MediaDisplayTitle {
    // Providers sometimes put a signed URL in a filename or description.
    // Match before title cleanup can turn it into ordinary-looking words.
    // Leave the original metadata untouched for matching and playback.
    private static let privateMarker = try? NSRegularExpression(pattern: #"""
        (?ix) :// | %3a%2f%2f | \bmagnet:\? | \bwww\.[\w-]+\. | (?:^|\s)//[\w.-]+\.[\w-]+
        | (?<![\p{L}\d])(?:api[_-]?key|key|token|(?:access|refresh)[_-]?token|password|secret|sig(?:nature)?|auth)\s*=\s*\S
        | \bauthorization\s*[:=]\s*\S | \bbearer\s+[\w.~+/=-]{12,}
        | \beyJ[\w-]{4,}\.[\w-]{4,}\.[\w-]{4,}
        """#)

    static func safeLabel(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 4_096, let privateMarker else { return nil }
        let text = value.contains("%") ? value.removingPercentEncoding ?? value : value
        let range = NSRange(text.startIndex..., in: text)
        return privateMarker.firstMatch(in: text, range: range) == nil ? value : nil
    }

    static func clean(_ value:String) -> String {
        guard let value = safeLabel(value) else { return "Video da Stremio" }
        var text = value.replacingOccurrences(of:#"\.(mkv|mp4|m4v|avi|webm|mov|ts)$"#,with:"",options:[.regularExpression,.caseInsensitive])
        text = text.replacingOccurrences(of:#"^\[[^\]]+\]\s*"#,with:"",options:.regularExpression)
        let episode = try? NSRegularExpression(pattern:#"(?i)\bS(\d{1,2})E(\d{1,3})\b"#)
        let range = NSRange(text.startIndex...,in:text)
        var suffix = ""
        if let match = episode?.firstMatch(in:text,range:range), let whole = Range(match.range,in:text),
           let season = Range(match.range(at:1),in:text), let number = Range(match.range(at:2),in:text) {
            suffix = " · S\(Int(text[season]) ?? 1) E\(Int(text[number]) ?? 1)"
            text = String(text[..<whole.lowerBound])
        }
        text = text.replacingOccurrences(of:#"(?i)[. _-](2160p|1080p|720p|480p|WEB[. _-]?DL|WEBRip|BluRay|BDRemux|BRRip|HDR10|HEVC|x26[45]|H[.]?26[45])\b.*$"#,with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:"[._]+",with:" ",options:.regularExpression).trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"-")))
        text = text.replacingOccurrences(of:"\\s+",with:" ",options:.regularExpression)
        return text.isEmpty ? "Video da Stremio" : text+suffix
    }
}



struct SeriesEpisode: Decodable, Identifiable, Equatable {
    let id:String
    let title:String
    let season:Int?
    let episode:Int?
    let released:String?
    // Stremio Core Video accepts `name` as an alias and defaults a missing
    // title to empty; one untitled video must not reject the entire catalogue.
    // MIT attribution: ThirdPartyNotices/Stremio-Core.txt.
    enum CodingKeys:String,CodingKey {case id,title,name,season,episode,released}
    init(from decoder:Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        id=try c.decode(String.self,forKey:.id)
        title=try c.decodeIfPresent(String.self,forKey:.title) ?? c.decodeIfPresent(String.self,forKey:.name) ?? ""
        season=try c.decodeIfPresent(Int.self,forKey:.season)
        episode=try c.decodeIfPresent(Int.self,forKey:.episode)
        released=try c.decodeIfPresent(String.self,forKey:.released)
    }
    var label:String { "S\(season ?? 0) E\(episode ?? 0)"+(title.isEmpty ? "":" · \(title)") }
    func aired(at now:Date = Date()) -> Bool {
        guard let released else { return false }
        let iso=ISO8601DateFormatter()
        iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let date=iso.date(from:released) ?? ISO8601DateFormatter().date(from:released)
        return date.map{$0 <= now} ?? false
    }
}
enum SeriesNavigation {
    static func seriesID(_ videoID:String) -> String? {
        let parts=videoID.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count==3,parts[0].range(of:#"^tt[0-9]+$"#,options:.regularExpression) != nil,
              let season=Int(parts[1]),season>=0,let episode=Int(parts[2]),episode>=0 else{return nil}
        return String(parts[0])
    }
    static func ordered(_ videos:[SeriesEpisode],series:String,includeSpecials:Bool) -> [SeriesEpisode] {
        var seen=Set<String>()
        return videos.filter {
            guard seriesID($0.id)==series,let season=$0.season,let episode=$0.episode,
                  season>=0,episode>=0,(includeSpecials || season>0),
                  $0.id=="\(series):\(season):\(episode)" else{return false}
            return seen.insert($0.id).inserted
        }.sorted {
            // Stremio Core VideoSortedVecAdapter places season zero last.
            if ($0.season==0) != ($1.season==0) {return $0.season != 0}
            return ($0.season!,$0.episode!) < ($1.season!,$1.episode!)
        }
    }
    static func target(_ videos:[SeriesEpisode],current:String,id:String)->SeriesEpisode? {
        guard id != current,let series=seriesID(current),seriesID(id)==series else{return nil}
        return videos.first{$0.id==id}
    }
    static func adjacent(_ videos:[SeriesEpisode],current:String,direction:Int) -> SeriesEpisode? {
        guard [-1,1].contains(direction),let index=videos.firstIndex(where:{$0.id==current}),
              videos.indices.contains(index+direction) else{return nil}
        return videos[index+direction]
    }
    /// Mirror Stremio's next_video boundary: normal seasons never autoplay
    /// into season-zero extras. Manual navigation remains available.
    static func autoplayNext(_ videos:[SeriesEpisode],current:String,at now:Date=Date()) -> SeriesEpisode? {
        guard let index=videos.firstIndex(where:{$0.id==current}),
              let next=adjacent(videos,current:current,direction:1),next.aired(at:now),
              next.season != 0 || videos[index].season == 0 else{return nil}
        return next
    }
    static func stremioURL(videoID:String,web:Bool) -> URL? {
        guard let series=seriesID(videoID) else{return nil}
        let base=web ? "https://web.stremio.com/#/detail/series/" : "stremio:///detail/series/"
        return URL(string:base+series+"/"+videoID)
    }
}

struct AutoplayRetryPlan {
    static func permits(status:Int)->Bool { ![401,403,429,451].contains(status) }
    private let ids:[String]
    private var cursor=0
    var attempt:Int {cursor}
    var limit:Int {ids.count}
    init(_ candidates:[String],limit:Int=3) {
        var seen=Set<String>()
        ids=Array(candidates.filter{!$0.isEmpty && seen.insert($0).inserted}.prefix(max(1,min(3,limit))))
    }
    mutating func next()->String? {
        guard ids.indices.contains(cursor) else{return nil}
        defer{cursor+=1};return ids[cursor]
    }
}


/// Only build first-party Stremio destinations, never an arbitrary return URL.
enum StremioReturnLink {
    static func url(type:String?,id:String?,web:Bool)->URL {
        let root=web ? "https://web.stremio.com/":"stremio:///"
        guard let type,let id,id.count<=100 else{return URL(string:root)!}
        let path:String
        if type=="series",let series=SeriesNavigation.seriesID(id) {
            path="series/"+series+"/"+id
        } else if type=="movie",id.range(of:"^tt[0-9]+$",options:.regularExpression) != nil {
            path="movie/"+id
        } else {return URL(string:root)!}
        return URL(string:(web ? "https://web.stremio.com/#/detail/":"stremio:///detail/")+path)!
    }
}

/// Monotonic deadline: wall-clock changes and delayed wakes cannot extend the wait.
/// Controller owns cancellation and consumes the pending request before launching.
struct EpisodeAutoplayWait {
    let sourceID:String
    let targetID:String
    let deadline:TimeInterval
    init(sourceID:String,targetID:String,delay:Int,now:TimeInterval) {
        self.sourceID=sourceID;self.targetID=targetID
        deadline=now+Double(PlaybackPreferences.autoplayDelays.contains(delay) ? delay:0)
    }
    func remaining(at now:TimeInterval)->Int {
        guard now.isFinite,deadline.isFinite else{return 0}
        return Int(ceil(max(0,min(15,deadline-now))))
    }
    func matches(current:String,next:String?,enabled:Bool)->Bool {
        enabled && current==sourceID && next==targetID
    }
}


#if CAST_R8_INPLACE
// A portable preferences snapshot, not an app/container or credential backup.
enum CastPreferencesArchive {
    enum Invalid:Error { case format }
    static let maxBytes=4096
    private enum Rule {
        case bool, values(Set<String>), seconds(Set<Int>)
        func check(_ input:Any)->Any? {
            switch self {
            case .bool:
                guard let n=input as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else { return nil }
                return n.boolValue
            case .seconds(let allowed):
                guard let n=input as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let value=allowed.first(where:{ Double($0)==n.doubleValue }) else { return nil }
                return value
            case .values(let allowed):
                guard let value=input as? String,allowed.contains(value) else { return nil }
                return value
            }
        }
    }
    private static let languages:Set<String> = ["auto","en","it","fr","de","es","ja","ko","pt","zh","ru"]
    private static let rules:[String:Rule] = [
        "cast.series.autoplay":.bool, "cast.series.autoplayDelay":.seconds([0,5,10,15]),
        "cast.series.specials":.bool, "cast.series.webFallback":.bool,
        "cast.series.autoReturn":.bool,
        "cast.controls.seekStep":.seconds([10,15,30,60]),
        "cast.preferred.audio":.values(languages),
        "cast.preferred.subtitle":.values(languages.union(["none"])),
        "cast.preferred.subtitleSource":.values(["internal","external","externalOnly"])
    ]
    static func pack(_ defaults:UserDefaults = .standard)throws -> Data {
        var items=[String:Any]()
        for (key,rule) in rules {
            if let value=defaults.object(forKey:key),let safe=rule.check(value) { items[key]=safe }
        }
        let bytes=try JSONSerialization.data(withJSONObject:["format":"castbridge-settings.1","settings":items],options:[.sortedKeys])
        guard bytes.count<=maxBytes else { throw Invalid.format }
        return bytes
    }
    private static func unpack(_ data:Data)throws -> [String:Any] {
        guard !data.isEmpty, data.count<=maxBytes,
              let root=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              Set(root.keys)==["format","settings"],root["format"] as? String=="castbridge-settings.1",
              let items=root["settings"] as? [String:Any],items.count<=rules.count
        else { throw Invalid.format }
        var values=[String:Any]()
        for (key,value) in items {
            guard let item=rules[key]?.check(value) else { throw Invalid.format }
            values[key]=item
        }
        return values
    }
    static func count(_ data:Data)throws -> Int { try unpack(data).count }
    static func restore(_ data:Data,defaults:UserDefaults = .standard)throws {
        let values=try unpack(data)
        for (key,value) in values { defaults.set(value,forKey:key) }
    }
}
#endif
