#!/usr/bin/env python3
"""Offline gate for the actual Cast Bridge presentation policy.

Run: python3 Tests/verify-cast-feedback.py
Uses Swift in memory. On Linux one may set SWIFT_FRONTEND=/path/to/swift-frontend.
This is not a substitute for the iOS simulator/VoiceOver or a Cast receiver.
"""
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
view = (ROOT / 'CastRemote/ContentView.swift').read_text()
controller = (ROOT / 'CastRemote/CastController.swift').read_text()


def section(text, start, end):
    first = text.index(start)
    return text[first:text.index(end, first + len(start))]


def declaration(path, marker):
    text = (ROOT / path).read_text()
    return section(text, marker, '\n}') + '\n}\n'


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


# Assert wiring separately from policy. No fixtures or diagnostic strings
# should be needed to decide whether there is an actionable failure.
player = section(view, 'struct ContentView: View', 'private struct SourcePickerSnapshot')
dashboard = section(player, 'var body: some View', 'private var episodeFirst:')
player_status = section(player, 'private var feedback:', '@ViewBuilder private var primaryAction:')
details = section(view, 'private struct PlaybackDiagnosticsView:', 'private struct TrackOptionsView:')
tracks = section(view, 'private struct TrackOptionsView:', 'private struct SubtitleSyncControls:')
picker = section(view, 'private struct TrackSelectionSheet:', 'private struct PlaybackDiagnosticsView:')
for name in ['cast.message', 'cast.processingDetail', 'cast.deliveryLabel', 'cast.remoteActionLabel',
             'cast.remoteOptionHint', 'DeliveryOptions()', 'cast.copyDiagnostics()']:
    require(name not in player and name not in tracks and name in details, 'Unscoped diagnostic: ' + name)
for name in ['StremioSyncPrompt()', 'optionsCard(', 'cast.useRemoteConversion()', 'cast.allowLocalConversion()']:
    require(name not in dashboard, 'Unexpected ordinary player choice: ' + name)
for name in ['cast.selectAudio(key)', 'cast.selectSubtitle(key)', 'sourceRevision == snapshot.sourceRevision',
             '.task(id: waitRequest)', 'Task.sleep(nanoseconds: request.kind.delay)',
             'guard !Task.isCancelled, request == waitRequest']:
    require(name in dashboard, 'Broken dashboard wiring: ' + name)
for identifier in ['choose-audio', 'choose-subtitles', 'browse-sources', 'source-compatible-only',
                   'stop-playback', 'playback-timeline', 'toggle-playback', 'cast-settings', 'cast-device',
                   'playback-options', 'playback-diagnostics', 'copy-diagnostics', 'playback-wait',
                   'playback-issue', 'track-online', 'subtitle-auto-sync', 'source-order']:
    require(view.count('.accessibilityIdentifier("' + identifier + '")') == 1, 'Lost/duplicated ID: ' + identifier)
require('audio ? "dock-audio" : "dock-subtitles"' in view and 'track-choice-"+choice.id' in picker,
        'Lost persistent track controls')
require(picker.index('ForEach(snapshot.choices)') < picker.index('ForEach(snapshot.actions.filter'),
        'Optional actions must not displace selectable tracks')
require('case .consent:' in player_status and player_status.count('qualityOptions') == 1,
        'Conversion consent must stay isolated')
require('cast.allowLocalConversion()' in player and 'cast.useOriginalSource()' in details,
        'Do not remove the remaining safe exit until the automatic route exists')
require('if cast.canRetryEmbeddedText' in player_status and 'if cast.canRetryCaptionIssue' in tracks,
        'Caption retry must keep its cost and choice gate')
require(player_status.index('Text(issue)') < player_status.index('cast.retryEmbeddedText()'),
        'Retry must not precede the full-read disclosure')
require('dynamicType.isAccessibilitySize' in player and 'AnyLayout(VStackLayout' in player,
        'Large text must keep the vertical layout')
require('source-row-\\(stream.rowID.uuidString)' in view and 'Video compatibile' in view,
        'Missing opaque source identity or compatibility tag')
for name in ['private func resetPlayback(', 'private func finishOwnedPlayback()', 'private func abandonDelivery()',
             'func selectEpisode(', 'private func startPlayback(', 'private func beginSources(']:
    require('actionNotice = nil' in section(controller, name, '\n    }'), 'Stale user action after ' + name)
require('DisclosureGroup("Sincronizzazione e strumenti")' in picker, 'Fallback options leaked into the track list')
for marker in ['actionNotice = .sourceError(error, opening: true)', 'actionNotice = .sourceError(error)',
               'actionNotice = .seek', 'actionNotice = .resume', 'actionNotice = .audio',
               'actionNotice = .sameNetwork', 'actionNotice = .tracks']:
    require(marker in controller, 'Missing terminal action: ' + marker)
print('PASS: player, diagnostic sheet, retry consent and accessibility wiring.', flush=True)

# Run actual Swift decisions, not a second version of their implementation.
# Only UIKit/GoogleCast observation and controller I/O are omitted.
wiring = section(player, 'private var feedback:', '@ViewBuilder private var status:')
observer = section(controller, '@Published private(set) var actionNotice:', '@Published private(set) var deviceMuted')
caption = section(controller, 'var hasCaptionAction:', '@Published private(set) var subtitleDelay')
program = '\n'.join([
    'import Foundation',
    declaration('CastRemote/BridgeClient.swift', 'enum BridgeError:'),
    declaration('Sources/RDNativeResolver.swift', 'enum RDResolverError:'),
    declaration('CastRemote/CastController.swift', 'enum CastActionNotice:'),
    declaration('Sources/PlaybackState.swift', 'enum BufferingConnectionNotice:'),
    declaration('Sources/PlaybackState.swift', 'struct BufferingConnectionAssessment'),
    declaration('Sources/PlaybackPreferences.swift', 'struct CastDashboard'),
    declaration('CastRemote/ContentView.swift', 'private enum DashboardFeedback:'),
    declaration('CastRemote/ContentView.swift', 'private extension CastActionNotice'),
    'private final class Stub {',
    'var sourceRevision = UUID(), isSeries = false, fallbackEpisode: Int?, episodeIssue: String?',
    'var busy = false, loading = false, remotePreparing = false, episodeBusy = false, awaitingQualityChoice = false',
    'var incomingIssue: CastActionNotice?, checkingHandoff: UUID?',
    'var wantsPlayback = true, hasLoaded = false, subtitleDownloadBusy = false, selectedSubtitle = "it"',
    'var subtitlePlaybackWarning: String?, subtitleIssue: String?, bufferingConnectionNotice: BufferingConnectionNotice?',
    observer.replace('@Published private(set) ', ''), caption, '}',
    'private struct Screen { enum Phase { case active, background }; var updatePhase = Phase.active; let cast = Stub()',
    wiring.replace('private var ', 'var '), '}',
    r'''
private typealias Feedback = DashboardFeedback
private var screen = Screen()
private let cast = screen.cast
private let nilNotice: CastActionNotice? = nil
private let faults: [CastActionNotice?] = [
    nilNotice, .playback, .seek, .resume, .audio, .limited(seconds: 9), .setup, .tracks, .source
]
private var checked = 0
for mask in 0..<256 {
    func flag(_ bit: Int) -> Bool { mask & (1 << bit) != 0 }
    let prepared = flag(0), connected = flag(1), loaded = flag(2), playing = flag(3)
    let loading = flag(4), choosing = flag(5), computing = flag(6), audio = flag(7)
    let dock = CastDashboard(prepared: prepared, connected: connected, loaded: loaded, playing: playing,
                            loading: loading, choosingQuality: choosing, preparing: computing, hasAudio: audio,
                            position: 13, duration: 7200)
    if loaded || playing || loading { precondition(dock.primary == .remote) }
    else if !prepared || choosing || computing { precondition(dock.primary == .none) }
    else if !connected { precondition(dock.primary == .connect) }
    else { precondition(dock.primary == (audio ? .play : .none)) }
    for fault in faults {
        cast.actionNotice = fault
        cast.loading = loading; cast.remotePreparing = computing; cast.awaitingQualityChoice = choosing
        cast.hasLoaded = loaded
        let actual = screen.feedback
        if let message = fault?.explanation {
            for forbidden in ["https:", "token=", "HTTP", "Real-Debrid", "HLS", "codec", "FFmpeg"] {
                precondition(!message.contains(forbidden))
            }
        }
        if loading || computing { precondition(actual == .wait(.video)) }
        else if choosing { precondition(actual == .consent) }
        else if let fault { precondition(actual == .action(fault)) }
        else { precondition(actual == .quiet) }
        checked += 1
    }
}
print("PASS: \(checked) combinations of player controls, progress, consent and terminal actions.")

// Every transition below uses the real @Published property's didSet and
// the same feedback + wait identity as the SwiftUI content.
cast.loading = false; cast.remotePreparing = false; cast.awaitingQualityChoice = false
cast.playbackIssue = "a localised detail not inspected by the player"
precondition(screen.feedback == .action(.playback))
cast.playbackIssue = nil
precondition(screen.feedback == .quiet)
cast.checkingHandoff = UUID()
private let link = screen.waitRequest!
precondition(link.kind == .handoff && link.kind.delay == 1_500_000_000)
cast.checkingHandoff = UUID()
precondition(link != screen.waitRequest)
cast.checkingHandoff = nil
cast.incomingIssue = .expired
precondition(screen.feedback == .incoming(.expired) && screen.waitRequest == nil)
cast.awaitingQualityChoice = true
precondition(screen.feedback == .consent)
cast.awaitingQualityChoice = false
cast.incomingIssue = nil
precondition(screen.feedback == .quiet)
cast.busy = true
private let first = screen.waitRequest!
precondition(first.kind == .video && first.kind.delay == 1_500_000_000)
cast.busy = false; cast.remotePreparing = true
precondition(first == screen.waitRequest)
cast.remotePreparing = false; cast.loading = true
precondition(first == screen.waitRequest)
cast.sourceRevision = UUID()
precondition(first != screen.waitRequest)
screen.updatePhase = .background
precondition(screen.waitRequest == nil)
screen.updatePhase = .active
cast.loading = false
precondition(screen.waitRequest == nil && screen.feedback == .quiet)
cast.subtitleDownloadBusy = true
precondition(screen.waitRequest?.kind == .subtitles && screen.waitRequest?.kind.delay == 2_500_000_000)
cast.episodeBusy = true
precondition(screen.waitRequest?.kind == .episode)
cast.episodeBusy = false; cast.subtitleDownloadBusy = false
cast.subtitlePlaybackWarning = "automatic fallback"
precondition(screen.feedback == .quiet)
cast.subtitleIssue = "an actual error"
precondition(screen.feedback == .captions)
cast.playbackIssue = "a second failure"
precondition(screen.feedback == .action(.playback))
cast.playbackIssue = nil; cast.subtitleIssue = nil; cast.selectedSubtitle = "none"
precondition(screen.feedback == .captions)
cast.wantsPlayback = false; cast.hasLoaded = false
precondition(screen.feedback == .quiet)
cast.isSeries = true; cast.episodeIssue = "episode metadata"
precondition(screen.feedback == .quiet)
cast.fallbackEpisode = 1
precondition(screen.feedback == .episode)
cast.actionNotice = .tracks
precondition(screen.feedback == .action(.tracks))
cast.actionNotice = nil; cast.fallbackEpisode = nil
var network = BufferingConnectionAssessment()
let stream = UUID()
for (seconds, offline, state) in [(0.0, false, Feedback.quiet), (2.99, true, .quiet),
                                   (3, true, .connection(.phoneOffline)), (4, false, .quiet),
                                   (8, false, .buffering)] {
    cast.bufferingConnectionNotice = network.update(active: true, stream: stream, now: seconds, local: true,
                                                    phoneOffline: offline, receiverFaultAt: nil)
    precondition(screen.feedback == state)
}
cast.bufferingConnectionNotice = network.update(active: false, stream: stream, now: 9, local: true,
                                                phoneOffline: true, receiverFaultAt: nil)
precondition(screen.feedback == .quiet)
precondition(CastActionNotice.sourceError(BridgeError.expired, opening: true) == .expired)
precondition(CastActionNotice.sourceError(BridgeError.handoffHTTP(429)) == .limited(seconds: nil))
precondition(CastActionNotice.sourceError(BridgeError.invalidLink, opening: true) == .reopen)
precondition(CastActionNotice.sourceError(URLError(.notConnectedToInternet)) == .network)
precondition(CastActionNotice.sourceError(RDResolverError.rateLimited(90)) == .limited(seconds: 90))
precondition(CastActionNotice.sourceError(RDResolverError.apiFailure(status: 403, code: 36, stage: "x")) == .limited(seconds: nil))
precondition(CastActionNotice.sourceError(RDResolverError.invalidConfiguration) == .setup)
precondition(CastActionNotice.sourceError(RDResolverError.fileNotReady("x", 3)) == .notReady)
precondition(CastActionNotice.sourceError(RDResolverError.invalidTrack) == .source)
print("PASS: source replacement, scene changes, slow text, episode, classification and network transitions.")
'''
])
frontend = os.environ.get('SWIFT_FRONTEND')
command = [frontend, '-interpret'] if frontend else ['swift']
subprocess.run(command + ['-swift-version', '5', '-'], text=True, input=program, check=True)
