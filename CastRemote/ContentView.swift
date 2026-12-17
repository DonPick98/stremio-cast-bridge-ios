import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CastPalette {
    static let background = Color(red: 0.045, green: 0.042, blue: 0.083)
    static let header = Color(red: 0.105, green: 0.083, blue: 0.177)
    static let surface = Color(red: 0.104, green: 0.099, blue: 0.158)
    static let highlight = Color(red: 0.205, green: 0.161, blue: 0.329)
    static let accent = Color(red: 0.755, green: 0.663, blue: 1.0)
    static let success = Color(red: 0.504, green: 0.884, blue: 0.746)
}

/// One presentation decision for the player. No network work, no retries,
/// and no comparisons against diagnostic strings or localized error text.
private enum DashboardFeedback: Equatable {
    enum Wait: Hashable {
        case video, episode, subtitles, handoff

        var delay: UInt64 { self == .subtitles ? 2_500_000_000 : 1_500_000_000 }
        var label: String {
            switch self {
            case .video: return "Caricamento…"
            case .episode: return "Preparo la puntata…"
            case .subtitles: return "Preparo i sottotitoli…"
            case .handoff: return "Apro il video da Stremio…"
            }
        }
    }

    struct WaitTicket: Equatable {
        let source: UUID
        let kind: Wait
    }
    func ticket(source: UUID, active: Bool) -> WaitTicket? {
        guard active, case .wait(let kind) = self else { return nil }
        return WaitTicket(source: source, kind: kind)
    }

    case quiet, wait(Wait), buffering, connection(BufferingConnectionNotice)
    case action(CastActionNotice), incoming(CastActionNotice), captions, consent, episode

    static func resolve(preparing: Bool, episodeBusy: Bool, waitingForChoice: Bool,
                        connection: BufferingConnectionNotice?, action: CastActionNotice?,
                        episodeIssue: Bool, captionIssue: Bool, captionBusy: Bool) -> Self {
        // The controller has already waited for persistent receiver/network
        // evidence (or eight seconds with no known cause). Don't delay again.
        if let connection, connection != .undetermined { return .connection(connection) }
        if episodeBusy { return .wait(.episode) }
        if preparing { return connection == .undetermined ? .buffering : .wait(.video) }
        if waitingForChoice { return .consent }
        if let action { return .action(action) }
        if episodeIssue { return .episode }
        if connection == .undetermined { return .buffering }
        if captionBusy { return .wait(.subtitles) }
        return captionIssue ? .captions : .quiet
    }
}

private extension CastActionNotice {
    var explanation: String {
        switch self {
        case .setup: return "Configura le sorgenti per continuare."
        case .reopen: return "Non riesco ad aprire il video. Riaprilo da Stremio."
        case .expired: return "Collegamento scaduto. Aggiorna l’elenco delle sorgenti in Stremio."
        case .network: return "Controlla la connessione e riprova."
        case .openFailed: return "Stremio non si apre. Riprova dall’app Stremio."
        case .sourceChanged: return "Non riesco a identificare la sorgente esatta. Scegline una dall’elenco."
        case .source: return "Questa sorgente non è disponibile. Prova un’altra sorgente."
        case .notReady: return "Il video non è ancora pronto. Prova un’altra sorgente o riprova più tardi."
        case .limited(let seconds):
            if let seconds { return "Troppe richieste. Attendi almeno \(seconds) s prima di riprovare." }
            return "Limite di richieste raggiunto. Riprova più tardi."
        case .connect: return "Ricollega la TV per continuare."
        case .sameNetwork: return "Collega l’iPhone alla stessa rete della TV e riprova."
        case .otherMedia: return "Sulla TV è in corso un altro video. Premi Riproduci per sostituirlo."
        case .playback: return "Il video non è riproducibile. Riprova o cambia sorgente."
        case .resume: return "Riproduzione interrotta. Puoi riprendere dal punto salvato."
        case .seek: return "La TV non ha confermato il salto. Prova un altro punto."
        case .audio: return "La TV ha mantenuto l’audio precedente. Scegli un’altra traccia."
        case .initialAudio: return "Scegli una traccia audio per questo video. La preferenza salvata non cambia."
        case .tracks: return "Questa combinazione non funziona. Cambia audio o sottotitoli."
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.scenePhase) private var updatePhase
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var sourcePicker: SourcePickerSnapshot?
    @State private var stopRevision: UUID?
    @AppStorage("cast.updates.automatic") private var autoUpdate=true
    private var allowUpdatePrompt:Bool {
        autoUpdate && updatePhase == .active && !cast.blocksAutomaticUpdate &&
        !showPreferences && !showEpisodes && !cast.showSetup && !showTrackOptions &&
        !showSubtitleAppearance && !showOnlineSubtitles && !showSubtitleSync &&
        trackPicker == nil && sourcePicker == nil && stopRevision == nil && !showDiagnostics
    }
    @State private var showTrackOptions = false
    @State private var showSubtitleAppearance = false
    @State private var showOnlineSubtitles = false
    @State private var autoStartSubtitles = false
    @State private var showSubtitleSync = false
    @State private var showDiagnostics = false
    @State private var shownWait: DashboardFeedback.WaitTicket?
    @AccessibilityFocusState private var incomingFocus: Bool
    @State private var showPreferences=false
    @State private var showEpisodes=false
    @State private var trackPicker:TrackPickerSnapshot?
    @State private var pendingTrackAction:TrackPickerAction?
    @ObservedObject private var updater=AppUpdater.shared
    @AppStorage("cast.controls.seekStep") private var storedSeekStep=30.0
    private var configuredSeekStep:Double {PlaybackPreferences.seekSteps.contains(storedSeekStep) ? storedSeekStep:30}
    @ViewBuilder private func bufferingBanner(_ notice: BufferingConnectionNotice) -> some View {
        switch notice {
        case .phoneOffline:
            Label("L’iPhone è offline. Controlla il Wi‑Fi e la connessione alla TV.", systemImage: "wifi.slash")
                .font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).castCard()
        case .receiverTransport:
            Label("Controlla la connessione di rete del Chromecast.", systemImage: "wifi.exclamationmark")
                .font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).castCard()
        case .undetermined:
            waitLabel("Attendo il video sulla TV…")
        }
    }
    private var dashboard: CastDashboard { cast.dashboard }
    private var showEmptyState: Bool {
        cast.selectedSource == nil && cast.sources.isEmpty && dashboard.primary != .remote &&
        !cast.busy && !cast.episodeBusy && cast.checkingHandoff == nil && cast.incomingChoice == nil
    }
    private var canBrowseSources: Bool {
        guard let source = cast.selectedSource, !cast.sources.isEmpty else { return false }
        if cast.prepared == nil && dashboard.primary != .remote { return true }
        return cast.sources.contains { !$0.sameChoice(as: source) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    status
                    if let offer = cast.incomingChoice {
                        incomingSources(offer)
                    } else {
                        if cast.isSeries && episodeFirst { episodeControls }
                        if let source = cast.selectedSource {
                            sourceCard(source)
                        } else if !cast.sources.isEmpty {
                            initialSources
                        } else if showEmptyState {
                            emptyState
                        }
                    }
                    if dashboard.primary == .remote { receiverControls }
                    if cast.incomingChoice == nil && cast.isSeries && !episodeFirst { episodeControls }
                }
                .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 24)
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            .id(cast.incomingChoice?.id ?? cast.sourceRevision)
            .safeAreaInset(edge: .bottom, spacing: 0) { primaryAction }
            .background {
                LinearGradient(colors: [CastPalette.header, CastPalette.background],
                               startPoint: .top, endPoint: .center).ignoresSafeArea()
            }
            .toolbar(.hidden, for: .navigationBar)
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
            // The same wait spans source checks, a route fallback and the TV
            // handshake. Source changes, foreground loss and errors cancel it.
            .task(id: waitRequest) { [request = waitRequest] in
                shownWait = nil
                guard let request else { return }
                do { try await Task.sleep(nanoseconds: request.kind.delay) } catch { return }
                guard !Task.isCancelled, request == waitRequest else { return }
                shownWait = request
            }
            .task(id:updatePhase) {
                if updatePhase == .active { await updater.checkIfNeeded() }
            }
            .overlay {
                if allowUpdatePrompt,let version=updater.automaticOffer {
                    AutomaticUpdatePrompt(version:version,cast:cast,updater:updater).id(version)
                }
            }
            .sheet(item: $sourcePicker, content: sourceBrowser)
            .sheet(isPresented:$showPreferences) { AppPreferencesView().environmentObject(cast) }
            .sheet(isPresented: $showDiagnostics) { PlaybackDiagnosticsView().environmentObject(cast) }
            .sheet(isPresented:$showEpisodes) { EpisodePickerView().environmentObject(cast) }
            .sheet(isPresented:$cast.showSetup) { AddonSetupView().environmentObject(cast) }
            .sheet(isPresented:$showTrackOptions) { TrackOptionsView().environmentObject(cast) }
            .sheet(isPresented:$showSubtitleAppearance) { SubtitleAppearanceView().environmentObject(cast) }
            .sheet(isPresented:$showOnlineSubtitles) { SubtitleBrowserView(autoStart:autoStartSubtitles).environmentObject(cast) }
            .sheet(isPresented:$showSubtitleSync) { SubtitlePhraseSyncView().environmentObject(cast) }
            .sheet(item:$trackPicker,onDismiss:finishTrackAction) { snapshot in
                TrackSelectionSheet(snapshot:snapshot,onSelect:{ key in
                    guard cast.sourceRevision == snapshot.sourceRevision else { return }
                    if snapshot.audio { cast.selectAudio(key) } else { cast.selectSubtitle(key) }
                },onAction:{ action in
                    guard cast.sourceRevision == snapshot.sourceRevision else { return }
                    pendingTrackAction=action
                }).equatable()
            }
            .onChange(of:cast.sourceRevision) { _ in
                sourcePicker = nil; stopRevision = nil
                pendingTrackAction=nil;trackPicker=nil
                showDiagnostics = false
                showTrackOptions = false; showSubtitleAppearance = false; showOnlineSubtitles = false; showSubtitleSync = false
            }
            .onChange(of: dashboard.primary) { action in
                if action != .remote { stopRevision = nil }
            }
            .onChange(of: cast.upcomingEpisode?.id) { next in
                if next != nil { sourcePicker = nil }
            }
    }
    private var episodeFirst: Bool {
        cast.selectedSource == nil || cast.upcomingEpisode != nil || cast.episodeBusy ||
        feedback == .episode || (cast.playbackIssue != nil && cast.fallbackEpisode != nil)
    }

    private var feedback: DashboardFeedback {
        // A failed new link must not impersonate a playback error on the
        // current movie. Dismissing it reveals that movie’s own feedback.
        if !cast.awaitingQualityChoice, cast.bufferingConnectionNotice == nil {
            if let issue = cast.incomingIssue { return .incoming(issue) }
            if cast.checkingHandoff != nil { return .wait(.handoff) }
        }
        return DashboardFeedback.resolve(
            preparing: cast.busy || cast.loading || cast.remotePreparing,
            episodeBusy: cast.episodeBusy, waitingForChoice: cast.awaitingQualityChoice,
            connection: cast.bufferingConnectionNotice, action: cast.actionNotice,
            episodeIssue: cast.isSeries && cast.episodeIssue != nil && cast.fallbackEpisode != nil,
            captionIssue: cast.hasCaptionAction, captionBusy: cast.subtitleDownloadBusy)
    }

    private var waitRequest: DashboardFeedback.WaitTicket? {
        feedback.ticket(source: cast.checkingHandoff ?? cast.sourceRevision, active: updatePhase == .active)
    }

    @ViewBuilder private var status: some View {
        switch feedback {
        case .quiet, .episode:
            // Episode recovery lives next to the episode, not in two banners.
            EmptyView()
        case .wait:
            if let shownWait, shownWait == waitRequest { waitLabel(shownWait.kind.label) }
        case .buffering:
            waitLabel("Attendo il video sulla TV…")
        case .connection(let notice):
            bufferingBanner(notice)
        case .incoming(let notice):
            VStack(alignment: .leading, spacing: 6) {
                Text("Nuovo video non aperto").font(.headline)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($incomingFocus)
                    .onAppear { incomingFocus = true }
                Text(notice.explanation).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("incoming-issue")
                if notice == .setup {
                    Button { cast.showSetup = true } label: { Text("Configura sorgenti").frame(minHeight: 44) }
                }
                Button { cast.dismissIncomingIssue() } label: { Text("Chiudi").frame(minHeight: 44) }
                    .accessibilityLabel("Chiudi avviso").accessibilityIdentifier("incoming-dismiss")
            }.frame(maxWidth: .infinity, alignment: .leading).castCard()
        case .action(let notice):
            VStack(alignment: .leading, spacing: 8) {
                let info = notice == .sourceChanged || notice == .otherMedia || notice == .connect
                Label(notice.explanation, systemImage: info ? "info.circle" : "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(info ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playback-issue")
                if notice == .setup {
                    Button { cast.showSetup = true } label: {
                        Text("Configura sorgenti").frame(minHeight: 44).contentShape(Rectangle())
                    }
                } else if notice == .initialAudio {
                    Button { openTracks(audio:true) } label: {
                        Text("Scegli traccia audio").frame(minHeight:44).contentShape(Rectangle())
                    }
                } else if notice == .audio || notice == .tracks {
                    Button { showTrackOptions = true } label: {
                        Text("Scegli tracce").frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).castCard()
        case .captions:
            captionAction
        case .consent:
            qualityOptions
        }
    }

    private func waitLabel(_ title: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
            .accessibilityIdentifier("playback-wait")
    }

    private var captionAction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { showTrackOptions = true } label: {
                Label(cast.firstEnglishDecision != nil ? "Sottotitoli richiesti non pronti" :
                      cast.selectedSubtitle == "none" ? "Il video continua senza sottotitoli. Scegli un’altra traccia."
                      : "Controlla i sottotitoli", systemImage: "captions.bubble")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.accessibilityHint("Mostra le tracce e le opzioni disponibili")
            if let decision=cast.firstEnglishDecision {
                let source=cast.sourceRevision
                Button {
                    cast.continueWithoutFirstEnglish(on:source,decision:decision)
                } label: {
                    Text("Disattiva sottotitoli per questo video").frame(minHeight:44).contentShape(Rectangle())
                }
            }
            // Preserve the full-file warning immediately before an explicit
            // retry. Never offer an unlabelled scan or skip the cost gate.
            if let issue = cast.subtitleIssue, cast.selectedSubtitle != "none" || cast.firstEnglishDecision != nil {
                Text(issue).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if cast.canRetryEmbeddedText {
                    Button { cast.retryEmbeddedText() } label: {
                        Text("Riprova sottotitoli dal file").frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
        }.buttonStyle(.plain).foregroundStyle(CastPalette.accent).castCard()
    }

    @ViewBuilder private var primaryAction: some View {
        switch dashboard.primary {
        case .remote:
            PlaybackDock(revision: cast.sourceRevision, seekStep: configuredSeekStep,
                         audio: cast.prepared.map(audioSummary),
                         subtitles: cast.prepared.map(subtitleSummary),
                         openTracks: openTracks)
                .id(cast.sourceRevision)
        case .play:
            StartPlaybackButton { }
        case .connect:
            HStack(spacing: 12) {
                Text("Scegli una TV per iniziare").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                receiverButton
            }.padding(.horizontal, 22).padding(.vertical, 8)
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
                .background(.regularMaterial)
        case .none:
            EmptyView()
        }
    }

    private var receiverButton: some View {
        CastButton().castHeaderControl()
            .accessibilityLabel(cast.connected ? "Dispositivo: \(cast.deviceName)" : "Connetti Chromecast")
            .accessibilityIdentifier("cast-device")
    }

    private var returnButton: some View {
        Button { cast.returnToStremio() } label: {
            Label("Torna a Stremio", systemImage: "arrow.uturn.backward")
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.accessibilityIdentifier("return-stremio")
    }

    private func sourceBrowser(_ snapshot: SourcePickerSnapshot) -> some View {
        NavigationStack {
            ScrollView {
                SourceList(sources: snapshot.sources, selected: snapshot.selected,
                           receiver: cast.sourceVideoReceiverModel) { requested in
                    guard sourcePicker?.id == snapshot.id else { return }
                    sourcePicker = nil
                    if !requested.sameChoice(as: cast.selectedSource),
                       let chosen = CastDashboard.alternative(requested: requested,
                        selected: cast.selectedSource, choices: cast.sources, revision: snapshot.revision,
                        currentRevision: cast.sourceRevision, id: { $0.rowID.uuidString }) {
                        cast.choose(chosen)
                    }
                }
                .padding(18).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            .background(CastPalette.background)
            .navigationTitle("Cambia sorgente").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { sourcePicker = nil }
                }
            }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }

    private var episodeControls:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(cast.orderedEpisodes.first(where:{$0.id==cast.currentEpisodeID})?.label ?? "Episodi").font(.headline)
            Button {showEpisodes=true} label:{Label("Scegli stagione e puntata",systemImage:"list.bullet")}
                .disabled(cast.orderedEpisodes.isEmpty || cast.episodeBusy || cast.busy || cast.loading)
            if let next=cast.upcomingEpisode {
                VStack(alignment:.leading,spacing:10) {
                    Text("Prossima puntata tra \(cast.autoplaySecondsRemaining) s").font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text(next.label).font(.footnote).foregroundStyle(.secondary)
                    ViewThatFits(in:.horizontal) {
                        HStack {Button("Avvia ora"){cast.startUpcomingEpisode()};Spacer();Button("Annulla"){cast.cancelUpcomingEpisode()}}
                        VStack(alignment:.leading,spacing:12) {Button("Avvia ora"){cast.startUpcomingEpisode()};Button("Annulla"){cast.cancelUpcomingEpisode()}}
                    }
                }.padding(.vertical,6)
            }
            HStack {
                Button {cast.moveEpisode(-1)} label:{Label("Precedente",systemImage:"backward.end")}
                    .disabled(cast.adjacentEpisode(-1)==nil || cast.episodeBusy || cast.busy || cast.loading)
                Spacer()
                Button {cast.moveEpisode(1)} label:{Label("Successivo",systemImage:"forward.end")}
                    .disabled(cast.adjacentEpisode(1)==nil || cast.episodeBusy || cast.busy || cast.loading)
            }
            if feedback == .episode, let issue = cast.episodeIssue {
                Text(issue).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Continua da Stremio") { cast.openEpisodeInStremio() }
            } else if cast.fallbackEpisode != nil, cast.playbackIssue != nil, case .action = feedback {
                Button("Continua da Stremio") { cast.openEpisodeInStremio() }
            } else if let issue = cast.episodeIssue, cast.fallbackEpisode == nil {
                if !cast.episodes.isEmpty, feedback == .quiet {
                    Text(issue).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button("Ricarica episodi") { cast.refreshEpisodes() }
            }
        }.castCard()
    }
    private var header: some View {
        // Increase the text area, not the width of the round controls.
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 6) {
                if !showEmptyState {
                    returnButton
                } else {
                    Text("Cast Bridge").font(.title2.weight(.semibold)).tracking(-0.6)
                }
                HStack(spacing: 6) {
                    Circle().fill(cast.connected ? CastPalette.success : Color.gray)
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(cast.connected ? cast.deviceName : dashboard.primary == .remote ? "Ricollego i controlli…" : "Collega una TV")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                settingsButton
                if dashboard.primary != .connect { receiverButton }
            }.fixedSize()
        }
    }

    private var settingsButton: some View {
        Menu {
            if let update=updater.available {
                if let store=updater.selected {
                    Button("Aggiorna a \(update.version) con \(store.title)") { updater.install() }.disabled(updater.busy)
                } else {
                    Button("Aggiornamento disponibile · \(update.version)") { showPreferences=true }
                }
            }
            Button("Preferenze app") { showPreferences=true }
            if cast.prepared != nil {
                Button { showTrackOptions = true } label: {
                    Label("Audio e sottotitoli", systemImage: "captions.bubble")
                }.accessibilityIdentifier("playback-options")
            }
            Button { showSubtitleAppearance = true } label: { Label("Aspetto sottotitoli",systemImage:"textformat.size") }
            Button { cast.showSetup = true } label: { Label("Configura sorgenti",systemImage:"link") }
            Button { showDiagnostics = true } label: {
                Label("Diagnostica", systemImage: "stethoscope")
            }.accessibilityIdentifier("playback-diagnostics")
            Link("Componenti open source",destination:URL(string:"https://github.com/DonPick98/stremio-cast-bridge-ios/blob/main/THIRD_PARTY_NOTICES.md")!)
        } label: {
            Image(systemName: "slider.horizontal.3")
                .resizable().scaledToFit().frame(width: 18, height: 18)
                .foregroundStyle(.white).castHeaderControl()
                .overlay(alignment: .topTrailing) {
                    if updater.available != nil {
                        Circle().fill(Color.orange).frame(width: 10, height: 10).padding(3)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .accessibilityLabel("Impostazioni")
        .accessibilityValue(updater.available == nil ? "" : "Aggiornamento disponibile")
        .accessibilityIdentifier("cast-settings")
    }

    private func incomingSources(_ offer: CastController.IncomingChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nuovo video da Stremio").font(.title2.bold())
                .accessibilityAddTraits(.isHeader).accessibilityFocused($incomingFocus)
                .accessibilityIdentifier("incoming-sources")
                .onAppear { incomingFocus = true }
            if offer.wasSelected {
                Text("Non riesco a identificare la sorgente esatta. Il video attuale non cambia finché non ne scegli una.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button { cast.cancelIncomingChoice(offer.id) } label: {
                Text("Mantieni il video attuale").frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("incoming-cancel")
            SourceList(sources: offer.rows, selected: nil, receiver: cast.sourceVideoReceiverModel) { stream in
                cast.chooseIncoming(offer.id, row: stream.rowID)
            }
        }
    }

    private var initialSources: some View {
        let revision = cast.sourceRevision
        return SourceList(sources: cast.sources, selected: nil, receiver: cast.sourceVideoReceiverModel) { stream in
            guard cast.sourceRevision == revision, cast.selectedSource == nil,
                  let selected = cast.sources.first(where: { $0.rowID == stream.rowID }) else { return }
            cast.choose(selected)
        }
    }

    /// Merely inspecting other sources must not pause the TV or tear down
    /// a working stream. Only a different, still-available choice calls choose.
    private func browseSources() {
        guard let source = cast.selectedSource, !cast.sources.isEmpty else { return }
        if cast.prepared == nil && dashboard.primary != .remote {
            // An unresolved or queued file still needs an immediate escape.
            cast.changeSource()
        } else {
            sourcePicker = SourcePickerSnapshot(revision: cast.sourceRevision, sources: cast.sources,
                                                selected: source)
        }
    }

    private func sourceCard(_ source: AddonStream) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionLabel("Sorgente")
                Spacer(minLength: 0)
                if canBrowseSources {
                    Button(action: browseSources) {
                        Label("Cambia", systemImage: "rectangle.stack")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }.accessibilityLabel("Cambia sorgente")
                        .accessibilityIdentifier("browse-sources")
                }
            }
            SourceInfo(source: source, featured: true).equatable()
            if let media = cast.prepared {
                Divider().padding(.top, 6)
                trackShortcuts(media)
            }
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [CastPalette.highlight, CastPalette.surface],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                }
        }
    }

    private func openTracks(audio: Bool) {
        guard let media = cast.prepared else { return }
        let actions: [TrackPickerAction] = cast.canTrySeparateText
            ? [.separate, .auto, .online, .sync] : [.auto, .online, .sync]
        trackPicker = TrackPickerSnapshot(cast: cast, media: media, audio: audio, actions: audio ? [] : actions)
    }

    private func trackShortcuts(_ media: RDPreparedMedia) -> some View {
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Button { openTracks(audio: true) } label: {
                quickTrackLabel("Audio", selection: audioSummary(media), icon: "waveform")
            }.accessibilityIdentifier("choose-audio")
            Button { openTracks(audio: false) } label: {
                quickTrackLabel("Sottotitoli", selection: subtitleSummary(media), icon: "captions.bubble")
            }.accessibilityIdentifier("choose-subtitles")
        }.buttonStyle(.plain)
    }

    private var receiverControls: some View {
        VStack(spacing: 4) {
            if cast.connected {
                ReceiverVolume(revision: cast.sourceRevision).id(cast.sourceRevision)
                if cast.deviceMuted {
                    Button { cast.unmuteDevice() } label: {
                        Label("Riattiva audio Chromecast", systemImage: "speaker.slash")
                            .font(.subheadline).frame(minHeight: 44)
                    }
                }
            }
            let layout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                if cast.connected && !cast.localProcessing {
                    Button { cast.openControls() } label: {
                        Label("Controlli TV", systemImage: "tv").frame(maxWidth: .infinity, minHeight: 44)
                    }.foregroundStyle(CastPalette.accent)
                }
                Button(role: .destructive) { stopRevision = cast.sourceRevision } label: {
                    Label("Interrompi", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityIdentifier("stop-playback")
                    .confirmationDialog("Interrompere la riproduzione sulla TV?",
                                        isPresented: Binding(get: { stopRevision != nil },
                                                             set: { if !$0 { stopRevision = nil } }),
                                        titleVisibility: .visible, presenting: stopRevision) { revision in
                        Button("Interrompi", role: .destructive) {
                            guard revision == cast.sourceRevision, cast.dashboard.primary == .remote else { return }
                            cast.stopPlayback()
                        }
                        Button("Annulla", role: .cancel) { }
                    }
            }.font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(CastPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func finishTrackAction() {
        let action=pendingTrackAction;pendingTrackAction=nil
        if action == .online || action == .auto { autoStartSubtitles = action == .auto; showOnlineSubtitles=true }
        else if action == .sync { showSubtitleSync=true }
        else if action == .separate { cast.trySeparateText() }
    }
    // Build 89 still needs a decision when the automatic route is exhausted.
    // These are not offered during normal playback or an automatic retry.
    private var qualityOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(cast.actionNotice != nil || cast.hasCaptionAction
                  ? "Questa versione non è disponibile" : "Come vuoi continuare?",
                  systemImage: "play.tv").font(.headline)
            if cast.connected {
                Text("Adattare il video può ridurre la definizione e modificare i colori HDR. Puoi anche cambiare sorgente o traccia.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if cast.canOfferRemote {
                    Button { cast.useRemoteConversion() } label: {
                        Label("Prova una versione per la TV", systemImage: "tv")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.disabled(!cast.canChangeDelivery)
                }
                Button { cast.allowLocalConversion() } label: {
                    Label("Adatta il video sull’iPhone", systemImage: "iphone")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.disabled(!cast.connected || cast.remotePreparing)
                Text("Solo per questo video. Usare l’iPhone può consumare più batteria.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Ricollega la TV per continuare.").font(.subheadline).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
            .foregroundStyle(CastPalette.accent).castCard()
            .accessibilityElement(children: .contain).accessibilityIdentifier("playback-consent")
    }
    private func quickTrackLabel(_ title:String,selection:String,icon:String) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label(title,systemImage:icon).font(.subheadline.weight(.medium))
            HStack(spacing:4) {
                Text(selection).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength:0)
                Image(systemName:"chevron.down").font(.caption2)
            }.font(.caption).foregroundStyle(CastPalette.accent)
        }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            .accessibilityElement(children:.combine)
    }
    private var emptyState: some View {
        VStack(spacing:16) {
            Image(systemName: "play.tv").font(.system(size: 44, weight: .light))
                .foregroundStyle(CastPalette.accent).accessibilityHidden(true)
            Text("Scegli cosa guardare").font(.title2.bold()).multilineTextAlignment(.center)
            if cast.actionNotice == nil {
                Text("Apri un video in Stremio e scegli Chromecast.").font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Button { cast.returnToStremio() } label: {
                Label("Apri Stremio", systemImage: "arrow.up.right")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(CastPalette.background)
                    .background(CastPalette.accent, in: Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("open-stremio")
        }.padding(.vertical, 16).frame(maxWidth: .infinity).castCard()
    }
    private func sectionLabel(_ title: String) -> some View { Text(title.uppercased()).font(.system(size:10,weight:.semibold)).tracking(1.3).foregroundStyle(.secondary) }
    private func audioSummary(_ media: RDPreparedMedia) -> String {
        if cast.selectedAudio.isEmpty,cast.actionNotice == .initialAudio {return "Da scegliere"}
        guard let track = media.audio.first(where:{$0.key == cast.selectedAudio}) else {
            return media.audioCodecsDescription.isEmpty ? "Audio del file" : "Audio del file · " + media.audioCodecsDescription
        }
        return trackLanguage(track)
    }
    private func subtitleSummary(_ media: RDPreparedMedia) -> String {
        if cast.selectedSubtitle == "none" { return "Disattivati" }
        if cast.selectedSubtitle == "embedded" { return cast.embeddedSubtitleLabel }
        if cast.selectedSubtitle == "external" { return cast.externalSubtitleLabel }
        return media.subtitles.first(where:{$0.key == cast.selectedSubtitle}).map(trackLanguage) ?? "Sottotitoli"
    }
}

private struct SourcePickerSnapshot: Identifiable {
    let id = UUID()
    let revision: UUID
    let sources: [AddonStream]
    let selected: AddonStream
}

private struct SourceList: View {
    let sources: [AddonStream]
    let selected: AddonStream?
    let receiver: String?
    let choose: (AddonStream) -> Void
    @State private var compatibleOnly = false

    var body: some View {
        let compatible = sources.filter { $0.videoCompatibilityHint?.mayCopy(on: receiver) == true }
        let canFilter = !compatible.isEmpty && compatible.count < sources.count
        let showingMatches = canFilter && compatibleOnly
        let visible = showingMatches ? compatible : sources
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(selected == nil ? "Scegli una sorgente" : "Sorgenti disponibili").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("\(visible.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            if canFilter {
                Toggle("Solo video compatibili (\(compatible.count))", isOn: $compatibleOnly)
                    .font(.subheadline).frame(minHeight: 44)
                    .accessibilityHint("Mostra solo i video stimati compatibili. Audio e sottotitoli esclusi.")
                    .accessibilityIdentifier("source-compatible-only")
            }
            if !compatible.isEmpty {
                Text(receiver == nil ? "Stima per Chromecast classico, solo video."
                     : "Compatibilità stimata per il video, non per le tracce.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // A network change can re-rank the list mid-tap. Keep each action
            // attached to the same provider row, never a position or a URL.
            ForEach(visible, id: \.rowID) { stream in
                let current = selected?.rowID == stream.rowID
                let sameFile = stream.sameChoice(as: selected)
                Button { choose(stream) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 7) {
                            SourceInfo(source: stream, featured: false).equatable()
                            if let variant = stream.handoffVariant {
                                Text("Variante \(variant)").font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            if current {
                                Label("Selezionata", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(CastPalette.accent).font(.caption.bold())
                            } else if sameFile {
                                Label("Stesso file", systemImage: "equal.circle")
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                            if stream.videoCompatibilityHint?.mayCopy(on: receiver) == true {
                                Label("Video compatibile", systemImage: "checkmark.circle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(CastPalette.success)
                                    .accessibilityLabel("Video probabilmente compatibile")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !sameFile {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }.multilineTextAlignment(.leading).padding(16).contentShape(Rectangle())
                        .background(CastPalette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("source-row-\(stream.rowID.uuidString)")
                    .accessibilityAddTraits(current ? .isSelected : [])
            }
        }.onChange(of: receiver) { _ in compatibleOnly = false }
    }
}

/// Keep title cleanup and size parsing out of the one-second playback tick.
/// No image fetch, metadata probe or additional media request is involved.
private struct SourceInfo: View, Equatable {
    let source: AddonStream
    let featured: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.featured == rhs.featured && lhs.source.name == rhs.source.name &&
        lhs.source.descriptionText == rhs.source.descriptionText && lhs.source.url == rhs.source.url &&
        lhs.source.behaviorHints?.filename == rhs.source.behaviorHints?.filename &&
        lhs.source.behaviorHints?.videoSize == rhs.source.behaviorHints?.videoSize
    }

    private var metadata: String {
        var parts: [String] = []
        if let video = source.videoCompatibilityHint?.video {
            parts.append("\(video.height)p")
            if !featured {
                if video.isH264 { parts.append("H.264") }
                else if video.isHEVC { parts.append("HEVC") }
            }
        } else if let height = SourcePreferences.resolution(source.filename ?? source.descriptionText) {
            parts.append("\(height)p")
        }
        let size = source.fileSizeLabel
        if size != "Dimensione non disponibile" { parts.append(size) }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        let details = metadata
        VStack(alignment: .leading, spacing: 5) {
            Text(sourceTitle(source)).font(featured ? .title2.bold() : .headline)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let provider = MediaDisplayTitle.safeLabel(source.name) {
                Text(provider.replacingOccurrences(of: "\n", with: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if !details.isEmpty {
                Text(details).font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(CastPalette.accent)
            }
        }
    }
}

private extension CastController {
    var dashboard: CastDashboard {
        CastDashboard(prepared: prepared != nil, connected: connected, loaded: hasLoaded,
                      playing: playing, loading: loading, choosingQuality: awaitingQualityChoice,
                      preparing: busy || episodeBusy || remotePreparing || upcomingEpisode != nil,
                      hasAudio: !selectedAudio.isEmpty, position: position, duration: duration)
    }
}

/// The same gate protects the main screen and playback-options sheet.
private struct StartPlaybackButton: View {
    @EnvironmentObject private var cast: CastController
    let didStart: () -> Void

    var body: some View {
        Button {
            guard cast.dashboard.primary == .play else { return }
            cast.load()
            didStart()
        } label: {
            Label(cast.actionNotice == .resume ? "Riprendi sulla TV"
                  : cast.actionNotice == .playback ? "Riprova sulla TV" : "Riproduci sulla TV",
                  systemImage: "play.fill")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(CastPalette.background)
                .background(CastPalette.accent, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityIdentifier("play-on-tv")
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

private struct PlaybackDock: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var scrub = CastControlDrag()
    let revision: UUID
    let seekStep: Double
    let audio: String?
    let subtitles: String?
    let openTracks: (Bool) -> Void

    private var current: Bool { cast.sourceRevision == revision && cast.dashboard.primary == .remote }
    private var changing: Bool { cast.loading || !cast.connected || cast.bufferingConnectionNotice != nil }

    var body: some View {
        VStack(spacing: 4) {
            timeline
            HStack(spacing: 0) {
                if let audio {
                    trackButton(audio: true, value: audio)
                    Spacer(minLength: 0)
                }
                skipButton(forward: false)
                Spacer(minLength: 0)
                Button { if current { cast.togglePlayback() } } label: {
                    Image(systemName: changing ? "playpause.fill" : cast.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .semibold)).foregroundStyle(CastPalette.background)
                        .frame(width: 56, height: 56).background(CastPalette.accent, in: Circle())
                }.accessibilityLabel(changing ? "Riproduci o metti in pausa" : cast.playing ? "Pausa" : "Riprendi")
                    .accessibilityIdentifier("toggle-playback")
                Spacer(minLength: 0)
                skipButton(forward: true)
                if let subtitles {
                    Spacer(minLength: 0)
                    trackButton(audio: false, value: subtitles)
                }
            }.foregroundStyle(.white).buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.top, 4)
        .padding(.bottom, heightClass == .compact ? 4 : 12)
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .onDisappear { cancelScrub() }
        .onChange(of: phase) { if $0 != .active { cancelScrub() } }
        .onChange(of: cast.dashboard.duration > 0) { if !$0 { cancelScrub() } }
    }

    @ViewBuilder private var timeline: some View {
        let state = cast.dashboard
        if state.duration > 0 {
            let time = min(scrub.value ?? state.position, state.duration)
            HStack(spacing: 10) {
                Text(playbackTime(time)).accessibilityHidden(true)
                Slider(value: Binding(get: { time }, set: { scrub.change($0, limit: state.duration) }),
                       in: 0...state.duration, onEditingChanged: editTime)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Posizione di riproduzione")
                    .accessibilityValue("\(playbackTime(time)) di \(playbackTime(state.duration))")
                    .accessibilityIdentifier("playback-timeline")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: skip(forward: true)
                        case .decrement: skip(forward: false)
                        @unknown default: break
                        }
                    }
                Text(playbackTime(state.duration)).accessibilityHidden(true)
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private func editTime(_ editing: Bool) {
        guard current, phase == .active else { cancelScrub(); return }
        if editing {
            scrub.begin(revision: revision)
            cast.userSeeking = true
        } else if scrub.active {
            let target = scrub.finish(revision: cast.sourceRevision, limit: cast.dashboard.duration)
            cast.userSeeking = false
            if let target { cast.seek(to: target) }
        }
    }
    private func cancelScrub() {
        guard scrub.active else { return }
        scrub = CastControlDrag()
        cast.userSeeking = false
    }

    private func skip(forward: Bool) {
        guard current else { return }
        let state = cast.dashboard
        let target = max(0, state.position + (forward ? seekStep : -seekStep))
        cast.seek(to: state.duration > 0 ? min(target, state.duration) : target)
    }

    private func skipButton(forward: Bool) -> some View {
        Button { skip(forward: forward) } label: {
            VStack(spacing: 2) {
                Image(systemName: forward ? "goforward" : "gobackward").font(.system(size: 20, weight: .medium))
                Text("\(Int(seekStep)) s").font(.caption2.monospacedDigit().weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }.frame(width: 48, height: 48)
        }.accessibilityLabel("\(forward ? "Avanti" : "Indietro") di \(Int(seekStep)) secondi")
            .accessibilityIdentifier(forward ? "skip-forward" : "skip-back")
    }

    private func trackButton(audio: Bool, value: String) -> some View {
        let selected = !audio && cast.selectedSubtitle != "none"
        return Button { if current { openTracks(audio) } } label: {
            Image(systemName: audio ? "waveform" : selected ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(selected ? CastPalette.accent : .white)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(audio ? "Audio" : "Sottotitoli").accessibilityValue(value)
            .accessibilityIdentifier(audio ? "dock-audio" : "dock-subtitles")
    }
}

private struct ReceiverVolume: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.scenePhase) private var phase
    @State private var drag = CastControlDrag()
    let revision: UUID

    private var volume: Double { cast.volume.isFinite ? min(1, max(0, cast.volume)) : 0 }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: cast.deviceMuted ? "speaker.slash.fill" : "speaker.fill").accessibilityHidden(true)
            Slider(value: Binding(get: { drag.value ?? volume }, set: { drag.change($0, limit: 1) }),
                   in: 0...1, onEditingChanged: editVolume)
                .tint(.white.opacity(0.65)).frame(minHeight: 44)
                .accessibilityLabel("Volume Chromecast")
                .accessibilityIdentifier("receiver-volume")
                .accessibilityAdjustableAction { direction in
                    guard cast.connected, cast.sourceRevision == revision else { return }
                    switch direction {
                    case .increment: cast.setVolume(min(1, volume + 0.05))
                    case .decrement: cast.setVolume(max(0, volume - 0.05))
                    @unknown default: break
                    }
                }
            Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
        }.font(.caption).foregroundStyle(.secondary)
            .onDisappear { cancelDrag() }
            .onChange(of: phase) { if $0 != .active { cancelDrag() } }
    }

    private func editVolume(_ editing: Bool) {
        guard cast.connected, cast.sourceRevision == revision, phase == .active else { cancelDrag(); return }
        if editing {
            drag.begin(revision: revision)
            cast.userAdjustingVolume = true
        } else if drag.active {
            let value = drag.finish(revision: cast.sourceRevision, limit: 1)
            cast.userAdjustingVolume = false
            if let value { cast.volume = value; cast.setVolume(value) }
        }
    }
    private func cancelDrag() {
        guard drag.active else { return }
        drag = CastControlDrag()
        cast.userAdjustingVolume = false
    }
}

private enum TrackPickerAction:String,Identifiable {
    case auto,online,sync,separate
    var id:String { rawValue }
    var title:String {
        switch self { case .auto: return "Auto Sync"; case .online: return "Stremio e OpenSubtitles"; case .sync: return "Sincronizza sottotitoli"; case .separate: return "Non li vedi? Prova come traccia separata" }
    }
    var icon:String {
        switch self { case .auto: return "wand.and.stars"; case .online: return "magnifyingglass"; case .sync: return "clock"; case .separate: return "captions.bubble" }
    }
}

/// Capture only on an explicit tap. Playback ticks and completed extraction
/// cannot mutate/reorder the rows of an already presented selector.
private struct TrackPickerSnapshot:Identifiable {
    struct Choice:Identifiable { let id:String;let title:String }
    let id=UUID()
    let sourceRevision:UUID
    let audio:Bool
    let selected:String
    let choices:[Choice]
    let actions:[TrackPickerAction]
    @MainActor init(cast:CastController,media:RDPreparedMedia,audio:Bool,actions:[TrackPickerAction]=[]) {
        self.sourceRevision=cast.sourceRevision;self.audio=audio
        self.selected=audio ? cast.selectedAudio:cast.selectedSubtitle
        self.actions=actions
        if audio { choices=media.audio.map{Choice(id:$0.key,title:trackLabel($0,in:media.audio))} }
        else {
            var rows=[Choice(id:"none",title:"Disattivati")]
            if cast.externalSubtitleURL != nil { rows.append(Choice(id:"external",title:cast.externalSubtitleLabel+" · esterni")) }
            let preparedID = cast.extractedTrackID
            let activeRaw = preparedID == cast.selectedSubtitle
            if cast.hasExtractedCaption && !activeRaw { rows.append(Choice(id:"embedded",title:cast.embeddedSubtitleLabel)) }
            rows += media.subtitles.filter { activeRaw || $0.key != preparedID }.map{Choice(id:$0.key,title:trackLabel($0,in:media.subtitles)+" · nel file")}
            choices=rows
        }
    }
}

/// No CastController observation here: the open List has one immutable
/// identity and stable row keys until selection, dismissal or source change.
private struct TrackSelectionSheet:View,Equatable {
    let snapshot:TrackPickerSnapshot
    let onSelect:(String)->Void
    var onAction:(TrackPickerAction)->Void = {_ in}
    @Environment(\.dismiss) private var dismiss
    static func ==(lhs:Self,rhs:Self)->Bool { lhs.snapshot.id == rhs.snapshot.id }
    var body:some View {
        NavigationStack {
            List {
                if snapshot.actions.contains(.online) {
                    Section {
                        Button { onAction(.online); dismiss() } label: {
                            Label("Cerca altri sottotitoli", systemImage: "magnifyingglass")
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("track-online")
                            .accessibilityHint("Cerca su Stremio e OpenSubtitles")
                    }
                }
                Section(snapshot.audio ? "Tracce audio":"Tracce sottotitoli") {
                    if snapshot.choices.isEmpty {
                        Text("Nessuna traccia audio selezionabile.").foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.choices) { choice in
                        Button { onSelect(choice.id);dismiss() } label: {
                            HStack(spacing:12) {
                                Text(choice.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                Spacer(minLength:8)
                                if choice.id == snapshot.selected { Image(systemName:"checkmark").foregroundStyle(CastPalette.accent) }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("track-choice-"+choice.id)
                            .accessibilityAddTraits(choice.id == snapshot.selected ? .isSelected:[])
                    }
                }
                if snapshot.actions.contains(where: { $0 != .online }) {
                    Section {
                        DisclosureGroup("Sincronizzazione e strumenti") {
                            ForEach(snapshot.actions.filter { $0 != .online }) { action in
                                Button { onAction(action); dismiss() } label: {
                                    Label(action.title, systemImage: action.icon).frame(minHeight: 44)
                                }
                            }
                        }
                    }
                }
            }.listStyle(.insetGrouped)
                .navigationTitle(snapshot.audio ? "Audio":"Sottotitoli")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }
}

/// Kept completely outside the ordinary player. The existing per-session
/// overrides stay reachable here until their automatic replacements have
/// passed receiver tests. Opening this sheet never changes the active route.
private struct PlaybackDiagnosticsView: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var offlineLab = OfflinePlaybackLab()
    @State private var copied = false
    @State private var exportLab = false
    @State private var labExportFailed = false

    private var allowOfflineLab: Bool {
        scenePhase == .active && cast.canRunOfflineLab
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { cast.copyDiagnostics(); copied = true } label: {
                        Label("Copia diagnostica", systemImage: "doc.on.doc")
                    }.accessibilityIdentifier("copy-diagnostics")
                    if let message = MediaDisplayTitle.safeLabel(cast.message) {
                        Text(message)
                    }
                    if let issue = MediaDisplayTitle.safeLabel(cast.playbackIssue) {
                        Text(issue).foregroundStyle(.orange)
                    }
                    if let issue = MediaDisplayTitle.safeLabel(cast.subtitlePlaybackWarning ?? cast.subtitleIssue) {
                        Text(issue).foregroundStyle(.secondary)
                    }
                    if cast.remotePreparing { Text(cast.remoteActionLabel) }
                    if cast.subtitleDownloadBusy { Text(cast.subtitlePreparation) }
                } header: { Text("Stato") }
                Section("Prova locale") {
                    Button("Prova senza Chromecast") {
                        if allowOfflineLab { offlineLab.begin() }
                    }.disabled(!allowOfflineLab || offlineLab.running)
                     .accessibilityIdentifier("offline-lab-start")
                    Text("Usa solo un campione incluso nell’app. Nessuna TV o rete utilizzata dal test.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if offlineLab.running {
                        Button("Interrompi prova") { offlineLab.cancel() }
                    }
                    if offlineLab.running || offlineLab.report != nil {
                        ForEach(offlineLab.steps) { step in
                            LabeledContent(step.stage.label, value:step.result.label)
                        }
                    }
                    if offlineLab.report != nil {
                        Button("Esporta rapporto LAB") { exportLab=true }
                    }
                }
                if let media = cast.prepared {
                    Section("Sorgente") {
                        Text(MediaDisplayTitle.safeLabel(cast.selectedSource?.displayName) ?? "Sorgente")
                            .font(.caption).textSelection(.enabled)
                        Text(media.videoDescription).font(.footnote)
                        if let source = cast.selectedSource {
                            LabeledContent("Dimensione", value: source.fileSizeLabel)
                        }
                        Text(cast.processingDetail).font(.footnote).foregroundStyle(.secondary)
                    }
                    DeliveryOptions()
                }
            }
            .navigationTitle("Diagnostica").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } } }
            .alert("Diagnostica copiata", isPresented: $copied) {
                Button("OK", role: .cancel) { }
            } message: { Text("Hai copiato gli ultimi due minuti di attività. Nessun dato è stato inviato.") }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
            .fileExporter(isPresented:$exportLab,document:offlineLab.report.map {OfflineLabDocument(data:$0)},
                          contentType:.json,defaultFilename:"CastBridge-LAB") { result in
                if case .failure = result { labExportFailed=true }
            }
            .alert("Rapporto non esportato",isPresented:$labExportFailed) { Button("OK",role:.cancel){} }
            .onChange(of: allowOfflineLab) { if !$0 {offlineLab.cancel()} }
            .onChange(of: cast.sourceRevision) { _ in offlineLab.cancel();dismiss() }
            .onDisappear { offlineLab.cancel() }
    }
}

private struct DeliveryOptions:View {
    @EnvironmentObject private var cast:CastController
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        Section {
            Label(cast.deliveryLabel,systemImage:cast.localProcessing ? "iphone":"play.tv")
                .font(.subheadline)
            Text("Riproduzione automatica").font(.footnote).foregroundStyle(.secondary)
            if cast.remoteConverted {
                Button {
                    cast.useOriginalSource()
                    dismiss()
                } label: { Label("Torna al file originale",systemImage:"film") }
                    .disabled(!cast.canChangeDelivery)
            } else {
                Button {
                    cast.useRemoteConversion()
                    dismiss()
                } label: { Label("Converti su Real-Debrid",systemImage:"cloud") }
                    .disabled(!cast.canChangeDelivery || !cast.canOfferRemote)
            }
        } header: {
            Text("Riproduzione video")
        } footer: {
            VStack(alignment:.leading,spacing:6) {
                Text("Cast Bridge invia il file originale se la TV può riprodurlo direttamente. Altrimenti prova Real-Debrid con le tracce selezionate.")
                Text(cast.remoteOptionHint)
                if (cast.prepared?.audio.count ?? 0)>1 && cast.canOfferRemote {
                    Text("Prima del cambio verifico la lingua e la playlist. Puoi cambiare audio anche durante il film.")
                }
            }
        }
    }
}

private struct TrackOptionsView: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.dismiss) private var dismiss
    @State private var showAppearance = false
    @State private var showOnline = false
    @State private var showSync = false
    @State private var trackPicker:TrackPickerSnapshot?
    var body: some View {
        NavigationStack {
            Form {
                if let media = cast.prepared {
                    Section {
                        Button { trackPicker=TrackPickerSnapshot(cast:cast,media:media,audio:true) } label: {
                            Label("Scegli traccia audio",systemImage:"waveform")
                        }
                    } header: { Text("Audio") }
                    Section("Sottotitoli") {
                        Button { trackPicker=TrackPickerSnapshot(cast:cast,media:media,audio:false) } label: {
                            Label("Scegli traccia sottotitoli",systemImage:"captions.bubble")
                        }
                        Button { showAppearance = true } label: { Label("Aspetto e anteprima",systemImage:"textformat.size") }
                        Button { showOnline = true } label: { Label("Scegli da Stremio e OpenSubtitles",systemImage:"captions.bubble") }
                        if cast.supportsOriginalSubtitleStyle,media.subtitles.contains(where:{["ssa","ass"].contains($0.codec.lowercased())}){
                            Toggle("Mantieni lo stile originale della traccia",isOn:Binding(get:{cast.preservesOriginalSubtitleStyle},set:{cast.setOriginalSubtitleStyle($0)}))
                        }
                        if cast.subtitleDownloadBusy { HStack { ProgressView(); Text("Preparo i sottotitoli…").font(.footnote) } }
                        if let issue = cast.subtitleIssue {
                            Text(issue).font(.footnote).foregroundStyle(.orange)
                            if cast.canRetryCaptionIssue {
                                Button("Riprova sottotitoli"){cast.retryIndependentCaptions()}
                            }
                        }
                        if cast.canTrySeparateText {
                            Button { cast.trySeparateText() } label: {
                                Label("Non li vedi? Prova come traccia separata",systemImage:"captions.bubble")
                            }
                            Text("Il video continua durante la lettura del file. Quando la traccia è pronta, la TV potrebbe ricaricare il video dallo stesso punto.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if media.subtitles.isEmpty { Text("Nessuna traccia incorporata rilevata.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    if cast.selectedSubtitle != "none" {
                        Section("Sincronizzazione") {
                            Button { showSync = true } label: {
                                Label("Allinea da una frase",systemImage:"text.alignleft")
                            }
                            SubtitleSyncControls()
                            if cast.loading { Button("Disattiva sottotitoli e riprendi") { cast.disableSubtitlesAndResume() } }
                        }
                    }
                    Section {
                        DisclosureGroup("Esportazione") {
                            Button("Esporta sottotitoli dal file") { cast.extractEmbeddedSubtitles() }.disabled(cast.busy || cast.loading)
                            if let file = cast.subtitleFile { ShareLink("Condividi sottotitoli",item:file) }
                        }
                    }
                }
            }.navigationTitle("Audio e sottotitoli").navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge:.bottom) {
                    if cast.dashboard.primary == .play {
                        StartPlaybackButton { dismiss() }
                    }
                }
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
            .sheet(isPresented:$showAppearance) { SubtitleAppearanceView().environmentObject(cast) }
            .sheet(isPresented:$showOnline) { SubtitleBrowserView().environmentObject(cast) }
            .sheet(isPresented:$showSync) { SubtitlePhraseSyncView().environmentObject(cast) }
            .sheet(item:$trackPicker) { snapshot in
                TrackSelectionSheet(snapshot:snapshot,onSelect:{ key in
                    guard cast.sourceRevision == snapshot.sourceRevision else { return }
                    if snapshot.audio { cast.selectAudio(key) } else { cast.selectSubtitle(key) }
                }).equatable()
            }
            .onChange(of:cast.sourceRevision) { _ in trackPicker=nil;showAppearance = false; showOnline = false; showSync = false; dismiss() }
    }
}

private struct SubtitleSyncControls:View {
    @EnvironmentObject private var cast:CastController
    @State private var draft:Double = 0
    @State private var editing = false
    var body:some View {
        VStack(spacing:14) {
            HStack {
                Button("−0,5 s") { cast.changeSubtitleDelay(cast.subtitleDelay-0.5) }.accessibilityLabel("Anticipa di mezzo secondo")
                Spacer()
                Text(String(format:"%+.1f s",locale:Locale.current,editing ? draft : cast.subtitleDelay)).monospacedDigit()
                Spacer()
                Button("+0,5 s") { cast.changeSubtitleDelay(cast.subtitleDelay+0.5) }.accessibilityLabel("Ritarda di mezzo secondo")
            }.buttonStyle(.borderless)
            Slider(value:$draft,in:-300...300,step:0.5,onEditingChanged:{ active in editing = active; if !active { cast.changeSubtitleDelay(draft) } })
            HStack { Button("−5 s") { cast.changeSubtitleDelay(cast.subtitleDelay-5) }; Spacer(); Button("Azzera") { cast.changeSubtitleDelay(0) }; Spacer(); Button("+5 s") { cast.changeSubtitleDelay(cast.subtitleDelay+5) } }.buttonStyle(.borderless)
            Text("Se il testo arriva dopo la voce, anticipalo con −. Se arriva prima, ritardalo con +. La regolazione resta salvata per questo file e sottotitolo.").font(.footnote).foregroundStyle(.secondary)
        }.onAppear { draft = cast.subtitleDelay }.onChange(of:cast.subtitleDelay) { value in if !editing { draft = value } }
    }
}

private struct SubtitlePhraseSyncView: View {
    private enum Transcript {
        case loading, ready, unavailable, failed(String)
    }
    @EnvironmentObject private var cast:CastController
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused:Bool
    @State private var transcript = Transcript.loading
    @State private var cues:[SubtitleCue] = []
    @State private var matches:[SubtitleCue] = []
    @State private var selection:CastController.SubtitleSyncSelection?
    @State private var selectedCue:Int?
    @State private var pinnedTime:Double?
    @State private var query = ""
    @State private var followsPlayback = true
    @State private var attempt = 0
    @State private var notice:String?
    @State private var manual = false
    @State private var nextCue:Int?
    @State private var marks:[(index:Int,mark:SubtitleCalibration.Mark)] = []

    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                if case .ready = transcript { transcriptHeader }
                switch transcript {
                case .loading:
                    ProgressView("Carico le frasi…").frame(maxWidth:.infinity,maxHeight:.infinity)
                case .ready:
                    TimelineView(.animation(minimumInterval:0.25,paused:!followsPlayback || isSearching || !cast.playing)) { _ in
                        transcriptList
                    }
                case .unavailable:
                    emptyState("Frasi non disponibili",detail:cast.selectedSubtitle == "none"
                        ? "Attiva una traccia di sottotitoli per sincronizzarla."
                        : "Per vedere le frasi, scegli sottotitoli testuali. Puoi comunque regolare il ritardo qui sotto.")
                case .failed(let detail):
                    VStack(spacing:4) {
                        emptyState("Impossibile leggere le frasi",detail:detail)
                        Button("Riprova") { attempt += 1 }.padding(.bottom,22)
                    }
                }
            }
            .background(CastPalette.background)
            .safeAreaInset(edge:.bottom,spacing:0) { adjustmentPanel }
            .navigationTitle("Sincronizza sottotitoli").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } }
                ToolbarItem(placement:.primaryAction) {
                    if case .ready = transcript {
                        Button(manual ? "Fine" : "Manuale") { toggleManualCalibration() }
                            .accessibilityLabel(manual ? "Esci dalla calibrazione" : "Avvia calibrazione manuale")
                    }
                }
            }
        }
        .preferredColorScheme(.dark).tint(CastPalette.accent)
        .task(id:attempt) {
            let current = cast.subtitleSyncSelection
            selection = current
            transcript = .loading
            do {
                if let parsed = try await cast.subtitleSyncPhrases(for:current) {
                    cues = parsed; filterPhrases(query); transcript = .ready
                } else { transcript = .unavailable }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                transcript = .failed((error as? SubtitleFetchError)?.localizedDescription
                    ?? "Riprova o scegli un’altra traccia.")
            }
        }
        .onChange(of:cast.subtitleSyncSelection) { current in
            if let selection, selection != current { dismiss() }
        }
        .onChange(of:query,perform:filterPhrases)
    }

    private var isSearching:Bool { searchFocused || !SubtitleCue.searchKey(query).isEmpty }
    private func filterPhrases(_ query:String) {
        let key = SubtitleCue.searchKey(query)
        matches = key.isEmpty ? cues : cues.filter { SubtitleCue.searchKey($0.text).contains(key) }
    }
    private var transcriptHeader: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(manual ? "Scegli una battuta riconoscibile. Segna l’inizio di cinque battute distribuite su circa un minuto."
                 : "Tocca l’ultima frase appena finisce. Se devi cercarla, fissa prima il punto TV.")
                .font(.footnote).foregroundStyle(.secondary)
            if !manual { Button {
                if pinnedTime != nil { pinnedTime = nil }
                else { pinnedTime = cast.subtitleSyncPlaybackTime }
                notice = pinnedTime == nil && cast.subtitleSyncPlaybackTime == nil ? "Attendi che la TV riproduca il video." : nil
            } label: {
                Label(pinnedTime.map { "Punto TV: \(clock($0))" } ?? "Fissa punto TV",
                      systemImage:pinnedTime == nil ? "pin" : "pin.fill")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            }.buttonStyle(.borderless)
                .accessibilityHint(pinnedTime == nil ? "Memorizza il punto attuale per cercare con calma" : "Tocca per usare di nuovo il punto in diretta")
            }
        }.frame(maxWidth:640,alignment:.leading).frame(maxWidth:.infinity)
            .padding(.horizontal,22).padding(.vertical,14)
    }
    private var transcriptList: some View {
        let active = cueAtPlayback()
        let centering = followsPlayback && !isSearching && !manual
        let centerTarget = centering ? active : nil
        return GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    if matches.isEmpty {
                        emptyState("Nessuna frase trovata",detail:"Prova con un’altra parola o frase.")
                            .padding(.vertical,36)
                    } else {
                        LazyVStack(alignment:.leading,spacing:8) {
                            ForEach(matches) { cue in cueRow(cue,active:active == cue.id).id(cue.id) }
                        }.frame(maxWidth:640).padding(.horizontal,14)
                            // Give the first and last rows room to reach the center.
                            .padding(.vertical,isSearching ? 8 : viewport.size.height/2)
                            .frame(maxWidth:.infinity)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance:12).onChanged { _ in
                    if centering { followsPlayback = false }
                })
                .onAppear { if let centerTarget { scroll.scrollTo(centerTarget,anchor:.center) } }
                .onChange(of:centerTarget) { target in
                    if let target {
                        withAnimation(.easeInOut(duration:0.22)) { scroll.scrollTo(target,anchor:.center) }
                    }
                }
                .onChange(of:viewport.size.height) { _ in
                    if let centerTarget { scroll.scrollTo(centerTarget,anchor:.center) }
                }
                .onChange(of:matches.first?.id) { first in
                    if isSearching, let first { scroll.scrollTo(first,anchor:.top) }
                }
                .overlay(alignment:.bottomTrailing) {
                    if !isSearching, !manual, active != nil {
                        Button { followsPlayback.toggle() } label: {
                            Image(systemName:centering ? "location.fill" : "location")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(centering ? CastPalette.accent : Color.primary)
                                .frame(width:46,height:46).background(.regularMaterial,in:Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(centering ? "Disattiva centratura automatica" : "Centra e segui i sottotitoli in corso")
                        .accessibilityAddTraits(centering ? .isSelected : [])
                        .padding(.trailing,16).padding(.bottom,10)
                    }
                }
            }
        }
    }
    private func cueRow(_ cue:SubtitleCue,active:Bool) -> some View {
        let chosen = manual ? nextCue.map { cues[$0].id == cue.id } ?? false : selectedCue == cue.id
        return Button {
            guard selection == cast.subtitleSyncSelection else { return }
            searchFocused = false
            if manual {
                if let index = cues.firstIndex(where:{$0.id == cue.id}) { chooseCalibrationCue(index) }
                return
            }
            guard let time = pinnedTime ?? cast.subtitleSyncPlaybackTime else {
                notice = "Attendi che la TV riproduca il video."
                return
            }
            guard let delay = SubtitleWindow.alignmentDelay(playbackTime:time,cueEnd:cue.end*cast.subtitleTimeScale) else {
                notice = "La frase è a più di 5 minuti dal punto TV. Scegline una più vicina."
                return
            }
            selectedCue = cue.id
            cast.changeSubtitleDelay(delay)
            pinnedTime = nil
            notice = nil
        } label: {
            HStack(alignment:.firstTextBaseline,spacing:14) {
                Text(clock(cue.start)).font(.caption.weight(.medium)).monospacedDigit()
                    .fixedSize().frame(minWidth:42,alignment:.leading)
                    .foregroundStyle(chosen || active ? CastPalette.accent : Color.secondary)
                Text(cue.text).font(.title3.weight(chosen || active ? .bold : .semibold))
                    .foregroundStyle(chosen || active ? Color.white : Color(white:0.72))
                    .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                if chosen { Image(systemName:"checkmark.circle.fill").foregroundStyle(CastPalette.accent) }
            }
            .padding(.horizontal,14).padding(.vertical,11)
            .background(chosen ? CastPalette.accent.opacity(0.15) : active ? CastPalette.surface : .clear,
                        in:RoundedRectangle(cornerRadius:14))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }
    private var adjustmentPanel: some View {
        VStack(spacing:10) {
            HStack {
                Button { cast.togglePlayback() } label: {
                    Label(cast.playing ? "Pausa" : "Riprendi",systemImage:cast.playing ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                }.buttonStyle(.bordered).disabled(!cast.hasLoaded && !cast.loading)
                if !manual && cast.selectedSubtitle != "none" {
                    Button { cast.resendSyncSubtitles() } label: { Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Rimanda i sottotitoli alla TV")
                        .disabled(cast.subtitleSyncPlaybackTime == nil)
                }
                Spacer()
                if !manual {
                    Text(String(format:"%+.1f s",locale:Locale.current,cast.subtitleDelay)).font(.title3.weight(.semibold)).monospacedDigit()
                        .accessibilityLabel("Ritardo \(cast.subtitleDelay.formatted()) secondi")
                }
            }
            if manual { calibrationPanel }
            else { ViewThatFits(in:.horizontal) {
                HStack { adjustment(-0.5); adjustment(-0.1); adjustment(0.1); adjustment(0.5) }
                VStack {
                    HStack { adjustment(-0.5); adjustment(-0.1) }
                    HStack { adjustment(0.1); adjustment(0.5) }
                }
            } }
            if let notice = notice ?? cast.subtitleIssue {
                Text(notice).font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
            }
            if !manual, cast.selectedSubtitle == "external", let videoRate = cast.subtitleVideoFrameRate {
                frameRateMenu(videoRate:videoRate)
            }
            if case .ready = transcript { searchField }
        }.frame(maxWidth:600).padding(.horizontal,22).padding(.vertical,12)
            .frame(maxWidth:.infinity).background(.regularMaterial)
    }
    private var calibrationPanel: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("\(marks.count) su \(SubtitleCalibration.markCount) segnate").font(.subheadline.weight(.semibold))
                Spacer()
                if !marks.isEmpty {
                    Button("Annulla ultimo") {
                        nextCue = marks.removeLast().index
                        notice = nil
                    }.font(.footnote)
                }
            }
            if let nextCue, cues.indices.contains(nextCue) {
                Text(cues[nextCue].text).font(.body.weight(.medium)).lineLimit(4)
                HStack {
                    Button("Salta frase") { nextCalibrationCue(after:nextCue,minimumGap:0) }
                        .font(.subheadline)
                    Spacer()
                    Button("Segna inizio",action:markCalibrationCue).buttonStyle(.borderedProminent)
                        .disabled(!cast.playing || cast.loading || marks.count == SubtitleCalibration.markCount)
                }
            } else {
                Text(marks.isEmpty ? "Tocca una frase nell’elenco per iniziare."
                     : "Scegli un’altra battuta più avanti. Puoi usare la ricerca.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func toggleManualCalibration() {
        manual.toggle()
        marks = []; nextCue = nil; pinnedTime = nil; notice = nil
        searchFocused = false
        if !manual { followsPlayback = true }
    }
    private func chooseCalibrationCue(_ index:Int) {
        guard marks.count < SubtitleCalibration.markCount else { return }
        if let last = marks.last, cues[index].start-last.mark.cueStart < SubtitleCalibration.minimumGap {
            notice = "Scegli una battuta almeno 12 secondi dopo l’ultima segnata."
            return
        }
        nextCue = index
        notice = nil
    }
    private func nextCalibrationCue(after index:Int,minimumGap:Double) {
        let start = cues[index].start
        let earliest = (marks.last?.mark.cueStart ?? -.infinity)+SubtitleCalibration.minimumGap
        nextCue = cues.indices.dropFirst(index+1).first {
            cues[$0].start >= max(start+max(0.3,minimumGap),earliest)
        }
    }
    private func markCalibrationCue() {
        guard let index = nextCue, selection == cast.subtitleSyncSelection, cast.playing,
              marks.count < SubtitleCalibration.markCount, let time = cast.subtitleSyncPlaybackTime else { return }
        if let last = marks.last, time-last.mark.playbackTime < SubtitleCalibration.minimumGap*0.5 {
            notice = "Aspetta l’inizio della battuta mostrata prima di segnare."
            return
        }
        marks.append((index,SubtitleCalibration.Mark(cueStart:cues[index].start,playbackTime:time)))
        notice = nil
        if marks.count < SubtitleCalibration.markCount {
            nextCalibrationCue(after:index,minimumGap:15)
            return
        }
        do {
            let result = try SubtitleCalibration.fit(marks.map { $0.mark })
            cast.applySubtitleCalibration(result)
            toggleManualCalibration()
            query = ""
            notice = result.scale == 1 ? "Calibrazione applicata. Le cinque battute indicano uno scarto fisso."
                : "Calibrazione applicata. Ho corretto lo scarto iniziale e la velocità dei sottotitoli."
        } catch {
            notice = error.localizedDescription
        }
    }
    private func frameRateMenu(videoRate:Double) -> some View {
        Menu {
            Button("Mantieni i tempi originali") { selectFrameRate(nil) }
            if let suggested = cast.subtitleSuggestedFrameRate {
                Button("Dati della traccia · \(formattedFrameRate(suggested)) FPS") { selectFrameRate(suggested) }
            }
            Section("FPS della versione dei sottotitoli") {
                ForEach(SubtitleFrameRate.options,id:\.self) { rate in
                    Button {
                        selectFrameRate(rate)
                    } label: {
                        if cast.subtitleSourceFrameRate == rate { Label(formattedFrameRate(rate),systemImage:"checkmark") }
                        else { Text(formattedFrameRate(rate)) }
                    }
                }
            }
        } label: {
            HStack {
                Label("Compensa FPS",systemImage:"speedometer")
                Spacer()
                Text(cast.subtitleMeasuredScale != nil ? "Calibrazione manuale" :
                     cast.subtitleSourceFrameRate.map { "\(formattedFrameRate($0)) → \(formattedFrameRate(videoRate))" } ?? "Video \(formattedFrameRate(videoRate)) FPS")
                    .foregroundStyle(.secondary).monospacedDigit()
                Image(systemName:"chevron.up.chevron.down").font(.caption2)
            }.font(.subheadline).frame(minHeight:34)
        }
        .accessibilityHint("Corregge una differenza di velocità fra i sottotitoli esterni e il video")
    }
    private func selectFrameRate(_ rate:Double?) {
        guard selection == cast.subtitleSyncSelection else { return }
        notice = nil
        cast.changeSubtitleFrameRate(rate,at:pinnedTime ?? cast.subtitleSyncPlaybackTime)
    }
    private func formattedFrameRate(_ value:Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)))
    }
    private var searchField: some View {
        HStack(spacing:10) {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("Cerca parole o frasi",text:$query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($searchFocused).submitLabel(.search)
                .onSubmit { searchFocused = false }
            if !query.isEmpty {
                Button { query = ""; searchFocused = false } label: {
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("Cancella ricerca")
            }
        }.padding(12).background(CastPalette.surface,in:RoundedRectangle(cornerRadius:12))
    }
    private func adjustment(_ delta:Double) -> some View {
        Button {
            guard selection == cast.subtitleSyncSelection else { return }
            cast.changeSubtitleDelay(cast.subtitleDelay+delta)
            notice = nil
        } label: {
            Text(String(format:"%+.1f s",locale:Locale.current,delta)).monospacedDigit().fixedSize()
                .frame(maxWidth:.infinity,minHeight:31)
        }.buttonStyle(.bordered)
            .disabled(cast.selectedSubtitle == "none" || SubtitleWindow.normalized(cast.subtitleDelay+delta) == cast.subtitleDelay)
            .accessibilityLabel("\(delta < 0 ? "Anticipa" : "Ritarda") di \(abs(delta).formatted()) secondi")
    }
    private func emptyState(_ title:String,detail:String) -> some View {
        VStack(spacing:8) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).padding(22).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func cueAtPlayback() -> Int? {
        guard let time = cast.subtitleSyncPlaybackTime ?? (cast.hasLoaded || cast.loading ? cast.position : nil) else { return nil }
        return SubtitleCue.followedID(in:cues,playbackTime:time,delay:cast.subtitleDelay,timeScale:cast.subtitleTimeScale)
    }
    private func clock(_ seconds:Double) -> String {
        let value = Int(seconds)
        if value >= 3600 { return String(format:"%d:%02d:%02d",value/3600,value/60%60,value%60) }
        return String(format:"%02d:%02d",value/60,value%60)
    }
}

private struct SubtitleBrowserView:View {
    var autoStart = false
    @EnvironmentObject private var cast:CastController
    @Environment(\.dismiss) private var dismiss
    @State private var language = "en"
    @State private var query = ""
    @State private var chosenID:String?
    @State private var autoAttempt:UUID?
    @State private var autoBusy = false
    @State private var autoNotice:String?
    @State private var autoFailed = false
    @State private var autoLanguage:String?
    private var languages:[String] { Array(Set(["it","en",cast.defaultSubtitleLanguage]+(cast.onlineSubtitles+cast.sourceSubtitleOptions).map{SubtitleLanguage.code($0.lang)})).filter{!["none","off"].contains($0)}.sorted { SubtitleLanguage.name($0) < SubtitleLanguage.name($1) } }
    private func visible(_ values:[OnlineSubtitle]) -> [OnlineSubtitle] { values.filter{SubtitleLanguage.code($0.lang) == language && (query.isEmpty || ($0.title+" "+$0.detail).localizedCaseInsensitiveContains(query))} }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Picker("Lingua",selection:$language) { ForEach(languages,id:\.self) { Text(SubtitleLanguage.name($0)).tag($0) } }
                    if let media = cast.prepared { Text("Il tuo video · "+media.videoDescription).font(.footnote).foregroundStyle(.secondary) }
                    Button { autoAttempt = UUID() } label: {
                        if autoBusy { HStack { ProgressView(); Text("Confronto i tempi…") } }
                        else { Label("Auto Sync",systemImage:"wand.and.stars") }
                    }.disabled(autoBusy || cast.subtitleDownloadBusy || cast.loading || cast.prepared == nil)
                        .accessibilityIdentifier("subtitle-auto-sync")
                    if let autoNotice { Text(autoNotice).font(.footnote).foregroundStyle(autoFailed ? Color.orange : Color.secondary) }
                    if let delay = cast.automaticAppliedDelay {
                        Text("Auto Sync applicato: "+String(format:"%+.1f s",delay))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if let delay = cast.automaticSubtitleDelay {
                        Button("Applica correzione rilevata") { cast.applySuggestedAutomaticTiming() }
                            .disabled(!cast.canApplyAutomaticSubtitleSuggestion)
                        Text("Correzione: "+String(format:"%+.1f s",delay)+". La TV potrebbe ricaricare il video dal punto attuale.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if cast.canUndoAutoSync {
                        Button("Annulla Auto Sync") {
                            cast.undoAutoSync()
                            autoNotice = "Ripristinata la traccia precedente."; autoFailed = false
                        }
                    }
                }
                if !visible(cast.sourceSubtitleOptions).isEmpty {
                    Section("Forniti dalla sorgente Stremio") { ForEach(visible(cast.sourceSubtitleOptions)) { subtitleRow($0) } }
                }
                Section {
                    if cast.subtitleSearchBusy { HStack { ProgressView(); Text("Cerco le versioni disponibili…") } }
                    if let issue = cast.subtitleBrowserIssue { Text(issue).font(.footnote).foregroundStyle(.orange) }
                    ForEach(visible(cast.onlineSubtitles)) { subtitleRow($0) }
                    if !cast.subtitleSearchBusy && cast.subtitleBrowserIssue == nil && visible(cast.onlineSubtitles).isEmpty { Text("Nessuna versione in questa lingua. Prova un’altra lingua o aggiorna l’elenco.").font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("OpenSubtitles") } footer: { Text("Lo stesso add-on ufficiale usato da Stremio. Controlla il nome della versione; edizioni diverse possono avere tempi diversi.") }
            }.navigationTitle("Scegli sottotitoli").navigationBarTitleDisplayMode(.inline)
                .searchable(text:$query,prompt:"Cerca versione o gruppo")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } }
                    ToolbarItem(placement:.primaryAction) { Button { cast.searchSubtitles(refresh:true) } label: { Image(systemName:"arrow.clockwise") }.disabled(cast.subtitleSearchBusy) }
                }
                .task {
                    let wanted = cast.selectedSubtitle == "external" ? cast.externalSubtitleLanguage : cast.defaultSubtitleLanguage
                    let code = SubtitleLanguage.code(wanted)
                    language = ["none","off","und",""].contains(code) ? "it" : code
                    if autoStart { autoAttempt = UUID() }
                    else { cast.searchSubtitles() }
                }
                .task(id:autoAttempt) {
                    if autoAttempt != nil { await runAutoSync() }
                }
                .onChange(of:language) { _ in
                    guard let autoLanguage, autoLanguage != language else { return }
                    if autoBusy { autoAttempt = nil; autoBusy = false }
                    autoNotice = nil
                }
                .onChange(of:cast.selectedOnlineSubtitleID) { id in if let chosenID, id == chosenID { dismiss() } }
                .onChange(of:cast.subtitleDownloadBusy) { active in if !active, chosenID != nil, cast.selectedOnlineSubtitleID == chosenID, cast.subtitleBrowserIssue == nil { dismiss() } }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }
    @MainActor private func runAutoSync() async {
        autoLanguage = language; autoBusy = true; autoNotice = nil; autoFailed = false
        defer { if !Task.isCancelled { autoBusy = false } }
        do {
            let result = try await cast.autoSyncSubtitles(language:language)
            try Task.checkCancellation()
            switch result {
            case .applied(let delay):
                if delay == 0 { autoNotice = "Scelta la versione già in sincrono." }
                else {
                    let amount = abs(delay).formatted(.number.precision(.fractionLength(1)))
                    autoNotice = delay < 0 ? "Traccia scelta · anticipo di \(amount) s." : "Traccia scelta · ritardo di \(amount) s."
                }
            case .alreadyAligned:
                autoNotice = "La traccia attiva è già in sincrono."
            case .noReference:
                autoNotice = "Non trovo una traccia di riferimento leggibile in questa lingua."; autoFailed = true
            case .noMatch:
                autoNotice = "Nessuna corrispondenza affidabile. Non ho cambiato la traccia."; autoFailed = true
            case .busy:
                autoNotice = "Aspetta che la riproduzione riprenda, poi riprova."; autoFailed = true
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { autoNotice = "Non sono riuscita a confrontare i sottotitoli."; autoFailed = true }
        }
    }

    private func subtitleRow(_ subtitle:OnlineSubtitle) -> some View {
        Button { chosenID = subtitle.id; cast.pickSubtitle(subtitle) } label: {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:5) {
                    Text(subtitle.title).font(.subheadline).foregroundStyle(.primary).lineLimit(3)
                    if cast.autoSyncBestSubtitle == subtitle {
                        Text("Migliore").font(.caption.weight(.semibold)).foregroundStyle(CastPalette.accent)
                    }
                    if !subtitle.detail.isEmpty { Text(subtitle.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                }
                Spacer(minLength:0)
                if cast.subtitleDownloadBusy && chosenID == subtitle.id { ProgressView() }
                else if cast.selectedOnlineSubtitleID == subtitle.id { Image(systemName:"checkmark").foregroundStyle(CastPalette.accent) }
            }.padding(.vertical,5)
        }.buttonStyle(.plain).disabled(autoBusy)
    }
}

private struct AddonSetupView: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.dismiss) private var dismiss
    @State private var torrentio = ""
    @State private var comet = ""
    @State private var subtitleEndpoint = ""
    @State private var subtitleToken = ""
    var body: some View {
        NavigationStack {
            Form {
                Section { Text(cast.setupMessage).font(.subheadline).foregroundStyle(.secondary) }
                Section {
                    SecureField("Collegamento Torrentio",text:$torrentio).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("Collegamento Comet",text:$comet).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } header: { Text("Sorgenti") } footer: { Text("Usa i collegamenti dei tuoi add-on Real-Debrid. Restano nel portachiavi di questo iPhone. Lascia vuoto un campo per mantenere quello salvato.") }
                Section {
                    DisclosureGroup("Servizio per i sottotitoli estratti") {
                        TextField("Indirizzo HTTPS",text:$subtitleEndpoint).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        SecureField("Chiave del servizio",text:$subtitleToken).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Text("Facoltativo. Rende il testo estratto disponibile alla TV anche con l’iPhone bloccato. Riceve solo i sottotitoli; il collegamento al film resta sull’iPhone.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }.navigationTitle("Sorgenti").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Salva") {
                            if cast.saveConfigurations(torrentio:torrentio,comet:comet,subtitleEndpoint:subtitleEndpoint,subtitleToken:subtitleToken) { torrentio = ""; comet = ""; dismiss() }
                        }.fontWeight(.semibold)
                    }
                }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }
}

private extension View {
    /// Share the silhouette and hit area, not the SDK-owned Cast artwork.
    func castHeaderControl() -> some View {
        frame(width: CastButton.diameter, height: CastButton.diameter, alignment: .center)
            .background {
                Circle().fill(.white.opacity(0.045))
                    .overlay { Circle().strokeBorder(.white.opacity(0.06), lineWidth: 1) }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
    }

    func castCard() -> some View {
        padding(20).frame(maxWidth:.infinity,alignment:.leading).background(CastPalette.surface,in:RoundedRectangle(cornerRadius:24))
            .overlay(RoundedRectangle(cornerRadius:24).strokeBorder(.white.opacity(0.035),lineWidth:1))
    }
}
private func sourceTitle(_ source: AddonStream) -> String { MediaDisplayTitle.clean(source.filename ?? source.descriptionText.components(separatedBy:.newlines).first(where:{!$0.isEmpty}) ?? source.name ?? "Sorgente") }
private func trackLanguage(_ track: RDTrack) -> String { track.language == "und" ? "Lingua non indicata" : (Locale(identifier:"it").localizedString(forLanguageCode:PlaybackPreferences.language(track.language)) ?? track.label).capitalized }
private func trackLabel(_ track: RDTrack, in tracks: [RDTrack]) -> String {
    let codec = track.channels.map { $0 > 2 ? " · Surround" : $0 == 1 ? " · Mono" : " · Stereo" } ?? ""
    let duplicates = tracks.filter{PlaybackPreferences.language($0.language) == PlaybackPreferences.language(track.language) && $0.channels == track.channels}
    let index = duplicates.count > 1 ? " · Traccia \((tracks.firstIndex(of:track) ?? 0)+1)" : ""
    return trackLanguage(track) + codec + (PlaybackPreferences.subtitleDetail(track).map{" · "+$0} ?? "") + index
}
private func qualityName(_ quality: RDQuality) -> String { switch quality { case .medium: return "720p"; case .high: return "1080p"; case .original: return "Originale" } }
private func playbackTime(_ seconds: Double) -> String {
    let n = Int(CastDashboard.cleanTime(seconds))
    return n >= 3600 ? String(format:"%d:%02d:%02d",n/3600,(n/60)%60,n%60) : String(format:"%d:%02d",n/60,n%60)
}




private struct UpdateStorePicker:View {
    @ObservedObject var updater:AppUpdater
    var compact=false
    var body:some View {
        if compact && updater.installed.count>1 {
            Picker("Store preferito",selection:$updater.preference) {
                Text("Auto").tag(UpdateStore.automatic)
                Text("Classic").tag(UpdateStore.altstore)
                Text("SideStore").tag(UpdateStore.sidestore)
            }.pickerStyle(.segmented)
        } else {
        Picker("Store preferito",selection:$updater.preference) {
            ForEach(UpdateStore.allCases,id:\.rawValue) { store in
                Text(store.title).tag(store)
                    .disabled(store != .automatic && !updater.installed.contains(store))
            }
        }.pickerStyle(.menu)
        }
        Text(updater.storeHint).font(.footnote).foregroundStyle(.secondary)
    }
}

private struct AutomaticUpdatePrompt:View {
    let version:String
    @ObservedObject var cast:CastController
    @ObservedObject var updater:AppUpdater
    @Environment(\.scenePhase) private var phase
    @State private var seconds=10
    private func start() {
        guard phase == .active,!cast.blocksAutomaticUpdate,updater.automaticOffer==version,
              updater.available?.version==version,!updater.busy else{return}
        updater.install()
    }
    var body:some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing:16) {
                Image(systemName:"arrow.down.app.fill").font(.largeTitle).foregroundStyle(CastPalette.accent)
                Text("Cast Bridge " + version).font(.title2.bold())
                UpdateStorePicker(updater:updater,compact:true)
                if let store=updater.selected {
                    Text(seconds>0 ? "\(store.title) si aprirà tra \(seconds) s." : "Apri \(store.title) per completare l’installazione.")
                        .multilineTextAlignment(.center).monospacedDigit()
                    Button("Aggiorna ora"){ start() }.buttonStyle(.borderedProminent).tint(CastPalette.accent).foregroundStyle(.black)
                } else if let update=updater.available {
                    Link("Scarica IPA da GitHub",destination:update.ipa)
                }
                Button("Ricordamelo domani"){updater.deferUpdate()}.buttonStyle(.bordered)
            }
            .padding(24).frame(maxWidth:350).background(CastPalette.surface,in:RoundedRectangle(cornerRadius:24))
            .padding().foregroundStyle(.white).accessibilityAddTraits(.isModal)
        }.task(id:updater.preference) {
            do {
                guard updater.selected != nil,!UIAccessibility.isVoiceOverRunning else {seconds=0;return}
                for remaining in (1...10).reversed() {
                    seconds=remaining
                    try await Task.sleep(nanoseconds:1_000_000_000)
                }
                try Task.checkCancellation()
                seconds=0
                guard !UIAccessibility.isVoiceOverRunning,
                      UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene})
                        .flatMap({$0.windows}).first(where:{$0.isKeyWindow})?.rootViewController?.presentedViewController == nil
                else {return}
                start()
            } catch {}
        }
    }
}

private struct AppPreferencesView:View {
    @EnvironmentObject private var cast:CastController
    @State private var showAppearance=false
    @State private var confirmReset=false
    @State private var confirmCacheClear=false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cast.series.autoplay") private var autoplay=true
    @AppStorage("cast.series.autoplayDelay") private var autoplayDelay=0
    @AppStorage("cast.series.matchSource") private var matchSource=true
    @AppStorage("cast.series.specials") private var specials=false
    @AppStorage("cast.series.webFallback") private var webFallback=false
    @AppStorage("cast.series.autoReturn") private var autoReturn=true
    @AppStorage("cast.series.sourceAttempts") private var sourceAttempts=3
    @AppStorage("cast.preferred.audio") private var audio="auto"
    @AppStorage("cast.preferred.subtitle") private var subtitle="auto"
    @AppStorage("cast.preferred.subtitleSource") private var subtitleSource="internal"
    @AppStorage("cast.controls.seekStep") private var seekStep=30.0
    @AppStorage("cast.updates.automatic") private var automaticUpdates=true
    @AppStorage("cast.sources.order") private var sourceOrder="auto"
    @AppStorage("cast.sources.resolution") private var sourceResolution=0
    @ObservedObject private var updater=AppUpdater.shared
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Audio preferito",selection:$audio) {languages(disabled:false)}
                    Picker("Sottotitoli preferiti",selection:$subtitle) {languages(disabled:true)}
                } header:{Text("Lingue")} footer:{Text("Le preferenze si applicano alle prossime selezioni. Puoi cambiare traccia per il video corrente dal player.")}
                Section("Sottotitoli") {
                    Picker("Selezione automatica",selection:$subtitleSource) {
                        Text("Preferisci esterni").tag("external")
                        Text("Preferisci interni").tag("internal")
                        Text("Solo esterni").tag("externalOnly")
                    }
                    Text("Si applica alle prossime sorgenti, nella lingua scelta. Con Solo esterni, se non ne sono disponibili i sottotitoli restano spenti: puoi cercarli da Stremio e OpenSubtitles nel player. La scelta manuale delle tracce rimane disponibile.").font(.footnote).foregroundStyle(.secondary)
                    Button { showAppearance=true } label: { Label("Aspetto e anteprima",systemImage:"textformat.size") }
                    Text("La sincronizzazione si regola per il video corrente dal menu Sottotitoli.").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Picker("Risoluzione preferita",selection:$sourceResolution) {
                        Text("Dall’add-on").tag(0)
                        Text("Fino a 720p").tag(720)
                        Text("Fino a 1080p").tag(1080)
                        Text("Fino a 2160p").tag(2160)
                    }
                    Picker("Ordine per dimensione",selection:$sourceOrder) {
                        Text("Automatico").tag("auto")
                        Text("Dall’add-on").tag("addon")
                        Text("Più piccole prima").tag("small")
                        Text("Più grandi prima").tag("large")
                    }.accessibilityIdentifier("source-order")
                    Button("Ripristina ordine sorgenti"){SourcePreferences.reset()}
                } header: { Text("Sorgenti") } footer: {
                    if sourceOrder == "auto" && sourceResolution == 0 {
                        Text("Su Chromecast classici, reti a consumo o con Risparmio dati, l’ordine automatico privilegia i video più leggeri che sembrano compatibili. Tutte le sorgenti restano disponibili.")
                    } else {
                        Text("Le tue preferenze hanno la precedenza. Restano visibili anche le sorgenti senza dati su risoluzione o dimensione. Il video in corso non cambia.")
                    }
                }
                Section("Serie") {
                    Toggle("Avvia la puntata successiva",isOn:$autoplay)
                    Picker("Attesa prima della prossima puntata",selection:$autoplayDelay) {
                        ForEach(PlaybackPreferences.autoplayDelays,id:\.self){seconds in
                            Text(seconds==0 ? "Nessuna attesa":"\(seconds) secondi").tag(seconds)
                        }
                    }.disabled(!autoplay)
                    Text("L’attesa inizia a fine puntata. Puoi annullarla o avviare subito la successiva dal player.").font(.footnote).foregroundStyle(.secondary)
                    Toggle("Riutilizza una sorgente equivalente",isOn:$matchSource)
                    Picker("Tentativi su sorgenti equivalenti",selection:$sourceAttempts) {
                        ForEach(1...3,id:\.self){Text("\($0)").tag($0)}
                    }
                    Toggle("Includi episodi speciali",isOn:$specials)
                }
                Section {
                    Toggle("Apri Stremio Web",isOn:$webFallback)
                    Toggle("Apri Stremio se la prossima puntata non parte",isOn:$autoReturn)
                } header:{Text("Continua da Stremio")} footer:{Text("Torna a Stremio apre il contenuto corrente senza interrompere il Cast. La web app della Home e la scheda originale non possono essere selezionate direttamente. Al termine dei tentativi, Stremio si apre automaticamente solo se questa app è in primo piano. In background rimane il pulsante nel player. Il supporto ai collegamenti varia fra app e dispositivi.")}
                Section("Stremio") {
                    NavigationLink("Libreria e punto di ripresa"){StremioSettingsView()}
                }
                Section("Controlli") {
                    Picker("Salto avanti e indietro",selection:$seekStep) {
                        ForEach(PlaybackPreferences.seekSteps,id:\.self){value in Text("\(Int(value)) secondi").tag(value)}
                    }
                    if #available(iOS 17.0,*) {
                        Text("Il telecomando compare automaticamente sulla schermata di blocco se iOS consente le attività in tempo reale. Il titolo del video è visibile.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if #available(iOS 18.0,*) {
                        Text("Nel Centro di Controllo tieni premuto uno spazio vuoto, tocca Aggiungi un controllo e cerca Cast Bridge. Puoi aggiungere Play e pausa TV e Stop TV anche alla schermata di blocco.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    LabeledContent("Versione installata",value:updater.currentLabel)
                    Toggle("Aggiornamenti automatici",isOn:$automaticUpdates)
                    UpdateStorePicker(updater:updater).onAppear {updater.detectStores()}
                    Button {Task{await updater.check()}} label:{
                        HStack{Text("Controlla aggiornamenti");if updater.busy{Spacer();ProgressView()}}
                    }.disabled(updater.busy)
                    Text(updater.message).font(.footnote).foregroundStyle(.secondary)
                    if let update=updater.available {
                        Text("Versione \(update.version) (\(update.build))").font(.headline)
                        if !update.notes.isEmpty {DisclosureGroup("Novità"){Text(update.notes).font(.footnote)}}
                        if let store=updater.selected {
                            Button("Aggiorna con \(store.title)"){updater.install()}.disabled(updater.busy)
                        }
                        Link("Scarica IPA da GitHub",destination:update.ipa)
                    }
                } header:{Text("Aggiornamenti")} footer:{Text("In modalità automatica, AltStore Classic 2.2 o successivo ha la precedenza su SideStore. AltStore PAL non è supportato. A riproduzione ferma hai 10 secondi per rimandare. Completa la firma e l’installazione nello store scelto.")}
#if CAST_R8_INPLACE
                Section("Copia delle preferenze") {
                    NavigationLink("Esporta o ripristina preferenze") { CastPreferencesArchiveView() }
                }
#endif
                Section("Memoria locale") {
                    LabeledContent("Cache sottotitoli",value:ByteCountFormatter.string(fromByteCount:Int64(cast.captionCacheBytes),countStyle:.file))
                    Button("Svuota cache sottotitoli",role:.destructive){confirmCacheClear=true}
                    if let notice=cast.captionCacheMessage{Text(notice).font(.footnote).foregroundStyle(.secondary)}
                }
                Section {
                    Button("Ripristina serie e preferenze tracce",role:.destructive) { confirmReset=true }
                } footer: { Text("Ripristina serie, lingue e priorità dei sottotitoli. Configurazioni delle sorgenti, aspetto dei sottotitoli e progressi di visione restano salvati. Le nuove preferenze si applicano alle prossime selezioni.") }
            }.navigationTitle("Preferenze").toolbar {ToolbarItem(placement:.confirmationAction){Button("Fine"){dismiss()}}}
        }
        .onAppear{cast.refreshCaptionCacheInfo()}
        .onChange(of:autoplay){enabled in if !enabled,cast.upcomingEpisode != nil{cast.cancelUpcomingEpisode()}}
        .onChange(of:sourceOrder){_ in cast.reorderSources()}
        .onChange(of:sourceResolution){_ in cast.reorderSources()}
        .onChange(of:automaticUpdates){_ in Task{await updater.checkIfNeeded()}}
        .confirmationDialog("Svuotare la cache sottotitoli?",isPresented:$confirmCacheClear,titleVisibility:.visible){
            Button("Svuota cache",role:.destructive){cast.clearCaptionCache()}
            Button("Annulla",role:.cancel){}
        } message:{Text("Le prossime tracce verranno preparate di nuovo. Il video e i sottotitoli già attivi continuano.")}
        .sheet(isPresented:$showAppearance) { SubtitleAppearanceView().environmentObject(cast) }
        .confirmationDialog("Ripristinare serie e preferenze tracce?",isPresented:$confirmReset,titleVisibility:.visible) {
            Button("Ripristina preferenze",role:.destructive) { PlaybackPreferences.resetAppSettings() }
            Button("Annulla",role:.cancel) {}
        }
    }
    @ViewBuilder private func languages(disabled:Bool)->some View {
        Text(disabled ? "Dal collegamento Stremio":"Dalla sorgente").tag("auto")
        if disabled {Text("Disattivati").tag("none")}
        ForEach(["en","it","fr","de","es","ja","ko","pt","zh","ru"],id:\.self) {code in
            Text(Locale(identifier:"it").localizedString(forLanguageCode:code) ?? code).tag(code)
        }
        let current=disabled ? subtitle:audio
        if !["en","it","fr","de","es","ja","ko","pt","zh","ru","none","auto"].contains(current) {Text(current).tag(current)}
    }
}

#if CAST_R8_INPLACE
private struct CastPreferencesArchiveFile:FileDocument {
    static var readableContentTypes:[UTType] { [.json] }
    let bytes:Data
    init(_ bytes:Data) { self.bytes=bytes }
    init(configuration:ReadConfiguration)throws {
        guard let data=configuration.file.regularFileContents,
              data.count <= CastPreferencesArchive.maxBytes else { throw CastPreferencesArchive.Invalid.format }
        bytes=data
    }
    func fileWrapper(configuration:WriteConfiguration)throws -> FileWrapper {
        FileWrapper(regularFileWithContents:bytes)
    }
}

private struct CastPreferencesArchiveView:View {
    @State private var document:CastPreferencesArchiveFile?
    @State private var pending:Data?
    @State private var importing=false
    @State private var exporting=false
    @State private var confirm=false
    @State private var notice=""
    var body:some View {
        Form {
            Section {
                Button("Salva preferenze in File") {
                    do {
                        document=CastPreferencesArchiveFile(try CastPreferencesArchive.pack())
                        exporting=true
                    } catch { notice="Non ho creato il file delle preferenze." }
                }
                Button("Importa preferenze da File") { importing=true }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            } footer: {
                Text("Salva alcune preferenze, tra cui lingue supportate, riproduzione automatica e salto. Non è un backup dell’app: non include account, accessi, cronologia o link.")
            }
        }
        .navigationTitle("Copia delle preferenze")
        .fileExporter(isPresented:$exporting,document:document,contentType:.json,
                      defaultFilename:"CastBridge-Preferenze") { result in
            if case .success = result { notice="Preferenze esportate." }
            else { notice="Esportazione non completata." }
            document=nil
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            pending=nil
            do {
                let url=try result.get()
                let scoped=url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let reader=try FileHandle(forReadingFrom:url)
                defer { try? reader.close() }
                guard let data=try reader.read(upToCount:CastPreferencesArchive.maxBytes+1),
                      try CastPreferencesArchive.count(data)>0 else { throw CastPreferencesArchive.Invalid.format }
                pending=data;confirm=true
            } catch { notice="Nessuna preferenza importata. Il file è vuoto o non compatibile." }
        }
        .confirmationDialog("Applicare le preferenze dal file?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Applica preferenze") {
                defer { pending=nil }
                guard let pending else { return }
                do { try CastPreferencesArchive.restore(pending);notice="Preferenze applicate." }
                catch { notice="Nessuna preferenza applicata." }
            }
            Button("Annulla",role:.cancel) { pending=nil }
        }
    }
}
#endif

private struct StremioSettingsView:View {
    @ObservedObject private var sync=StremioSync.shared
    @State private var email=""
    @State private var password=""
    @State private var showLogin=false
    @State private var confirmDisconnect=false
    @State private var confirmRemote=false
    @AppStorage("cast.stremio.resume") private var remoteResume=true
    var body:some View {
        Form {
            if sync.connected {
                Section("Account") {
                    Text(sync.accountLabel)
                    Toggle("Sincronizza con Stremio",isOn:Binding(get:{sync.enabled},set:{sync.setEnabled($0)}))
                    Toggle("Usa il punto di ripresa da Stremio",isOn:$remoteResume).disabled(!sync.enabled)
                    Button("Ripeti accesso"){showLogin=true}
                    Button("Disconnetti",role:.destructive){confirmDisconnect=true}
                }
            }
            if !sync.connected || showLogin {
                Section {
                    TextField("Email Stremio",text:$email).textContentType(.username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password Stremio",text:$password).textContentType(.password)
                    Button {
                        let address=email,secret=password;password=""
                        Task{if await sync.connect(email:address,password:secret){showLogin=false}}
                    } label:{HStack{Text("Collega e sincronizza");if sync.busy{Spacer();ProgressView()}}}
                        .disabled(sync.busy || email.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || password.isEmpty)
                } header:{Text("Accesso Stremio")} footer:{Text("Usa email e password di Stremio. La password non viene salvata. Confermando l’accesso attivi la sincronizzazione di visti e punto di ripresa; puoi disattivarla qui in qualsiasi momento.")}
            }
            Section {
                Text(sync.message)
                if let last=sync.lastSynced {LabeledContent("Ultima verifica",value:last.formatted(date:.omitted,time:.shortened))}
                if sync.pending>0 {LabeledContent("Aggiornamenti in attesa",value:String(sync.pending))}
                if sync.enabled {Button("Sincronizza ora"){sync.flush(force:true)}}
                if sync.conflicts>0 {
                    Button("Mantieni i dati Stremio in conflitto"){confirmRemote=true}
                }
            } header:{Text("Stato")} footer:{Text("Per i contenuti IMDb, salva il punto confermato dalla TV e segna visto dopo il 70% di visione effettiva o alla fine. Salti e pause non contano come tempo guardato. Gli invii vengono riletti da Stremio prima della conferma; senza rete restano in coda. I dati remoti più recenti sono conservati. La lettura del punto remoto avviene alla prossima scelta di una sorgente.")}
        }.navigationTitle("Stremio")
        .onDisappear{password=""}
        .confirmationDialog("Disconnettere Stremio?",isPresented:$confirmDisconnect,titleVisibility:.visible){
            Button("Disconnetti",role:.destructive){sync.disconnect()}
            Button("Annulla",role:.cancel){}
        } message:{Text("Rimuove l’accesso e gli aggiornamenti ancora in coda su questo iPhone. La libreria Stremio rimane salvata.")}
        .confirmationDialog("Mantenere i dati Stremio?",isPresented:$confirmRemote,titleVisibility:.visible){
            Button("Mantieni Stremio"){sync.discardConflicts()}
            Button("Annulla",role:.cancel){}
        } message:{Text("Ignora solo gli aggiornamenti locali in conflitto. Gli altri progressi in attesa rimangono in coda.")}
    }
}

private struct EpisodePickerView:View {
    @EnvironmentObject private var cast:CastController
    @Environment(\.dismiss) private var dismiss
    @State private var season:Int?
    private var seasons:[Int] {
        let values=Set(cast.orderedEpisodes.compactMap(\.season))
        return values.sorted {left,right in
            if left==0 || right==0{return left != 0 && right==0}
            return left<right
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if !seasons.isEmpty {
                    Section {
                        Picker("Stagione",selection:$season) {
                            ForEach(seasons,id:\.self){value in
                                Text(value==0 ? "Speciali":"Stagione \(value)").tag(Optional(value))
                            }
                        }.pickerStyle(.menu)
                    }
                }
                Section {
                    ForEach(cast.orderedEpisodes.filter{$0.season==season}){episode in
                        Button {
                            if cast.selectEpisode(episode.id){dismiss()}
                        } label:{
                            HStack(alignment:.top,spacing:12) {
                                VStack(alignment:.leading,spacing:4) {
                                    Text("Puntata \(episode.episode ?? 0)").font(.subheadline.weight(.semibold))
                                    if !episode.title.isEmpty {Text(episode.title).font(.subheadline).foregroundStyle(.secondary)}
                                }
                                Spacer(minLength:0)
                                if episode.id==cast.currentEpisodeID {
                                    Image(systemName:"checkmark.circle.fill").foregroundStyle(CastPalette.accent)
                                        .accessibilityLabel("Puntata corrente")
                                }
                            }.padding(.vertical,5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .disabled(episode.id==cast.currentEpisodeID || cast.episodeBusy || cast.busy || cast.loading)
                    }
                } footer:{
                    Text("Il cambio mantiene la puntata attuale finché sono disponibili le nuove sorgenti. Le preferenze audio e sottotitoli restano applicate.")
                }
                if let issue=cast.episodeIssue {Text(issue).font(.footnote).foregroundStyle(.orange)}
            }
            .navigationTitle("Episodi").navigationBarTitleDisplayMode(.inline)
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("Fine"){dismiss()}}}
            .onAppear{season=cast.orderedEpisodes.first{$0.id==cast.currentEpisodeID}?.season ?? seasons.first}
            .onChange(of:seasons){values in if season.map({!values.contains($0)}) ?? true{season=values.first}}
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }
}


