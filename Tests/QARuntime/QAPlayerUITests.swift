// Launch the real app through its exported URL scheme. No direct state writes.
#if !targetEnvironment(simulator)
#error("New simulator only")
#endif
import XCTest
import Foundation

@MainActor final class QAPlayerUITests:XCTestCase {
    let lab=URL(string:"http://127.0.0.1:__QA_PORT__")!
    struct Row:Decodable {
        let kind:String,at:Double,p:Double,load:Int,v:Int
    }
    private func event(_ mode:String,_ name:String) async throws {
        let fields:[String:Any]=["kind":name,"at":ProcessInfo.processInfo.systemUptime,"p":0,"load":0,"v":0]
        var q=URLRequest(url:lab.appendingPathComponent("event").appendingPathComponent(mode))
        q.httpMethod="POST"
        q.setValue("application/json",forHTTPHeaderField:"Content-Type")
        q.httpBody=try JSONSerialization.data(withJSONObject:fields)
        let (_,reply)=try await URLSession.shared.data(for:q)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode,204)
    }
    private func rows(_ mode:String) async throws->[Row] {
        let url=lab.appendingPathComponent("events").appendingPathComponent(mode)
        let r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:4)
        return try JSONDecoder().decode([Row].self,from:try await URLSession.shared.data(for:r).0)
    }
    private func find(_ app:XCUIApplication,_ id:String)->XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    private func inspect(_ app:XCUIApplication,_ mode:String,_ seconds:Double,_ match:([Row])->Bool) async throws->Bool {
        let deadline=ProcessInfo.processInfo.systemUptime+seconds
        var notedWait=false
        while ProcessInfo.processInfo.systemUptime<deadline {
            let recent=try await rows(mode)
            if !notedWait && find(app,"playback-wait").exists {notedWait=true;try await event(mode,"wait")}
            if find(app,"playback-consent").exists {
                try await event(mode,"consent");XCTFail("A route choice was required");return false
            }
            if find(app,"playback-issue").exists {
                try await event(mode,"issue")
                if mode=="exhausted" {return true}
                XCTFail("Recoverable scenario presented a blocker");return false
            }
            if match(recent){return true}
            try await Task.sleep(nanoseconds:220_000_000)
        }
        XCTFail("Scenario did not reach its expected evidence before the deadline")
        return false
    }
    private func control(_ app:XCUIApplication,_ mode:String,_ tag:String,_ kind:String) async throws->Bool {
        let button=find(app,tag)
        guard button.waitForExistence(timeout:4),button.isHittable && button.isEnabled else{XCTFail("Transport control missing");return false}
        try await event(mode,"userCommand")
        let at=ProcessInfo.processInfo.systemUptime;button.tap()
        let arrived=try await inspect(app,mode,7){rows in rows.contains{$0.kind==kind && $0.at>=at}}
        return arrived
    }
    private func exercise(_ mode:String) async throws {
        let app=XCUIApplication()
        app.launchEnvironment["CAST_QA_CASE"]=mode
        app.launchArguments=["-AppleLanguages","(it)","-AppleLocale","it_IT","-cast.updates.automatic","NO",
                             "-cast.stremio.enabled","NO","-cast.stremio.resume","NO"]
        // Prepared in a newly-created simulator. No Apple ID or other user account.
        app.launch()
        defer{app.terminate()}
        XCTAssertTrue(find(app,"cast-settings").waitForExistence(timeout:10))
        app.open(URL(string:"stremiocast://open?ticket=cbqa_synthetic_only_2026_test")!)
        let row=app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH %@", "source-row-")).firstMatch
        guard row.waitForExistence(timeout:10),row.isHittable else{
            XCTFail("URL handoff did not produce a hittable real source row");return
        }
        try await event(mode,"tapped")
        row.tap() // production auto-play, never manually rescue a pending route
        if mode=="exhausted" {
            guard try await inspect(app,mode,72,{_ in false}) else{return}
            let problem=find(app,"playback-issue")
            let details=([problem.label]+problem.staticTexts.allElementsBoundByIndex.map{$0.label}).joined(separator:" ").lowercased()
            let suggestions=["riprova","sorgente","riprovi","riprendi","nuovamente","rete","collega","controlla"]
            XCTAssertTrue(suggestions.contains(where:{details.contains($0)}),"No understandable recovery offered")
            XCTAssertFalse(details.contains("hls") || details.contains("ffmpeg") || details.contains("debrid"),"Transport leakage in the blocker")
        } else {
            let seq=(mode=="stalled" || mode=="frozen") ? 2:1
            guard try await inspect(app,mode,seq==2 ? 85:40,{rows in
                let visible=rows.filter{$0.kind=="frame" && $0.load==seq}
                if mode=="frozen" {
                    let cleared=rows.contains{$0.kind=="senderClock" && $0.load==seq && $0.p>=16.351}
                    return visible.count>=4 && cleared && rows.contains{$0.kind=="vtt" && $0.load==seq}
                }
                return visible.count>=4 && (seq==2 || rows.contains{$0.kind=="vtt" && $0.load==seq})
            }) else{return}
            guard find(app,"toggle-playback").waitForExistence(timeout:5) else{
                XCTFail("Receiver progressed but app never offered playback control");return
            }
            XCTAssertTrue(find(app,"dock-subtitles").exists || find(app,"choose-subtitles").exists)
            XCTAssertTrue(find(app,"dock-audio").exists || find(app,"choose-audio").exists)
            if mode=="controls" {
                guard try await control(app,mode,"toggle-playback","pause") else{return}
                try await Task.sleep(nanoseconds:650_000_000)
                let frozen=try await rows(mode)
                guard let paused=frozen.last(where:{$0.kind=="pause"}) else{XCTFail("No receiver pause");return}
                XCTAssertFalse(frozen.contains{$0.kind=="frame" && $0.at>paused.at+0.3 && $0.p>paused.p+0.6})
                guard try await control(app,mode,"toggle-playback","play") else{return}
                guard try await inspect(app,mode,8,{items in items.contains{$0.kind=="frame" && $0.at>paused.at && $0.p>paused.p+0.5}}) else{return}
                guard try await control(app,mode,"skip-forward","seek") else{return}
                guard try await inspect(app,mode,8,{items in
                    guard let aim=items.last(where:{$0.kind=="seek"}) else{return false}
                    return items.contains{$0.kind=="frame" && $0.at>aim.at && abs($0.p-aim.p)<3}
                }) else{return}
                let at=ProcessInfo.processInfo.systemUptime
                XCUIDevice.shared.press(.home)
                _=app.wait(for:.runningBackground,timeout:3)
                try await Task.sleep(nanoseconds:1_300_000_000)
                app.activate()
                guard try await inspect(app,mode,10,{items in
                    guard let bg=items.last(where:{$0.kind=="background" && $0.at>at}),
                          let fg=items.last(where:{$0.kind=="foreground" && $0.at>bg.at}) else{return false}
                    return items.contains{$0.kind=="frame" && $0.at>fg.at}
                }) else{return}
                XCTAssertTrue(find(app,"toggle-playback").isHittable)
            }
        }
        try await event(mode,"finished")
    }
    func testReceiverTransport() async throws {
        let app=XCUIApplication()
        let mode="probes"
        app.launchEnvironment["CAST_QA_CASE"]=mode
        app.launchArguments=["-cast.updates.automatic","NO","-cast.stremio.enabled","NO","-cast.stremio.resume","NO"]
        app.launch()
        defer{app.terminate()}
        XCTAssertTrue(find(app,"cast-settings").waitForExistence(timeout:10))
        let deadline=ProcessInfo.processInfo.systemUptime+140
        while ProcessInfo.processInfo.systemUptime<deadline {
            let recent=try await rows(mode)
            if recent.contains(where:{$0.kind=="probeComplete"}) && recent.filter({$0.kind=="probeEnd"}).count==6 {
                XCTAssertEqual(app.state,.runningForeground)
                try await event(mode,"finished")
                return
            }
            try await Task.sleep(nanoseconds:500_000_000)
        }
        XCTFail("Receiver diagnostics did not complete")
    }
    func testClassic() async throws {try await exercise("classic")}
    func testMetered() async throws {try await exercise("metered")}
    func testControls() async throws {try await exercise("controls")}
    func testRDVideoFirst() async throws {try await exercise("stalled")}
    func testHLSFreeze() async throws {try await exercise("frozen")}
    func testExhaustionVisible() async throws {try await exercise("exhausted")}
}
