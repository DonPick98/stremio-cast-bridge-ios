#!/usr/bin/env python3
"""Offline Stremio handoff regression. Run python3 Tests/verify-cast-handoff.py.

Compile the exact Swift controller/link functions with an in-memory transport
and lifecycle spies. No network, app storage, credentials, or Cast SDK.
On Linux set SWIFT_FRONTEND to the local swift-frontend binary.
"""
from pathlib import Path
import os
import subprocess as sp

root = Path(__file__).resolve().parents[1]
def read(path):
    return (root / path).read_text()

def section(src, first, last):
    i = src.index(first)
    return src[i:src.index(last, i + len(first))]

def declaration(src, first):
    return section(src, first, '\n}') + '\n}\n'

controller = read('CastRemote/CastController.swift')
bridge = read('CastRemote/BridgeClient.swift')
view = read('CastRemote/ContentView.swift')

# The spies do not implement teardown or read app state. Confirm that the
# controller really invalidates a probe at the owners of those transitions.
for selector in ['func stopPlayback()', 'private func resetPlayback(', 'private func systemCommand(', 'private func abandonDelivery()',
                 'func selectEpisode(']:
    if 'discardHandoff()' not in section(controller, selector, '\n    }'):
        raise RuntimeError('Missing preemption at ' + selector)
for marker in ['.accessibilityIdentifier("incoming-sources")', '.accessibilityIdentifier("incoming-cancel")',
               '.accessibilityIdentifier("incoming-issue")', '.accessibilityIdentifier("incoming-dismiss")',
               'cast.chooseIncoming(offer.id, row: stream.rowID)', 'cast.cancelIncomingChoice(offer.id)',
               '.accessibilityFocused($incomingFocus)', 'if dashboard.primary == .remote { receiverControls }',
               'if let variant = stream.handoffVariant']:
    if marker not in view:
        raise RuntimeError('Missing handoff action: ' + marker)
entry = section(controller, '    struct IncomingChoice: Identifiable', '    private func rankedSources(')
if any(marker in entry for marker in ('client?.pause(', 'client?.stop(', 'lockScreen.clear(', 'CastDirectControl.clear(')):
    raise RuntimeError('An incoming link may not issue direct media commands')

prelude = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum SourceVideoCompatibility {
  struct Hint {}
  static func hint(_ text:String) -> Hint? { nil }
}
enum SourceFileSize {static func label(bytes:Int64?,description:String)->String? {nil}}
enum PlaybackDiagnostics {enum Event {case source}; static func record(_ e:Event,_ s:[String:String]){}}
@MainActor struct AddonConfigStore {
  static var exists = true, writes = 0
  static func parse(_ text:String,provider:String)throws->AddonConfiguration {
    AddonConfiguration(provider:provider,manifest:URL(string:"https://addon.invalid/manifest.json")!,realDebridKey:"local")
  }
  static func save(_ value:AddonConfiguration)throws{writes+=1; exists=true}
  static func load(provider:String)throws->AddonConfiguration? {
    guard exists else{return nil}
    return AddonConfiguration(provider:provider,manifest:URL(string:"https://addon.invalid/manifest.json")!,realDebridKey:"fixture")
  }
}

enum SubtitleHosting { static func save(endpoint:String,token:String)throws{} }
enum SubtitleError: Error {case failed}
'''
transport = r'''
@MainActor final class FixtureSession {
    var status=200,sourceStatus=200,holdMethod="",count=0
    var callback:CheckedContinuation<Void,Never>?
    var reply=Data(#"{"version":1,"status":"ready","provider":"torrentio","type":"movie","id":"tt1","selection":"file:example.mkv"}"#.utf8)
    var rows=Data(#"{"streams":[{"url":"https://test.invalid/a","behaviorHints":{"filename":"example.mkv"},"infoHash":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},{"url":"https://test.invalid/b","behaviorHints":{"filename":"example.mkv"},"infoHash":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}"#.utf8)
    func data(for request:URLRequest) async throws->(Data,URLResponse){
        count+=1
        let post = request.httpMethod=="POST", body=post ? reply : rows, result=post ? status:sourceStatus
        if request.httpMethod == holdMethod {holdMethod="";await withCheckedContinuation{callback=$0}}
        return (body,HTTPURLResponse(url:request.url!,statusCode: result,httpVersion:"HTTP/1.1",headerFields:nil)!)
    }
}
@MainActor final class BridgeClient {
    static let shared=BridgeClient()
    let session=FixtureSession(),endpoint=URL(string:"https://bridge.invalid/")!

'''
host = r'''
@MainActor final class Host {
    var episodeRequest=UUID(),episodeBusy=false,episodeTask:Task<Void,Never>?,episodes=[1],fallbackEpisode:Int?,episodeIssue:String?
    var work:Task<Void,Never>?,handoff:BridgeHandoff?,configuration:AddonConfiguration?,client:Int?=1
    var providerSources=[AddonStream](),sources=[AddonStream](),selectedSource:AddonStream?
    var prepared:Int?=1,originalURL:URL?,hasLoaded=true,lastGoodPosition=42.25,sourceResume:Int?=1,sourceRevision=UUID()
    var playing=true,wantsPlayback=true,requireEpisodeLanguage=false
    var busy=false,showSetup=false,setupMessage="",message="active",actionNotice:CastActionNotice?
    var resets=0,localStops=0,lockClears=0,captionCancels=0,picked=0
    var releaseWork=false,finishedWork=false
    func clearSubtitleChoices(){captionCancels+=1}
    func resetPlayback(){
        discardHandoff()
        resets+=1;localStops+=1;lockClears+=1
        sourceRevision=UUID();work?.cancel();work=nil;busy=false;playing=false;wantsPlayback=false
    }
    func refreshEpisodes(){}
    func rankedSources(_ items:[AddonStream])->[AddonStream]{Array(items.reversed())}
    func prepareChosenSource(_ source:AddonStream){selectedSource=source;picked+=1}
    func assertUntouched(_ original:UUID){
        precondition(resets == 0 && localStops == 0 && lockClears == 0 && captionCancels == 0)
        precondition(picked == 0 && sourceRevision == original && lastGoodPosition == 42.25 && sourceResume == 1)
        precondition(prepared == 1 && hasLoaded && playing && wantsPlayback && episodes == [1])
    }
    func startPendingMovie() -> Task<Void,Never> {
        busy=true
        let old=Task<Void,Never>{[weak self] in
            while self?.releaseWork == false && !Task.isCancelled {await Task.yield()}
            if !Task.isCancelled {self?.finishedWork=true}
        }
        work=old
        return old
    }
'''
tests = r'''
}
@MainActor func eventually(_ condition: ()->Bool) async {
    for _ in 0..<20_000 {
        if condition(){return}
        await Task.yield()
    }
    fatalError("Timed out waiting for handoff transition")
}
@MainActor func replay() async {
    let session=BridgeClient.shared.session
    let ticket=String(repeating:"Q",count:30)
    let good=URL(string:"stremiocast://open?ticket="+ticket)!
    let invalid=URL(string:"stremiocast://open?ticket=wrong")!
    let normal=session.reply,twins=session.rows
    let single=Data(#"{"streams":[{"url":"https://test.invalid/new","behaviorHints":{"filename":"example.mkv"}}]}"#.utf8)
    func release() {
        let c=session.callback
        session.callback=nil
        c?.resume()
    }
    for raw in [invalid.absoluteString,"stremiocast://other?ticket="+ticket,
                good.absoluteString+"&ticket="+ticket,"stremiocast://open?ticket="+ticket+"%20invalid"] {
        let h=Host(),revision=h.sourceRevision,before=session.count
        let old=h.startPendingMovie()
        h.open(URL(string:raw)!)
        precondition(session.count == before && h.incomingIssue == .reopen && h.checkingHandoff == nil)
        h.assertUntouched(revision)
        h.releaseWork=true;await old.value
        precondition(h.finishedWork && !old.isCancelled && h.busy)
    }
    print("PASS: malformed/duplicate tickets rejected before network or playback mutation")
    for (status,sourceStatus,invalidBody,expected) in [
        (410,200,false,CastActionNotice.expired),(429,200,false,.limited(seconds:nil)),(503,200,false,.reopen),
        (200,200,true,.reopen),(200,429,false,.limited(seconds:nil)),(200,503,false,.reopen),(200,200,false,.reopen)] {
        let h=Host(),revision=h.sourceRevision
        let old=h.startPendingMovie()
        session.status=status;session.sourceStatus=sourceStatus
        session.reply=invalidBody ? Data("bad".utf8):normal
        session.rows=Data(#"{"streams":[]}"#.utf8)
        h.open(good);await eventually { h.checkingHandoff == nil }
        h.assertUntouched(revision)
        precondition(h.message == "active" && h.actionNotice == nil && h.incomingIssue == expected)
        h.releaseWork=true;await old.value
        precondition(h.finishedWork && !old.isCancelled && h.busy)
        h.dismissIncomingIssue();precondition(h.incomingIssue == nil)
    }
    print("PASS: expired, limited, failed, malformed and empty results preserve current task, position, captions and Live Activity")
    session.status=200;session.sourceStatus=200;session.rows=single;session.reply=normal
    for stage in ["POST","GET"] {
        let h=Host(),revision=h.sourceRevision
        let old=h.startPendingMovie()
        session.holdMethod=stage;h.open(good)
        await eventually {session.callback != nil}
        h.assertUntouched(revision)
        let token=h.checkingHandoff
        h.open(invalid)
        precondition(h.checkingHandoff == token && !old.isCancelled && h.busy)
        release();await eventually { h.checkingHandoff == nil }
        precondition(h.resets == 1 && h.picked == 1 && h.handoff?.id == "tt1" && old.isCancelled)
        await old.value
        precondition(!h.finishedWork)
    }
    print("PASS: delayed bridge and source results commit once only after both validations")
    session.reply=Data(#"{"version":1,"status":"ready","provider":"torrentio","type":"movie","id":"tt1","selection":null}"#.utf8)
    let manual=Host(),activeRevision=manual.sourceRevision
    manual.open(good);await eventually {manual.checkingHandoff == nil}
    guard let offer=manual.incomingChoice,!offer.wasSelected else{fatalError("Lost manual selection")}
    manual.assertUntouched(activeRevision)
    manual.cancelIncomingChoice(offer.id)
    manual.assertUntouched(activeRevision)
    session.reply=normal
    session.rows=twins
    for cancel in [true,false] {
        let h=Host(),revision=h.sourceRevision
        h.open(good);await eventually { h.checkingHandoff == nil }
        guard let offer=h.incomingChoice,offer.rows.count==2 else{fatalError("Did not offer ambiguous sources")}
        let row=offer.rows[0]
        precondition(row.infoHash?.first=="b" && offer.wasSelected)
        precondition(row.handoffVariant == 2 && offer.rows[1].handoffVariant == 1)
        h.chooseIncoming(UUID(),row:row.rowID);h.chooseIncoming(offer.id,row:UUID())
        h.cancelIncomingChoice(UUID())
        h.assertUntouched(revision)
        if cancel {h.cancelIncomingChoice(offer.id)}
        h.chooseIncoming(offer.id,row:row.rowID)
        h.chooseIncoming(offer.id,row:offer.rows[1].rowID)
        precondition(h.incomingChoice == nil)
        if cancel {h.assertUntouched(revision)}
        else {precondition(h.picked == 1 && h.resets == 1 && h.selectedSource?.rowID == row.rowID)}
    }
    let fresh=Host()
    fresh.prepared=nil;fresh.hasLoaded=false;fresh.playing=false;fresh.wantsPlayback=false
    fresh.open(good);await eventually{fresh.checkingHandoff == nil}
    precondition(fresh.incomingChoice == nil && fresh.actionNotice == .sourceChanged)
    precondition(fresh.sources.count == 2 && fresh.picked == 0)
    print("PASS: ambiguous first open, selection by immutable row, cancellation, stale tap and double tap")
    let filler=(0..<150).map { #"{"url":"https://test.invalid/f\#($0)","behaviorHints":{"filename":"f\#($0).mkv"}}"# }
    let a=#"{"url":"https://test.invalid/a","behaviorHints":{"filename":"example.mkv"}}"#
    let b=#"{"url":"https://test.invalid/b","behaviorHints":{"filename":"example.mkv"}}"#
    var limits: [([String], Bool)] = []
    limits.append(([a] + filler + [b], true))
    limits.append((filler + [a,b], true))
    limits.append((filler + [a,a], false))
    limits.append(([a] + filler + [a], false))
    limits.append((Array(repeating:a,count:150) + [b], true))
    for (rows,ambiguous) in limits {
        session.rows=Data(("{\"streams\":["+rows.joined(separator:",")+"]}").utf8)
        let h=Host(),revision=h.sourceRevision
        h.open(good);await eventually {h.checkingHandoff == nil}
        if ambiguous {
            h.assertUntouched(revision)
            guard let page=h.incomingChoice?.rows else{fatalError("Lost rows beyond cap")}
            precondition(page.count==150 && page.contains(where:{$0.url.hasSuffix("/a")}) && page.contains(where:{$0.url.hasSuffix("/b")}))
            precondition(Set(page.compactMap{$0.handoffVariant}) == Set([1,2]))
        } else {
            precondition(h.sources.count==150 && h.picked==1 && h.selectedSource?.url.hasSuffix("/a")==true)
            precondition(!h.sources.contains(where:{$0.handoffVariant != nil}))
        }
    }
    print("PASS: late matches and collisions on both sides of the 150-row cap preserve explicit choice")
    session.rows=single
    for stage in ["POST","GET"] {
        for stop in [true,false] {
            let h=Host()
            session.holdMethod=stage
            h.open(good)
            await eventually {session.callback != nil}
            if stop { h.resetPlayback() }
            else {
                session.reply=Data(#"{"version":1,"status":"ready","provider":"torrentio","type":"movie","id":"tt2","selection":"file:example.mkv"}"#.utf8)
                h.open(good);await eventually {h.checkingHandoff == nil}
                session.reply=normal
            }
            release()
            for _ in 0..<60 {await Task.yield()}
            precondition(h.resets==1 && h.picked == (stop ? 0:1) && h.handoff?.id == (stop ? nil:"tt2"))
            precondition(h.incomingIssue == nil && h.checkingHandoff == nil)
        }
    }
    print("PASS: late responses cannot supersede Stop, reset or the latest valid movie")
    let needs=Host(),revision=needs.sourceRevision
    AddonConfigStore.exists=false
    needs.open(good);await eventually {needs.checkingHandoff == nil}
    needs.assertUntouched(revision)
    precondition(needs.showSetup && needs.incomingIssue == .setup)
    precondition(!needs.saveConfigurations(torrentio:"",comet:"fixture"))
    precondition(AddonConfigStore.writes == 0 && needs.showSetup)
    precondition(needs.saveConfigurations(torrentio:"fixture",comet:""))
    await eventually {needs.checkingHandoff == nil}
    precondition(needs.resets==1 && needs.picked==1 && !needs.showSetup && needs.incomingIssue==nil)
    needs.prepared=2;needs.hasLoaded=true;needs.playing=true;needs.wantsPlayback=true
    let before=session.count
    precondition(needs.saveConfigurations(torrentio:"fixture",comet:""))
    precondition(session.count == before && needs.checkingHandoff == nil && needs.picked==1)
    precondition(needs.playing && needs.wantsPlayback && needs.hasLoaded && needs.prepared==2)
    let prior=Host(),priorRevision=prior.sourceRevision
    let controls=URL(string:"stremiocast://controls")!
    prior.open(controls);prior.assertUntouched(priorRevision)
    precondition(prior.checkingHandoff == nil && prior.incomingIssue == nil && session.count == before)
    print("PASS: setup resumes only its waiting request; unrelated settings cannot replay a movie")
}
await replay()
'''
program = '\n'.join([
    prelude, section(bridge,'struct BridgeHandoff:', 'final class BridgeClient'),
    declaration(bridge,'struct AddonConfiguration'), declaration(bridge,'enum AddonConfigError:'),
    declaration(read('Sources/RDNativeResolver.swift'),'enum RDResolverError:'),
    declaration(controller,'enum CastActionNotice:'), transport, section(bridge,'    func ticket(', '    func episodes('),
    section(bridge,'    func sources(', '    // Rank only'), '}', host,
    entry.replace('@Published ', ''), tests
])
frontend = os.environ.get('SWIFT_FRONTEND')
command = [frontend,'-interpret'] if frontend else ['swift']
sp.run(command + ['-swift-version','5','-'], text=True, input=program, check=True)
