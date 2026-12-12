import SwiftUI
import UIKit

enum CastPalette {
    static let background = Color(red:0.045,green:0.052,blue:0.065)
    static let surface = Color(red:0.078,green:0.089,blue:0.108)
    static let accent = Color(red:0.65,green:0.87,blue:0.79)
}

struct ContentView: View {
    @EnvironmentObject private var cast: CastController
    @Environment(\.scenePhase) private var updatePhase
    @AppStorage("cast.updates.automatic") private var autoUpdate=true
    private var allowUpdatePrompt:Bool {
        autoUpdate && updatePhase == .active && !cast.blocksAutomaticUpdate &&
        !showPreferences && !showEpisodes && !cast.showSetup && !showTrackOptions &&
        !showSubtitleAppearance && !showOnlineSubtitles && !showSubtitleSync &&
        trackPicker == nil && !diagnosticsCopied
    }
    @State private var showTrackOptions = false
    @State private var showSubtitleAppearance = false
    @State private var showOnlineSubtitles = false
    @State private var autoStartSubtitles = false
    @State private var showSubtitleSync = false
    @State private var diagnosticsCopied = false
    @State private var showPreferences=false
    @State private var showEpisodes=false
    @State private var trackPicker:TrackPickerSnapshot?
    @State private var pendingTrackAction:TrackPickerAction?
    @ObservedObject private var updater=AppUpdater.shared
    @AppStorage("cast.controls.seekStep") private var storedSeekStep=30.0
    private var configuredSeekStep:Double {PlaybackPreferences.seekSteps.contains(storedSeekStep) ? storedSeekStep:30}
    private func bufferingBanner(_ notice:BufferingConnectionNotice) -> some View {
        let title:String, detail:String, icon:String
        switch notice {
        case .phoneOffline:
            title="Connessione iPhone non disponibile"
            detail="L’iPhone segnala di non avere una rete disponibile. Controlla il Wi‑Fi e che la TV sia sulla stessa rete."
            icon="wifi.slash"
        case .receiverTransport:
            title="Problema di collegamento al Chromecast"
            detail="L’app ha rilevato un errore di rete mentre inviava il video alla TV. Controlla il Wi‑Fi o il cavo di rete del Chromecast."
            icon="wifi.exclamationmark"
        case .undetermined:
            title="Buffering: causa non identificata"
            detail="L’app non può stabilire se dipende dalla rete, dalla sorgente o dall’elaborazione del video."
            icon="info.circle"
        }
        return VStack(alignment:.leading,spacing:6) {
            Label(title,systemImage:icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(notice == .undetermined ? Color.secondary : Color.orange)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).castCard()
            .accessibilityElement(children:.combine)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    header
                    Button {cast.returnToStremio()} label:{
                        Label("Torna a Stremio",systemImage:"arrow.uturn.backward")
                            .font(.subheadline.weight(.medium)).padding(.vertical,6)
                    }.buttonStyle(.plain).foregroundStyle(CastPalette.accent)
                    HStack(alignment:.top,spacing:10) {
                        if cast.busy || cast.loading { ProgressView().controlSize(.small).padding(.top,2) }
                        Text(cast.message).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if let notice=cast.bufferingConnectionNotice { bufferingBanner(notice) }
                    if cast.subtitleDownloadBusy {
                        HStack(spacing:8){ProgressView().controlSize(.small);Text(cast.subtitlePreparation).font(.footnote).foregroundStyle(.secondary)}
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if cast.awaitingQualityChoice { qualityOptions }
                    else if cast.remotePreparing && !cast.subtitleDownloadBusy {
                        HStack { ProgressView(); Text(cast.remoteActionLabel).font(.footnote) }
                    }
                    if let issue = cast.playbackIssue {
                        Label(issue,systemImage:"exclamationmark.circle").font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true).castCard()
                    }
                    if let warning = cast.subtitlePlaybackWarning {
                        Button { showTrackOptions = true } label: {
                            Label(warning,systemImage:"captions.bubble").font(.subheadline).foregroundStyle(.orange).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true).castCard()
                        }.buttonStyle(.plain)
                    }
                    if cast.canRetryEmbeddedText { Button("Riprova sottotitoli dal file"){cast.retryEmbeddedText()} }
                    StremioSyncPrompt()
                    if cast.isSeries { episodeControls }
                    if let source = cast.selectedSource { sourceCard(source) }
                    else if !cast.sources.isEmpty { sourcesCard }
                    else { emptyState }
                    if cast.hasLoaded || cast.playing || (cast.loading && cast.duration > 0) { playerCard }
                    if let media = cast.prepared {
                        optionsCard(media)
                        if !cast.hasLoaded && !cast.awaitingQualityChoice { playButton }
                    }
                }.padding(.horizontal,22).padding(.top,20).padding(.bottom,32)
                    .frame(maxWidth:600).frame(maxWidth:.infinity)
            }.background(CastPalette.background).toolbar(.hidden,for:.navigationBar)
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
            .task(id:updatePhase) {
                if updatePhase == .active { await updater.checkIfNeeded() }
            }
            .overlay {
                if allowUpdatePrompt,let version=updater.automaticOffer {
                    AutomaticUpdatePrompt(version:version,cast:cast,updater:updater).id(version)
                }
            }
            .sheet(isPresented:$showPreferences) { AppPreferencesView().environmentObject(cast) }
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
                pendingTrackAction=nil;trackPicker=nil
                showTrackOptions = false; showSubtitleAppearance = false; showOnlineSubtitles = false; showSubtitleSync = false
            }
            .alert("Diagnostica copiata",isPresented:$diagnosticsCopied) {
                Button("OK",role:.cancel) { }
            } message: {
                Text("Incollala nella chat con Codex. Contiene gli ultimi 2 minuti, senza link personali o credenziali.")
            }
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
                if cast.episodeBusy {ProgressView()}
                Button {cast.moveEpisode(1)} label:{Label("Successivo",systemImage:"forward.end")}
                    .disabled(cast.adjacentEpisode(1)==nil || cast.episodeBusy || cast.busy || cast.loading)
            }
            if cast.episodeIssue==nil,cast.fallbackEpisode != nil,cast.playbackIssue != nil {Button("Continua da Stremio"){cast.openEpisodeInStremio()}}
            if let issue=cast.episodeIssue {
                Text(issue).font(.footnote).foregroundStyle(.orange)
                if cast.fallbackEpisode != nil {Button("Continua da Stremio"){cast.openEpisodeInStremio()}}
                else {Button("Ricarica episodi"){cast.refreshEpisodes()}}
            }
        }.castCard()
    }
    private var header: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:6) {
                Text("Cast Bridge").font(.title2.weight(.semibold)).tracking(-0.6)
                HStack(spacing:6) {
                    Circle().fill(cast.connected ? CastPalette.accent : Color.gray).frame(width:5,height:5)
                    Text(cast.connected ? cast.deviceName : cast.hasLoaded ? "Ricollego i controlli…" : "Collega una TV").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                cast.copyDiagnostics(); diagnosticsCopied = true
            } label: {
                Image(systemName:"terminal").font(.system(size:17)).frame(width:44,height:44).background(.white.opacity(0.045),in:Circle())
            }.foregroundStyle(.white).accessibilityLabel("Codex: copia diagnostica")
            Menu {
                if let update=updater.available {
                    if let store=updater.selected {
                        Button("Aggiorna a \(update.version) con \(store.title)") { updater.install() }.disabled(updater.busy)
                    } else {
                        Button("Aggiornamento disponibile · \(update.version)") { showPreferences=true }
                    }
                }
                Button("Preferenze app") { showPreferences=true }
                Button { showSubtitleAppearance = true } label: { Label("Aspetto sottotitoli",systemImage:"textformat.size") }
                Button { cast.showSetup = true } label: { Label("Configura sorgenti",systemImage:"link") }
                Link("Componenti open source",destination:URL(string:"https://github.com/DonPick98/stremio-cast-bridge-ios/blob/main/THIRD_PARTY_NOTICES.md")!)
            } label: {
                Image(systemName:"slider.horizontal.3").font(.system(size:17)).frame(width:44,height:44).background(.white.opacity(0.045),in:Circle())
                    .overlay(alignment:.topTrailing) {
                        if updater.available != nil { Circle().fill(Color.orange).frame(width:10,height:10).padding(3) }
                    }
            }.foregroundStyle(.white).accessibilityLabel("Impostazioni")
            CastButton().frame(width:44,height:44).accessibilityLabel("Connetti Chromecast")
        }
    }
    private func sourceCard(_ source: AddonStream) -> some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.firstTextBaseline) { sectionLabel("Sorgente"); Spacer(); sizeBadge(source) }
            Text(sourceTitle(source)).font(.headline.weight(.medium)).lineLimit(3).lineSpacing(3)
            HStack {
                Text(source.name ?? "Sorgente selezionata").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button { cast.changeSource() } label: { HStack(spacing:5) { Text("Cambia"); Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)) } }.font(.caption.weight(.medium))
            }
        }.castCard()
    }
    private var sourcesCard: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack { sectionLabel("Scegli la sorgente"); Spacer(); Text("\(cast.sources.count)").font(.caption).foregroundStyle(.tertiary) }.padding(.bottom,10)
            Text(cast.sourceVideoReceiverModel == nil
                 ? "Stima video per Chromecast classico. Audio e sottotitoli esclusi."
                 : "Stima video dai dati della fonte. Audio e sottotitoli esclusi.")
                .font(.caption2).foregroundStyle(.secondary).padding(.bottom,5)
            ForEach(Array(cast.sources.enumerated()),id:\.offset) { item in
                Button { cast.choose(item.element) } label: {
                    HStack(spacing:12) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(sourceTitle(item.element)).font(.subheadline.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                            Text(item.element.name ?? "Sorgente").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            if item.element.videoCompatibilityHint?.mayCopy(on:cast.sourceVideoReceiverModel) == true {
                                Label("Video compatibile",systemImage:"checkmark.circle")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal,7).padding(.vertical,4)
                                    .background(.green.opacity(0.13),in:Capsule())
                                    .accessibilityLabel("Video probabilmente compatibile")
                            }
                        }
                        Spacer(minLength:0)
                        sizeBadge(item.element).frame(width:90,alignment:.trailing)
                        Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.tertiary)
                    }.padding(.vertical,12).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if item.offset < cast.sources.count-1 { Divider().overlay(.white.opacity(0.03)) }
            }
        }.castCard()
    }
    private var playerCard: some View {
        VStack(spacing:20) {
            HStack { sectionLabel("Sulla tua TV"); Spacer(); Text(cast.playing ? "In riproduzione" : "TV collegata").font(.caption).foregroundStyle(.secondary) }
            VStack(spacing:0) {
                Slider(value:Binding(get:{ min(max(0,cast.position),max(1,cast.duration)) },set:{ cast.position = $0 }),in:0...max(1,cast.duration),onEditingChanged:{ editing in
                    cast.userSeeking = editing
                    if !editing { cast.seek(to:cast.position) }
                }).disabled(cast.duration <= 0)
                HStack { Text(playbackTime(cast.position)); Spacer(); Text(playbackTime(cast.duration)) }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing:36) {
                Button { cast.seek(to:cast.position-configuredSeekStep) } label: { VStack(spacing:2){Image(systemName:"gobackward").font(.system(size:24));Text("\(Int(configuredSeekStep))s").font(.caption2)}.frame(width:48,height:48) }.accessibilityLabel("Indietro di \(Int(configuredSeekStep)) secondi")
                Button { cast.togglePlayback() } label: {
                    Image(systemName:cast.playing ? "pause.fill" : "play.fill").font(.system(size:24,weight:.semibold)).foregroundStyle(CastPalette.background)
                        .frame(width:70,height:70).background(Color.white,in:Circle())
                }.accessibilityLabel(cast.playing ? "Pausa" : "Riprendi")
                Button { cast.seek(to:cast.position+configuredSeekStep) } label: { VStack(spacing:2){Image(systemName:"goforward").font(.system(size:24));Text("\(Int(configuredSeekStep))s").font(.caption2)}.frame(width:48,height:48) }.accessibilityLabel("Avanti di \(Int(configuredSeekStep)) secondi")
            }.foregroundStyle(.white).buttonStyle(.plain)
            HStack(spacing:12) {
                Image(systemName:"speaker.fill").font(.caption2).foregroundStyle(.secondary)
                Slider(value:$cast.volume,in:0...1,onEditingChanged:{ editing in
                    cast.userAdjustingVolume = editing
                    if !editing { cast.setVolume(cast.volume) }
                }).tint(.white.opacity(0.55))
                Image(systemName:"speaker.wave.3.fill").font(.caption2).foregroundStyle(.secondary)
            }
            if cast.deviceMuted {
                Button { cast.unmuteDevice() } label: { Label("Riattiva audio Chromecast",systemImage:"speaker.slash") }.font(.subheadline)
            }
            HStack {
                if !cast.localProcessing { Button("Controlli TV") { cast.openControls() } }
                Spacer()
                Button("Interrompi") { cast.stopPlayback() }
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }.castCard()
    }
    private func optionsCard(_ media: RDPreparedMedia) -> some View {
        VStack(spacing:0) {
            HStack(spacing:16) {
                Button { trackPicker=TrackPickerSnapshot(cast:cast,media:media,audio:true) }
                    label: { quickTrackLabel("Audio",selection:audioSummary(media),icon:"waveform") }
                    .buttonStyle(.plain)
                Divider().frame(height:40)
                Button { trackPicker=TrackPickerSnapshot(cast:cast,media:media,audio:false,actions:cast.canTrySeparateText ? [.separate,.auto,.online,.sync] : [.auto,.online,.sync]) }
                    label: { quickTrackLabel("Sottotitoli",selection:subtitleSummary(media),icon:"captions.bubble") }
                    .buttonStyle(.plain)
            }.padding(.vertical,18).id(cast.sourceRevision)
            Button { showTrackOptions = true } label: { optionRow(icon:"slider.horizontal.3",title:"Opzioni di riproduzione",detail:"Real-Debrid, audio e sottotitoli") }.buttonStyle(.plain)
            Divider().padding(.leading,38)
            Button { showSubtitleAppearance = true } label: { optionRow(icon:"textformat.size",title:"Aspetto sottotitoli",detail:"Anteprima e preferenze") }.buttonStyle(.plain)
            Divider()
            VStack(alignment:.leading,spacing:6) {
                Text("Sorgente · \(media.videoDescription)")
                Label(cast.deliveryLabel,systemImage:cast.localProcessing ? "iphone" : "play.tv")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(cast.processingDetail)
            }.font(.footnote).foregroundStyle(.secondary).padding(.vertical,14).frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.horizontal,20).background(CastPalette.surface,in:RoundedRectangle(cornerRadius:24))
    }
    private func finishTrackAction() {
        let action=pendingTrackAction;pendingTrackAction=nil
        if action == .online || action == .auto { autoStartSubtitles = action == .auto; showOnlineSubtitles=true }
        else if action == .sync { showSubtitleSync=true }
        else if action == .separate { cast.trySeparateText() }
    }
    private var qualityOptions:some View {
        VStack(alignment:.leading,spacing:12) {
            Label("Mantieni la qualità originale",systemImage:"film")
                .font(.headline)
            Text("Puoi cambiare sorgente o traccia. La conversione può ridurre risoluzione e qualità e alterare l’HDR.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button { cast.changeSource() } label: {
                Label("Scegli un’altra sorgente",systemImage:"rectangle.stack")
            }
            if cast.canOfferRemote {
                Button { cast.useRemoteConversion() } label: {
                    if cast.remotePreparing { ProgressView() }
                    else {Label("Converti su Real-Debrid",systemImage:"cloud")}
                }.disabled(!cast.canChangeDelivery)
                Text("La TV riceve il video da Real-Debrid. L’iPhone invia separatamente i sottotitoli di testo.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !cast.canOfferRemote {
                Text("Dai prossimi video, mantieni il file originale quando la TV lo legge direttamente. Altrimenti, con questa opzione attiva, prova prima la conversione sul server.")
                Text(cast.remoteOptionHint)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button { cast.allowLocalConversion() } label: {
                Label("Consenti conversione su iPhone",systemImage:"iphone")
            }.disabled(!cast.connected || cast.remotePreparing)
            Text("Solo per questa sorgente. Restano disponibili le tracce del file.")
                .font(.footnote).foregroundStyle(.secondary)
        }.buttonStyle(.plain).foregroundStyle(CastPalette.accent).castCard()
    }
    private var playButton: some View {
        Button { cast.load(preservePosition:cast.hasLoaded) } label: {
            HStack(spacing:9) { Image(systemName:"play.rectangle"); Text(cast.loading ? "Attendo la TV…" : "Riproduci sulla TV") }.font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,17)
        }.buttonStyle(.plain).foregroundStyle(CastPalette.background).background(Color.white,in:RoundedRectangle(cornerRadius:18))
            .opacity(!cast.connected || cast.busy || cast.loading ? 0.45 : 1).disabled(!cast.connected || cast.busy || cast.loading || cast.episodeBusy || cast.selectedAudio.isEmpty)
    }
    private func quickTrackLabel(_ title:String,selection:String,icon:String) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label(title,systemImage:icon).font(.subheadline.weight(.medium))
            HStack(spacing:4) {
                Text(selection).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength:0)
                Image(systemName:"chevron.down").font(.caption2)
            }.font(.caption).foregroundStyle(CastPalette.accent)
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            .accessibilityElement(children:.combine)
    }
    private var emptyState: some View {
        VStack(spacing:16) {
            Image(systemName:"tv").font(.system(size:38,weight:.ultraLight)).foregroundStyle(CastPalette.accent).padding(.top,15)
            VStack(spacing:7) {
                Text("Apri un film da Stremio").font(.headline.weight(.medium))
                Text("La sorgente e i controlli compariranno qui.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.padding(.vertical,26).frame(maxWidth:.infinity).castCard()
    }
    private func sizeBadge(_ source: AddonStream) -> some View {
        Text(source.fileSizeLabel == "Dimensione non disponibile" ? "Non disponibile" : source.fileSizeLabel)
            .font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(CastPalette.accent).multilineTextAlignment(.trailing).accessibilityLabel("Dimensione: " + source.fileSizeLabel)
    }
    private func optionRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing:14) {
            Image(systemName:icon).font(.system(size:17)).foregroundStyle(.secondary).frame(width:22)
            VStack(alignment:.leading,spacing:4) { Text(title).font(.subheadline.weight(.medium)); Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            Spacer(minLength:4)
            Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.tertiary)
        }.padding(.vertical,18).contentShape(Rectangle())
    }
    private func sectionLabel(_ title: String) -> some View { Text(title.uppercased()).font(.system(size:10,weight:.semibold)).tracking(1.3).foregroundStyle(.secondary) }
    private func audioSummary(_ media: RDPreparedMedia) -> String {
        guard let track = media.audio.first(where:{$0.key == cast.selectedAudio}) else {
            return media.audioCodecsDescription.isEmpty ? "Audio del file" : "Audio del file · " + media.audioCodecsDescription
        }
        return trackLanguage(track)
    }
    private func subtitleSummary(_ media: RDPreparedMedia) -> String {
        if cast.selectedSubtitle == "none" { return "Sottotitoli disattivati" }
        if cast.selectedSubtitle == "embedded" { return cast.embeddedSubtitleLabel }
        if cast.selectedSubtitle == "external" { return cast.externalSubtitleLabel }
        return media.subtitles.first(where:{$0.key == cast.selectedSubtitle}).map(trackLanguage) ?? "Sottotitoli"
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
                if !snapshot.actions.isEmpty {
                    Section {
                        ForEach(snapshot.actions) { action in
                            Button { onAction(action);dismiss() } label: { Label(action.title,systemImage:action.icon) }
                        }
                    }
                }
                Section(snapshot.audio ? "Tracce audio":"Tracce sottotitoli") {
                    ForEach(snapshot.choices) { choice in
                        Button { onSelect(choice.id);dismiss() } label: {
                            HStack(spacing:12) {
                                Text(choice.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                Spacer(minLength:8)
                                if choice.id == snapshot.selected { Image(systemName:"checkmark").foregroundStyle(CastPalette.accent) }
                            }.padding(.vertical,6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("track-choice-"+choice.id)
                            .accessibilityAddTraits(choice.id == snapshot.selected ? .isSelected:[])
                    }
                }
            }.listStyle(.insetGrouped)
                .navigationTitle(snapshot.audio ? "Audio":"Sottotitoli")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Chiudi") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(CastPalette.accent)
    }
}

private struct DeliveryOptions:View {
    @AppStorage("cast.remote.prefer") private var preferRemote=false
    @EnvironmentObject private var cast:CastController
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        Section {
            Label(cast.deliveryLabel,systemImage:cast.localProcessing ? "iphone":"play.tv")
                .font(.subheadline)
            Toggle("Preferisci Real-Debrid",isOn:$preferRemote)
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
                    DeliveryOptions()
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
                        if cast.subtitleDownloadBusy { HStack { ProgressView(); Text(cast.subtitlePreparation).font(.footnote) } }
                        if let issue = cast.subtitleIssue {
                            Text(issue).font(.footnote).foregroundStyle(.orange)
                            Button("Riprova sottotitoli"){cast.retryIndependentCaptions()}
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
                        Label("Formato automatico",systemImage:"wand.and.stars")
                        Text(cast.processingDetail).font(.footnote).foregroundStyle(.secondary)
                    } header: { Text("Riproduzione") } footer: { Text("L’app adatta audio, contenitore e video quando necessario. Durante l’adattamento l’iPhone deve restare collegato alla rete Wi-Fi della TV.") }
                    Section {
                        DisclosureGroup("Dettagli sorgente") {
                            Text(cast.selectedSource?.displayName ?? "Sorgente").font(.caption).textSelection(.enabled)
                            Text(media.videoDescription).font(.caption).foregroundStyle(.secondary)
                            if let source = cast.selectedSource { LabeledContent("Dimensione",value:source.fileSizeLabel) }
                            Button("Esporta sottotitoli dal file") { cast.extractEmbeddedSubtitles() }.disabled(cast.busy || cast.loading)
                            if let file = cast.subtitleFile { ShareLink("Condividi sottotitoli",item:file) }
                        }
                    }
                }
            }.navigationTitle("Opzioni di riproduzione").navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge:.bottom) {
                    if !cast.hasLoaded {
                    Button { cast.load(preservePosition:cast.hasLoaded); dismiss() } label: {
                        Text(cast.loading ? "Verifica e caricamento…" : cast.hasLoaded ? "Applica modifiche" : "Riproduci sulla TV").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,15)
                    }.buttonStyle(.plain).foregroundStyle(.black).background(.white,in:RoundedRectangle(cornerRadius:16))
                        .opacity(!cast.connected || cast.busy || cast.loading ? 0.45 : 1)
                        .disabled(!cast.connected || cast.busy || cast.loading || cast.selectedAudio.isEmpty)
                        .padding(.horizontal,20).padding(.vertical,12).background(.ultraThinMaterial)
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
                    if let issue = cast.subtitleIssue { Text(issue).font(.footnote).foregroundStyle(.orange) }
                    ForEach(visible(cast.onlineSubtitles)) { subtitleRow($0) }
                    if !cast.subtitleSearchBusy && visible(cast.onlineSubtitles).isEmpty { Text("Nessuna versione in questa lingua. Prova un’altra lingua o aggiorna l’elenco.").font(.footnote).foregroundStyle(.secondary) }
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
                .onChange(of:cast.subtitleDownloadBusy) { active in if !active, chosenID != nil, cast.selectedOnlineSubtitleID == chosenID, cast.subtitleIssue == nil { dismiss() } }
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
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let n = Int(seconds)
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
    @EnvironmentObject private var controls:CastController
    @AppStorage("cast.controls.panel") private var controlsPanel=false
    @EnvironmentObject private var cast:CastController
    @State private var showAppearance=false
    @State private var confirmReset=false
    @State private var confirmControlReset=false
    @State private var confirmCacheClear=false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cast.background.extended") private var extendedProcessing=false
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
    @AppStorage("cast.sources.order") private var sourceOrder="addon"
    @AppStorage("cast.sources.resolution") private var sourceResolution=0
    @ObservedObject private var updater=AppUpdater.shared
    var body:some View {
        NavigationStack {
            Form {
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
                Section {
                    Picker("Audio preferito",selection:$audio) {languages(disabled:false)}
                    Picker("Sottotitoli preferiti",selection:$subtitle) {languages(disabled:true)}
                } header:{Text("Lingue")} footer:{Text("Le preferenze si applicano alle prossime selezioni. Puoi cambiare traccia per il video corrente dal player.")}

                Section {
                    Picker("Risoluzione preferita",selection:$sourceResolution) {
                        Text("Dall’add-on").tag(0)
                        Text("Fino a 720p").tag(720)
                        Text("Fino a 1080p").tag(1080)
                        Text("Fino a 2160p").tag(2160)
                    }
                    Picker("Ordine per dimensione",selection:$sourceOrder) {
                        Text("Dall’add-on").tag("addon")
                        Text("Più piccole prima").tag("small")
                        Text("Più grandi prima").tag("large")
                    }
                    Button("Ripristina ordine sorgenti"){SourcePreferences.reset()}
                } header:{Text("Sorgenti")} footer:{Text("Ordina le sorgenti senza nasconderle. Usa risoluzione e dimensione quando riconoscibili; i dati mancanti rimangono visibili. Vale anche per i tentativi automatici equivalenti. Non cambia il video già avviato né la qualità di conversione.")}
                Section("Stremio") {
                    NavigationLink("Libreria e punto di ripresa"){StremioSettingsView()}
                }
                Section("Controlli") {
                    Picker("Salto avanti e indietro",selection:$seekStep) {
                        ForEach(PlaybackPreferences.seekSteps,id:\.self){value in Text("\(Int(value)) secondi").tag(value)}
                    }
                    if #available(iOS 17.0,*) {
                        Toggle("Telecomando sulla schermata di blocco",isOn:$controlsPanel)
                            .onChange(of:controlsPanel) { _ in controls.refreshSystemControls() }
                        Text("Aggiunge una scheda con salti, pausa e stop anche nella Dynamic Island. Il titolo è visibile a schermo bloccato.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if #available(iOS 18.0,*) {
                        Text("Nel Centro di Controllo tieni premuto uno spazio vuoto, tocca Aggiungi un controllo e cerca Cast Bridge. Puoi aggiungere Play e pausa TV e Stop TV anche alla schermata di blocco.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if #available(iOS 26.0,*) {
                        Toggle("Elaborazione prolungata in background",isOn:$extendedProcessing)
                        Text("Se la trasmissione si ferma a schermo bloccato, attiva questa opzione prima di avviare il video. Quando l’iPhone elabora il film, iOS può mostrare una scheda di avanzamento e chiedere conferma. I controlli multimediali restano disponibili anche con l’opzione disattivata.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Ripristina controlli") {confirmControlReset=true}
                }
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
        .confirmationDialog("Ripristinare i controlli?",isPresented:$confirmControlReset,titleVisibility:.visible){
            Button("Ripristina"){PlaybackPreferences.resetControls()}
            Button("Annulla",role:.cancel){}
        }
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


private struct StremioSyncPrompt:View {
    @ObservedObject private var sync=StremioSync.shared
    var body:some View {
        if sync.connected && !sync.enabled {
            Button {sync.setEnabled(true)} label: {
                Label("Attiva sincronizzazione Stremio",systemImage:"arrow.triangle.2.circlepath")
                    .font(.subheadline).frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.plain).foregroundStyle(CastPalette.accent)
        }
    }
}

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


