import Foundation

@main struct PlaybackPreferencesTests {
    private static func testDashboard() {
        // An active, loading or restored remote outranks every other action.
        // Never offer LOAD concurrently with a change, conversion, or prompt.
        var counts: [CastDashboard.Primary: Int] = [:]
        for flags in 0..<256 {
            let prepared = flags & 1 != 0, connected = flags & 2 != 0
            let loaded = flags & 4 != 0, playing = flags & 8 != 0, loading = flags & 16 != 0
            let choosing = flags & 32 != 0, preparing = flags & 64 != 0, audio = flags & 128 != 0
            let state = CastDashboard(prepared: prepared, connected: connected, loaded: loaded,
                                      playing: playing, loading: loading, choosingQuality: choosing,
                                      preparing: preparing, hasAudio: audio, position: 99, duration: 60)
            counts[state.primary, default: 0] += 1
            precondition(state.position == 60)
            switch state.primary {
            case .remote: precondition(loaded || playing || loading)
            case .connect: precondition(!connected && prepared && !choosing && !preparing)
            case .play:
                precondition(prepared && connected && audio && !choosing && !preparing)
                precondition(!loaded && !playing && !loading)
            case .none:
                precondition(!prepared || choosing || preparing || (!audio && connected))
            }
        }
        precondition(counts == [.remote: 224, .play: 1, .connect: 2, .none: 29])
        for bad in [Double.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude] {
            precondition(CastDashboard.cleanTime(bad) == 0)
        }
        let restored = CastDashboard(prepared: false, connected: false, loaded: true,
                                     playing: false, loading: false, choosingQuality: false,
                                     preparing: false, hasAudio: false, position: 27, duration: .nan)
        precondition(restored.primary == .remote && restored.duration == 0 && restored.position == 27)

        let rev = UUID(), next = UUID()
        struct Choice: Equatable { let key: Int; let size: Int }
        let a = Choice(key: 1, size: 2), b = Choice(key: 2, size: 3), updated = Choice(key: 2, size: 4)
        func pick(_ requested: Choice, current: Choice?, available: [Choice], at currentRevision: UUID) -> Choice? {
            CastDashboard.alternative(requested: requested, selected: current, choices: available,
                                      revision: rev, currentRevision: currentRevision, id: { String($0.key) })
        }
        precondition(pick(a, current: a, available: [a, b], at: rev) == nil)
        precondition(pick(b, current: a, available: [a, b], at: next) == nil)
        precondition(pick(b, current: nil, available: [a, b], at: rev) == nil)
        precondition(pick(b, current: a, available: [a], at: rev) == nil)
        precondition(pick(b, current: a, available: [updated, a], at: rev) == updated)

        var drag = CastControlDrag()
        drag.change(12, limit: 30)
        precondition(drag.value == nil && !drag.active)
        drag.begin(revision: rev)
        precondition(drag.finish(revision: rev, limit: 30) == nil)
        drag.begin(revision: rev)
        for i in 1...1000 { drag.change(Double(i), limit: 300) }
        precondition(drag.value == 300)
        precondition(drag.finish(revision: rev, limit: 299) == 299)
        precondition(!drag.active && drag.value == nil)
        precondition(drag.finish(revision: rev, limit: 299) == nil)
        drag.begin(revision: rev)
        drag.change(45, limit: 100)
        precondition(drag.finish(revision: next, limit: 100) == nil && !drag.active)
        drag.begin(revision: rev)
        drag.change(.infinity, limit: 1)
        precondition(drag.value == nil)
        drag.change(-1, limit: 1)
        precondition(drag.finish(revision: rev, limit: 1) == 0)
        drag.begin(revision: rev)
        drag.change(0.7, limit: 1)
        precondition(drag.finish(revision: rev, limit: 0) == nil)
        print("Cast dashboard passed: 256 presentation states, source identity/revisions, clocks, drag lifecycle")
    }

    static func main() {
        testDashboard()
        let suite = "cast.preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set("preserve",forKey:"cast.personal.configuration")
        defaults.set(321.0,forKey:"cast.position.example")
        for key in PlaybackPreferences.appSettingKeys { defaults.set("changed",forKey:key) }
        PlaybackPreferences.resetAppSettings(defaults:defaults)
        precondition(PlaybackPreferences.appSettingKeys.allSatisfy { defaults.object(forKey:$0)==nil })
        precondition(defaults.string(forKey:"cast.personal.configuration")=="preserve")
        precondition(defaults.double(forKey:"cast.position.example")==321)
        precondition(PlaybackPreferences.sourceAttempts(defaults:defaults)==3)
        for invalid in [-3,0,4,999] {
            defaults.set(invalid,forKey:"cast.series.sourceAttempts")
            precondition(PlaybackPreferences.sourceAttempts(defaults:defaults)==3)
        }
        for valid in 1...3 {
            defaults.set(valid,forKey:"cast.series.sourceAttempts")
            precondition(PlaybackPreferences.sourceAttempts(defaults:defaults)==valid)
        }
        precondition(PlaybackPreferences.autoplayDelay(defaults:defaults)==0)
        for delay in PlaybackPreferences.autoplayDelays {
            defaults.set(delay,forKey:"cast.series.autoplayDelay")
            precondition(PlaybackPreferences.autoplayDelay(defaults:defaults)==delay)
        }
        for invalid in [-1.0,1.0,5.5,16.0,1_000_000.0] {
            defaults.set(invalid,forKey:"cast.series.autoplayDelay")
            precondition(PlaybackPreferences.autoplayDelay(defaults:defaults)==0)
        }
        let wait=EpisodeAutoplayWait(sourceID:"tt1:1:1",targetID:"tt1:1:3",delay:10,now:100)
        precondition(wait.remaining(at:100)==10 && wait.remaining(at:100.1)==10)
        precondition(wait.remaining(at:109.1)==1 && wait.remaining(at:110)==0)
        precondition(wait.remaining(at:160)==0,"A delayed wake must not restart the wait")
        precondition(wait.remaining(at:.nan)==0)
        precondition(wait.matches(current:"tt1:1:1",next:"tt1:1:3",enabled:true))
        precondition(!wait.matches(current:"tt1:1:2",next:"tt1:1:3",enabled:true))
        precondition(!wait.matches(current:"tt1:1:1",next:"tt1:1:4",enabled:true))
        precondition(!wait.matches(current:"tt1:1:1",next:nil,enabled:true))
        precondition(!wait.matches(current:"tt1:1:1",next:"tt1:1:3",enabled:false))
        PlaybackPreferences.resetAppSettings(defaults:defaults)
        precondition(PlaybackPreferences.autoplayDelay(defaults:defaults)==0)
        var plan=AutoplayRetryPlan(["", "a", "a", "b", "c", "d"])
        precondition(plan.limit==3 && plan.attempt==0)
        precondition(plan.next()=="a" && plan.next()=="b" && plan.next()=="c")
        precondition(plan.attempt==3 && plan.next()==nil && plan.next()==nil)
        var short=AutoplayRetryPlan(["a","b"],limit:1)
        precondition(short.next()=="a" && short.next()==nil)
        var empty=AutoplayRetryPlan([])
        precondition(empty.limit==0 && empty.next()==nil)
        for status in [401,403,429,451] {precondition(!AutoplayRetryPlan.permits(status:status))}
        for status in [404,500,502,503] {precondition(AutoplayRetryPlan.permits(status:status))}
        let tracks = [RDTrack(key:"a",language:"eng",label:"English",codec:"aac"),RDTrack(key:"b",language:"ita",label:"Italiano",codec:"ac3")]
        precondition(PlaybackPreferences.audio(tracks,fallback:"a",defaults:defaults) == "a")
        PlaybackPreferences.remember(audio:tracks[1],subtitle:"it",defaults:defaults)
        let changed = [RDTrack(key:"new",language:"it-IT",label:"Italiano",codec:"eac3")]
        precondition(PlaybackPreferences.audio(changed,fallback:"other",defaults:defaults) == "new")
        precondition(PlaybackPreferences.subtitleSource(defaults:defaults)=="external")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults)=="external")
        defaults.set("internal",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults) == "new")
        precondition(PlaybackPreferences.subtitle([],external:true,handoff:"ita",defaults:defaults) == "external")
        precondition(PlaybackPreferences.subtitle(tracks,external:true,handoff:"eng",defaults:defaults) == "b")
        precondition(PlaybackPreferences.subtitle([],external:true,handoff:"eng",defaults:defaults) == "none")
        precondition(PlaybackPreferences.subtitle(changed,external:false,handoff:"ita",defaults:defaults) == "new")
        PlaybackPreferences.remember(audio:nil,subtitle:"none",defaults:defaults)
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults) == "none")
        defaults.set("auto",forKey:"cast.preferred.audio")
        defaults.set("auto",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.audio(tracks,fallback:"b",defaults:defaults)=="b")
        precondition(PlaybackPreferences.subtitle(tracks,external:true,handoff:"eng",defaults:defaults)=="a")
        precondition(PlaybackPreferences.subtitleLanguage(handoff:"ita",defaults:defaults)=="it")
        precondition(PlaybackPreferences.subtitleLanguage(handoff:"off",defaults:defaults)=="en")
        precondition(!PlaybackPreferences.subtitlesRequested(handoff:"off",defaults:defaults))
        precondition(PlaybackPreferences.subtitlesRequested(handoff:"eng",defaults:defaults))
        defaults.set("none",forKey:"cast.preferred.subtitle")
        precondition(!PlaybackPreferences.subtitlesRequested(handoff:"eng",defaults:defaults))
        defaults.set("it",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.subtitlesRequested(handoff:"off",defaults:defaults))
        defaults.set("fr",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.subtitle([],external:true,handoff:"eng",externalLanguage:"fra",defaults:defaults)=="external")
        precondition(PlaybackPreferences.subtitle([],external:true,handoff:"eng",externalLanguage:"it",defaults:defaults)=="none")
        defaults.set("none",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.subtitle([],external:true,handoff:"eng",externalLanguage:"fr",defaults:defaults)=="none")
        defaults.set("it",forKey:"cast.preferred.subtitle")
        defaults.set("external",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"eng",externalLanguage:"ita",defaults:defaults)=="external")
        precondition(PlaybackPreferences.subtitle(changed,external:false,handoff:"ita",defaults:defaults)=="new")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",externalLanguage:"fr",defaults:defaults)=="new")
        defaults.set("externalOnly",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle(changed,external:false,handoff:"ita",defaults:defaults)=="none")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",externalLanguage:"fr",defaults:defaults)=="none")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",externalLanguage:"it",defaults:defaults)=="external")
        defaults.set("none",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults)=="none")
        defaults.set("auto",forKey:"cast.preferred.subtitle")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"off",defaults:defaults)=="none")
        defaults.set("it",forKey:"cast.preferred.subtitle")
        defaults.set("internal",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults)=="new")
        let full=RDTrack(key:"vlc_5",language:"it",label:"Italiano · SDH",codec:"subt")
        let other=RDTrack(key:"vlc_4",language:"en",label:"English",codec:"subt")
        for label in ["Forced","FORZATI","forzato","forzate","sign","signs","Cartelli","Songs","Commentary","Commento"] {
            let partial=RDTrack(key:"vlc_3",language:"ita",label:"Italiano [\(label)]",codec:"subt")
            let choices=[partial,other,full]
            precondition(PlaybackPreferences.subtitle(choices,external:true,handoff:"ita",defaults:defaults)==full.key)
            precondition(PlaybackPreferences.subtitle([full,partial],external:false,handoff:"it",defaults:defaults)==full.key)
            precondition(PlaybackPreferences.subtitle([partial,other],external:false,handoff:"it",defaults:defaults)==partial.key)
            precondition(choices.first?.key==partial.key)
        }
        defaults.set("externalOnly",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle([full],external:true,handoff:"it",defaults:defaults)=="external")
        precondition(PlaybackPreferences.subtitle([full],external:false,handoff:"it",defaults:defaults)=="none")
        defaults.set("invalid",forKey:"cast.preferred.subtitleSource")
        precondition(PlaybackPreferences.subtitle(changed,external:true,handoff:"ita",defaults:defaults)=="new")
        defaults.removeObject(forKey:"cast.preferred.subtitleSource")
        precondition(MediaDisplayTitle.clean("[Provider] Example.Movie.2025.1080p.WEB-DL.AC3.mkv") == "Example Movie 2025")
        precondition(MediaDisplayTitle.clean("Example.Series.S02E03.1080p.mkv") == "Example Series · S2 E3")
        precondition(MediaDisplayTitle.clean("...") == "Video da Stremio")
        for label in ["HTTPS://example.invalid/a.mkv", "Title\nhttps://example.invalid/watch",
                      "https%3A%2F%2Fexample.invalid%2Fa", "magnet:?xt=demo", "//example.invalid/a",
                      "File.mkv?access_token=demo", "apiKey%3Ddemo", "X-Amz-Signature=demo",
                      "Authorization: Basic demo", "Bearer example-demo-123", "eyJdemo.abcd.efgh"] {
            precondition(MediaDisplayTitle.safeLabel(label) == nil)
            precondition(MediaDisplayTitle.clean(label) == "Video da Stremio")
        }
        for label in ["The Key", "The Last Token: Roma", "Password", "Bearer of Dreams", "Mr. Robot",
                      "100% Wolf", "Add-on +\n4K · 2,8 GB", "The Secret – 夢"] {
            precondition(MediaDisplayTitle.safeLabel(label) == label)
        }
        precondition(MediaDisplayTitle.safeLabel(nil) == nil)
        precondition(MediaDisplayTitle.safeLabel(String(repeating: "a", count: 4_097)) == nil)
        defaults.set(15,forKey:"cast.controls.seekStep")
        defaults.set(false,forKey:"cast.activity.enabled")
        precondition(PlaybackPreferences.seekStep(defaults:defaults)==15)
        defaults.set(-1,forKey:"cast.controls.seekStep")
        precondition(PlaybackPreferences.seekStep(defaults:defaults)==30)
        defaults.set(999,forKey:"cast.controls.seekStep")
        precondition(PlaybackPreferences.seekStep(defaults:defaults)==30)
        defaults.set(60,forKey:"cast.controls.seekStep")
        precondition(PlaybackPreferences.seekStep(defaults:defaults)==60)
        let savedSubtitle=defaults.string(forKey:"cast.preferred.subtitle")
        PlaybackPreferences.resetControls(defaults:defaults)
        precondition(PlaybackPreferences.seekStep(defaults:defaults)==30 && defaults.object(forKey:"cast.activity.enabled")==nil)
        precondition(defaults.string(forKey:"cast.preferred.subtitle")==savedSubtitle)
        precondition(defaults.string(forKey:"cast.personal.configuration")=="preserve" && defaults.double(forKey:"cast.position.example")==321)
        print("Playback preferences passed: language aliases, new track IDs, embedded captions first, external fallback, persistent off, clean titles")
    }
}


