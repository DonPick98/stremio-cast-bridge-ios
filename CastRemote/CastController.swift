import Foundation
import GoogleCast
import SwiftUI
import ActivityKit
import CryptoKit
import UIKit
import AVFAudio
import Network

@MainActor final class CastController: NSObject, ObservableObject, @preconcurrency GCKRequestDelegate, @preconcurrency GCKSessionManagerListener, @preconcurrency GCKRemoteMediaClientListener {
    @Published private(set) var episodes:[SeriesEpisode]=[]
    @Published private(set) var episodeIssue:String?
    @Published private(set) var episodeBusy=false
    @Published private(set) var fallbackEpisode:SeriesEpisode?
    @Published private(set) var upcomingEpisode:SeriesEpisode?
    @Published private(set) var autoplaySecondsRemaining=0
    private var autoplayWait:EpisodeAutoplayWait?
    private var autoplayWaitTask:Task<Void,Never>?
    private var autoplayWaitToken=UUID()
    private func clearUpcomingEpisode() {
        autoplayWaitToken=UUID()
        autoplayWaitTask?.cancel();autoplayWaitTask=nil
        autoplayWait=nil;upcomingEpisode=nil;autoplaySecondsRemaining=0
    }
    func cancelUpcomingEpisode() {
        clearUpcomingEpisode()
        message="Avvio automatico annullato. Puoi scegliere una puntata."
    }
    func startUpcomingEpisode() {
        guard let wait=autoplayWait else{return}
        let valid=wait.matches(current:currentEpisodeID,
            next:SeriesNavigation.autoplayNext(orderedEpisodes,current:currentEpisodeID)?.id,
            enabled:UserDefaults.standard.object(forKey:"cast.series.autoplay") as? Bool ?? true)
        // Consume before starting work: timer and button can never launch twice.
        clearUpcomingEpisode()
        guard valid else{return}
        selectEpisode(wait.targetID,automatic:true)
    }
    private func scheduleUpcomingEpisode() {
        clearUpcomingEpisode()
        guard let next=SeriesNavigation.autoplayNext(orderedEpisodes,current:currentEpisodeID) else{return}
        let delay=PlaybackPreferences.autoplayDelay()
        guard delay>0 else{moveEpisode(1,automatic:true);return}
        let wait=EpisodeAutoplayWait(sourceID:currentEpisodeID,targetID:next.id,
            delay:delay,now:ProcessInfo.processInfo.systemUptime)
        let token=autoplayWaitToken
        autoplayWait=wait;upcomingEpisode=next;autoplaySecondsRemaining=delay
        autoplayWaitTask=Task { [weak self] in
            let lease=CastBackgroundLease(name:"Next episode countdown") { [weak self] in
                guard let self,self.autoplayWaitToken==token else{return}
                self.cancelUpcomingEpisode()
            }
            defer{lease.end()}
            guard lease.valid || UIApplication.shared.applicationState == .active else {
                if let self,self.autoplayWaitToken==token {self.cancelUpcomingEpisode()}
                return
            }
            while !Task.isCancelled {
                guard let self,self.autoplayWaitToken==token else{return}
                guard wait.matches(current:self.currentEpisodeID,
                    next:SeriesNavigation.autoplayNext(self.orderedEpisodes,current:self.currentEpisodeID)?.id,
                    enabled:UserDefaults.standard.object(forKey:"cast.series.autoplay") as? Bool ?? true) else{
                    self.clearUpcomingEpisode();return
                }
                let remaining=wait.remaining(at:ProcessInfo.processInfo.systemUptime)
                self.autoplaySecondsRemaining=remaining
                if remaining==0 {self.startUpcomingEpisode();return}
                do{try await Task.sleep(nanoseconds:1_000_000_000)}catch{return}
            }
        }
    }
    private var episodeTask:Task<Void,Never>?
    private var episodeRequest=UUID()
    private var requireEpisodeLanguage=false
    private struct EpisodeAudioChoice {
        let source:UUID
        let revision:UUID
        let input:URL
        var selected=false
    }
    private var episodeAudioChoice:EpisodeAudioChoice?
    var episodeAudioSelectionPending:Bool {episodeAudioChoice?.selected == false}

    private struct EpisodeAutoplay {
        let content:String
        let target:SeriesEpisode
        let sources:[String:AddonStream]
        var plan:AutoplayRetryPlan
    }
    private var episodeAutoplay:EpisodeAutoplay?
    private var returnedEpisodes=Set<String>()
    private func returnToStremioAutomatically() {
        guard let target=fallbackEpisode,UIApplication.shared.applicationState == .active,
              UserDefaults.standard.object(forKey:"cast.series.autoReturn") as? Bool ?? true,
              returnedEpisodes.insert(target.id).inserted else{return}
        if returnedEpisodes.count>16{returnedEpisodes=[target.id]}
        openEpisodeInStremio()
    }
    @discardableResult private func advanceAutoplaySource(allowRetry:Bool=true)->Bool {
        guard var context=episodeAutoplay,context.content==currentEpisodeID,!hasLoaded else{return false}
        if allowRetry,let key=context.plan.next(),let source=context.sources[key] {
            episodeAutoplay=context
            choose(source,automaticEpisode:true)
            message="Provo una sorgente equivalente (\(context.plan.attempt)/\(context.plan.limit))…"
            PlaybackDiagnostics.record(.source,["phase":"autoplay_candidate","attempt":String(context.plan.attempt)])
            return true
        }
        resetPlayback();hasLoaded=false
        fallbackEpisode=context.target
        episodeIssue="Non riesco ad avviare una sorgente equivalente con le lingue richieste. Continua da Stremio o scegli un’altra sorgente."
        message="La puntata richiede una nuova sorgente."
        returnToStremioAutomatically();return true
    }
    private func autoplayMayRetry(_ error:Error)->Bool {
        if let rd=error as? RDResolverError {
            switch rd {
            case .rateLimited:return false
            case .http(let status):return AutoplayRetryPlan.permits(status:status)
            case .apiFailure(let status,_,_):return AutoplayRetryPlan.permits(status:status)
            default:break
            }
        }
        return true
    }

    var isSeries:Bool { handoff?.type=="series" }
    var currentEpisodeID:String { handoff?.id ?? "" }
    var orderedEpisodes:[SeriesEpisode] {
        guard let id=SeriesNavigation.seriesID(currentEpisodeID) else{return []}
        return SeriesNavigation.ordered(episodes,series:id,includeSpecials:UserDefaults.standard.bool(forKey:"cast.series.specials"))
    }
    func adjacentEpisode(_ direction:Int) -> SeriesEpisode? { SeriesNavigation.adjacent(orderedEpisodes,current:currentEpisodeID,direction:direction) }
    func refreshEpisodes() {
        episodeTask?.cancel();episodes=[];episodeIssue=nil
        guard isSeries,SeriesNavigation.seriesID(currentEpisodeID) != nil else{return}
        let id=currentEpisodeID
        episodeTask=Task { [weak self] in
            do {
                let videos=try await BridgeClient.shared.episodes(videoID:id)
                guard !Task.isCancelled,let self,self.currentEpisodeID==id else{return}
                self.episodes=videos
                if self.orderedEpisodes.isEmpty {self.episodeIssue="Nessun elenco episodi disponibile."}
            } catch {
                guard !Task.isCancelled,let self,self.currentEpisodeID==id else{return}
                self.episodeIssue="Elenco episodi non disponibile. Puoi riprovare."
            }
        }
    }
    func returnToStremio() {
        // This navigation does not reset or cancel the playing Cast session.
        clearUpcomingEpisode()
        openStremio(type:handoff?.type,id:handoff?.id)
    }
    private func openStremio(type:String?,id:String?) {
        let web=UserDefaults.standard.bool(forKey:"cast.series.webFallback")
        let url=StremioReturnLink.url(type:type,id:id,web:web)
        UIApplication.shared.open(url,options:[:]) { [weak self] success in
            guard !success else{return}
            Task { @MainActor [weak self] in
                if !web {
                    let fallback=StremioReturnLink.url(type:type,id:id,web:true)
                    UIApplication.shared.open(fallback,options:[:]) { [weak self] opened in
                        if !opened {Task { @MainActor [weak self] in self?.message="Non riesco ad aprire Stremio. Riprova dal pulsante."}}
                    }
                } else {self?.message="Non riesco ad aprire Stremio Web. Riprova dal pulsante."}
            }
        }
    }
    func openEpisodeInStremio() {
        if episodeAutoplay != nil && !hasLoaded {resetPlayback()}
        guard let target=fallbackEpisode else{return}
        openStremio(type:"series",id:target.id)
    }
    func moveEpisode(_ direction:Int,automatic:Bool=false) {
        guard let target=adjacentEpisode(direction) else{return}
        selectEpisode(target.id,automatic:automatic)
    }
    @discardableResult func selectEpisode(_ id:String,automatic:Bool=false)->Bool {
        guard !busy,!loading,!episodeBusy,let current=handoff,
              let target=SeriesNavigation.target(orderedEpisodes,current:currentEpisodeID,id:id),
              !automatic || SeriesNavigation.autoplayNext(orderedEpisodes,current:currentEpisodeID)?.id==target.id else{return false}
        clearUpcomingEpisode()
        let family=selectedSource?.behaviorHints?.bingeGroup
        let next=BridgeHandoff(version:current.version,status:current.status,provider:current.provider,type:current.type,id:target.id,selection:nil,subtitleLanguage:current.subtitleLanguage,externalSubtitleURL:nil)
        guard let config=configuration else{fallbackEpisode=target;episodeIssue="Configura le sorgenti oppure continua da Stremio.";if automatic{returnToStremioAutomatically()};return false}
        episodeRequest=UUID();let token=episodeRequest
        episodeBusy=true;episodeIssue=nil;fallbackEpisode=nil
        if automatic{updateActivity(status:"Preparo la prossima puntata")}
        work=Task { [weak self] in
            let owner="episode-prepare-"+UUID().uuidString
            CastAudioSession.shared.acquire(owner)
            let background=CastBackgroundLease(name:"Choose next episode") { [weak self] in
                guard let self,self.episodeRequest==token else{return}
                self.work?.cancel();self.work=nil;self.episodeBusy=false
                self.episodeIssue="iOS ha interrotto la preparazione della puntata. Puoi riprovare."
            }
            defer {
                CastAudioSession.shared.release(owner)
                background.end()
            }
            do {
                let found=try await BridgeClient.shared.sources(next,manifest:config.manifest)
                try Task.checkCancellation()
                guard let self,self.episodeRequest==token,self.currentEpisodeID==current.id else{return}
                self.episodeBusy=false
                let ranked=self.rankedSources(found)
                let matching=family.flatMap{group in group.isEmpty ? nil:ranked.first{$0.behaviorHints?.bingeGroup==group}}
                let useMatch=UserDefaults.standard.object(forKey:"cast.series.matchSource") as? Bool ?? true
                if automatic && useMatch && matching==nil {
                    self.fallbackEpisode=target;self.episodeIssue="Nessuna sorgente equivalente scelta automaticamente. Continua da Stremio o scegli l’episodio manualmente.";self.returnToStremioAutomatically();return
                }
                self.capturePosition();self.resetPlayback();self.clearSubtitleChoices()
                self.sourceResume=nil;self.handoff=next;self.providerSources=found;self.sources=ranked;self.selectedSource=nil;self.prepared=nil
                self.userSeeking=false;self.sourceRevision=UUID();self.position=0;self.duration=0;self.hasLoaded=false;self.busy=false
                if useMatch,let matching {
                    if automatic {
                        let candidates=self.sources.filter{$0.behaviorHints?.bingeGroup==family}
                        let ids=candidates.map{self.contentDigest($0.url+"|"+($0.torrentHash ?? "")+"|"+$0.identity)}
                        let lookup=Dictionary(zip(ids,candidates),uniquingKeysWith:{first,_ in first})
                        self.episodeAutoplay=EpisodeAutoplay(content:target.id,target:target,sources:lookup,plan:AutoplayRetryPlan(ids,limit:PlaybackPreferences.sourceAttempts()))
                        _ = self.advanceAutoplaySource()
                    } else {self.choose(matching);self.fallbackEpisode=target}
                }
                else {self.fallbackEpisode=target;self.message="\(target.label): scegli una sorgente."}
            } catch {
                guard !Task.isCancelled,let self,self.episodeRequest==token else{return}
                self.episodeBusy=false;self.fallbackEpisode=target
                self.episodeIssue="Non riesco a trovare la sorgente della puntata. La riproduzione corrente è conservata. Puoi continuare da Stremio."
                if automatic{self.returnToStremioAutomatically()}
            }
        }
        return true
    }
    @Published var showSetup = false
    @Published private(set) var sourceRevision = UUID()
    @Published var setupMessage = "Inserisci i tuoi collegamenti personali una sola volta."
    @Published var sources: [AddonStream] = []
    private var providerSources:[AddonStream]=[]
    @Published var selectedSource: AddonStream?
    @Published var prepared: RDPreparedMedia?
    @Published var selectedAudio = ""
    @Published var selectedSubtitle = "none"
    @Published var selectedQuality: RDQuality = .high
    @Published var compatibilityMode = false
    @Published var message = "Apri una sorgente Chromecast da Stremio."
    @Published var busy = false
    @Published var connected = false
    @Published var playing = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 0.5
    @Published var userSeeking = false
    @Published var userAdjustingVolume = false
    @Published var hasLoaded = false
    @Published private(set) var loading = false
    @Published private(set) var playbackIssue: String?
    @Published private(set) var deviceMuted = false
    @Published private(set) var localProcessing = false
    @Published private(set) var processingDetail = "Automatico"
    @Published private(set) var onlineSubtitles:[OnlineSubtitle] = []
    @Published private(set) var subtitleSearchBusy = false
    @Published private(set) var subtitleDownloadBusy = false
    @Published private(set) var subtitlePreparation = "Preparo i sottotitoli…"
    @Published private(set) var subtitleIssue:String?
    @Published private(set) var subtitlePlaybackWarning:String?
    @Published private(set) var subtitleDelay:Double = 0
    @Published private(set) var subtitleSourceFrameRate:Double?
    @Published private(set) var subtitleMeasuredScale:Double?
    private var selectedOnlineSubtitle:OnlineSubtitle?
    private var subtitleSearchTask:Task<Void,Never>?
    private var subtitlePickTask:Task<Void,Never>?
    private var subtitleChoices = PlaybackRequestState()
    private var warmDocument:(cache:String,text:String)?
    private var automaticWarmSource:UUID?
    private var missingCoverage:(key:String,time:Date)?
    private func recentlyUnindexed(_ key:String)->Bool {
        guard let miss=missingCoverage else{return false}
        return CaptionWarmPolicy.skipIndex(key:key,miss:miss.key,elapsed:Date().timeIntervalSince(miss.time))
    }
    private var menuCaptionTask:Task<Void,Never>?
    private var menuCaptionKey:String?
    private var menuCaptionToken=UUID()
    private func cancelMenuCaption() {
        menuCaptionToken=UUID()
        menuCaptionTask?.cancel()
        menuCaptionTask=nil
        menuCaptionKey=nil
    }
    // Warm at most one preferred text track. Never select it, start a full
    // scan, or change transport while the picker is open.
    func prepareSubtitleMenu(automatic:Bool=false) {
        guard let media=prepared,hasLoaded,ownsCurrentMedia,!loadPending,!checkingStream,
              nativeEngine?.acceptsLiveText==true,embeddedCaptionTask==nil,
              !subtitleDownloadBusy,!userSeeking,!trackChangePending else{return}
        guard canWarmCaption(automatic:automatic) else{return}
        if automatic {
            guard automaticWarmSource != sourceRequests.generation,selectedSubtitle=="none" else{return}
            automaticWarmSource=sourceRequests.generation
        }
        let key=PlaybackPreferences.subtitle(media.subtitles,external:false,handoff:handoff?.subtitleLanguage)
        warmIndexedCaption(media,key:key)
    }
    private func canWarmCaption(automatic:Bool)->Bool {
        let device=UIDevice.current, process=ProcessInfo.processInfo
        return CaptionWarmPolicy.allowed(menu:!automatic,foreground:UIApplication.shared.applicationState == .active,
            stable:playing && progress.stable && bufferingSince==nil,
            lowPower:process.isLowPowerModeEnabled,thermal:process.thermalState.rawValue,
            battery:device.batteryLevel,charging:device.batteryState == .charging || device.batteryState == .full)
    }
    private func warmIndexedCaption(_ media:RDPreparedMedia,key:String) {
        guard RemoteTextStartup.indexCandidate(media,key:key),
              let ordinal=media.subtitles.firstIndex(where:{$0.key==key}),
              key != extractedCaptionKey else{return}
        let track=media.subtitles[ordinal]
        guard SubtitleAutoSync.usableLabel(track.label),CastQualityPolicy.languageID(track.language) != nil else{return}
        let cache=CaptionDocumentCache.startupKey(input:media.directURL,downloadID:media.downloadID,ordinal:ordinal,track:track)
        guard menuCaptionKey != cache,warmDocument?.cache != cache,!recentlyUnindexed(cache) else{return}
        cancelMenuCaption()
        if let text=completeCaptionCache.get(cache) {
            warmDocument=(cache,text)
            return
        }
        if completeCaptionCache.get(CaptionDocumentCache.key(input:media.directURL,track:key)) != nil {return}
        let token=menuCaptionToken,source=sourceRequests.generation,start=Date()
        menuCaptionKey=cache
        menuCaptionTask=Task { [weak self] in
            defer {if let self,self.menuCaptionToken==token {self.menuCaptionKey=nil;self.menuCaptionTask=nil}}
            do {
                let text=try await CaptionExtractor.indexedStartupDocument(input:media.directURL,ordinal:ordinal,track:track)
                guard let self,!Task.isCancelled,self.menuCaptionToken==token,self.sourceRequests.accepts(source),
                      self.prepared?.directURL==media.directURL else{return}
                if text.utf8.count<=1_048_576 { self.warmDocument=(cache,text) }
                self.completeCaptionCache.put(text,key:cache)
                PlaybackDiagnostics.record(.tracks,["phase":"menu_caption_ready","subtitle":key,"seconds":PlaybackDiagnostics.number(Date().timeIntervalSince(start))])
            } catch {
                if let self,!Task.isCancelled,self.menuCaptionToken==token,self.sourceRequests.accepts(source),
                   ["coverage","index","limit","deadline","idle_timeout","index_budget"].contains(IndexedCaptionExtraction.failureCode(error)) {
                    self.missingCoverage=(cache,Date())
                }
                if !Task.isCancelled {PlaybackDiagnostics.record(.tracks,["phase":"menu_caption_miss","subtitle":key])}
            }
        }
    }
    private var embeddedCaptionTask:Task<Void,Never>?
    private let independentCaptions=IndependentCaptions()
    private var loadedAudioKey=""
    private var loadedSourceInput:URL?
    private var attemptedEmbeddedCaptions = Set<String>()
    private var subtitleSearchStamp = Date.distantPast
    private var subtitleRetryAfter = Date.distantPast
    private var extractedCaptionText:String?
    private let completeCaptionCache=CaptionDocumentCache()
    private let standardCaptions=StandardCaptionHost()
    private var directCaptionTask:Task<Void,Never>?
    private var directCaptionAttempt=""
    private var mediaCORS:[URL:Bool]=[:]
    private var loadedDirectCaptionURLs:[Int:URL]=[:]
    private var loadedDirectCaptionIdentity=""
    private var cachedCaptionCatalog:(URL,CaptionCatalog)?
    private var extractedCaptionKey = ""
    private var exactASSDocument:(source:UUID,choice:UUID,key:String)?
    private var failedBufferedASS:(source:UUID,choice:UUID,key:String)?
    private var bufferedASSBinding:(engine:ObjectIdentifier,source:UUID,choice:UUID,key:String,document:String)?
    private var extractedCaptionLanguage = "en"
    private var lastAppliedSubtitleDelay:Double = 0
    private var pendingSubtitleDelay:Double?
    private var lastAppliedSubtitleScale = 1.0
    private var pendingSubtitleScale = 1.0
    private var loadStartPosition:Double = 0
    @Published var subtitleFile: URL?
    @Published private(set) var embeddedSubtitleURL: URL?
    private var handoff: BridgeHandoff?
    private var configuration: AddonConfiguration?
    private var preparedCache: [String:(RDPreparedMedia,Date)] = [:]
    private var originalURL: URL?
    private var work: Task<Void, Never>?
    private struct ProgressiveLoadAnchorFence {
        let session:ObjectIdentifier
        let client:ObjectIdentifier
        let engine:ObjectIdentifier
        let source:UUID
        let stream:UUID
        let choice:UUID
        let control:UUID
        let downloadID:String
        let sentAt:TimeInterval
    }
    private var progressiveLoadAnchorFence:ProgressiveLoadAnchorFence?
    private var loadRequest:GCKRequest? {
        didSet {progressiveLoadAnchorFence=nil}
    }
    private var timer: Timer?
    private var lastPersistedPosition: Double?
    private var lastGoodPosition: Double = 0
    private var loadPending = false
    private var loadAccepted = false
    private var observedLoadSession:Int?
    private var automaticRemoteLoad=false
    private var loadTimeout: Task<Void, Never>?
    private var sourceRequests = PlaybackRequestState()
    private var streamRequests = PlaybackRequestState()
    private var controlRequests = PlaybackRequestState()
    private var playbackIntent = PlaybackIntent()
    private var timeline = PlaybackTimeline()
    private var playWhenReady = true
    private var transportRetries = 0
    private var recovery = PlaybackRecoveryState()
    private var remoteSeekWatch:(stream:UUID,seek:UUID,session:Int)?
    private var progress = PlaybackProgressMonitor()
    private var lastConfirmedPosition:Double?
    private var confirmedChoice:(audio:String,subtitle:String,online:OnlineSubtitle?,delay:Double,sourceFrameRate:Double?,measuredScale:Double?)?
    private var sourceResume: (content:PlaybackContent,position:Double,duration:Double,playing:Bool)?
    private var lastPositionSave = Date.distantPast
    private var positionKey: String?
    private var bufferingKind="playback"
    private var bufferingStartUptime:TimeInterval?
    private var bufferingSince: Date? {
        didSet {
            guard (oldValue==nil) != (bufferingSince==nil) else{return}
            let now=ProcessInfo.processInfo.systemUptime
            if bufferingSince != nil {
                bufferingStartUptime=now
                bufferingKind=loadPending || !hasLoaded ? "load":
                    (timeline.target != nil || timeline.queuedTarget != nil ? "seek":"playback")
                PlaybackDiagnostics.record(.cast,["phase":"buffer_begin","kind":bufferingKind,"mode":playbackRoute])
            } else if let began=bufferingStartUptime {
                PlaybackDiagnostics.record(.cast,["phase":"buffer_end","kind":bufferingKind,
                                                   "seconds":PlaybackDiagnostics.number(max(0,now-began))])
                bufferingStartUptime=nil
            }
            // Periodic snapshots alone miss an entire short stall. These
            // transitions need neither a timer nor a network speed test.
            if playbackEnergy.active {samplePlaybackEnergy()}
        }
    }
    @Published private(set) var bufferingConnectionNotice:BufferingConnectionNotice?
    private var bufferingAssessment=BufferingConnectionAssessment()
    private let bufferingPathMonitor=NWPathMonitor()
    // The phone's Low Data Mode / expensive-path signal is a preference, not
    // a measurement of the TV link or proof that a stall is network-related.
    private var constrainedPath=false
    private var bufferingPhoneOffline=false
    private var bufferingMetricsTask:Task<Void,Never>?
    private var lastBufferingMetricsAt:TimeInterval?
    private var receiverNetworkErrorAt:TimeInterval?
    private var bufferingEngine: ObjectIdentifier?
    private var bufferingStream: UUID?

    private var shouldAssessBuffering:Bool {
        connected && !rejoinStatus.pending && wantsPlayback && playWhenReady &&
        !backgroundServiceStopped && !checkingStream && !userSeeking &&
        !seekIntent.pending && !seekRebuildPending && timeline.queuedTarget == nil &&
        (!hasLoaded || timeline.target == nil) &&
        (!loadPending || loadAccepted) && client?.mediaStatus?.playerState == .buffering && ownsCurrentMedia
    }
    private func publishBufferingNotice(_ notice:BufferingConnectionNotice?) {
        if notice != bufferingConnectionNotice { bufferingConnectionNotice=notice }
    }
    private func clearBufferingConnectionNotice() {
        bufferingAssessment.clear(); bufferingEngine=nil; bufferingStream=nil
        lastBufferingMetricsAt=nil; receiverNetworkErrorAt=nil
        bufferingMetricsTask?.cancel(); bufferingMetricsTask=nil
        publishBufferingNotice(nil)
    }
    private func updateBufferingConnectionNotice(sample:Bool=true) {
        guard shouldAssessBuffering else { clearBufferingConnectionNotice(); return }
        let current=streamRequests.generation
        let now=ProcessInfo.processInfo.systemUptime
        let engine=nativeEngine
        let identity=engine.map { ObjectIdentifier($0) }
        if identity != bufferingEngine || bufferingStream != current {
            clearBufferingConnectionNotice(); bufferingEngine=identity; bufferingStream=current
        }
        let local=localProcessing && engine != nil
        publishBufferingNotice(bufferingAssessment.update(active:true,stream:current,now:now,local:local,
            phoneOffline:bufferingPhoneOffline,receiverFaultAt:receiverNetworkErrorAt))
        guard sample, local, let engine, bufferingMetricsTask == nil,
              lastBufferingMetricsAt.map({ now - $0 >= 1 }) ?? true else { return }
        lastBufferingMetricsAt=now
        bufferingMetricsTask=Task { [weak self,weak engine] in
            let metrics=await engine?.transferMetrics()
            guard !Task.isCancelled, let self else { return }
            self.bufferingMetricsTask=nil
            guard let engine, self.nativeEngine === engine, self.streamRequests.accepts(current), self.shouldAssessBuffering else { return }
            self.receiverNetworkErrorAt=metrics?.receiverNetworkErrorAt
            self.updateBufferingConnectionNotice(sample:false)
        }
    }

    private var expectedContentID: String?
    private var loadedSignature: String?
    private var loadedStreamGeneration: UUID?
    private var naturalEnd=CastNaturalEndWitness()
    private var loadedMediaSessionID:Int?
    private var loadedSubtitle: String?
    private var subtitleDeadline: Task<Void,Never>?
    private var subtitleSwitchFailed = false
    private var subtitleRequest: GCKRequest? {
        didSet {
            subtitleDeadline?.cancel()
            subtitleDeadline = nil
            guard let request = subtitleRequest else { return }
            subtitleDeadline = Task { [weak self,weak request] in
                do { try await Task.sleep(nanoseconds:12_000_000_000) } catch { return }
                guard let self,let request,self.subtitleRequest === request else { return }
                PlaybackDiagnostics.record(.error,["phase":"subtitle_timeout"])
                self.failSubtitleSwitch(request)
            }
        }
    }

    private func failSubtitleSwitch(_ request:GCKRequest) {
        let automatic = finishAutomaticSwitch(request,failed:true)
        let superseded = trackChangePending || pendingSubtitle != selectedSubtitle || pendingSubtitleDelay != subtitleDelay || pendingSubtitleScale != subtitleTimeScale
        subtitleRequest = nil; pendingSubtitle = nil; pendingSubtitleDelay = nil
        let reserved=pendingTextID.map{RemoteCaptionKey.reserved.contains($0)} ?? false
        pendingTextID=nil
        if !automatic && !superseded && reserved && remoteConverted {
            fastTextDisabled=true;remoteCaptionError=true
            subtitleIssue="La TV ha rifiutato il cambio rapido. Riprova per caricare la traccia con il video."
            subtitlePlaybackWarning=subtitleIssue
        } else if !automatic && !superseded {
            subtitleSwitchFailed = true
            subtitleIssue = "La TV non ha confermato il cambio. Puoi riprovare senza fermare il video."
            subtitlePlaybackWarning = subtitleIssue
        }
        flushQueuedSeek()
        applyPendingTrackChange()
        _ = resumePendingRecovery()
    }
    private var pendingSubtitle: String?
    private weak var observedClient: GCKRemoteMediaClient?
    private var listenersAttached = false
    private var directCaptureTask: Task<Void,Never>?
    private var directCaptureKey: String?
    private var directCaptureAttempt = Date.distantPast
    private var directCaptureAttemptKey: String?
    private var subtitleStyleWork: Task<Void,Never>?
    private var subtitleStylePending = false
    private var streamCheckTask: Task<Void,Never>?
    private var checkingStream = false
    private var nativeEngine: EmbeddedMediaEngine?
    private var captionCache: [URL:String] = [:]
    private var captionFailures: [URL:Date] = [:]
    private struct NativeSelection: Equatable {
        let input: URL
        let audio: String
        let subtitle: String
        let appearance: SubtitleAppearance
        let external: URL?
        let extracted: URL?
        let captionIdentity:String
        let overlayDelay:Double
    }
    private var nativeSelection: NativeSelection?
    private var receiverClock=ReceiverPlaybackClock()
    private var streamOffset: Double { receiverClock.offset }
    private var forceLocalPlayback = false
    private var conversionApproved = false
    private var remoteJob:Task<Void,Never>?
    private var remoteGeneration=UUID()
    @Published private(set) var awaitingQualityChoice=false
    @Published private(set) var remotePreparing=false
    @Published private(set) var remoteConverted=false
    private var activeRemoteURL:URL?
    private var remotePlan:RDNativeResolver.RemotePlan?
    private let remoteSlots=RemoteCaptionSlots()
    private var startupText:RemoteTextStartup?
    private var preparingTextID:UUID?
    private var startupSource:(input:URL,downloadID:String?,ordinal:Int,track:RDTrack)?
    private var startupOpening:Task<Void,Never>?
    private var startupFailure:CaptionFailure?
    private var startupTextTask:Task<Void,Never>?
    private var startupDocument:(id:Int,key:RemoteCaptionKey,text:String,language:String)?
    private var fastTextDisabled=false
    private var activeTextID:Int?
    private var pendingTextID:Int?
    private var triedPreferredRemote=false
    private var reservedTextID:Int? {
        guard !fastTextDisabled,!captionIsIndependent,["embedded","external"].contains(selectedSubtitle) else{return nil}
        return remoteSlots.id(RemoteCaptionKey(identity:subtitleIdentity,delay:subtitleDelay,scale:subtitleTimeScale),peer:castSession?.device.ipAddress)
    }
    private func fastTextID(delay:Double)->Int? {
        guard remoteConverted,!fastTextDisabled,selectedSubtitle != "none" else{return nil}
        let key=RemoteCaptionKey(identity:subtitleIdentity,delay:delay,scale:subtitleTimeScale)
        return key.registered(remoteSlots.id(key,peer:castSession?.device.ipAddress),urls:remoteSlots.urls,loaded:loadedDirectCaptionURLs)
    }
    private var remoteCaptionError=false
    private var remoteTextCheck:Task<Void,Never>?
    private func verifyRemoteText() {
        remoteTextCheck?.cancel();remoteTextCheck=nil
        if localProcessing,let engine=nativeEngine,let id=activeTextID,
           engine.captionURLs[id] != nil,["embedded","external"].contains(selectedSubtitle) {
            let identity=subtitleIdentity, generation=streamRequests.generation
            remoteTextCheck=Task { [weak self,weak engine] in
                do {try await Task.sleep(nanoseconds:5_000_000_000)} catch {return}
                guard let self,let engine,self.nativeEngine===engine,self.streamRequests.accepts(generation),
                      self.hasLoaded,self.ownsCurrentMedia,self.subtitleIdentity==identity,
                      self.activeTextID==id,self.subtitleRequest==nil,!self.loadPending,
                      !self.trackChangePending,!self.checkingStream,!self.rejoinStatus.pending else{return}
                let sent=engine.deliveredCaption(id)
                let active=self.client?.mediaStatus?.activeTrackIDs?.contains(where:{$0.intValue==id})
                PlaybackDiagnostics.record(.tracks,["phase":"local_caption_get","code":String(id),
                    "result":sent ? "sent":"missing","kind":active.map{$0 ? "active":"inactive"} ?? "unknown"])
                if !sent || active == false {
                    self.subtitleIssue="La TV non ha confermato i sottotitoli. Tocca di nuovo la traccia per riprovare."
                    self.subtitlePlaybackWarning=self.subtitleIssue
                    self.subtitleSwitchFailed=true
                }
            }
            return
        }
        guard remoteConverted,!captionIsIndependent,let loaded=loadedSubtitle,loaded==selectedSubtitle,
              let id=activeTextID,
              let url=loadedDirectCaptionURLs[id] else{return}
        let generation=streamRequests.generation, identity=subtitleIdentity
        remoteTextCheck=Task { [weak self] in
            let fast=RemoteCaptionKey.reserved.contains(id)
            do {try await Task.sleep(nanoseconds:fast ? 5_000_000_000:15_000_000_000)} catch {return}
            guard let self else{return}
            let requested:Bool
            if fast {requested=await self.remoteSlots.received(url)}
            else {requested=await self.standardCaptions.receivedRequest(for:url)}
            guard !Task.isCancelled,self.streamRequests.accepts(generation),self.remoteConverted,
                  self.hasLoaded,self.ownsCurrentMedia,self.subtitleIdentity==identity,
                  self.loadedDirectCaptionURLs[id]==url,self.activeTextID==id,!self.remotePreparing,!self.trackChangePending else{return}
            PlaybackDiagnostics.record(.tracks,["phase":"remote_caption_get","result":requested ? "yes":"no"])
            if requested,let status=self.client?.mediaStatus,status.mediaSessionID==self.loadedMediaSessionID,
               let ids=status.activeTrackIDs,!ids.contains(where:{$0.intValue==id}),
               self.subtitleRequest==nil,!self.loadPending,!self.checkingStream,!self.rejoinStatus.pending {
                self.activeTextID=nil
                self.subtitleSwitchFailed=true
                self.subtitleIssue="La TV ha ricevuto i sottotitoli ma non ha attivato la traccia. Riprova senza interrompere il video."
                self.subtitlePlaybackWarning=self.subtitleIssue
                return
            }
            if !requested {
                if fast {self.fastTextDisabled=true}
                self.remoteCaptionError=true
                self.subtitleIssue="La TV non ha richiesto il testo. Riprova a inviarlo o scegli un’altra traccia."
                self.subtitlePlaybackWarning=self.subtitleIssue
            }
        }
    }
    var canOfferRemote:Bool {
        guard let prepared else {return false}
        return CastQualityPolicy.canOfferRemote(media:prepared,audio:selectedAudio,subtitle:selectedSubtitle)
    }
    var remoteActionLabel:String {
        if remoteConverted,selectedAudio != loadedAudioKey {return "Verifico la nuova traccia audio…"}
        if remoteConverted {return "Preparo i sottotitoli…"}
        return "Collego Real-Debrid alla TV…"
    }
    var deliveryLabel:String {
        if remotePreparing {return "Verifica su Real-Debrid…"}
        if checkingStream || loadPending {return "Connessione alla TV…"}
        guard hasLoaded else {return awaitingQualityChoice ? "Qualità originale protetta" : "In attesa della TV"}
        if localProcessing {return "Video tramite iPhone"}
        if remoteConverted {
            return loadedSubtitle == "none" ? "TV autonoma · video convertito" : "Video da Real-Debrid · sottotitoli tramite iPhone"
        }
        if loadedSubtitle != nil && loadedSubtitle != "none" {return "Video diretto · sottotitoli tramite iPhone"}
        return "TV autonoma · video originale"
    }
    private func cancelRemotePreparation() {
        cancelStartupText()
        remoteTextCheck?.cancel();remoteTextCheck=nil
        remoteGeneration=UUID()
        remoteJob?.cancel();remoteJob=nil;remotePreparing=false;remoteCaptionError=false
    }
    private func interruptPreparationForTrackChange() {
        // The cancelled job no longer owns fallback. Transfer its start intent
        // to the latest selection, not to an error string or to an old Task.
        if remotePreparing || awaitingQualityChoice {
            if !hasLoaded && wantsPlayback {
                trackIntent.enqueue(interruptedStartup:true)
                triedPreferredRemote=false
                playbackIssue=nil
            } else if hasLoaded {
                trackIntent.enqueue()
            }
        }
        cancelRemotePreparation()
        awaitingQualityChoice=false
    }
    private func askForConversion() {
        awaitingQualityChoice=true
        // Use the choice interval for a bounded text read. No video encoder
        // runs before consent, and accepting never waits for this task.
        if !hasLoaded,let media=prepared,selectedEmbeddedText,!captionIsIndependent,
           startupRetry==nil,embeddedCaptionTask==nil,!subtitleDownloadBusy,
           canWarmCaption(automatic:false) {
            warmIndexedCaption(media,key:selectedSubtitle)
        }
        timeline.cancelActive()
        playbackIssue=nil
        message="La combinazione scelta richiede una conversione video. Puoi cambiare sorgente o traccia."
        if !hasLoaded {
            processingDetail="Nessuna conversione avviata"
            if nativeEngine?.failed == true {stopLocalProcessing()}
        }
    }
    func allowLocalConversion() {
        guard awaitingQualityChoice,connected,!loading,!checkingStream else {return}
        cancelRemotePreparation()
        awaitingQualityChoice=false
        conversionApproved=true
        load(preservePosition:true)
    }
    var canChangeDelivery:Bool {
        connected && !busy && !episodeBusy && !checkingStream && !loading && !loadPending &&
        !remotePreparing && !subtitleDownloadBusy && subtitleRequest==nil &&
        timeline.target==nil && timeline.queuedTarget==nil && (!hasLoaded || ownsCurrentMedia)
    }
    var remoteOptionHint:String {
        guard let prepared,prepared.downloadID != nil else{return "Questa sorgente non ha un identificativo Real-Debrid."}
        guard CastQualityPolicy.uniqueAudio(prepared.audio,key:selectedAudio) != nil else {
            return "Lingua sconosciuta o più tracce nella stessa lingua. Scegli un’altra traccia oppure usa il file originale."
        }
        guard canOfferRemote else {return "Scegli sottotitoli di testo, anche esterni. Le tracce a immagini richiedono l’iPhone."}
        guard connected else{return "Collega la TV per avviare la conversione."}
        return "La conversione può ridurre risoluzione e qualità e alterare l’HDR. I sottotitoli di testo passano dall’iPhone."
    }
    func useRemoteConversion() {
        guard canChangeDelivery,canOfferRemote else{return}
        trackApplyTask?.cancel();trackApplyTask=nil;trackIntent = .none
        playbackIssue=nil
        prepareRemotePlayback(reusing:nil)
    }
    func useOriginalSource() {
        guard canChangeDelivery,remoteConverted else{return}
        capturePosition()
        cancelRemotePreparation()
        trackApplyTask?.cancel();trackApplyTask=nil;trackIntent = .none
        activeRemoteURL=nil
        triedPreferredRemote=true
        forceLocalPlayback=false;conversionApproved=false
        playbackIssue=nil
        startPlayback(requestedPosition:lastGoodPosition,autoplay:playWhenReady)
    }
    private func remoteTextFailure() {
        remoteCaptionError=true
        subtitleIssue="La traccia non è pronta per la TV. Riprova o scegli un altro sottotitolo."
        subtitlePlaybackWarning=subtitleIssue
    }
    // A catalog/search failure is not a playback error and, in particular,
    // cannot turn the browser's retry into consent for a full-file read.
    @Published private(set) var subtitleBrowserIssue:String?
    private var startupIssue:(choice:UUID,key:String,reason:CaptionStartupIssue)?
    private func reportStartupIssue(_ reason:CaptionStartupIssue) {
        PlaybackDiagnostics.record(.tracks,["phase":"caption_startup_issue","kind":reason.rawValue,"subtitle":selectedSubtitle])
        startupIssue=(subtitleChoices.generation,selectedSubtitle,reason)
        subtitleIssue=reason.message
        subtitlePlaybackWarning=subtitleIssue
    }
    private var retainedStartupIssue:CaptionStartupIssue? {
        guard selectedEmbeddedText,let media=prepared else{return nil}
        if let issue=startupIssue,subtitleChoices.accepts(issue.choice),issue.key==selectedSubtitle {return issue.reason}
        guard startupSource?.track.key==selectedSubtitle || embeddedCaptionTask != nil else{return nil}
        if let failure=startupFailure {return CaptionStartupIssue(failure)}
        return RemoteTextStartup.indexCandidate(media,key:selectedSubtitle) ? .interrupted:.format
    }
    // Audio-only changes are not permission to read an entire movie. A new
    // LOAD may keep text off only if the owned receiver already has it off.
    private var canRetainVideoOnly:Bool {
        guard hasLoaded,remoteConverted,!captionIsIndependent,selectedEmbeddedText,startupRetry != nil,
              loadedSubtitle=="none",activeTextID==nil,loadedSourceInput==prepared?.directURL,ownsCurrentMedia,
              let status=client?.mediaStatus,status.mediaSessionID>0,status.mediaSessionID==loadedMediaSessionID,
              status.activeTrackIDs?.isEmpty != false else{return false}
        return true
    }
    private var startupSourceMatches:Bool {
        guard let source=startupSource,let media=prepared,media.directURL==source.input,media.downloadID==source.downloadID,
              media.subtitles.indices.contains(source.ordinal),
              media.subtitles[source.ordinal]==source.track else{return false}
        return true
    }
    private var startupContext:RemoteTextStartup.Context? {
        guard startupSourceMatches,startupSource?.track.key==selectedSubtitle,remoteConverted,!forceLocalPlayback,!captionIsIndependent,!fastTextDisabled,
              let session=castSession,let url=activeRemoteURL,expectedContentID==url.absoluteString,
              loadedStreamGeneration==streamRequests.generation,loadedSourceInput==prepared?.directURL,
              loadedAudioKey==selectedAudio,selectedEmbeddedText else{return nil}
        return .init(source:sourceRequests.generation,stream:streamRequests.generation,choice:subtitleChoices.generation,
                     session:ObjectIdentifier(session),manifest:url,audio:selectedAudio,subtitle:selectedSubtitle)
    }
    private func reserveStartupText() {
        guard let context=startupContext else{failStartupText(index:false);return}
        startupText=RemoteTextStartup(context:context)
        subtitleDownloadBusy=true
        subtitlePreparation="Preparo i sottotitoli…"
        PlaybackDiagnostics.record(.tracks,["phase":"remote_text_deferred","subtitle":selectedSubtitle])
    }
    private func cancelStartupText() {
        guard startupText != nil || preparingTextID != nil else{return}
        startupOpening?.cancel();startupOpening=nil
        preparingTextID=nil;startupSource=nil;startupFailure=nil
        startupTextTask?.cancel();startupTextTask=nil;startupText=nil;startupDocument=nil
        subtitleDownloadBusy=false
    }
    private func failStartupText(index:Bool) {
        let reason:CaptionStartupIssue=index ? CaptionStartupIssue(startupFailure):.receiver
        cancelStartupText()
        reportStartupIssue(reason)
        PlaybackDiagnostics.record(.tracks,["phase":"remote_text_wait_user","kind":reason.rawValue])
    }
    /// The first acknowledged movie must be ours. A caption completing after
    /// a pause or seek waits for its ACK; it never drives the transport itself.
    private func applyStartupTextIfReady() {
        guard var state=startupText else{return}
        let status=client?.mediaStatus
        let ready=connected && hasLoaded && !loading && !loadPending && !checkingStream && !rejoinStatus.pending
            && (status?.playerState == .playing || status?.playerState == .paused)
        let busy=remotePreparing || trackChangePending || userSeeking || commandRequest != nil || intentCorrectionRequest != nil
            || seekDispatchTask != nil || timeline.target != nil || timeline.queuedTarget != nil
            || subtitleRequest != nil || bufferingSince != nil || startupTextTask != nil
        let currentIDs:[NSNumber]?=status?.activeTrackIDs
        let active=loadedSubtitle != "none" || activeTextID != nil || (ready && currentIDs?.isEmpty==false)
        let decision=state.decision(current:startupContext,sessionID:status?.mediaSessionID,
                                    ownsMedia:ownsCurrentMedia,ready:ready,busy:busy,trackAlreadyActive:active)
        startupText=state
        switch decision {
        case .wait:return
        case .discard:
            if startupContext==state.context {failStartupText(index:false)}
            else {cancelStartupText()}
            return
        case .activate:break
        }
        guard let document=startupDocument else {failStartupText(index:startupFailure != .network);return}
        guard document.key.delay==subtitleDelay,document.key.scale==subtitleTimeScale,
              document.key.registered(document.id,urls:remoteSlots.urls,loaded:loadedDirectCaptionURLs)==document.id,
              remoteSlots.id(document.key,peer:castSession?.device.ipAddress)==document.id else {
            failStartupText(index:false);return
        }
        cancelStartupText()
        extractedCaptionText=document.text;extractedCaptionKey=state.context.subtitle;extractedCaptionLanguage=document.language
        selectedSubtitle="embedded"
        guard fastTextID(delay:subtitleDelay)==document.id,applyLoadedSubtitleTrack() else {
            remoteTextFailure();return
        }
        PlaybackDiagnostics.record(.tracks,["phase":"remote_text_no_reload","kind":"startup"])
    }
    /// One speculative job for the selected indexed track, never a full scan.
    /// The video path joins only the existing LAN slot registration. It never
    /// waits for media information, index ranges or a text document.
    private func beginStartupText(_ media:RDPreparedMedia,peer:String,automatic:Bool)->UUID? {
        guard automatic,!hasLoaded,!fastTextDisabled,!captionIsIndependent,selectedEmbeddedText,
              RemoteTextStartup.remoteText(media,key:selectedSubtitle),embeddedCaptionTask==nil,
              !attemptedEmbeddedCaptions.contains(selectedSubtitle),let session=castSession,
              let ordinal=media.subtitles.firstIndex(where:{$0.key==selectedSubtitle}) else{return nil}
        cancelStartupText()
        let id=UUID(),source=sourceRequests.generation,stream=streamRequests.generation,choice=subtitleChoices.generation
        let generation=remoteGeneration,audio=selectedAudio,sessionID=ObjectIdentifier(session)
        let track=media.subtitles[ordinal]
        startupIssue=nil
        preparingTextID=id
        startupSource=(media.directURL,media.downloadID,ordinal,track)
        subtitleDownloadBusy=true;subtitlePreparation="Preparo i sottotitoli…"
        let opening=Task { [weak self] in
            guard let self,!Task.isCancelled,self.preparingTextID==id,
                  let address=try? EmbeddedMediaEngine.localAddress(to:peer) else{return}
            await self.remoteSlots.open(peer:peer,localIP:address)
        }
        startupOpening=opening
        startupTextTask=Task(priority:.utility) { [weak self] in
            guard let self,!Task.isCancelled,self.preparingTextID==id else{return}
            @MainActor func current()->Bool {
                guard !Task.isCancelled,self.preparingTextID==id,self.startupSourceMatches,self.selectedSubtitle==track.key,
                      self.sourceRequests.accepts(source),self.subtitleChoices.accepts(choice),
                      self.selectedAudio==audio,let currentSession=self.castSession,
                      ObjectIdentifier(currentSession)==sessionID,currentSession.device.ipAddress==peer else{return false}
                // LOAD atomically transfers ownership from preparation to the
                // new stream generation. No older session may bind or activate.
                if let state=self.startupText {return self.startupContext==state.context}
                return self.remoteGeneration==generation && self.streamRequests.accepts(stream) && self.remotePreparing
            }
            defer {
                if self.preparingTextID==id,!current(),self.startupFailure==nil {self.cancelStartupText()}
            }
            await opening.value
            guard current() else{return}
            let lease=CastBackgroundLease(name:"Prepare indexed captions") { [weak self] in
                guard let self,self.preparingTextID==id,self.startupTextTask != nil else{return}
                self.startupTextTask?.cancel();self.startupTextTask=nil;self.startupFailure = .timeout
                self.applyStartupTextIfReady()
            }
            defer {lease.end()}
            do {
                guard !self.remoteSlots.urls.isEmpty else{throw CaptionFailure.network}
                guard CastQualityPolicy.languageID(track.language) != nil,SubtitleAutoSync.usableLabel(track.label)
                else{throw CaptionFailure.track}
                guard RemoteTextStartup.indexCandidate(media,key:track.key) else{throw CaptionFailure.unsupported}
                let cacheKey=CaptionDocumentCache.startupKey(input:media.directURL,downloadID:media.downloadID,ordinal:ordinal,track:track)
                let text:String
                if let cached=self.completeCaptionCache.get(cacheKey) {
                    text=cached
                    PlaybackDiagnostics.record(.tracks,["phase":"remote_text_cache","subtitle":track.key])
                } else {
                    PlaybackDiagnostics.record(.tracks,["phase":"remote_text_start","subtitle":track.key])
                    text=try await CaptionExtractor.indexedStartupDocument(input:media.directURL,ordinal:ordinal,track:track)
                    guard current() else{return}
                    self.completeCaptionCache.put(text,key:cacheKey)
                }
                let key=RemoteCaptionKey(identity:"embedded:"+track.key,delay:self.subtitleDelay,scale:self.subtitleTimeScale)
                let slot=await self.remoteSlots.bind(key,text:text)
                guard current() else{return}
                guard let slot,self.remoteSlots.urls[slot] != nil else{throw CaptionFailure.network}
                self.startupDocument=(slot,key,text,track.language)
            } catch {
                guard current() else{return}
                self.startupFailure=(error as? CaptionFailure) ?? .document
            }
            self.startupTextTask=nil
            self.applyStartupTextIfReady()
        }
        return id
    }
    private func prepareRemotePlayback(reusing existing:URL?,automatic:Bool=false) {
        guard canOfferRemote,!remotePreparing,!loading,!checkingStream,!loadPending,
              connected,let media=prepared,let id=media.downloadID,
              let key=configuration?.realDebridKey,!key.isEmpty,
              let initialSession=castSession,let peer=castSession?.device.ipAddress else{return}
        let retainingVideoOnly = !automatic && selectedEmbeddedText && !captionIsIndependent && startupRetry != nil
        guard !retainingVideoOnly || canRetainVideoOnly else{return}
        let retainedSession=loadedMediaSessionID
        let generation=UUID(), source=sourceRequests.generation, audio=selectedAudio
        let choice=subtitleChoices.generation, picked=subtitleIdentity
        let retry=remoteCaptionError
        if retry {fastTextDisabled=true}
        let stream=streamRequests.generation
        remoteGeneration=generation; remotePreparing=true; remoteCaptionError=false
        directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt=""
        standardCaptions.cancelPreparation()
        remoteJob=Task { [weak self] in
            guard let self,!Task.isCancelled,self.remoteGeneration==generation else{return}
            @MainActor func ownsRequest()->Bool {
                !Task.isCancelled && self.remoteGeneration==generation && self.sourceRequests.accepts(source)
                    && self.streamRequests.accepts(stream) && self.subtitleChoices.accepts(choice) && self.selectedAudio==audio
                    && self.prepared?.directURL==media.directURL && self.prepared?.downloadID==media.downloadID
                    && self.castSession===initialSession && self.castSession?.device.ipAddress==peer
                    && (!retainingVideoOnly || (self.canRetainVideoOnly && self.loadedMediaSessionID==retainedSession))
            }
            guard ownsRequest(),self.subtitleIdentity==picked else {
                self.remotePreparing=false;self.remoteJob=nil;self.flushQueuedSeek();return
            }
            let startupID=self.beginStartupText(media,peer:peer,automatic:automatic)
            @MainActor func current()->Bool {
                ownsRequest() && (startupID==nil || (self.preparingTextID==startupID && self.startupSourceMatches))
            }
            defer {
                let fallbackAllowed=automatic && current()
                if let startupID,self.preparingTextID==startupID,self.startupText==nil {self.cancelStartupText()}
                if self.remoteGeneration==generation {
                    self.remotePreparing=false;self.remoteJob=nil
                    self.flushQueuedSeek()
                    if fallbackAllowed,self.connected,self.wantsPlayback,!self.hasLoaded,!self.loading,!self.loadPending {
                        self.playbackIssue=nil
                        self.message="Real-Debrid non disponibile per queste tracce. Provo il file originale."
                        self.load(preservePosition:true)
                    }
                }
            }
            let url:URL
            if let existing,self.loadedAudioKey==audio,self.loadedSourceInput==media.directURL {url=existing}
            else {
                let config=URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest=8;config.timeoutIntervalForResource=12
                let session=URLSession(configuration:config)
                defer {session.invalidateAndCancel()}
                let resolver=RDNativeResolver(apiKey:key,session:session)
                do {
                    let receiver=CastReceiverVideoProfile(modelName:self.castSession?.device.modelName)
                    let compact=self.constrainedPath || !receiver.allowsHEVC
                    let budget=AutomaticRemoteBudget(started:ProcessInfo.processInfo.systemUptime)
                    let cached=self.remotePlan
                    let selection=Task {
                        try await resolver.remoteSelection(id:id,original:media,audioKey:audio,cached:cached,preferCompact:compact)
                    }
                    let cutoff:Task<Void,Never>? = automatic ? Task {
                        do {try await Task.sleep(nanoseconds:5_500_000_000)} catch {return}
                        selection.cancel()
                    } : nil
                    defer {cutoff?.cancel()}
                    let result=try await withTaskCancellationHandler(operation:{
                        try await selection.value
                    },onCancel:{selection.cancel()})
                    cutoff?.cancel()
                    guard current() else{return}
                    let probeStart=Date()
                    let firstWindow=automatic ? budget.probe(at:ProcessInfo.processInfo.systemUptime):1.5
                    guard let firstWindow else {
                        PlaybackDiagnostics.record(.prepare,["phase":"rd_budget","result":"expired"])
                        self.remotePlan=nil;return
                    }
                    var probe=await RDStartupCheck.check(result.playlist,base:result.url,position:max(0,self.lastGoodPosition),timeout:firstWindow)
                    guard current(),self.subtitleIdentity==picked else{return}
                    PlaybackDiagnostics.record(.prepare,["phase":"rd_segment","result":probe.0,"code":String(probe.1),"seconds":PlaybackDiagnostics.number(Date().timeIntervalSince(probeStart))])
                    if automatic && probe.0=="inconclusive" && probe.1==NSURLErrorTimedOut {
                        guard let retryWindow=budget.probe(at:ProcessInfo.processInfo.systemUptime) else {
                            self.remotePlan=nil;return
                        }
                        probe=await RDStartupCheck.check(result.playlist,base:result.url,position:max(0,self.lastGoodPosition),timeout:retryWindow)
                        guard current(),self.subtitleIdentity==picked else{return}
                        PlaybackDiagnostics.record(.prepare,["phase":"rd_segment_retry","result":probe.0,"code":String(probe.1)])
                        if probe.0=="inconclusive" && probe.1==NSURLErrorTimedOut {
                            self.remotePlan=nil
                            return // The automatic preparation defer starts the original file.
                        }
                    }
                    if automatic && (probe.0=="denied" || probe.0=="error_body") {
                        self.remotePlan=nil
                        return
                    }
                    self.remotePlan=result.plan
                    url=result.url
                    PlaybackDiagnostics.record(.prepare,["phase":"remote_manifest","kind":receiver.rawValue,"mode":result.plan.quality.rawValue,"result":"ready"])
                } catch {
                    guard current(),self.subtitleIdentity==picked else{return}
                    PlaybackDiagnostics.record(.prepare,PlaybackDiagnostics.errorFields(error,phase:"remote_manifest_failed"))
                    self.remotePlan=nil
                    if self.hasLoaded,self.remoteConverted,self.loadedAudioKey != audio,
                       let previous=media.audio.first(where:{$0.key==self.loadedAudioKey}) {
                        self.selectedAudio=previous.key
                        PlaybackPreferences.remember(audio:previous,subtitle:nil)
                        self.playbackIssue="Audio non confermato da Real-Debrid. Resta attiva la traccia precedente. Torna al file originale per cambiare lingua."
                    } else {
                        self.playbackIssue=media.audio.count>1 ? "Real-Debrid non conferma la traccia o la playlist scelta. Prova il file originale." : "Versione remota non disponibile. Puoi cambiare sorgente o usare l’iPhone."
                    }
                    return
                }
            }
            guard current(),self.subtitleIdentity==picked else{return}
            if startupID != nil {
                await self.startupOpening?.value
                guard current(),self.subtitleIdentity==picked else{return}
            } else if !self.fastTextDisabled && !self.captionIsIndependent,let address=try? EmbeddedMediaEngine.localAddress(to:peer) {
                await self.remoteSlots.open(peer:peer,localIP:address)
                guard current(),self.subtitleIdentity==picked else{return}
            }
            // First automatic LOAD only: keep the original intent, but don't
            // hold RD video hostage to a full scan of the remote movie.
            let indexed=RemoteTextStartup.indexCandidate(media,key:self.selectedSubtitle)
            var deferredText=startupID != nil
            if let startupID,self.preparingTextID==startupID {
                self.attemptedEmbeddedCaptions.insert(self.selectedSubtitle)
                if let document=self.startupDocument,document.key.delay==self.subtitleDelay,
                   document.key.scale==self.subtitleTimeScale,self.remoteSlots.id(document.key,peer:peer)==document.id {
                    self.extractedCaptionText=document.text;self.extractedCaptionKey=self.selectedSubtitle
                    self.extractedCaptionLanguage=document.language;self.selectedSubtitle="embedded"
                    deferredText=false
                    PlaybackDiagnostics.record(.tracks,["phase":"remote_text_at_load"])
                }
            } else if self.selectedEmbeddedText && !self.captionIsIndependent && !retainingVideoOnly {
                if self.extractedCaptionKey != self.selectedSubtitle || self.extractedCaptionText == nil {
                    if automatic {
                        guard self.embeddedCaptionTask==nil,
                              self.attemptedEmbeddedCaptions.insert(self.selectedSubtitle).inserted else{return}
                    }
                    await self.extractSelectedTextTrack(indexOnly:automatic && indexed)
                }
                guard current(),self.subtitleIdentity==picked else{return}
                guard self.extractedCaptionKey==self.selectedSubtitle,self.extractedCaptionText != nil else {
                    if !automatic {self.remoteTextFailure()}
                    return
                }
                self.promoteReadyEmbeddedText()
            }
            let identity=self.subtitleIdentity, delay=self.subtitleDelay, scale=self.subtitleTimeScale
            if !deferredText && !retainingVideoOnly && self.selectedSubtitle != "none" && !self.captionIsIndependent && (retry || (!self.directCaptionReady && self.reservedTextID==nil)) {
                let kind=self.selectedSubtitle=="embedded" ? 2:1
                do {
                    let text:String
                    if kind==2,let extracted=self.extractedCaptionText {text=extracted}
                    else if let file=kind==1 ? self.externalSubtitleURL:self.embeddedSubtitleURL,
                            let loaded=await self.readCaption(file) {text=loaded}
                    else {throw CaptionFailure.document}
                    guard current(),self.subtitleIdentity==identity else{return}
                    if !retry,!self.fastTextDisabled,!self.remoteSlots.urls.isEmpty {
                        let slot=await self.remoteSlots.bind(RemoteCaptionKey(identity:identity,delay:delay,scale:scale),text:text)
                        guard current(),self.subtitleIdentity==identity,self.streamRequests.accepts(stream) else{return}
                        if let slot,self.hasLoaded,self.remoteConverted,self.ownsCurrentMedia,self.activeRemoteURL==url,
                           self.loadedAudioKey==audio,self.loadedDirectCaptionURLs[slot] != nil,self.subtitleDelay==delay,self.subtitleTimeScale==scale,
                           self.applyLoadedSubtitleTrack() {
                            self.subtitleIssue=nil;self.subtitlePlaybackWarning=nil
                            PlaybackDiagnostics.record(.tracks,["phase":"remote_text_no_reload"])
                            return
                        }
                    }
                    if self.reservedTextID==nil {
                        try await self.standardCaptions.prepare(text:text,kind:kind,identity:identity,delay:delay,
                            peer:peer,localIP:EmbeddedMediaEngine.localAddress(to:peer),timeScale:scale)
                    }
                } catch {
                    if current(),self.subtitleIdentity==identity {self.remoteTextFailure()}
                    return
                }
            }
            guard current(),self.subtitleIdentity==identity,self.connected,self.client != nil,
                  !self.loading,!self.checkingStream,!self.loadPending,self.subtitleRequest==nil else{return}
            guard self.subtitleDelay==delay,self.subtitleTimeScale==scale else {
                self.remotePreparing=false;self.prepareRemotePlayback(reusing:url,automatic:automatic);return
            }
            guard deferredText || retainingVideoOnly || self.selectedSubtitle=="none" || self.captionIsIndependent || self.directCaptionReady || self.reservedTextID != nil else {
                self.remoteTextFailure();return
            }
            guard self.streamRequests.accepts(stream) else{return}
            self.capturePosition()
            if !retainingVideoOnly {self.subtitleIssue=nil;self.subtitlePlaybackWarning=nil}
            self.awaitingQualityChoice=false
            self.conversionApproved=false
            self.backgroundServiceStopped=false
            self.playbackEnergy.begin()
            self.stopLocalProcessing()
            self.streamRequests.invalidate()
            self.timeline.begin(at:self.lastGoodPosition)
            self.selectedQuality=self.remotePlan?.quality ?? .high
            self.processingDetail=self.selectedQuality == .medium ? "Real-Debrid · qualità media" : "Real-Debrid · qualità alta"
            self.forceLocalPlayback=false
            self.wantsPlayback=true
            self.sendLoad(preservePosition:true,autoplay:self.playWhenReady,remoteManifest:url,automaticRemote:automatic,deferredText:deferredText,retainingVideoOnly:retainingVideoOnly)
        }
    }
    private var progressiveCaptionFailed = false
    private var streamingOverlayFailures = Set<String>()
    private var normalizedOverlayTracks = Set<String>()
    private var overlayOriginalResult:String?
    private var overlayNormalizedResult:String?
    private var localFallbackLevel = 0
    private var nativeEngineGeneration:UUID?
    private var commandRequest: GCKRequest?
    private var commandContinuation: CheckedContinuation<Bool, Never>?
    private struct BufferedResumeScope:Equatable {
        let session:ObjectIdentifier
        let client:ObjectIdentifier
        let engine:ObjectIdentifier
        let source:UUID
        let stream:UUID
        let mediaID:Int
    }
    private var bufferedResume:(scope:BufferedResumeScope,control:UUID,accepted:Bool,witness:BufferedResumeWitness)?
    private var bufferedResumeProbe:Task<Void,Never>?
    private var commandTimeout: Task<Void, Never>?
    private var commandAction = "none"
    private var commandGeneration:UUID?
    private var intentCorrectionRequest:GCKRequest?
    private var intentCorrection:Bool?
    private let lockScreen = LockScreenPlayback()
    private var lastDevice: GCKDevice?
    private var reconnectTask: Task<Void,Never>?
    private var rejoinStatus = CastRejoinStatus()
    private var trackIntent = PlaybackTrackIntent.none
    private var trackChangePending: Bool { trackIntent != .none }
    private var trackApplyTask: Task<Void,Never>?
    private var subtitleWindowTask: Task<Void,Never>?
    private var seekDispatchTask: Task<Void,Never>?
    private var seekIntent=PlaybackSeekIntent()
    private var seekRebuildPending=false
    var blocksAutomaticUpdate:Bool {
        wantsPlayback || hasLoaded || playing || busy || loading || remotePreparing || checkingStream || loadPending || subtitleDownloadBusy || awaitingQualityChoice
    }
    private var wantsPlayback = false {
        didSet {
            if wantsPlayback != oldValue { UIDevice.current.isBatteryMonitoringEnabled = wantsPlayback }
        }
    }
    private var lastDiagnosticSnapshot = Date.distantPast
    private var transferCheckpoint:(engine:ObjectIdentifier,time:Date,metrics:LocalTransferMetrics)?
    var displayTitle: String { MediaDisplayTitle.clean(selectedSource?.filename ?? selectedSource?.descriptionText.components(separatedBy:.newlines).first ?? "Video da Stremio") }
    var sourceVideoReceiverModel: String? { connected ? castSession?.device.modelName : nil }
    var deviceName: String { castSession?.device.friendlyName ?? lastDevice?.friendlyName ?? "Chromecast" }

    private var backgroundServiceStopped=false
    override init() {
        super.init()
        bufferingPathMonitor.pathUpdateHandler={ [weak self] path in
            let offline=path.status == .unsatisfied
            let constrained=path.isExpensive || path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.bufferingPhoneOffline=offline
                if self.constrainedPath != constrained {
                    self.constrainedPath=constrained
                    self.reorderSources()
                }
                self.updateBufferingConnectionNotice(sample:false)
            }
        }
        bufferingPathMonitor.start(queue:DispatchQueue(label:"app.castbridge.buffering-path",qos:.utility))
        independentCaptions.onStatus={ [weak self] busy,issue in
            self?.subtitleDownloadBusy=busy
            self?.subtitleIssue=issue
            self?.subtitlePlaybackWarning=issue
        }
        NotificationCenter.default.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.automaticSyncTask?.cancel()
                self?.automaticSyncTask = nil
            }
        }
        PlaybackDiagnostics.record(.app,["phase":"launch"])
        NotificationCenter.default.addObserver(forName:UIApplication.didReceiveMemoryWarningNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in
                self?.warmDocument=nil
                self?.cancelMenuCaption()
                PlaybackDiagnostics.record(.app,["phase":"memory_warning"])
            }
        }
        positionKey = UserDefaults.standard.string(forKey: "cast.session.positionKey")
        if let positionKey { lastGoodPosition = UserDefaults.standard.double(forKey: positionKey) }
        CastActivityCommands.handler = { [weak self] command in await self?.systemCommand(command) ?? false }
        lockScreen.handler = { [weak self] command in await self?.systemCommand(command) ?? false }
    }
    deinit { bufferingPathMonitor.cancel() }
    private var castSession: GCKCastSession? { GCKCastContext.sharedInstance().sessionManager.currentCastSession }
    private var client: GCKRemoteMediaClient? { castSession?.remoteMediaClient }
    private func contentDigest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private var ownsCurrentMedia: Bool {
        guard let info = client?.mediaStatus?.mediaInformation else { return false }
        let candidates = [info.contentURL?.absoluteString, info.contentID].compactMap { $0 }.filter { !$0.isEmpty }
        if let expectedContentID { return CastContentIdentity.matches(expected:expectedContentID,contentURL:info.contentURL?.absoluteString,contentID:info.contentID) }
        guard let saved = UserDefaults.standard.string(forKey: "cast.session.content") else { return false }
        return candidates.contains { contentDigest($0) == saved }
    }
    private func capturePosition() {
        guard connected, !rejoinStatus.pending, timeline.target == nil, timeline.queuedTarget == nil, !checkingStream, ownsCurrentMedia, !loadPending, let client,
              let state = client.mediaStatus?.playerState, state == .playing || state == .paused else { return }
        guard let value=receiverClock.capture(relative:client.approximateStreamPosition(),loaded:hasLoaded,suspended:backgroundServiceStopped) else{return}
        lastGoodPosition = value
        persistPosition(value, now:Date())
    }
    private func persistPosition(_ value: Double, now: Date) {
        guard episodeAudioChoice==nil,let positionKey,
              lastPersistedPosition.map({abs(value - $0) >= 0.1}) ?? true else {return}
        UserDefaults.standard.set(value,forKey:positionKey)
        UserDefaults.standard.set(now,forKey:positionKey+".updated")
        lastPersistedPosition = value; lastPositionSave = now
    }
    func savePlaybackPosition(phase:String = "background") {
        if embeddedCaptionTask==nil {cancelMenuCaption()}
        capturePosition();syncStremioProgress(force:true)
        refreshSystemControls()
        PlaybackDiagnostics.record(.app,["phase":phase,"position":PlaybackDiagnostics.number(lastGoodPosition)])
        recordEnergySnapshot(); PlaybackDiagnostics.shared.flush()
        updateStatusTimer()
    }
    private func syncStremioProgress(completed:Bool=false,force:Bool=false) {
        guard episodeAudioChoice==nil,let handoff,let confirmed=lastConfirmedPosition,
              confirmed.isFinite,confirmed>=0,duration.isFinite,duration>0 else{return}
        let ended=completed && confirmed>=duration-max(2,min(30,duration*0.02))
        StremioSync.shared.observe(type:handoff.type,videoID:handoff.id,
            title:handoff.type=="series" ? displayTitle.components(separatedBy:" · S").first ?? displayTitle:displayTitle,
            position:ended ? duration:confirmed,duration:duration,completed:ended,force:force,
            episodes:SeriesNavigation.seriesID(handoff.id).map{SeriesNavigation.ordered(episodes,series:$0,includeSpecials:true).map(\.id)} ?? [],
            playing:playing && !loadPending && !checkingStream && !loading && timeline.target==nil && timeline.queuedTarget==nil)
    }
    private var playbackEnergy = PlaybackEnergySummary()
    private var playbackRoute:String {
        if checkingStream || (!hasLoaded && !loadPending && (remotePreparing || expectedContentID==nil)) {return "preparazione"}
        if remoteConverted{return "real-debrid"}
        return nativeEngine.map{String(describing:$0.diagnosticMode)} ?? "diretto"
    }
    private func samplePlaybackEnergy() {
        let device=UIDevice.current
        playbackEnergy.sample(time:ProcessInfo.processInfo.systemUptime,mode:playbackRoute,thermal:ProcessInfo.processInfo.thermalState.rawValue,
                              battery:device.batteryLevel,power:device.batteryState.rawValue,buffering:bufferingSince != nil,bufferKind:bufferingKind)
    }

    private func recordEnergySnapshot() {
        samplePlaybackEnergy()
        if let prepared {
            let video=prepared.video
            let audio=prepared.audio.first(where:{$0.key==selectedAudio})
            let subtitle=prepared.subtitles.first(where:{$0.key==selectedSubtitle})
            var format:[String:String]=["phase":"context","codec":video?.codec ?? "unknown",
                "audio":audio?.codec ?? "unknown","channels":String(audio?.channels ?? 0),
                "subtitle":subtitle?.codec ?? selectedSubtitle,"mode":playbackRoute,
                "local":String(localProcessing),"generation":String((nativeEngineGeneration ?? streamRequests.generation).uuidString.prefix(8)),"requestGeneration":String(streamRequests.generation.uuidString.prefix(8)),
                "session":String(client?.mediaStatus?.mediaSessionID ?? 0),"previousSession":String(loadedMediaSessionID ?? 0)]
            if let video {
                format["width"]=String(video.width);format["height"]=String(video.height)
                format["fps"]=PlaybackDiagnostics.number(video.frameRate)
                if video.bitrate>0 {format["rate"]=String(video.bitrate)}
            }
            if let bytes=selectedSource?.behaviorHints?.videoSize,bytes>0 {format["bytes"]=String(bytes)}
            format["overlayOriginal"]=overlayOriginalResult
            format["overlayNormalized"]=overlayNormalizedResult
            PlaybackDiagnostics.record(.metadata,format)
        }
        let device=UIDevice.current
        PlaybackDiagnostics.record(.snapshot,["phase":"energy","writes":String(PlaybackDiagnostics.shared.persistenceWrites),"battery":device.batteryLevel < 0 ? "unknown":PlaybackDiagnostics.number(Double(device.batteryLevel)*100),"power":String(device.batteryState.rawValue),"thermal":String(ProcessInfo.processInfo.thermalState.rawValue),"lowPower":String(ProcessInfo.processInfo.isLowPowerModeEnabled),"local":String(localProcessing),"position":PlaybackDiagnostics.number(position)])
        guard let engine=nativeEngine else { return }
        if var metrics=engine.productionMetrics() {
            metrics["mode"]=String(describing:engine.diagnosticMode)
            metrics["generation"]=String((nativeEngineGeneration ?? streamRequests.generation).uuidString.prefix(8))
            metrics["paused"]=String(!playWhenReady)
            PlaybackDiagnostics.record(.producer,metrics)
        }
        let source=sourceRequests.generation
        Task { [weak self,weak engine] in
            guard let self,let engine,let metrics=await engine.transferMetrics(),self.nativeEngine === engine,self.sourceRequests.accepts(source) else { return }
            let now=Date(),identity=ObjectIdentifier(engine)
            if let old=self.transferCheckpoint,old.engine==identity {
                let seconds=now.timeIntervalSince(old.time)
                if seconds>0 {
                    PlaybackDiagnostics.record(.producer,["phase":"transfer","writes":String(max(0,metrics.mediaWrites-old.metrics.mediaWrites)),"bytes":String(metrics.bytes),"seconds":PlaybackDiagnostics.number(seconds),"rate":PlaybackDiagnostics.number(Double(max(0,metrics.bytes-old.metrics.bytes))*8/seconds),"upstreamWait":PlaybackDiagnostics.number(max(0,metrics.upstreamWait-old.metrics.upstreamWait)),"downstreamWait":PlaybackDiagnostics.number(max(0,metrics.downstreamWait-old.metrics.downstreamWait)),"paused":String(!self.playWhenReady),"mode":String(describing:engine.diagnosticMode),"generation":String((self.nativeEngineGeneration ?? self.streamRequests.generation).uuidString.prefix(8))])
                }
            }
            let canary=metrics.canary
            if canary.count>0,(self.transferCheckpoint?.engine != identity || self.transferCheckpoint?.metrics.canary != canary),
               let generation=self.nativeEngineGeneration,self.streamRequests.accepts(generation) {
                PlaybackDiagnostics.record(.producer,["phase":"local_transport_canary",
                    "generation":String(generation.uuidString.prefix(8)),
                    "get":String(canary.count),"getOrder":canary.firstFour.joined(separator:":"),
                    "rangeNone":String(canary.none),"rangeZero":String(canary.zero),"rangeOther":String(canary.other),
                    "initSent":String(canary.initResponses),"fragmentsSentMax":String(canary.maxCompletedFragmentsOnOneResponse),
                    "shapeUnknown":String(canary.unknownResponses)])
            }
            if let generation=self.nativeEngineGeneration { self.playbackEnergy.observeBytes(metrics.bytes,generation:generation) }
            self.transferCheckpoint=(identity,now,metrics)
        }
    }
    var canRunOfflineLab:Bool {
        !busy && !hasLoaded && !loading && !loadPending && !checkingStream && !remotePreparing &&
        !subtitleDownloadBusy && !playing && nativeEngine == nil
    }
    func copyDiagnostics() {
        PlaybackDiagnostics.record(.snapshot,["phase":"copy","connected":String(connected),"local":String(localProcessing),"position":PlaybackDiagnostics.number(position),"duration":PlaybackDiagnostics.number(duration),"pending":String(loading || loadPending || checkingStream)])
        samplePlaybackEnergy()
        let report = [playbackEnergy.report,PlaybackDiagnostics.shared.report()].compactMap{$0}.joined(separator:"\n\n")
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:report]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(3600)])
    }
    func refreshConnection(retryImmediately: Bool = false) {
        independentCaptions.attach(castSession)
        let manager = GCKCastContext.sharedInstance().sessionManager
        if !listenersAttached { manager.add(self); listenersAttached = true }
        if observedClient !== client {
            observedClient?.remove(self); observedClient = client; client?.add(self)
        }
        if !rejoinStatus.pending { client?.requestStatus() }
        if let device = castSession?.device { lastDevice = device }
        if retryImmediately && !manager.hasConnectedCastSession() { reconnectControls(immediate:true) }
        updateStatus()
        if let status=client?.mediaStatus,blocksAutomaticWorkForTerminal(status) {return}
        if resumePendingRecovery() { return }
        if trackIntent == .resumeStartup && !hasLoaded {
            applyPendingTrackChange()
            return
        }
        if !remotePreparing && !awaitingQualityChoice && connected && !rejoinStatus.pending && wantsPlayback && prepared != nil && !busy && !loading && !hasLoaded && !loadPending {
            if recovery.attempts>0 {
                if !recoverPlayback(allowVideoConversion:false) {
                    message="Il recupero automatico non è riuscito. Puoi riprovare dal punto conservato."
                    playbackIssue=message
                }
            } else {load()}
        }
    }
    func sessionManager(_ manager: GCKSessionManager, didStart session: GCKSession) { refreshConnection() }
    func sessionManager(_ manager: GCKSessionManager, didResumeSession session: GCKSession) { refreshConnection() }
    @objc(sessionManager:didSuspendSession:withReason:)
    func sessionManager(_ manager:GCKSessionManager,didSuspend session:GCKSession,with reason:GCKConnectionSuspendReason) {
        guard castSession == nil || castSession === session else { return }
        PlaybackDiagnostics.record(.cast,["phase":"suspend","code":String(reason.rawValue)])
        castConnectionLost()
    }
    func sessionManager(_ manager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        guard castSession == nil || castSession === session else { return }
        var fields=error.map{PlaybackDiagnostics.errorFields($0,phase:"end")} ?? ["phase":"end"]
        fields["result"]=error == nil ? "normal":"error"
        PlaybackDiagnostics.record(.cast,fields)
        if wantsPlayback && (error != nil || UIApplication.shared.applicationState != .active) {
            castConnectionLost()
            return
        }
        capturePosition()
        abandonDelivery()
        connected = false; updateStatusTimer()
    }
    private func castConnectionLost() {
        naturalEnd=CastNaturalEndWitness()
        if startupText != nil {failStartupText(index:false)}
        connected = false; clearBufferingConnectionNotice()
        if wantsPlayback && !backgroundServiceStopped {
            if hasLoaded || loadPending || expectedContentID != nil { rejoinStatus.disconnected() }
            progress.reset(); bufferingSince = nil
            loadTimeout?.cancel(); loadTimeout = nil
            if let request=subtitleRequest,!finishAutomaticSwitch(request,failed:true) {
                // Retry a manual receiver track edit after rejoining the same film.
                trackIntent.enqueue()
            }
            subtitleRequest = nil; pendingSubtitle = nil; pendingSubtitleDelay = nil; pendingTextID=nil
            finishCommand(false)
            message = "Ricollego i controlli alla TV…"
            updateActivity(status:"Riconnessione")
            reconnectControls()
        }
        updateStatusTimer()
    }
    func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        guard client === observedClient, client === self.client else { return }
        let sameSample=mediaStatus != nil && mediaStatus?.mediaSessionID==client.mediaStatus?.mediaSessionID &&
            mediaStatus?.playerState==client.mediaStatus?.playerState && mediaStatus?.streamPosition==client.mediaStatus?.streamPosition
        updateStatus(fresh:mediaStatus != nil,freshClock:sameSample,terminalSample:mediaStatus)
    }
    private func updateStatusTimer() {
        let interval = CastStatusCadence.interval(foreground:UIApplication.shared.applicationState == .active,
            connected:connected,deliveringLocally:localProcessing,starting:loadPending || checkingStream,
            ownsPlayback:wantsPlayback && !backgroundServiceStopped)
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate(); timer = nil
        guard let interval else { return }
        timer = Timer.scheduledTimer(withTimeInterval:interval,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateStatus() }
        }
        timer?.tolerance = interval / 10
    }
    private func naturalEndScope(_ status:GCKMediaStatus,session:GCKCastSession,client:GCKRemoteMediaClient) -> CastNaturalEndWitness.Scope? {
        guard hasLoaded,!loadPending,!checkingStream,!seekIntent.pending,
              timeline.target==nil,timeline.queuedTarget==nil,
              client === observedClient,client === self.client,session === castSession,
              let stream=loadedStreamGeneration,streamRequests.accepts(stream),
              status.mediaSessionID>0,status.mediaSessionID==loadedMediaSessionID else{return nil}
        return .init(source:sourceRequests.generation,stream:stream,seek:seekIntent.generation,
                     client:ObjectIdentifier(client),session:ObjectIdentifier(session),media:status.mediaSessionID)
    }

    private func blocksAutomaticWorkForTerminal(_ status:GCKMediaStatus) -> Bool {
        guard status.playerState == .idle,status.idleReason == .finished,
              status.mediaInformation == nil || ownsCurrentMedia else{return false}
        // A terminal status cannot describe a replacement that is still preparing
        // or has not yet been confirmed. Never let it cancel that transaction.
        if loadPending || checkingStream {return true}
        guard let stream=loadedStreamGeneration,streamRequests.accepts(stream) else{return false}
        return hasLoaded || (loadedMediaSessionID ?? 0)>0
    }

    private func updateStatus(fresh: Bool = false,freshClock:Bool=false,terminalSample:GCKMediaStatus?=nil) {
        defer { updateStatusTimer(); updateBufferingConnectionNotice() }
        let isConnected = GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession()
        PlaybackDiagnostics.shared.changed("connection",event:.cast,["connected":String(isConnected)])
        guard let session = castSession, let client = session.remoteMediaClient, isConnected else {
            if connected { castConnectionLost() }
            else if wantsPlayback && !backgroundServiceStopped { reconnectControls() }
            return
        }
        let justConnected = !connected
        connected = true
        if justConnected {reorderSources()}
        guard !backgroundServiceStopped else { return }
        reconnectTask?.cancel(); reconnectTask = nil
        // FINISHED can outlive a LOAD, including when CAF reuses URL and mediaSessionID.
        // Consume it here, before any reconnect/recovery or ordinary playback side effects.
        if let status=client.mediaStatus,blocksAutomaticWorkForTerminal(status) {
            guard !loadPending,!checkingStream else{return}
            let now=ProcessInfo.processInfo.systemUptime
            let scope=terminalSample === status ? naturalEndScope(status,session:session,client:client) : nil
            if let scope,naturalEnd.consume(scope:scope,now:now) {
                if bufferedResume != nil {finishCommand(false,refresh:false,flush:false,restorePump:false)}
                finishOwnedPlayback()
            } else if rejoinStatus.pending {
                if rejoinStatus.settleUnconfirmedTerminal(now:now) {
                    PlaybackDiagnostics.record(.cast,["phase":"rejoin","result":"terminal_unconfirmed"])
                    message="Fine della riproduzione non confermata. La posizione è conservata."
                } else if rejoinStatus.shouldRequest(now:now) {
                    client.requestStatus()
                }
            } else if let scope,naturalEnd.reportUnconfirmed(scope:scope,now:now) {
                PlaybackDiagnostics.record(.cast,["phase":"terminal","result":"unconfirmed"])
                message="Fine della riproduzione non confermata. La posizione è conservata."
            }
            return
        }
        if rejoinStatus.pending {
            let now = ProcessInfo.processInfo.systemUptime
            if rejoinStatus.shouldRequest(now:now) { client.requestStatus() }
            guard let status = client.mediaStatus else { return }
            let owns = ownsCurrentMedia
            let sameSession = loadedMediaSessionID.map { $0 > 0 && $0 == status.mediaSessionID } ?? false
            let idle = status.playerState == .idle
            let stopped = !loadPending && !checkingStream && idle && status.idleReason == .cancelled
                && (owns || (sameSession && status.mediaInformation == nil))
            let decision = rejoinStatus.observe(now:now,fresh:fresh,matches:owns,
                hasMedia:status.mediaInformation != nil,idle:idle,stopped:stopped)
            guard decision != .wait else { return }
            rejoinStatus.reset()
            PlaybackDiagnostics.record(.cast,["phase":"rejoin","result":String(describing:decision)])
            switch decision {
            case .owned:
                if loadPending {
                    // A fresh status for the requested content can outlive the
                    // transport acknowledgement. Existing readiness checks still apply.
                    loadAccepted = loadAccepted || !idle
                    armLoadTimeout()
                }
            case .stopped:
                abandonDelivery(); message = "Riproduzione interrotta."
                return
            case .otherMedia:
                abandonDelivery(); message = "La TV sta riproducendo un altro contenuto."
                return
            case .missing:
                if !checkingStream {
                    clearLoadRequest()
                    if !recoverPlayback(allowVideoConversion:false,forceLocalOnDirectFailure:false,transportOnly:true) {
                        abandonDelivery()
                        message = "Il recupero automatico non è riuscito. Puoi riprovare dal punto conservato."
                        playbackIssue = message
                    }
                }
                return
            case .wait: return
            }
        }
        if resumePendingRecovery() { return }
        if !userAdjustingVolume { volume = Double(session.currentDeviceVolume) }
        deviceMuted = session.currentDeviceMuted
        if let status = client.mediaStatus {
            PlaybackDiagnostics.shared.changed("receiver",event:.cast,["status":String(status.playerState.rawValue),"idle":String(status.idleReason.rawValue),"owned":String(ownsCurrentMedia),"pending":String(loadPending),"local":String(localProcessing),"session":String(status.mediaSessionID),"previousSession":String(loadedMediaSessionID ?? 0)])
            if Date().timeIntervalSince(lastDiagnosticSnapshot) >= 15 {
                lastDiagnosticSnapshot = Date()
                PlaybackDiagnostics.record(.snapshot,["position":PlaybackDiagnostics.number(position),"reported":PlaybackDiagnostics.number(client.approximateStreamPosition()+streamOffset),"raw":PlaybackDiagnostics.number(status.streamPosition+streamOffset),"confirmed":PlaybackDiagnostics.number(lastConfirmedPosition ?? -1),"offset":PlaybackDiagnostics.number(streamOffset),"duration":PlaybackDiagnostics.number(duration),"target":PlaybackDiagnostics.number(timeline.target ?? -1)])
                recordEnergySnapshot()
            }
            // This status still belongs to the stream being replaced. Keep the
            // requested position, autoplay intent and any new preparation intact.
            if checkingStream { return }
            if let loadedStreamGeneration, !streamRequests.accepts(loadedStreamGeneration) { return }
            if status.playerState == .idle, status.idleReason == .cancelled, hasLoaded, !loadPending,
               status.mediaInformation == nil, let loadedMediaSessionID, loadedMediaSessionID > 0,
               loadedMediaSessionID == status.mediaSessionID {
                abandonDelivery(); message = "Riproduzione interrotta."
                return
            }
            if loadPending,ownsCurrentMedia,status.playerState != .idle,status.mediaSessionID>0 {
                observedLoadSession=status.mediaSessionID
            }
            if status.playerState == .idle,status.idleReason == .error,
               ClassicStartup.currentError(pending:loadPending,accepted:loadAccepted,seen:observedLoadSession,
                                           session:status.mediaSessionID,missingInfo:status.mediaInformation==nil) {
                PlaybackDiagnostics.record(.cast,["phase":"load_idle_error","session":String(status.mediaSessionID),"local":String(localProcessing)])
                clearLoadRequest()
                hasLoaded=false
                if nativeEngine?.progressiveCaptions != nil,recoverPlayback(allowVideoConversion:false){return}
                if advanceAutoplaySource() || recoverPlayback(allowVideoConversion:false){return}
                message="La TV ha rifiutato il flusso. La posizione è conservata."
                playbackIssue=message
                return
            }
            // Receivers can reuse mediaSessionID across LOAD calls. Match the
            // expected content instead; never copy another video's position.
            guard ownsCurrentMedia else {
                bufferingSince=nil
                if hasLoaded && !loadPending && status.mediaInformation != nil {
                    abandonDelivery(); message = "La TV sta riproducendo un altro contenuto."
                }
                if !loadPending && timeline.target == nil { playing = false }
                return
            }
            if loadPending && !loadAccepted { return }
            if status.playerState != .buffering {bufferingSince=nil}
            if loadPending && status.playerState == .idle && status.idleReason != .error { return }
            if var resume=bufferedResume {
                if !controlRequests.accepts(resume.control) || bufferedResumeScope(client) != resume.scope ||
                   (fresh && freshClock && status.playerState == .idle) {
                    // Let the normal receiver state machine handle a genuine current terminal status.
                    finishCommand(false,refresh:false,flush:false,restorePump:false)
                } else {
                    // During this one attempt a stale PAUSED does not send another PLAY.
                    let now=ProcessInfo.processInfo.systemUptime
                    resume.witness.observe(status.streamPosition,at:now,fresh:fresh && freshClock,playing:status.playerState == .playing)
                    bufferedResume=resume
                    guard resume.accepted,status.playerState == .playing,resume.witness.recentMovement(at:now) else{return}
                    finishCommand(true,refresh:false,flush:false)
                }
            }
            if (status.playerState == .playing || status.playerState == .paused) && !playbackIntent.accepts(status.playerState == .playing) {
                if intentCorrection != playWhenReady {
                    intentCorrection=playWhenReady
                    PlaybackDiagnostics.record(.command,["phase":"intent_correction","action":playWhenReady ? "play":"pause"])
                    let request=playWhenReady ? client.play():client.pause()
                    intentCorrectionRequest=request;request.delegate=self
                }
                return
            }
            if status.playerState == .playing || status.playerState == .paused { intentCorrection=nil }
            let wasPlaying=playing
            playing = status.playerState == .playing
            if (status.playerState == .playing && (!loadPending || playWhenReady)) || (status.playerState == .paused && (!loadPending || !playWhenReady)) { nativeEngine?.setReceiverPaused(status.playerState == .paused) }
            if loadPending && loadAccepted && playWhenReady && status.playerState == .paused { _ = client.play() }
            if loadPending && loadAccepted && !playWhenReady && status.playerState == .playing { _ = client.pause() }
            let observed = client.approximateStreamPosition() + streamOffset
            if !loadPending,!checkingStream,timeline.target == nil,timeline.queuedTarget == nil {
                let relative = playing ? observed-streamOffset : status.streamPosition
                nativeEngine?.progressiveCaptions?.update(position:relative)
            }
            let ready = (status.playerState == .playing && (!loadPending || playWhenReady)) || (status.playerState == .paused && (!loadPending || !playWhenReady))
            // A transient PLAYING acknowledgement at time zero is not proof
            // that video has started. Keep the timeout armed until real media
            // time advances; a paused load can be acknowledged without motion.
            let reportedTime = status.streamPosition+streamOffset
            let progressed = !loadPending || PlaybackReadiness.progressed(actual:reportedTime,start:loadStartPosition,paused:!playWhenReady)
            let freshLoad = fresh && loadPending && loadAccepted && playWhenReady && playing
            let remoteJump = timeline.awaitingRemoteSeek
            let confirmed = remoteJump
                ? timeline.observeRemoteSeek(reported:reportedTime,ready:ready && !loadPending,
                    fresh:freshClock && loadedMediaSessionID == status.mediaSessionID,playing:playing)
                : timeline.observe(observed,ready:ready && progressed && (!loadPending || loadAccepted),
                freshPlayingLoad:freshLoad ? (reportedTime,Date.timeIntervalSinceReferenceDate) : nil)
            if loadPending,loadAccepted,ready,!confirmed,!fresh,
               timeline.shouldProbeLoad(now:Date.timeIntervalSinceReferenceDate) {
                client.requestStatus()
            }
            if confirmed && timeline.queuedTarget == nil {
                let observed = remoteJump ? reportedTime : observed
                lastGoodPosition = observed
                let actual=status.streamPosition+streamOffset
                if actual.isFinite,actual >= 0 { lastConfirmedPosition=actual }
                let now = Date()
                if observed > 0, now.timeIntervalSince(lastPositionSave) >= 10 {
                    persistPosition(observed,now:now)
                }
                position = observed
            }
            let reported = status.mediaInformation?.streamDuration ?? 0
            let known = prepared?.duration ?? UserDefaults.standard.double(forKey:"cast.session.duration")
            let d = localProcessing ? (known > 0 ? known : (reported > 0 ? reported + streamOffset : duration)) : (reported.isFinite && reported > 0 ? reported : (known > 0 ? known : duration))
            if d.isFinite && d > 0 { duration = d }
            if let scope=naturalEndScope(status,session:session,client:client),bufferedResume==nil {
                let now=ProcessInfo.processInfo.systemUptime
                if status.playerState == .playing,playWhenReady {
                    if terminalSample === status {
                        naturalEnd.observe(scope:scope,raw:reportedTime,duration:duration,now:now)
                    }
                    if !fresh,naturalEnd.shouldProbe(scope:scope,estimate:observed,duration:duration,now:now) {
                        client.requestStatus()
                    }
                } else if status.playerState == .paused {
                    naturalEnd.pause(scope:scope)
                }
            }
            let currentLoad = !loadPending || loadAccepted
            let watchRemote = remoteConverted && !localProcessing && remoteSeekWatch?.stream == streamRequests.generation &&
                remoteSeekWatch?.seek == seekIntent.generation && remoteSeekWatch?.session == status.mediaSessionID &&
                hasLoaded && !remotePreparing && !rejoinStatus.pending && !trackChangePending && !userSeeking &&
                commandContinuation == nil && subtitleRequest == nil && !backgroundServiceStopped
            if (localProcessing || watchRemote),!loadPending,!checkingStream,timeline.target == nil,timeline.queuedTarget == nil {
                let expected=playWhenReady && (status.playerState == .playing || status.playerState == .buffering)
                let localStart = localProcessing && status.playerState == .buffering && (0.0...1.0).contains(status.streamPosition)
                    && hasLoaded && !rejoinStatus.pending && !trackChangePending && !userSeeking
                    && commandContinuation == nil && subtitleRequest == nil && !backgroundServiceStopped
                    && UIApplication.shared.applicationState == .active
                if progress.observe(position:reportedTime,now:Date(),expectedToAdvance:expected,fresh:freshClock,afterRemoteSeek:watchRemote,localStartupBuffer:localStart) {
                    if watchRemote {
                        remoteSeekWatch=nil
                        lastConfirmedPosition=reportedTime
                        lastGoodPosition=reportedTime
                    }
                    progress.reset()
                    PlaybackDiagnostics.record(.recovery,["phase":"clock_stalled","position":PlaybackDiagnostics.number(lastConfirmedPosition ?? lastGoodPosition)])
                    if recoverPlayback(allowVideoConversion:false) { return }
                } else if progress.shouldProbe {
                    PlaybackDiagnostics.record(.cast,["phase":"clock_probe","position":PlaybackDiagnostics.number(reportedTime)])
                    client.requestStatus()
                }
            }
            if watchRemote && progress.stable {remoteSeekWatch=nil}
            if progress.stable && (!localProcessing || nativeEngine?.failed != true) { recovery.reset() }
            if ready && confirmed && currentLoad && (!localProcessing || nativeEngine?.failed != true) {
                if timeline.queuedTarget==nil,!checkingStream,!seekIntent.pending,commandContinuation==nil {
                    if let jump=jumpStart {
                        recordLatency(jump.kind,start:jump.time,actual:reportedTime,target:jump.target)
                        jumpStart=nil
                    }
                    if playing,let start=sourceStart {
                        recordLatency("source_playing",start:start,actual:reportedTime)
                        if let handoffStart {recordLatency("handoff_playing",start:handoffStart,actual:reportedTime)}
                        sourceStart=nil;handoffStart=nil
                    }
                }
                if loadPending || !hasLoaded { playbackIssue = nil }
                hasLoaded = true; wantsPlayback = true
                episodeAutoplay=nil;requireEpisodeLanguage=false
                loadedMediaSessionID=status.mediaSessionID
                if let choice=episodeAudioChoice,choice.selected,sourceRequests.accepts(choice.source),
                   sourceRevision==choice.revision,prepared?.directURL==choice.input,
                   loadedAudioKey==selectedAudio,let actual=lastConfirmedPosition,actual>0 {
                    episodeAudioChoice=nil
                    persistPosition(actual,now:Date())
                }
                syncStremioProgress(force:wasPlaying && !playing)
                if loadedAudioKey==selectedAudio,loadedSubtitle==selectedSubtitle {
                    confirmedChoice=(selectedAudio,selectedSubtitle,selectedOnlineSubtitle,subtitleDelay,subtitleSourceFrameRate,subtitleMeasuredScale)
                }
                playWhenReady = playing
                if loadPending {
                    loadPending = false; loading = false; loadTimeout?.cancel(); hasLoaded = true
                    verifyRemoteText()
                }
                if !checkingStream { message = playing ? "In riproduzione sulla TV." : "In pausa sulla TV." }
                updateActivity(status: playing ? "In riproduzione" : "In pausa")
                prepareDirectControls()
                flushQueuedSeek()
                applyPendingTrackChange()
                applyStartupTextIfReady()
                applyLateOpeningCaption()
                tryExternalReplacement()
                applyPendingSubtitleAppearance()
                applySubtitleTiming()
                applyAutomaticSubtitleTimingIfSafe()
                if progress.stable,playing,localProcessing,selectedSubtitle=="none",
                   automaticWarmSource != sourceRequests.generation {
                    prepareSubtitleMenu(automatic:true)
                }
            } else if status.playerState == .buffering {
                if bufferingSince == nil { bufferingSince = Date() }
                let stalled = Date().timeIntervalSince(bufferingSince!) >= 45
                if stalled && localProcessing && freshClock {
                    if recoverPlayback(allowVideoConversion:false) { return }
                    playbackIssue = "Il flusso è fermo. La posizione è conservata: puoi riprovare o cambiare sorgente."
                    hasLoaded = false; loading = false; loadPending = false
                }
                message = stalled ? "Buffering prolungato. Riprova dal punto conservato o cambia sorgente." : "Caricamento sulla TV…"
                updateActivity(status: stalled ? "Buffering: apri l’app per riprovare" : "Caricamento")
            } else if status.playerState == .idle && currentLoad && status.idleReason == .error {
                loadPending = false; loading = false; loadTimeout?.cancel(); loadRequest = nil
                hasLoaded=false
                if nativeEngine?.progressiveCaptions != nil, recoverPlayback(allowVideoConversion:false) {return}
                if advanceAutoplaySource(){return}
                if recoverPlayback(allowVideoConversion:false) { return }
                message = "La riproduzione si è interrotta. Riprova: la posizione è conservata."
                updateActivity(status: "Errore: apri l’app per riprovare")
            } else if status.playerState == .idle && currentLoad && status.idleReason == .cancelled {
                abandonDelivery(); message = "Riproduzione interrotta."
            }
        }
    }
    private func reconnectControls(immediate: Bool = false) {
        guard wantsPlayback, !backgroundServiceStopped, let device = lastDevice else { return }
        if immediate { reconnectTask?.cancel(); reconnectTask = nil }
        guard reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in
            var schedule = CastReconnectSchedule()
            var delay: TimeInterval = immediate ? 0 : schedule.delay(foreground:UIApplication.shared.applicationState == .active)
            while !Task.isCancelled {
                if delay > 0 { try? await Task.sleep(nanoseconds:UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled, let self else { return }
                guard self.wantsPlayback, !self.backgroundServiceStopped else { self.reconnectTask = nil; return }
                let manager = GCKCastContext.sharedInstance().sessionManager
                if manager.hasConnectedCastSession(), self.client != nil {
                    self.reconnectTask = nil; self.refreshConnection(); return
                }
                if !manager.hasConnectedCastSession(), manager.connectionState != .connecting {
                    _ = manager.startSession(with:device)
                }
                delay = schedule.delay(foreground:UIApplication.shared.applicationState == .active)
            }
        }
    }
    private func abandonDelivery() {
        samplePlaybackEnergy(); playbackEnergy.end()
        wantsPlayback = false; reconnectTask?.cancel(); reconnectTask = nil; rejoinStatus.reset()
        recovery.reset(); progress.reset(); bufferingSince = nil; clearBufferingConnectionNotice()
        streamRequests.invalidate()
        streamCheckTask?.cancel(); streamCheckTask = nil; checkingStream = false
        clearLoadRequest(); finishCommand(false)
        stopCaptionDelivery(); independentCaptions.stop(); stopLocalProcessing()
        directCaptureTask?.cancel();directCaptureKey=nil;CastDirectControl.clear()
        lockScreen.clear(); hasLoaded = false; playing = false
    }
    private func finishOwnedPlayback() {
        guard wantsPlayback || hasLoaded else{return}
        bufferingSince=nil
        samplePlaybackEnergy()
        playbackEnergy.end()
        PlaybackDiagnostics.record(.load,["phase":"finished","position":PlaybackDiagnostics.number(lastConfirmedPosition ?? lastGoodPosition)])
        syncStremioProgress(completed:true,force:true)
        let continueSeries=(UserDefaults.standard.object(forKey:"cast.series.autoplay") as? Bool ?? true) && (SeriesNavigation.autoplayNext(orderedEpisodes,current:currentEpisodeID) != nil)
        directCaptureTask?.cancel();directCaptureKey=nil;CastDirectControl.clear()
        streamRequests.invalidate()
        stopCaptionDelivery();wantsPlayback=false;lockScreen.clear(reason:"finished")
        reconnectTask?.cancel(); reconnectTask = nil; rejoinStatus.reset()
        loadPending=false;loading=false;loadTimeout?.cancel();loadRequest=nil
        if let positionKey { UserDefaults.standard.set(0,forKey:positionKey);UserDefaults.standard.set(Date(),forKey:positionKey+".updated") }
        sourceResume=nil;hasLoaded=false;lastGoodPosition=0;lastConfirmedPosition=nil
        loadedMediaSessionID=nil;timeline.reset();recovery.reset();progress.reset()
        stopLocalProcessing();playing=false;message="Riproduzione terminata."
        if continueSeries {scheduleUpcomingEpisode()}
    }
    private func prepareDirectControls() {
        guard connected, ownsCurrentMedia, let session = castSession,
              let digest = UserDefaults.standard.string(forKey:"cast.session.content") else { return }
        let host = session.device.ipAddress
        let key = host + "|" + digest
        guard directCaptureKey != key, directCaptureAttemptKey != key || Date().timeIntervalSince(directCaptureAttempt) > 30 else { return }
        directCaptureAttempt = Date()
        directCaptureAttemptKey = key
        directCaptureKey = key
        directCaptureTask?.cancel()
        directCaptureTask = Task {
            do { try await CastDirectControl.capture(host:host,contentDigest:digest) }
            catch { if !Task.isCancelled { directCaptureKey = nil } }
        }
    }
    func open(_ url: URL) {

        if url.scheme == "stremiocast" && url.host == "controls" {
            if client == nil { message = "Riconnetti Chromecast per usare i controlli." }
            return
        }
        handoffStart=ProcessInfo.processInfo.systemUptime
        PlaybackDiagnostics.record(.source,["phase":"handoff"])
        episodeRequest=UUID();episodeBusy=false;episodeTask?.cancel();episodes=[];fallbackEpisode=nil;episodeIssue=nil
        work?.cancel()
        clearSubtitleChoices()
        sourceResume = nil
        resetPlayback()
        providerSources=[];sources = []; selectedSource = nil; prepared = nil; handoff = nil; configuration = nil; originalURL = nil; hasLoaded = false; lastGoodPosition = 0
        do {
            let ticket = try BridgeClient.shared.ticket(from:url)
            let sourceToken = sourceRequests.generation
            busy = true; message = "Apro la sorgente…"
            work = Task {
                do {
                    let data = try await BridgeClient.shared.handoff(ticket:ticket)
                    try validateSource(sourceToken)
                    handoff = data; work = nil
                    beginSources(data)
                } catch is CancellationError { } catch {
                    if Task.isCancelled || !sourceRequests.accepts(sourceToken) { return }
                    busy = false
                    message = (error as? BridgeError)?.localizedDescription ?? "Non riesco ad aprire il collegamento. Riprova da Stremio."
                }
            }
        } catch { busy = false; message = (error as? BridgeError)?.localizedDescription ?? "Collegamento non valido." }
    }
    private func beginSources(_ data: BridgeHandoff) {
        cancelMenuCaption()
        warmDocument=nil
        refreshEpisodes()
        work?.cancel()
        sourceRequests.invalidate()
        let sourceToken = sourceRequests.generation
        do {
            guard let saved = try AddonConfigStore.load(provider:data.provider) else {
                busy = false; showSetup = true
                setupMessage = "Aggiungi il tuo collegamento personale " + data.provider.capitalized + " per continuare."
                message = "Configura l’add-on su questo iPhone."
                return
            }
            configuration = saved; busy = true; message = "Cerco la sorgente sul tuo account…"
            work = Task {
                do {
                    let found = try await BridgeClient.shared.sources(data,manifest:saved.manifest)
                    try validateSource(sourceToken)
                    providerSources=found;sources = rankedSources(found); busy = false; work = nil
                    if let wanted = data.selection, let selected = found.first(where: { $0.identity == wanted }) {
                        choose(selected)
                    } else {
                        message = data.selection == nil ? "Scegli una sorgente." : "La sorgente è cambiata: scegli un file dall’elenco aggiornato."
                    }
                } catch is CancellationError { } catch {
                    if Task.isCancelled || !sourceRequests.accepts(sourceToken) { return }
                    busy = false
                    message = (error as? BridgeError)?.localizedDescription ?? "Non riesco a leggere le sorgenti. Riprova da Stremio."
                }
            }
        } catch {
            busy = false; showSetup = true
            setupMessage = (error as? AddonConfigError)?.localizedDescription ?? "Non riesco a leggere la configurazione."
        }
    }
    @discardableResult func saveConfigurations(torrentio: String, comet: String, subtitleEndpoint: String = "", subtitleToken: String = "") -> Bool {
        do {
            var values: [AddonConfiguration] = []
            for (provider,input) in [("torrentio",torrentio),("comet",comet)] where !input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                do {values.append(try AddonConfigStore.parse(input,provider:provider))}
                catch {
                    setupMessage=(provider=="torrentio" ? "Torrentio: ":"Comet: ")+((error as? AddonConfigError)?.localizedDescription ?? "Collegamento non valido.")
                    return false
                }
            }
            guard !values.isEmpty || !subtitleEndpoint.isEmpty else { setupMessage = "Incolla almeno un collegamento personale."; return false }
            if !subtitleEndpoint.isEmpty { try SubtitleHosting.save(endpoint:subtitleEndpoint,token:subtitleToken) }
            for value in values { try AddonConfigStore.save(value) }
            showSetup = false; setupMessage = "Configurazione salvata."
            if let data = handoff {
                beginSources(data)
                if showSetup { return false }
            } else { message = "Configurazione salvata. Apri una sorgente Chromecast da Stremio." }
            return true
        } catch {
            setupMessage = (error as? AddonConfigError)?.localizedDescription ?? (error as? SubtitleError)?.localizedDescription ?? "Non riesco a salvare la configurazione."
            return false
        }
    }
    private func rankedSources(_ sources:[AddonStream]) -> [AddonStream] {
        let receiver = castSession.map { CastReceiverVideoProfile(modelName:$0.device.modelName) }
        return BridgeClient.orderedSources(sources,receiver:receiver,constrained:constrainedPath)
    }
    func reorderSources(){
        guard !providerSources.isEmpty else{return}
        let next=rankedSources(providerSources)
        if !sources.elementsEqual(next,by:{$0.rowID==$1.rowID}) {sources=next}
    }
    func changeSource() {
        clearSubtitleChoices()
        PlaybackDiagnostics.record(.source,["phase":"chooser","position":PlaybackDiagnostics.number(position)])
        captureSourceResume()
        resetPlayback()
        work?.cancel(); work = nil; busy = false; selectedSource = nil; prepared = nil; hasLoaded = false
        message = "Scegli una sorgente."
    }
    func choose(_ source: AddonStream,automaticEpisode:Bool=false) {
        let chosenAt=ProcessInfo.processInfo.systemUptime
        if !automaticEpisode{episodeAutoplay=nil}
        episodeRequest=UUID();episodeBusy=false;fallbackEpisode=automaticEpisode ? episodeAutoplay?.target:nil;episodeIssue=nil;requireEpisodeLanguage=automaticEpisode
        clearSubtitleChoices()
        if selectedSource != nil { captureSourceResume() }
        resetPlayback(preserveAutoplay:automaticEpisode)
        sourceStart=chosenAt
        if automaticEpisode {handoffStart=nil}
        wantsPlayback = true
        work?.cancel(); subtitleFile = nil; embeddedSubtitleURL = nil; selectedSource = source; prepared = nil; originalURL = nil; hasLoaded = false; lastGoodPosition = 0
        guard let handoff else { message = "Riapri la sorgente da Stremio."; return }
        let content = PlaybackContent(type:handoff.type,id:handoff.id)
        positionKey = content.positionKey
        // Old per-file keys were not scoped to an episode and can refer to a
        // different cut or episode. Only the canonical content key is trusted.
        let stored = UserDefaults.standard.double(forKey:content.positionKey)
        let resume = sourceResume?.content == content ? sourceResume : nil
        lastGoodPosition = max(0,resume?.position ?? stored)
        duration = resume?.duration ?? 0
        playWhenReady = resume?.playing ?? true
        if !automaticEpisode {UserDefaults.standard.set(lastGoodPosition,forKey:content.positionKey)}
        position = lastGoodPosition
        let sourceToken = sourceRequests.generation
        PlaybackDiagnostics.record(.source,["phase":"choose","generation":String(sourceToken.uuidString.prefix(8)),"position":PlaybackDiagnostics.number(lastGoodPosition)])
        busy = true; message = "Leggo audio e sottotitoli del file…"
        let owner="source-prepare-"+UUID().uuidString
        CastAudioSession.shared.acquire(owner)
        work = Task {
            let background=CastBackgroundLease(name:"Prepare episode source") { [weak self] in
                guard let self,self.sourceRequests.accepts(sourceToken) else{return}
                self.work?.cancel();self.work=nil;self.busy=false
                self.message="iOS ha interrotto la preparazione della sorgente. Puoi riprovare."
            }
            defer {
                CastAudioSession.shared.release(owner)
                background.end()
            }
            do {
                guard let key = configuration?.realDebridKey, !key.isEmpty else { throw BridgeError.cannotResolve }
                try validateSource(sourceToken)
                if PlaybackPreferences.subtitleSource() != "internal" {beginOpeningCaptions()}
                defer {if sourceRequests.accepts(sourceToken),openingMedia==nil {cancelOpeningCaptions()}}
                let resolver = RDNativeResolver(apiKey:key, session:URLSession(configuration:.ephemeral))
                var result: RDPreparedMedia
                let cacheKey = contentDigest(key + "|" + handoff.id + "|" + source.identity + "|" + (source.torrentHash ?? "") + "|" + source.url)
                if let (saved,time) = preparedCache[cacheKey], Date().timeIntervalSince(time) < 120 {
                    result = saved
                } else {
                    let direct: URL?
                    do { direct = try await BridgeClient.shared.resolveDirect(source) }
                    catch BridgeError.cannotResolve { direct = nil }
                    try validateSource(sourceToken)
                    if let direct {
                        let file = try await resolver.originalFile(directLink:direct)
                        try validateSource(sourceToken)
                        originalURL = file.download
                        result = try await EmbeddedMediaEngine.inspect(file.download,filename:file.filename)
                        result.downloadID=file.id
                    } else if let hash = source.torrentHash, let filename = source.filename {
                        let link = try await resolver.resolveTorrentLink(torrentHash:hash, filename:filename, videoSize:source.behaviorHints?.videoSize,onProgress:{ [weak self] state,progress in
                            guard let self else { return }
                            await self.showPreparationStatus(state,progress:progress,sourceToken:sourceToken)
                        })
                        let file = try await resolver.originalFile(directLink:link)
                        try validateSource(sourceToken)
                        originalURL = file.download
                        result = try await EmbeddedMediaEngine.inspect(file.download,filename:file.filename)
                        result.downloadID=file.id
                    } else { throw BridgeError.cannotResolve }
                    if preparedCache.count >= 8, let oldest = preparedCache.min(by:{$0.value.1 < $1.value.1})?.key { preparedCache[oldest] = nil }
                    preparedCache[cacheKey] = (result,Date())
                }
                try validateSource(sourceToken)
                guard !result.audio.isEmpty else { throw BridgeError.cannotResolve }
                if resume==nil {
                    let updated=UserDefaults.standard.object(forKey:content.positionKey+".updated") as? Date ?? (stored>0 ? Date.distantFuture:Date.distantPast)
                    let remote=await StremioSync.shared.resume(type:handoff.type,videoID:handoff.id,localUpdated:updated)
                    try validateSource(sourceToken)
                    if let remote {
                        lastGoodPosition=remote;position=remote
                        if !automaticEpisode {UserDefaults.standard.set(remote,forKey:content.positionKey)}
                    }
                }
                let preferredInternal=PlaybackPreferences.subtitleSource()=="internal"
                let internalKey=PlaybackPreferences.subtitle(result.subtitles,external:false,handoff:handoff.subtitleLanguage)
                if preferredInternal && internalKey=="none" {beginOpeningCaptions()}
                let openingPoint=PlaybackResume.initial(lastGoodPosition,duration:result.duration,liveHandoff:resume != nil)
                if openingChoice != nil {
                    openingMedia=(result.video?.frameRate ?? 0,result.duration,openingPoint)
                    let deadline=ProcessInfo.processInfo.systemUptime+(automaticEpisode ? 2.5:1.5)
                    while openingPending>0,openingChoice==subtitleChoices.generation,
                          matchingOpeningCaption(at:openingPoint)==nil,ProcessInfo.processInfo.systemUptime<deadline {
                        try await Task.sleep(nanoseconds:50_000_000)
                        try validateSource(sourceToken)
                    }
                }
                let audioLanguage=UserDefaults.standard.string(forKey:"cast.preferred.audio")
                let matches:[RDTrack]? = requireEpisodeLanguage && audioLanguage != "auto" ? audioLanguage.map { language in
                    result.audio.filter {PlaybackPreferences.language($0.language)==language}
                } : nil
                // A source label or list position cannot distinguish program audio
                // from commentary. Also reject an ID reused by any other track.
                let needsEpisodeAudioChoice=matches.map { candidates in
                    guard let first=candidates.first else{return false}
                    return candidates.count != 1 || Self.distinctAudioChoices(result.audio).allSatisfy {$0.key != first.key}
                } ?? false
                if automaticEpisode && !needsEpisodeAudioChoice {
                    UserDefaults.standard.set(lastGoodPosition,forKey:content.positionKey)
                }
                if matches?.isEmpty == true {
                    busy=false;if advanceAutoplaySource(){return};episodeIssue="La sorgente della prossima puntata non contiene l’audio preferito. Continua da Stremio o scegli un’altra sorgente."
                    message="Scegli una sorgente con la lingua desiderata.";return
                }
                if needsEpisodeAudioChoice {
                    episodeAudioChoice=EpisodeAudioChoice(source:sourceToken,revision:sourceRevision,input:result.directURL)
                    wantsPlayback=false;episodeAutoplay=nil
                    selectedAudio=""
                } else {
                    selectedAudio=PlaybackPreferences.audio(result.audio,fallback:result.defaultAudioKey)
                }
                prepared = result
                PlaybackDiagnostics.record(.metadata,["codec":result.video?.codec ?? "unknown","width":String(result.video?.width ?? 0),"height":String(result.video?.height ?? 0),"fps":PlaybackDiagnostics.number(result.video?.frameRate ?? 0),"duration":PlaybackDiagnostics.number(result.duration),"tracks":String(result.audio.count),"subtitle":String(result.subtitles.count)])
                for track in result.audio { PlaybackDiagnostics.record(.metadata,["kind":"audio","audio":track.key,"codec":track.codec,"tracks":String(track.channels ?? 0)]) }
                for track in result.subtitles { PlaybackDiagnostics.record(.metadata,["kind":"subtitle","subtitle":track.key,"codec":track.codec]) }
                selectedQuality = result.availableQualities.contains(.high) ? .high : (result.availableQualities.first ?? .high)
                compatibilityMode = false
                let opening=matchingOpeningCaption(at:openingPoint)
                selectedSubtitle = PlaybackPreferences.subtitle(result.subtitles,external:opening != nil,handoff:handoff.subtitleLanguage,externalLanguage:defaultSubtitleLanguage)
                if selectedSubtitle=="external",let opening {
                    useOpeningCaption(opening)
                    selectedOnlineSubtitle=opening.row
                    subtitleIssue=nil;subtitlePlaybackWarning=nil
                } else if selectedSubtitle != "none" || openingPending==0 {
                    cancelOpeningCaptions()
                }
                restoreSubtitleDelay()
                busy = false
                if result.duration > 0 {
                    duration = result.duration
                    let restored = PlaybackResume.initial(lastGoodPosition,duration:duration,liveHandoff:resume != nil)
                    if restored != lastGoodPosition { PlaybackDiagnostics.record(.recovery,["phase":"resume_reset","position":PlaybackDiagnostics.number(lastGoodPosition),"duration":PlaybackDiagnostics.number(duration)]) }
                    lastGoodPosition = restored
                    if !needsEpisodeAudioChoice,restored>0,let positionKey {UserDefaults.standard.set(restored,forKey:positionKey)}
                    position = lastGoodPosition
                }
                if needsEpisodeAudioChoice {
                    let hasChoice = !Self.distinctAudioChoices(result.audio).isEmpty
                    episodeIssue=hasChoice ? "Più tracce possono corrispondere alla lingua preferita. Scegli l’audio di questa puntata." :
                        "Non riesco a distinguere le tracce di questa sorgente. Puoi scegliere un altro file o continuare da Stremio."
                    message=hasChoice ? "Scegli l’audio, poi premi Riproduci sulla TV." : "La sorgente non è stata cambiata."
                    return
                }
                if requireEpisodeLanguage,selectedSubtitle=="none",PlaybackPreferences.subtitlesRequested(handoff:handoff.subtitleLanguage) {
                    if advanceAutoplaySource(){return}
                    episodeIssue="La prossima puntata non offre i sottotitoli preferiti. Scegli una traccia o continua da Stremio."
                    message="Conferma i sottotitoli prima di continuare.";return
                }
                playbackIssue = nil
                message = "Video pronto. Collega la TV per iniziare."
                queueAutomaticSubtitleTiming()
                if connected && wantsPlayback { load() }
            } catch is CancellationError { } catch {
                if Task.isCancelled || !sourceRequests.accepts(sourceToken) { return }
                PlaybackDiagnostics.record(.error,["phase":"resolve","kind":String(describing:type(of:error)),"code":String((error as NSError).code)])
                if let rd = error as? RDResolverError {
                    switch rd {
                    case .apiFailure(let status,let code,_): PlaybackDiagnostics.record(.error,["phase":"debrid","status":String(status),"code":code.map{String($0)} ?? "none"])
                    case .http(let status): PlaybackDiagnostics.record(.error,["phase":"debrid","status":String(status)])
                    case .rateLimited(let seconds): PlaybackDiagnostics.record(.error,["phase":"debrid","status":"429","seconds":String(seconds)])
                    default: break
                    }
                }
                busy = false
                if advanceAutoplaySource(allowRetry:autoplayMayRetry(error)){return}
                if fallbackEpisode != nil {episodeIssue="La sorgente della puntata non si è avviata. Continua da Stremio o scegli un’altra sorgente."}
                message = (error as? RDResolverError)?.localizedDescription ?? (error as? BridgeError)?.localizedDescription ?? "Non riesco a leggere le tracce di questo file. Scegli un’altra sorgente."
            }
        }
    }
    private func validateSource(_ token: UUID) throws {
        try Task.checkCancellation()
        guard sourceRequests.accepts(token) else { throw CancellationError() }
    }
    private func captureSourceResume() {
        // A preview of an unplayed, shorter cut is not a position handoff.
        if episodeAudioChoice != nil {sourceResume=nil;return}
        guard let handoff else { return }
        capturePosition()
        let point=timeline.checkpoint(lastGood:lastGoodPosition,confirmed:lastConfirmedPosition)
        sourceResume = point.map { (PlaybackContent(type:handoff.type,id:handoff.id),$0,duration,playWhenReady) }
        if ownsCurrentMedia { _ = client?.pause() }
    }
    private func showPreparationStatus(_ state: String, progress: Int?, sourceToken: UUID) {
        guard !Task.isCancelled, sourceRequests.accepts(sourceToken) else { return }
        PlaybackDiagnostics.shared.changed("debrid",event:.source,["phase":state])
        let percent = progress.map { " (\($0)%)" } ?? ""
        switch state {
        case "downloading": message = "Real-Debrid sta scaricando questa sorgente\(percent). Attendo automaticamente; puoi cambiare sorgente."
        case "queued": message = "Questa sorgente è in coda su Real-Debrid\(percent). Attendo automaticamente; puoi cambiare sorgente."
        case "waiting_files_selection": message = "Seleziono il file su Real-Debrid…"
        case "downloaded", "reading_metadata": message = "File disponibile: leggo audio e sottotitoli…"
        default: message = "Real-Debrid prepara questa sorgente\(percent). Attendo automaticamente; puoi cambiare sorgente."
        }
    }
    func load(preservePosition: Bool = false) {
        guard !episodeBusy,!episodeAudioSelectionPending else{return}
        backgroundServiceStopped=false
        wantsPlayback = true
        transportRetries = 0; recovery.reset()
        startPlayback(requestedPosition:nil,autoplay:playWhenReady)
    }
    private func startPlayback(requestedPosition: Double?, autoplay: Bool, explicitSeek:Bool = false,
                               rejectedHLSAnchor:PacketCopyResume? = nil,videoOnlyRetry:Bool = false) {
        guard !episodeAudioSelectionPending else{return}
        clearUpcomingEpisode()
        guard let prepared, client != nil else { message = "Collega prima il Chromecast e scegli un file."; return }
        guard !loading, !loadPending, !remotePreparing, subtitleRequest == nil else { return }
        guard embeddedCaptionTask == nil || selectedEmbeddedText else { return }
        if trackIntent == .resumeStartup { trackIntent = .none }
        applyAutomaticSubtitleTimingIfSafe()
        queueAutomaticSubtitleTiming()
        if let handoff {StremioSync.shared.suspendWatchSampling(type:handoff.type,videoID:handoff.id)}
        let receiverProfile = CastReceiverVideoProfile(modelName:castSession?.device.modelName)
        let direct = receiverProfile.supportsOriginal(prepared,audioKey:selectedAudio,modelName:castSession?.device.modelName)
        prepareInitialCaption(in:prepared)
        let skipText = videoOnlyRetry && selectedEmbeddedText && !captionIsIndependent
        let overlayText = !skipText && usesStreamingTextOverlay
        if !skipText && !captionIsIndependent && !overlayText {promoteReadyEmbeddedText()}
        if captionIsIndependent, requestedPosition == nil, timeline.target == nil, timeline.queuedTarget == nil,
           hasLoaded, ownsCurrentMedia, loadedSourceInput == prepared.directURL, loadedAudioKey == selectedAudio,
           nativeSelection?.subtitle == nil || nativeSelection?.subtitle == "none" {
            syncIndependentCaptions();return
        }
        if requestedPosition == nil, timeline.target == nil, timeline.queuedTarget == nil, applyLoadedSubtitleTrack() { return }
        if remoteConverted,!forceLocalPlayback,canOfferRemote,let url=activeRemoteURL {
            prepareRemotePlayback(reusing:url)
            return
        }
        // Prefer a separate text document or a packet-copy HLS rendition.
        // Keep compatible AVC and UHD video in its original codec when MKV text can
        // travel as a separate document. Never replace an active remote stream.
        let preferredKey = selectedSubtitle == "embedded" ? extractedCaptionKey:selectedSubtitle
        let compatibleAVC = prepared.video.map {
            ClassicStartup.preferCopy(h264:$0.isH264,copyable:receiverProfile.canCopy($0),width:$0.width,height:$0.height)
        } ?? false
        let googleTextCopy = receiverProfile == .googleTV && selectedEmbeddedText &&
            prepared.video.map { $0.isHEVC && receiverProfile.canCopy($0) } == true
        let quickStart=UserDefaults.standard.object(forKey:"cast.controls.quickStart") as? Bool ?? true
        let indexedCopyStart = !direct && !hasLoaded && !remoteConverted && !captionIsIndependent && !overlayText &&
            ((googleTextCopy && quickStart) || (startupRetry != .manualScan && startupRetry != .unavailable)) && (prepared.video.map {
                googleTextCopy || compatibleAVC || CaptionWarmPolicy.preferIndexedCopy(width:$0.width,height:$0.height,hevc:$0.isHEVC,
                    copyable:receiverProfile.canCopy($0),indexed:RemoteTextStartup.indexCandidate(prepared,key:preferredKey))
            } ?? false)
        if indexedCopyStart {PlaybackDiagnostics.record(.tracks,["phase":googleTextCopy ? "hevc_text_copy":compatibleAVC ? "avc_index_copy":"uhd_index_copy","subtitle":preferredKey])}
        // For a cold HEVC text choice use one reader for video and captions.
        // Never replace a playing copy stream or retry a rejected HLS route.
        let progressiveStart = !quickStart && googleTextCopy && indexedCopyStart && !progressiveCaptionFailed &&
            !hasLoaded && !forceLocalPlayback && embeddedCaptionTask==nil &&
            (extractedCaptionKey != selectedSubtitle || extractedCaptionText==nil)
        let indexedLocal = !progressiveStart && (forceLocalPlayback || indexedCopyStart) && selectedEmbeddedText && !overlayText &&
            RemoteTextStartup.indexCandidate(prepared,key:selectedSubtitle) &&
            (prepared.video.map(receiverProfile.canCopy) ?? false) && startupRetry != .manualScan
        let keepCopy=explicitSeek && nativeEngine?.diagnosticMode == .copy && nativeEngine?.progressiveCaptions == nil
        let hlsTrack = indexedLocal || keepCopy || (quickStart && googleTextCopy) ? nil : progressiveCaptionTrack(in:prepared)
        if progressiveStart,hlsTrack != nil {
            PlaybackDiagnostics.record(.tracks,["phase":"hevc_progressive_text","subtitle":selectedSubtitle])
        }
        if indexedLocal,!hasLoaded,!captionIsIndependent,embeddedCaptionTask==nil,
           startupRetry == nil || startupRetry == .bounded {
            cancelStartupText()
            startupIssue=nil
            attemptedEmbeddedCaptions.remove(selectedSubtitle)
        }

        capturePosition()
        let requested = timeline.consumeQueued() ?? requestedPosition
        let audio = selectedAudio, subtitle = selectedSubtitle
        PlaybackDiagnostics.record(.prepare,["phase":"request","audio":audio,"subtitle":subtitle,"position":PlaybackDiagnostics.number(requested ?? lastGoodPosition)])
        let separateCaption=captionIsIndependent
        let burnedSubtitle = !separateCaption && (overlayText || (!selectedEmbeddedText && subtitle.hasPrefix("vlc_"))) ? subtitle : "none"
        let textSelected = !separateCaption && ["external","embedded"].contains(subtitle)
        playbackEnergy.begin()
        samplePlaybackEnergy()
        PlaybackDiagnostics.record(.prepare,["phase":"route_plan","kind":receiverProfile.rawValue,
                                            "copyAudio":String(prepared.audio.first(where:{$0.key==audio})?.canCopyForCast == true),
                                            "codec":prepared.video?.codec ?? "unknown"])
        let needsLocal = indexedCopyStart || hlsTrack != nil || DirectCaptionPolicy.needsMediaProxy(force:forceLocalPlayback,compatible:direct,audioChanged:audio != prepared.defaultAudioKey,burn:burnedSubtitle != "none",textSelected:textSelected,corsAllowed:mediaCORS[prepared.directURL])
        if needsLocal,!indexedCopyStart,(!compatibleAVC || burnedSubtitle != "none"),!hasLoaded,!remoteConverted,!forceLocalPlayback,
           !conversionApproved,!awaitingQualityChoice,requested==nil,recovery.attempts==0,
           CastQualityPolicy.shouldTryRemote(media:prepared,audio:audio,subtitle:subtitle,direct:direct,alreadyAttempted:triedPreferredRemote) {
            triedPreferredRemote=true
            prepareRemotePlayback(reusing:nil,automatic:true)
            if remotePreparing {return}
        }
        let copyable=prepared.video.map(receiverProfile.canCopy) ?? !prepared.requiresVideoConversion
        if needsLocal && CastQualityPolicy.requiresPermission(copyable:copyable,burn:burnedSubtitle != "none",failedCopy:false,approved:conversionApproved) {
            askForConversion()
            return
        }
        awaitingQualityChoice=false
        if !skipText,hlsTrack==nil,!overlayText,!captionIsIndependent,selectedEmbeddedText,!attemptedEmbeddedCaptions.contains(selectedSubtitle){
            beginAutomaticTextPreparation(in:prepared,firstLoad:!hasLoaded)
        }
        if !needsLocal {
            if textSelected { prepareDirectCaption() }
            // Preparing text must not reload an already playing direct movie.
            if requested == nil,timeline.target == nil,hasLoaded,!localProcessing,ownsCurrentMedia,loadedSourceInput == prepared.directURL,loadedAudioKey == audio,
               textSelected,!directCaptionReady{return}
            let target = requested ?? timeline.target ?? lastGoodPosition
            timeline.begin(at:target); position = target; lastGoodPosition = target
            stopLocalProcessing(); compatibilityMode = false; processingDetail = "Diretto sulla TV · \(prepared.video?.label ?? prepared.videoDescription)"
            sendLoad(preservePosition:true,autoplay:playWhenReady)
            return
        }
        if directCaptionTask != nil{
            directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt="";standardCaptions.cancelPreparation()
            if embeddedCaptionTask==nil{subtitleDownloadBusy=false}
        }
        let appearance = burnedSubtitle == "none" ? SubtitleAppearance() : SubtitleAppearance.load()
        let bitmapSubtitle = prepared.subtitles.first(where:{$0.key==burnedSubtitle})?.isBitmapSubtitle == true
        let selection = NativeSelection(input:prepared.directURL,audio:audio,subtitle:burnedSubtitle,appearance:appearance,external:separateCaption ? nil:externalSubtitleURL,extracted:separateCaption ? nil:embeddedSubtitleURL,captionIdentity:separateCaption ? "receiver":subtitleIdentity,overlayDelay:burnedSubtitle != "none" ? subtitleDelay:0)
        // Burning a subtitle is not a permanent reason to re-encode the movie.
        // Re-evaluate the original-video route when the selected tracks change.
        let previousFallback=localFallbackLevel
        if selection != nativeSelection { localFallbackLevel = 0 }
        let requiredCaption = separateCaption ? nil:subtitle == "external" ? 1 : subtitle == "embedded" ? 2 : nil
        let bufferedASSKey = (googleTextCopy && indexedCopyStart) || skipText || separateCaption || overlayText || burnedSubtitle != "none" ? nil : selectedASSKey(in:prepared,selection:subtitle)
        let assChoice = subtitleChoices.generation
        let assClient = self.client, assSession = self.castSession
        let assInitialStatus=assClient?.mediaStatus
        let assContentID=assInitialStatus?.mediaInformation?.contentID
        let assContentURL=assInitialStatus?.mediaInformation?.contentURL
        let assLanguage=prepared.subtitles.first(where:{$0.key==bufferedASSKey})?.language ?? "und"
        let delay = subtitleDelay
        let timeScale = subtitleTimeScale
        if requested == nil, hasLoaded, ownsCurrentMedia, selection == nativeSelection, let engine = nativeEngine, engine.running, engine.progressiveCaptions == nil, let url = engine.streamURL, requiredCaption == nil || engine.captionURLs[requiredCaption!] != nil {
            if bufferedASSKey == nil {
                sendLoad(preservePosition:false,urlOverride:url,contentTypeOverride:engine.contentType,autoplay:playWhenReady)
                return
            }
            if let binding=bufferedASSBinding,binding.engine==ObjectIdentifier(engine),binding.key==bufferedASSKey,
               sourceRequests.accepts(binding.source),subtitleChoices.accepts(binding.choice),
               let caption=preparedBufferedASSTrack(engine,document:binding.document,language:assLanguage,delay:delay,scale:timeScale) {
                sendLoad(preservePosition:false,urlOverride:url,contentTypeOverride:engine.contentType,autoplay:playWhenReady,bufferedASS:caption)
                return
            }
            // An unbound older engine cannot prove what its lazy URL renders. Build a verified candidate instead.
        }
        guard let host = castSession?.device.ipAddress, CastWire.localIPv4(host) else { playbackIssue = EmbeddedMediaError.address.localizedDescription; return }
        let start = requested ?? timeline.target ?? lastGoodPosition
        let sourceToken = sourceRequests.generation
        let previousRequests=streamRequests,previousTimeline=timeline
        let previousLoaded=hasLoaded && ownsCurrentMedia
        let previousDetail=processingDetail
        let previousChoice=confirmedChoice
        let previousEngine=nativeEngine
        let assPreviousMediaID=assInitialStatus?.mediaSessionID
        // The dashboard already shows the requested position. Use only a
        // sample from our previous receiver to identify a real forward jump.
        let forwardFrom:Double? = {
            guard explicitSeek,previousLoaded,localProcessing,copyable,localFallbackLevel==0,
                  previousEngine?.diagnosticMode == .copy,previousEngine?.running==true,
                  selection==nativeSelection,burnedSubtitle=="none",
                  let client,let status=client.mediaStatus,status.mediaSessionID==loadedMediaSessionID,
                  status.playerState == .playing || status.playerState == .paused else{return nil}
            let relative=status.playerState == .paused ? status.streamPosition:client.approximateStreamPosition()
            let current=relative+streamOffset
            return current.isFinite && current>=0 && start>current+0.25 ? current:nil
        }()
        streamRequests.invalidate()
        let streamToken = streamRequests.generation
        timeline.begin(at:start); progress.reset(); position = start; lastGoodPosition = start
        // Freeze the old stream while replacing its audio/subtitle pipeline.
        // Its late statuses must not move the new original-media timeline.
        if ownsCurrentMedia {
            nativeEngine?.setReceiverPaused(true)
            _ = client?.pause()
        }
        checkingStream = true; loading = true; playbackIssue = nil
        bufferingSince=nil;samplePlaybackEnergy()
        processingDetail = "Preparazione del flusso…"
        message = "Preparo il flusso sull’iPhone…"
        updateActivity(status:"Caricamento")
        streamCheckTask = Task { [weak self] in
            let background=CastBackgroundLease(name:"Prepare Cast stream") { [weak self] in
                guard let self,self.streamRequests.accepts(streamToken) else{return}
                self.backgroundProcessingExpired()
            }
            defer {background.end()}
            var missingDocument=false
            var progressiveResume:PacketCopyResume?
            do {
                guard let self else { return }
                if let rejectedHLSAnchor,autoplay,!explicitSeek,requested != nil,hlsTrack==nil,
                   !overlayText,burnedSubtitle=="none",copyable,self.localFallbackLevel==0,
                   rejectedHLSAnchor.offset>0,abs(rejectedHLSAnchor.offset-start)<=0.001 {
                    progressiveResume=rejectedHLSAnchor
                }
                if let forwardFrom {
                    // This is the normal copy probe, shared with both engines,
                    // not an additional download or a hidden transcode.
                    progressiveResume=try await CaptionExtractor.packetCopyResume(input:prepared.directURL,position:start,
                        sourceStartTime:nil,forwardFrom:forwardFrom,duration:self.duration)
                    try self.validateStream(source:sourceToken,stream:streamToken)
                }
                if let hlsTrack,let video=prepared.video {
                    let engine=EmbeddedMediaEngine()
                    do {
                        let catalog=try await self.captionCatalog(for:prepared.directURL,sourceToken:sourceToken)
                        try self.validateStream(source:sourceToken,stream:streamToken)
                        let track=try catalog.selected(ordinal:hlsTrack.ordinal,vlcID:Int(subtitle.dropFirst(4)),language:hlsTrack.track.language,codec:hlsTrack.track.codec)
                        let audioIndex=prepared.audio.firstIndex(where:{$0.key==audio}) ?? 0
                        let audioTrack=prepared.audio.first(where:{$0.key==audio})
                        let copyAudio=audioTrack?.codec.lowercased()=="aac" && audioTrack?.canCopyForCast==true
                        let url=try await engine.startProgressiveCaptions(input:prepared.directURL,deviceIP:host,
                            start:max(start,progressiveResume?.offset ?? 0),video:video,audioIndex:audioIndex,copyAudio:copyAudio,
                            track:track,delay:delay,reusingResume:progressiveResume,preceding:previousEngine?.progressiveCaptions)
                        try self.validateStream(source:sourceToken,stream:streamToken)
                        guard self.selectedAudio==audio,self.selectedSubtitle==subtitle,self.subtitleDelay==delay else {throw CaptionFailure.cancelled}
                        if let latest=self.timeline.queuedTarget,abs(latest-start)>0.001 {
                            engine.stop();self.checkingStream=false;self.loading=false
                            self.timeline.cancelActive();self.seekRebuildPending=true;self.flushQueuedSeek();return
                        }
                        self.nativeEngine?.stop();self.nativeEngine=engine
                        self.nativeEngineGeneration=streamToken;self.nativeSelection=selection
                        self.localProcessing=true;self.compatibilityMode=true;CastActivityCommands.usesLocalStream=true
                        self.processingDetail="Video originale · sottotitoli progressivi"+PacketCopyResume.adjustment(target:start,actual:engine.offset)
                        self.subtitleIssue=nil;self.subtitlePlaybackWarning=nil
                        engine.onFailure={ [weak self,weak engine] _ in
                            guard let self,let engine,self.nativeEngine===engine,!self.checkingStream else{return}
                            self.clearLoadRequest()
                            if !self.recoverPlayback(allowVideoConversion:false) {self.playbackIssue="Il flusso HLS si è interrotto. La posizione è conservata."}
                        }
                        if engine.offset != start {self.timeline.begin(at:engine.offset)}
                        self.lastGoodPosition=engine.offset;self.position=engine.offset
                        self.checkingStream=false;self.loading=false
                        self.sendLoad(preservePosition:false,urlOverride:url,contentTypeOverride:engine.contentType,autoplay:self.playWhenReady)
                        return
                    } catch {
                        engine.stop()
                        try self.validateStream(source:sourceToken,stream:streamToken)
                        if self.selectedAudio != audio || self.selectedSubtitle != subtitle || self.subtitleDelay != delay {
                            self.checkingStream=false;self.loading=false
                            self.startPlayback(requestedPosition:start,autoplay:self.playWhenReady);return
                        }
                        self.progressiveCaptionFailed=true
                        progressiveResume=engine.progressiveResume ?? progressiveResume
                        var fields=PlaybackDiagnostics.errorFields(error,phase:"caption_hls_fallback")
                        if let reason=error as? CaptionFailure {fields["kind"]=String(describing:reason)}
                        PlaybackDiagnostics.record(.tracks,fields)
                        if self.usesStreamingTextOverlay {
                            self.checkingStream=false;self.loading=false;self.timeline.cancelActive()
                            self.startPlayback(requestedPosition:start,autoplay:self.playWhenReady);return
                        }
                        if !self.attemptedEmbeddedCaptions.contains(subtitle) {
                            self.beginAutomaticTextPreparation(in:prepared,firstLoad:!previousLoaded)
                        }
                    }
                }
                var captions: [Int:String] = [:]
                if let key=bufferedASSKey {
                    // Reuse a single existing extraction. Only complete text from the exact selected track may enter buffered LOAD.
                    if self.extractedCaptionKey != key || self.extractedCaptionText == nil {
                        if let existing=self.embeddedCaptionTask { await existing.value }
                        else if self.selectedSubtitle==key,self.startupRetry==nil {
                            await self.extractSelectedTextTrack(indexOnly:!previousLoaded)
                        }
                    }
                    try self.validateStream(source:sourceToken,stream:streamToken)
                    guard self.subtitleChoices.accepts(assChoice),self.selectedSubtitle==subtitle,
                          self.selectedAudio==audio else {missingDocument=true;throw CaptionFailure.cancelled}
                    guard key==self.extractedCaptionKey,let text=self.extractedCaptionText,
                          (try? WebVTTTimeline.phrases(text).isEmpty)==false else {
                        missingDocument=true;throw CaptionFailure.document
                    }
                    captions[2]=text
                }
                for (id,url) in [(1,selection.external),(2,selection.extracted)] {
                    if id == requiredCaption,captions[id]==nil {
                        if id == 2, let text = self.extractedCaptionText { captions[id] = text }
                        else if let url, let text = await self.readCaption(url) { captions[id] = text }
                    }
                    try self.validateStream(source:sourceToken,stream:streamToken)
                }
                if let requiredCaption, captions[requiredCaption] == nil {
                    missingDocument=true
                    throw CaptionFailure.document
                }
                let copyVideo = prepared.video.map(receiverProfile.canCopy) ?? !prepared.requiresVideoConversion
                let convertVideo = !copyVideo || burnedSubtitle != "none"
                let modes: [(EmbeddedMediaEngine.VideoMode,Bool)]
                if overlayText {
                    modes=self.normalizedOverlayTracks.contains(subtitle) ? [(.hardwareH264,true)]:[(.hardwareH264,false),(.hardwareH264,true)]
                } else {
                    modes=EmbeddedMediaEngine.modes(requiresVideo:convertVideo,fallbackLevel:self.localFallbackLevel,video:prepared.video,burn:burnedSubtitle != "none",bitmap:bitmapSubtitle).map{($0,false)}
                }
                var lastError: Error = EmbeddedMediaError.encoder
                var triedNormalizedOverlay=false
                for (mode,normalizeOverlay) in modes {
                    if mode != .copy && !self.conversionApproved {break}
                    if overlayText && normalizeOverlay && triedNormalizedOverlay {continue}
                    PlaybackDiagnostics.record(.prepare,["phase":"attempt","mode":String(describing:mode),"generation":String(streamToken.uuidString.prefix(8)),"offset":PlaybackDiagnostics.number(start)])
                    try self.validateStream(source:sourceToken,stream:streamToken)
                    self.message = mode == .copy ? "Adatto l’audio sull’iPhone, mantenendo il video originale…" : "Adatto il video sull’iPhone per il Chromecast…"
                    let engine = EmbeddedMediaEngine()
                    if mode != .copy { self.playbackEnergy.addEncoderAttempt() }
                    do {
                        let audioID = prepared.audio.count > 1 && audio.hasPrefix("vlc_") ? Int(audio.dropFirst(4)) : nil
                        let audioTrack = prepared.audio.first(where:{$0.key == audio})
                        let copyAudio = audioTrack?.canCopyForCast == true
                        let expectsHEVC = mode == .copy && prepared.video?.isHEVC == true && receiverProfile.allowsHEVC
                        let subtitleID = burnedSubtitle.hasPrefix("vlc_") ? Int(burnedSubtitle.dropFirst(4)) : nil
                        let repairAudio = AudioRepairPipe.required(audioTrack?.codec ?? "")
                        let audioIndex = prepared.audio.firstIndex(where:{$0.key == audio}) ?? 0
                        let subtitleIndex = prepared.subtitles.firstIndex(where:{$0.key == burnedSubtitle})
                        let sourceSubtitle=subtitleIndex.map{prepared.subtitles[$0]}
                        var resolvedCaption:CaptionTrack?
                        if overlayText,let subtitleIndex,let sourceSubtitle {
                            let catalog=try await self.captionCatalog(for:prepared.directURL,sourceToken:sourceToken)
                            resolvedCaption=try catalog.selected(ordinal:subtitleIndex,vlcID:subtitleID,language:sourceSubtitle.language,codec:sourceSubtitle.codec)
                            try self.validateStream(source:sourceToken,stream:streamToken)
                        }
                        let resolvedStart=mode == .copy ? max(start,progressiveResume?.offset ?? 0):start
                        if mode == .copy,let rejectedHLSAnchor,progressiveResume?.absoluteSeek==rejectedHLSAnchor.absoluteSeek {
                            PlaybackDiagnostics.record(.seek,["phase":"rejected_hls_anchor_reused","offset":PlaybackDiagnostics.number(resolvedStart)])
                        }
                        let url = try await engine.start(input:prepared.directURL,deviceIP:host,start:resolvedStart,videoMode:mode,audioID:audioID,subtitleID:subtitleID,style:appearance,copyAudio:copyAudio,repairAudio:repairAudio,audioIndex:audioIndex,subtitleIndex:subtitleIndex,captions:captions,subtitleDelay:delay,captionTimeScale:timeScale,video:prepared.video,bitmapSubtitle:bitmapSubtitle,audioCodec:audioTrack?.codec ?? "",subtitleTrack:sourceSubtitle,expectsHEVC:expectsHEVC,normalizeOverlayInput:normalizeOverlay,resolvedCaption:resolvedCaption,reusingResume:progressiveResume)
                        try self.validateStream(source:sourceToken,stream:streamToken)
                        guard self.prepared?.directURL == prepared.directURL, self.selectedAudio == audio, separateCaption ? self.captionIsIndependent:self.selectedSubtitle == subtitle,
                              separateCaption || (self.externalSubtitleURL == selection.external && self.subtitleIdentity == selection.captionIdentity),
                              bufferedASSKey != nil || (requiredCaption.map({engine.captionID(kind:$0,delay:self.subtitleDelay,timeScale:self.subtitleTimeScale) != nil}) ?? true),
                              !overlayText || self.subtitleDelay == delay,
                              burnedSubtitle == "none" || SubtitleAppearance.load() == appearance else {
                            engine.stop()
                            self.checkingStream = false; self.loading = false
                            self.startPlayback(requestedPosition:start,autoplay:self.playWhenReady)
                            return
                        }
                        // Never publish a candidate for a seek superseded while
                        // engine.start was suspended. Keep the latest intent.
                        if let latest=self.timeline.queuedTarget,abs(latest-start)>0.001 {
                            engine.stop();self.checkingStream=false;self.loading=false
                            self.timeline.cancelActive();self.seekRebuildPending=true
                            self.flushQueuedSeek();return
                        }
                        var publishedSelection=selection
                        var preparedASS:PreparedBufferedASSTrack?
                        if let key=bufferedASSKey {
                            guard self.subtitleChoices.accepts(assChoice),self.selectedASSKey(in:prepared,selection:self.selectedSubtitle)==key,
                                  self.subtitleDelay==delay,self.subtitleTimeScale==timeScale,
                                  self.client===assClient,self.castSession===assSession,
                                  self.connected,!self.rejoinStatus.pending,GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession(),
                                  !self.loadPending,self.subtitleRequest==nil,
                                  !previousLoaded || ((assPreviousMediaID ?? 0)>0 && self.ownsCurrentMedia),
                                  self.client?.mediaStatus?.mediaSessionID==assPreviousMediaID,
                                  self.client?.mediaStatus?.mediaInformation?.contentID==assContentID,
                                  self.client?.mediaStatus?.mediaInformation?.contentURL==assContentURL else {
                                missingDocument=true;throw CaptionFailure.document
                            }
                            guard let frozenDocument=captions[2],
                                  let track=self.preparedBufferedASSTrack(engine,document:frozenDocument,language:assLanguage,delay:delay,scale:timeScale) else {
                                missingDocument=true;throw CaptionFailure.document
                            }
                            preparedASS=track
                            self.bufferedASSBinding=(ObjectIdentifier(engine),sourceToken,assChoice,key,frozenDocument)
                            self.failedBufferedASS=nil
                            // Both labels name one exact document; retain the timing already used by the engine.
                            self.selectedSubtitle="embedded"
                            publishedSelection=NativeSelection(input:selection.input,audio:selection.audio,subtitle:selection.subtitle,
                                appearance:selection.appearance,external:selection.external,extracted:self.embeddedSubtitleURL,
                                captionIdentity:self.subtitleIdentity,overlayDelay:selection.overlayDelay)
                        }
                        // Extraction can finish while engine.start is suspended.
                        // Attach it before this candidate's first LOAD instead of
                        // starting a second encoder after the video begins.
                        if !skipText,bufferedASSKey == nil,!separateCaption, !overlayText, self.selectedEmbeddedText,
                           self.extractedCaptionKey == subtitle, let text=self.extractedCaptionText {
                            let previousDelay=self.subtitleDelay
                            let previousScale=self.subtitleMeasuredScale
                            self.promoteReadyEmbeddedText()
                            do {
                                if try engine.attachCaptionsBeforeLoad([2:text],delay:self.subtitleDelay,timeScale:self.subtitleTimeScale) {
                                    publishedSelection=NativeSelection(input:selection.input,audio:selection.audio,subtitle:selection.subtitle,appearance:selection.appearance,external:selection.external,extracted:self.embeddedSubtitleURL,captionIdentity:self.subtitleIdentity,overlayDelay:selection.overlayDelay)
                                    PlaybackDiagnostics.record(.tracks,["phase":"caption_first_load","tracks":"1"])
                                } else {
                                    self.selectedSubtitle=subtitle;self.subtitleDelay=previousDelay;self.subtitleMeasuredScale=previousScale
                                }
                            } catch {
                                // Caption attachment cannot discard a playable
                                // candidate. Existing delivery retries after LOAD.
                                self.selectedSubtitle=subtitle;self.subtitleDelay=previousDelay;self.subtitleMeasuredScale=previousScale
                                PlaybackDiagnostics.record(.tracks,["phase":"caption_first_load_fallback"])
                            }
                        }
                        if !separateCaption,self.selectedEmbeddedText {
                            self.extractedCaptionLanguage = prepared.subtitles.first(where:{$0.key==subtitle})?.language ?? "und"
                        }
                        if preparedASS == nil {self.bufferedASSBinding=nil}
                        self.nativeEngine?.stop()
                        self.nativeEngine = engine;self.nativeEngineGeneration=streamToken; self.nativeSelection = publishedSelection
                        if burnedSubtitle != "none" { engine.setBurnedSubtitleDelay(self.subtitleDelay) }
                        PlaybackDiagnostics.record(.prepare,["phase":"ready","mode":String(describing:mode)])
                        engine.refreshBackground()
                        self.localProcessing = true; self.compatibilityMode = true; CastActivityCommands.usesLocalStream = true
                        self.localFallbackLevel = mode == .copy ? 0 : mode == .softwareVP8 ? 2 : 1
                        let rate = prepared.video.map { format in
                            format.conversionFrameRate.map { "\(Int($0)) fps" } ?? format.frameRateLabel
                        } ?? "fps originali"
                        let format = prepared.video
                        let scale = format.map{ min(1,min(1920 / Double(max(1,$0.width)),1080 / Double(max(1,$0.height)))) } ?? 1
                        let dimensions = format.flatMap{ $0.width > 0 && $0.height > 0 ? "\(Int(Double($0.width)*scale)/2*2)×\(Int(Double($0.height)*scale)/2*2)" : nil } ?? "risoluzione non rilevata"
                        self.processingDetail = mode == .copy ? "Video originale · \(prepared.video?.label ?? prepared.videoDescription) · \(copyAudio ? "audio originale" : "audio AAC stereo")" : "Video convertito \(mode == .softwareVP8 ? "VP8" : "H.264") · \(dimensions) · \(rate)"
                        if overlayText {
                            if engine.usesNormalizedOverlayInput {
                                self.normalizedOverlayTracks.insert(subtitle);self.overlayNormalizedResult="ready"
                            } else {self.overlayOriginalResult="ready"}
                            self.processingDetail += " · sottotitoli nel video"
                            self.subtitleIssue=nil;self.subtitlePlaybackWarning=nil
                            PlaybackDiagnostics.record(.tracks,["phase":"caption_streaming_overlay_ready","subtitle":subtitle,"codec":prepared.subtitles.first(where:{$0.key==subtitle})?.codec ?? "unknown"])
                        }
                        engine.onFailure = { [weak self, weak engine] allowVideoConversion in
                            guard let self, let engine, self.nativeEngine === engine, self.sourceRequests.accepts(sourceToken), self.streamRequests.accepts(streamToken), !self.checkingStream else { return }
                            self.loadPending=false;self.loading=false;self.loadTimeout?.cancel();self.loadRequest=nil
                            let sameProducer=self.recovery.retrySameProducer(mode:String(describing:engine.diagnosticMode),code:engine.backendExitCode)
                            if sameProducer{PlaybackDiagnostics.record(.recovery,["phase":"retry_same_producer","mode":String(describing:engine.diagnosticMode),"attempt":String(self.recovery.attempts)])}
                            if !self.recoverPlayback(allowVideoConversion:allowVideoConversion && !sameProducer) { self.playbackIssue = "Il motore integrato ha interrotto la conversione. La posizione è conservata." }
                        }
                        if engine.offset != start {
                            self.timeline.begin(at:engine.offset)
                            if mode == .copy {self.processingDetail += PacketCopyResume.adjustment(target:start,actual:engine.offset)}
                        }
                        self.lastGoodPosition = engine.offset; self.position = engine.offset
                        self.checkingStream = false; self.loading = false
                        if !skipText,mode == .copy,!separateCaption,burnedSubtitle=="none",
                           prepared.subtitles.contains(where:{CaptionTrack.isTextCodec($0.codec)}) {
                            engine.reserveLiveText()
                        }
                        self.sendLoad(preservePosition:false,urlOverride:url,contentTypeOverride:engine.contentType,autoplay:self.playWhenReady,bufferedASS:preparedASS,videoOnlyRetry:skipText)
                        return
                    } catch {
                        let code=engine.startupFailureCode ?? (error as? EmbeddedMediaError).map{String(describing:$0)} ?? "other"
                        if overlayText,!Task.isCancelled,self.streamRequests.accepts(streamToken) {
                            if normalizeOverlay || engine.usesNormalizedOverlayInput {
                                triedNormalizedOverlay=true;self.overlayNormalizedResult=code
                            } else {self.overlayOriginalResult=code}
                        }
                        PlaybackDiagnostics.record(.error,["phase":"prepare","mode":String(describing:mode),"kind":String(describing:type(of:error)),"code":code])
                        engine.stop(); lastError = error
                        if missingDocument {throw error}
                        try self.validateStream(source:sourceToken,stream:streamToken)
                    }
                }
                throw lastError
            } catch {
                guard !Task.isCancelled, let self, self.sourceRequests.accepts(sourceToken), self.streamRequests.accepts(streamToken) else { return }
                self.checkingStream = false; self.loading = false
                if overlayText,self.selectedSubtitle==subtitle,self.selectedAudio==audio {
                    self.streamingOverlayFailures.insert(subtitle)
                    PlaybackDiagnostics.record(.tracks,["phase":"caption_streaming_overlay_fallback","subtitle":subtitle])
                    self.timeline.cancelActive()
                    self.startPlayback(requestedPosition:start,autoplay:self.playWhenReady)
                    return
                }
                let blockedConversion = !missingDocument && self.selectedAudio==audio && self.selectedSubtitle==subtitle &&
                    CastQualityPolicy.requiresPermission(copyable:true,burn:false,failedCopy:true,approved:self.conversionApproved)
                // A failed candidate never owns the current receiver session.
                // Restore the generation and timeline as well as the UI, or
                // old receiver updates and the next selection remain blocked.
                let sameASSDelivery=bufferedASSKey == nil || (self.client===assClient && self.castSession===assSession &&
                    self.client?.mediaStatus?.mediaSessionID==assPreviousMediaID &&
                    self.client?.mediaStatus?.mediaInformation?.contentID==assContentID &&
                    self.client?.mediaStatus?.mediaInformation?.contentURL==assContentURL)
                let latestChoiceChanged=self.selectedAudio != audio || self.selectedSubtitle != subtitle ||
                    (bufferedASSKey != nil && !self.subtitleChoices.accepts(assChoice))
                if previousLoaded,previousEngine?.failed != true,self.ownsCurrentMedia,sameASSDelivery {
                    self.streamRequests=previousRequests;self.timeline=self.timeline.restoring(previousTimeline)
                    self.hasLoaded=true;self.processingDetail=previousDetail;self.localFallbackLevel=previousFallback
                    if let key=bufferedASSKey,missingDocument {
                        // This candidate never published a producer or dispatched LOAD. Do not retry it as an encoder failure.
                        if self.connected,!self.rejoinStatus.pending,let id=assPreviousMediaID,id>0,
                           let status=assClient?.mediaStatus,status.mediaSessionID==id,
                           status.playerState == .playing || status.playerState == .paused {
                            let oldPosition=status.streamPosition+self.streamOffset
                            if oldPosition.isFinite,oldPosition>=0 {self.position=oldPosition;self.lastGoodPosition=oldPosition}
                            self.nativeEngine?.setReceiverPaused(!self.playWhenReady)
                            _ = self.playWhenReady ? assClient?.play():assClient?.pause()
                        }
                        if !latestChoiceChanged {
                            self.trackIntent = .none
                            self.failedBufferedASS=(sourceToken,assChoice,key)
                            self.subtitleIssue="La traccia integrata non è pronta. Ho mantenuto la riproduzione precedente."
                            self.subtitlePlaybackWarning=self.subtitleIssue;self.playbackIssue=nil
                        }
                        self.flushQueuedSeek();self.applyPendingTrackChange();return
                    }
                    if let forwardFrom,progressiveResume==nil {
                        // We could not verify an advancing frame. Keep the
                        // existing stream and never report the target as real.
                        self.lastGoodPosition=forwardFrom;self.position=forwardFrom
                        self.nativeEngine?.setReceiverPaused(!self.playWhenReady)
                        _ = self.playWhenReady ? self.client?.play():self.client?.pause()
                        self.playbackIssue="Non ho trovato un fotogramma utile per il salto. Prova più avanti."
                        PlaybackDiagnostics.record(.seek,["phase":"copy_no_advance","target":PlaybackDiagnostics.number(start),"position":PlaybackDiagnostics.number(forwardFrom)])
                        self.updateActivity(status:self.playWhenReady ? "In riproduzione":"In pausa")
                        self.flushQueuedSeek();self.applyPendingTrackChange();return
                    }
                    if !blockedConversion,!latestChoiceChanged,let previousChoice {
                        self.selectedAudio=previousChoice.audio;self.selectedSubtitle=previousChoice.subtitle
                        self.selectedOnlineSubtitle=previousChoice.online;self.subtitleDelay=previousChoice.delay
                        self.subtitleSourceFrameRate=previousChoice.sourceFrameRate
                        self.subtitleMeasuredScale=previousChoice.measuredScale
                        self.trackIntent = .none
                    }
                    self.nativeEngine?.setReceiverPaused(!self.playWhenReady)
                    _ = self.playWhenReady ? self.client?.play():self.client?.pause()
                    if blockedConversion {
                        self.trackIntent = .none
                        self.askForConversion()
                        return
                    }
                    self.subtitleIssue="Questa traccia non si è avviata. Ho mantenuto la riproduzione precedente."
                    self.subtitlePlaybackWarning=self.subtitleIssue;self.playbackIssue=nil
                    PlaybackDiagnostics.record(.recovery,["phase":"track_rollback","audio":audio,"subtitle":subtitle])
                    self.flushQueuedSeek();self.applyPendingTrackChange();return
                }
                if bufferedASSKey != nil,missingDocument,!sameASSDelivery {
                    // A receiver or delivery changed while awaiting this candidate. Do not recover, replace, or command it.
                    self.timeline.cancelActive()
                    return
                }
                self.timeline.cancelActive();self.loadedStreamGeneration=nil;self.progress.reset()
                self.hasLoaded = false
                if blockedConversion {
                    self.askForConversion()
                    return
                }
                if missingDocument {
                    if let key=bufferedASSKey {
                        guard !latestChoiceChanged else {self.applyPendingTrackChange();return}
                        self.failedBufferedASS=(sourceToken,assChoice,key)
                    }
                    self.subtitleIssue="Non riesco a leggere la traccia selezionata. Riprova o scegli un’altra traccia."
                    self.subtitlePlaybackWarning=self.subtitleIssue
                    self.playbackIssue=self.subtitleIssue
                    self.message="Preparazione interrotta. Scegli come continuare."
                    self.processingDetail="Traccia non disponibile"
                    return
                }
                if self.advanceAutoplaySource(){return}
                self.processingDetail = "Flusso non disponibile"
                self.playbackIssue = (error as? EmbeddedMediaError)?.localizedDescription ?? "Il motore integrato non ha preparato questa sorgente."
                self.message = "Preparazione del flusso non riuscita."
            }
        }
    }
    private func validateStream(source:UUID,stream:UUID) throws {
        try validateSource(source)
        guard streamRequests.accepts(stream) else { throw CancellationError() }
    }
    private struct PreparedBufferedASSTrack {
        let id:Int
        let url:URL
        let track:GCKMediaTrack
    }
    private func preparedBufferedASSTrack(_ engine:EmbeddedMediaEngine,document:String,language:String,delay:Double,scale:Double) -> PreparedBufferedASSTrack? {
        guard engine.progressiveCaptions == nil,
              let id=engine.captionID(kind:2,delay:delay,timeScale:scale),let url=engine.captionURLs[id] else{return nil}
        // URLs register lazy renderers. Validate this exact renderer now so a malformed
        // later cue cannot fail for the first time on the TV after we discard its old engine.
        let variantDelay=engine.captionWindow.delay(for:id)
        guard (try? WebVTTTimeline.rebased(document,offset:engine.offset,delay:variantDelay,timeScale:scale)) != nil,
              let track=GCKMediaTrack(identifier:id,contentIdentifier:url.absoluteString,contentType:"text/vtt",type:.text,
                                      textSubtype:.subtitles,name:SubtitleLanguage.name(language),
                                      languageCode:SubtitleLanguage.code(language),customData:nil) else {return nil}
        return .init(id:id,url:url,track:track)
    }
    private func sendLoad(preservePosition: Bool, urlOverride: URL? = nil, contentTypeOverride: String? = nil, autoplay: Bool = true, remoteManifest:URL? = nil, automaticRemote:Bool = false, deferredText:Bool = false,retainingVideoOnly:Bool = false,bufferedASS:PreparedBufferedASSTrack? = nil,videoOnlyRetry:Bool = false) {
        guard !episodeAudioSelectionPending else{return}
        PlaybackDiagnostics.record(.load,["phase":"request","local":String(urlOverride != nil),"position":PlaybackDiagnostics.number(position),"paused":String(!autoplay),"mode":remoteManifest != nil ? "remote":urlOverride == nil ? "direct":nativeEngine?.progressiveCaptions != nil ? "hls":"buffered"])
        guard let prepared else { return }
        guard let client, GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession() else {
            castConnectionLost()
            _ = recoverPlayback(allowVideoConversion:false,forceLocalOnDirectFailure:false,transportOnly:true)
            return
        }
        guard !loadPending, subtitleRequest == nil else { return }
        // startPlayback captured the original-media position before replacing
        // the old engine. Reading it again here would lose the old stream offset.
        do {
            let url = remoteManifest ?? urlOverride ?? prepared.directURL
            let hls = urlOverride != nil && nativeEngine?.progressiveCaptions != nil
            let loadOffset=urlOverride == nil ? 0:(nativeEngine?.offset ?? 0)
            let reservedID=remoteManifest == nil ? nil:reservedTextID
            let directURLs = reservedID==nil && (directCaptionReady || (selectedSubtitle == "none" && remoteManifest==nil)) ? standardCaptions.urls : [:]
            let captions:[Int:URL] = videoOnlyRetry || captionIsIndependent ? [:]:urlOverride != nil ? (nativeEngine?.captionURLs ?? [:]) : directURLs
            let signature = url.absoluteString + (captionIsIndependent ? "|receiver":"|" + captions.sorted(by:{$0.key<$1.key}).map{"\($0.key):\($0.value.absoluteString)"}.joined(separator:"|"))
            let captionKind = captionIsIndependent ? nil:selectedSubtitle == "external" ? 1 : selectedSubtitle == "embedded" ? 2 : nil
            let standardID:Int? = captionKind.flatMap{kind in urlOverride != nil ? nativeEngine?.captionID(kind:kind,delay:subtitleDelay,timeScale:subtitleTimeScale) : standardCaptions.identifier(kind:kind,delay:subtitleDelay,timeScale:subtitleTimeScale)}.flatMap{captions[$0] == nil ? nil : $0}
            let activeID=bufferedASS?.id ?? reservedID ?? standardID
            // Text tracks are attached even when disabled, so selecting one
            // later does not need to reload the movie or recreate its buffer.
            if remoteManifest==nil && hasLoaded && ownsCurrentMedia && loadedSignature == signature && loadedSubtitle != selectedSubtitle,
               selectedSubtitle == "none" || activeID != nil {
                let ids:[NSNumber] = activeID.map{[NSNumber(value:$0)]} ?? []
                if selectedSubtitle == "external" && externalSubtitleURL == nil { return }
                let request = client.setActiveTrackIDs(ids)
                subtitleRequest = request; request.delegate = self
                pendingTextID=activeID
                pendingSubtitle = selectedSubtitle
                pendingSubtitleDelay = subtitleDelay
                pendingSubtitleScale = subtitleTimeScale
                message = "Aggiorno i sottotitoli sulla TV…"
                return
            }
            if remoteManifest==nil && hasLoaded && ownsCurrentMedia && loadedSignature == signature && loadedSubtitle == selectedSubtitle { return }
            let info = GCKMediaInformationBuilder(contentURL:url)
            info.contentID = url.absoluteString
            if !hls && prepared.duration > 0 { info.streamDuration = max(1,prepared.duration-loadOffset) }
            info.streamType = hls ? .live:.buffered
            if hls {
                if let format=GCKHLSVideoSegmentFormat(rawValue:2){info.hlsVideoSegmentFormat=format}
                if let format=GCKHLSSegmentFormat(rawValue:7){info.hlsSegmentFormat=format}
            }
            info.contentType = remoteManifest != nil ? "application/x-mpegURL" : (contentTypeOverride ?? prepared.directContentType)
            let metadata = GCKMediaMetadata(metadataType:.movie)
            metadata.setString(displayTitle, forKey:kGCKMetadataKeyTitle)
            info.metadata = metadata
            info.textTrackStyle = SubtitleAppearance.load().castStyle
            if independentCaptions.enabled{
                independentCaptions.attach(castSession)
                if captionIsIndependent{syncIndependentCaptions()}else{independentCaptions.clearSource()}
                independentCaptions.bind(epoch:streamRequests.generation.uuidString,offset:loadOffset)
                info.customData=["bridge":independentCaptions.mediaData]
            }
            let load = GCKMediaLoadRequestDataBuilder()
            load.autoplay = NSNumber(value:autoplay)
            var textTracks: [GCKMediaTrack] = []
            var registeredCaptions:[Int:URL] = [:]
            for (id,url) in captions.sorted(by:{$0.key < $1.key}) {
                if let bufferedASS,id==bufferedASS.id,url==bufferedASS.url {
                    textTracks.append(bufferedASS.track);registeredCaptions[id]=bufferedASS.url
                    continue
                }
                if LiveTextSlots.pool.contains(id) {
                    if let track=GCKMediaTrack(identifier:id,contentIdentifier:url.absoluteString,contentType:"text/vtt",type:.text,textSubtype:.subtitles,name:"Cast Bridge · (id-82000)",languageCode:"und",customData:nil) {
                        textTracks.append(track);registeredCaptions[id]=url
                    }
                    continue
                }
                let kind = SubtitleWindow.kind(id)
                let language = kind == 2 ? extractedCaptionLanguage : externalSubtitleLanguage
                let window = urlOverride != nil ? (nativeEngine?.captionWindow ?? SubtitleWindow(center:0)) : standardCaptions.window
                let delay = window.delay(for:id)
                let name = SubtitleLanguage.name(language) + (urlOverride == nil ? "" : String(format:" · %+.1f s",delay))
                if urlOverride != nil || url.pathExtension.lowercased() == "vtt",
                   let track = GCKMediaTrack(identifier:id,contentIdentifier:url.absoluteString,contentType:"text/vtt",type:.text,textSubtype:.subtitles,name:name,languageCode:SubtitleLanguage.code(language),customData:nil) {
                    textTracks.append(track)
                    registeredCaptions[id] = url
                }
            }
            if remoteManifest != nil && !fastTextDisabled && !captionIsIndependent {
                for (id,location) in remoteSlots.urls.sorted(by:{$0.key<$1.key}) {
                    let lang=selectedSubtitle=="embedded" ? extractedCaptionLanguage:externalSubtitleLanguage
                    let name=id==reservedID ? SubtitleLanguage.name(lang):"Cast Bridge · \(id-71000)"
                    guard registeredCaptions[id]==nil,let track=GCKMediaTrack(identifier:id,contentIdentifier:location.absoluteString,contentType:"text/vtt",type:.text,textSubtype:.subtitles,name:name,languageCode:id==reservedID ? SubtitleLanguage.code(lang):"und",customData:nil) else{continue}
                    textTracks.append(track);registeredCaptions[id]=location
                }
            }
            let registeredActiveID = activeID.flatMap { registeredCaptions[$0] == nil ? nil : $0 }
            if deferredText {
                guard remoteManifest != nil,!hls,!hasLoaded,!fastTextDisabled,!captionIsIndependent,
                      selectedEmbeddedText,registeredActiveID==nil,castSession != nil,
                      preparingTextID != nil,RemoteTextStartup.remoteText(prepared,key:selectedSubtitle),
                      (RemoteTextStartup.registered(slots:remoteSlots.urls,loaded:registeredCaptions)
                       || (remoteSlots.urls.isEmpty && registeredCaptions.isEmpty)) else {
                    timeline.cancelActive()
                    awaitingQualityChoice=true;remoteTextFailure()
                    return
                }
            }
            if retainingVideoOnly {
                guard remoteManifest != nil,!hls,!deferredText,registeredActiveID==nil,canRetainVideoOnly else {
                    timeline.cancelActive();return
                }
            }
            if remoteManifest != nil && !CastQualityPolicy.canSendRemote(subtitle:(deferredText || retainingVideoOnly) ? "none":selectedSubtitle,registeredID:registeredActiveID,independent:captionIsIndependent) {
                timeline.cancelActive()
                if !hasLoaded {awaitingQualityChoice=true}
                remoteTextFailure();return
            }
            if !hls {
                info.mediaTracks = textTracks
                if urlOverride != nil {
                    PlaybackDiagnostics.record(.tracks,["phase":"caption_local_load","subtitle":selectedSubtitle,
                        "tracks":String(textTracks.count),"result":registeredActiveID == nil ? "inactive":"requested"])
                }
                load.activeTrackIDs = registeredActiveID.map{[NSNumber(value:$0)]} ?? []
            }
            load.mediaInformation = info.build()
            if urlOverride != nil { load.startTime = 0 }
            else if preservePosition || lastGoodPosition > 0 { load.startTime = max(0, lastGoodPosition) }
            if !deferredText {cancelStartupText()}
            bufferingSince=nil
            subtitleSwitchFailed = false
            observedLoadSession=nil
            automaticRemoteLoad=automaticRemote && remoteManifest != nil
            loadPending = true
            loadStartPosition = urlOverride == nil ? max(0,lastGoodPosition) : loadOffset
            lastAppliedSubtitleDelay = subtitleDelay
            lastAppliedSubtitleScale = subtitleTimeScale
            playbackIssue = nil
            loading = true
            hasLoaded = false
            loadAccepted = false
            expectedContentID = url.absoluteString
            receiverClock.load(offset:loadOffset)
            activeTextID=registeredActiveID;pendingTextID=nil
            if remoteManifest==nil || fastTextDisabled {remoteSlots.stop()}
            activeRemoteURL=remoteManifest
            remoteConverted = remoteManifest != nil
            loadedSignature = signature
            loadedStreamGeneration = streamRequests.generation
            if videoOnlyRetry {subtitlePlaybackWarning="La TV ha rifiutato il flusso HLS. Riprovo senza sottotitoli."}
            loadedSubtitle = videoOnlyRetry || deferredText || retainingVideoOnly || (captionKind != nil && registeredActiveID == nil) ? "none" : selectedSubtitle
            loadedDirectCaptionURLs = urlOverride == nil ? registeredCaptions : [:]
            loadedDirectCaptionIdentity = urlOverride == nil ? standardCaptions.identity : ""
            loadedAudioKey=selectedAudio;loadedSourceInput=prepared.directURL
            UserDefaults.standard.set(contentDigest(url.absoluteString), forKey: "cast.session.content")
            UserDefaults.standard.set(prepared.duration, forKey:"cast.session.duration")
            if let positionKey { UserDefaults.standard.set(positionKey, forKey: "cast.session.positionKey") }
            samplePlaybackEnergy()
            playbackEnergy.addLoad()
            timeline.dispatchedLoad(now:Date.timeIntervalSinceReferenceDate)
            naturalEnd=CastNaturalEndWitness()
            let request = client.loadMedia(with:load.build())
            loadRequest = request
            if hls,autoplay,let session=castSession,let engine=nativeEngine,
               let stream=nativeEngineGeneration,streamRequests.accepts(stream),let downloadID=prepared.downloadID,
               let anchor=engine.progressiveResume,anchor.offset>0 {
                progressiveLoadAnchorFence = .init(session:ObjectIdentifier(session),client:ObjectIdentifier(client),engine:ObjectIdentifier(engine),
                    source:sourceRequests.generation,stream:stream,choice:subtitleChoices.generation,control:controlRequests.generation,
                    downloadID:downloadID,sentAt:ProcessInfo.processInfo.systemUptime)
            }
            request.delegate = self
            if deferredText {reserveStartupText()}
            message = "Invio il video al Chromecast…"
            updateActivity(status: "Caricamento")
            armLoadTimeout()
            updateStatusTimer()
        } catch { message = "Non riesco a preparare il video con queste tracce." }
    }
    private func reuseRejectedHLSAnchor() -> PacketCopyResume? {
        // Only the SDK rejection of the still-pending LOAD can take this hint.
        // Never keep an anchor for a later retry after a seek, pause, or reconnect.
        guard let fence=progressiveLoadAnchorFence,loadPending,!hasLoaded,localProcessing,connected,playWhenReady,
              !rejoinStatus.pending,!backgroundServiceStopped,timeline.queuedTarget==nil,
              sourceRequests.accepts(fence.source),streamRequests.accepts(fence.stream),
              subtitleChoices.accepts(fence.choice),controlRequests.accepts(fence.control),
              nativeEngineGeneration==fence.stream,loadedStreamGeneration==fence.stream,
              let session=castSession,ObjectIdentifier(session)==fence.session,
              let client,ObjectIdentifier(client)==fence.client,
              let prepared,prepared.downloadID==fence.downloadID,loadedSourceInput==prepared.directURL,
              let selection=nativeSelection,selection.input==prepared.directURL,selection.audio==selectedAudio,
              loadedAudioKey==selectedAudio,loadedSubtitle==selectedSubtitle,selection.captionIdentity==subtitleIdentity,
              subtitleDelay==lastAppliedSubtitleDelay,subtitleTimeScale==lastAppliedSubtitleScale,
              let engine=nativeEngine,ObjectIdentifier(engine)==fence.engine,engine.progressiveCaptions != nil,
              let manifest=engine.streamURL,expectedContentID==manifest.absoluteString,
              let anchor=engine.progressiveResume,let target=timeline.target,
              target.isFinite,target>0,abs(anchor.offset-target)<=0.001,anchor.offset==engine.offset else{return nil}
        let elapsed=ProcessInfo.processInfo.systemUptime-fence.sentAt
        return elapsed>=0 && elapsed<=10 ? anchor:nil
    }
    private func clearLoadRequest() {
        cancelStartupText()
        bufferingSince=nil
        loadTimeout?.cancel(); loadTimeout = nil; loadPending = false
        loading = false; loadAccepted = false; loadRequest = nil
    }
    private func armLoadTimeout() {
        loadTimeout?.cancel()
        let armedAt = Date()
        let seconds:UInt64=automaticRemoteLoad ? 10 : 20
        loadTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds:seconds*1_000_000_000)
            guard !Task.isCancelled, let self, self.loadPending else { return }
            if Date().timeIntervalSince(armedAt) > Double(seconds)+2,self.connected {
                // iOS may deliver this timer before the first status on wake.
                // Give that status a bounded chance to preserve a healthy TV.
                self.client?.requestStatus()
                try? await Task.sleep(nanoseconds:2_000_000_000)
                guard !Task.isCancelled,self.loadPending,!self.rejoinStatus.pending else { return }
            }
            guard GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession() else {
                self.castConnectionLost(); return
            }
            PlaybackDiagnostics.record(.cast,["phase":"load_timeout","mode":self.remoteConverted ? "remote":"other","result":self.observedLoadSession==nil ? "no_session":"no_progress","seconds":String(seconds)])
            self.clearLoadRequest()
            if self.nativeEngine?.progressiveCaptions != nil,self.recoverPlayback(allowVideoConversion:false){return}
            if self.advanceAutoplaySource() || self.recoverPlayback(allowVideoConversion:false) { return }
            self.message = "La TV non ha avviato il video dopo l’adattamento automatico. La posizione è conservata."
            self.playbackIssue = "La TV non ha avviato il flusso dopo l’adattamento automatico. La posizione è conservata."
            self.updateActivity(status:"Apri l’app per riprovare")
        }
    }
    func extractEmbeddedSubtitles() {
        guard let prepared, !busy, !loading else { return }
        busy = true; subtitleFile = nil
        message = "Estraggo i sottotitoli dal file: mantieni l’app aperta…"
        work?.cancel()
        work = Task {
            var reader: SubtitleRangeReader?
            do {
                let ranges = try SubtitleRangeReader(url:prepared.directURL); reader = ranges
                let language = handoff?.subtitleLanguage == "ita" ? "it" : "en"
                let vtt = try await MkvSubtitleExtractor.extract(read:{ try await ranges.read($0,$1) },language:language)
                await ranges.close(); reader = nil
                try Task.checkCancellation()
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("subtitles-\(UUID().uuidString).vtt")
                try Data(vtt.utf8).write(to:file,options:.atomic)
                subtitleFile = file
                if let hosting = try SubtitleHosting.load() {
                    message = "Rendo disponibili i sottotitoli alla TV…"
                    let url = try await hosting.upload(vtt)
                    try Task.checkCancellation()
                    embeddedSubtitleURL = url; selectedSubtitle = "embedded"
                    message = "Sottotitoli dal file pronti. Premi Applica le tracce; verifica testo e sincronizzazione."
                } else {
                    message = "WebVTT estratto. Puoi esportarlo; per usarlo sulla TV configura un servizio sottotitoli."
                }
                busy = false
            } catch {
                if let reader { await reader.close() }
                guard !Task.isCancelled else { return }
                busy = false
                message = (error as? SubtitleError)?.localizedDescription ?? "Preparazione sottotitoli non riuscita. Il WebVTT estratto, se presente, resta esportabile."
            }
        }
    }
    private func readCaption(_ url:URL) async -> String? {
        if let text = captionCache[url] { return text }
        if let failed = captionFailures[url], Date().timeIntervalSince(failed) < 60 { return nil }
        do {
            let text = try await WebVTTTimeline.fetch(url)
            _ = try WebVTTTimeline.rebased(text,offset:0)
            if captionCache.count >= 4 { captionCache.removeAll() }
            captionCache[url] = text; return text
        } catch {
            if !Task.isCancelled {
                captionFailures[url] = Date()
                PlaybackDiagnostics.record(.error,PlaybackDiagnostics.errorFields(error,phase:"caption_read"))
                if let error=error as? SubtitleFetchError { subtitleIssue=error.localizedDescription }
            }
            return nil
        }
    }
    var externalSubtitleLanguage:String { selectedOnlineSubtitle?.lang ?? defaultSubtitleLanguage }
    var externalSubtitleLabel:String { SubtitleLanguage.name(externalSubtitleLanguage) }
    var embeddedSubtitleLabel:String {
        let detail=prepared?.subtitles.first(where:{$0.key==extractedCaptionKey}).flatMap{PlaybackPreferences.subtitleDetail($0)}
        return SubtitleLanguage.name(extractedCaptionLanguage)+(detail.map{" · "+$0} ?? "")+" · dal file"
    }
    var extractedTrackID:String? {
        extractedCaptionText == nil || extractedCaptionKey.isEmpty ? nil : extractedCaptionKey
    }
    var hasExtractedCaption:Bool { embeddedSubtitleURL != nil || extractedCaptionText != nil }
    var selectedOnlineSubtitleID:String? { selectedOnlineSubtitle?.id }
    private var subtitleIdentity:String {
        if selectedSubtitle == "none" { return "none" }
        if selectedSubtitle == "embedded" { return "embedded:"+extractedCaptionKey }
        if selectedSubtitle.hasPrefix("vlc_") { return selectedSubtitle }
        if let chosen = selectedOnlineSubtitle { return "online:"+chosen.id+":"+SubtitleLanguage.code(chosen.lang) }
        return externalSubtitleURL.map{"source:"+String(contentDigest($0.absoluteString).prefix(24))} ?? "source"
    }
    private var subtitlePreferenceKey:String? {
        // The VLC selection and its promoted VTT are the same track. Read
        // and write one timing key before binding the immutable Cast URL.
        if selectedEmbeddedText {return subtitleKey(selection:"embedded",identity:"embedded:"+selectedSubtitle)}
        return subtitleKey(selection:selectedSubtitle,identity:subtitleIdentity)
    }
    private func subtitleKey(selection:String,identity:String)->String? {
        guard let handoff, let source = selectedSource else { return nil }
        return "cast.subtitle.delay." + contentDigest(handoff.type+"|"+handoff.id+"|"+source.identity+"|"+selection+"|"+identity)
    }
    var externalSubtitleURL: URL? {
        if let chosen = selectedOnlineSubtitle { return OnlineSubtitle.safeURL(chosen.url) }
        guard PlaybackPreferences.subtitlesRequested(handoff:handoff?.subtitleLanguage) else { return nil }
        return SubtitleCatalog.sourceURL(sourceSubtitleOptions,language:defaultSubtitleLanguage,
            fallback:handoff?.externalSubtitleURL,fallbackLanguage:handoff?.subtitleLanguage)
    }
    var sourceSubtitleOptions:[OnlineSubtitle] {
        (selectedSource?.subtitles ?? []).enumerated().compactMap { index,item in
            guard let raw = URL(string:item.url), let url = OnlineSubtitle.safeURL(raw) else { return nil }
            return OnlineSubtitle(id:item.id ?? "source-"+String(contentDigest(url.absoluteString).prefix(16)),url:url,lang:item.lang ?? "und",label:item.label ?? "Sottotitoli Stremio \(index+1)",provider:"Stremio")
        }
    }
    @Published private(set) var captionCacheBytes=0
    @Published private(set) var captionCacheMessage:String?
    func refreshCaptionCacheInfo(){captionCacheBytes=completeCaptionCache.diskBytes()}
    func clearCaptionCache(){
        cancelMenuCaption()
        warmDocument=nil
        let cleared=completeCaptionCache.clear()
        captionCache.removeAll();captionFailures.removeAll();refreshCaptionCacheInfo()
        captionCacheMessage=cleared ? "Cache sottotitoli svuotata. La traccia attiva resta disponibile.":"Non riesco a eliminare tutti i file della cache. Puoi riprovare."
    }
    var defaultSubtitleLanguage:String { PlaybackPreferences.subtitleLanguage(handoff:handoff?.subtitleLanguage) }
    // Each provider owns one bounded download at a time. Never hold the video
    // for the full add-on timeout or let a late result replace a manual pick.
    private var openingTasks=[Task<Void,Never>]()
    private var openingDocs=[OpeningCaption]()
    private var openingPending=0
    private var openingGeneration=UUID()
    private var openingChoice:UUID?
    private var openingURLs=Set<URL>()
    private var openingMedia:(fps:Double,duration:Double,position:Double)?
    private func cancelOpeningCaptions() {
        openingGeneration=UUID()
        for task in openingTasks {task.cancel()}
        openingTasks.removeAll();openingDocs.removeAll();openingPending=0
        openingChoice=nil;openingMedia=nil;openingURLs.removeAll()
    }
    private func beginOpeningCaptions() {
        cancelOpeningCaptions()
        guard let handoff,let source=selectedSource,
              PlaybackPreferences.subtitlesRequested(handoff:handoff.subtitleLanguage) else{return}
        let language=defaultSubtitleLanguage
        let generation=openingGeneration,token=sourceRequests.generation,choice=subtitleChoices.generation
        openingChoice=choice
        var rows=sourceSubtitleOptions
        if let url=handoff.externalSubtitleURL,let lang=handoff.subtitleLanguage,
           OnlineSubtitle.safeURL(url) != nil {
            rows.insert(OnlineSubtitle(id:"handoff-"+String(contentDigest(url.absoluteString).prefix(16)),
                                        url:url,lang:lang,provider:"Stremio"),at:0)
        }
        let local=rows
        let online=handoff.type=="movie" || (handoff.type=="series" && handoff.id.split(separator:":").count==3)
        if online {searchSubtitles(automatic:true)}
        for remote in [false,true] {
            if remote ? !online : local.isEmpty {continue}
            openingPending+=1
            openingTasks.append(Task { [weak self] in
                guard let self else{return}
                defer {if self.openingGeneration==generation {self.openingPending-=1}}
                @MainActor func current()->Bool {
                    !Task.isCancelled && self.openingGeneration==generation &&
                    self.sourceRequests.accepts(token) && self.subtitleChoices.accepts(choice) &&
                    self.defaultSubtitleLanguage==language &&
                    PlaybackPreferences.subtitlesRequested(handoff:handoff.subtitleLanguage)
                }
                guard current() else{return}
                if remote {await self.subtitleSearchTask?.value}
                guard current() else{return}
                let ranked=SubtitleCatalog.replacements(remote ? self.onlineSubtitles:local,language:language,
                    type:handoff.type,id:handoff.id,filename:source.filename,fps:self.openingMedia?.fps ?? 0)
                var attempts=0
                for candidate in ranked {
                    guard current(),attempts<2 else{return}
                    guard let url=OnlineSubtitle.safeURL(candidate.url),self.openingURLs.insert(url).inserted else{continue}
                    attempts+=1
                    do {
                        let text:String
                        if let cached=self.captionCache[url] {text=cached}
                        else {text=try await WebVTTTimeline.fetch(url)}
                        guard current() else{return}
                        let doc=try await Task.detached(priority:.userInitiated) {
                            try OpeningCaption(row:candidate,text:text)
                        }.value
                        guard current() else{return}
                        self.openingDocs.append(doc)
                        // Wait for real duration and cadence before giving up on a second release.
                        while current(),self.openingMedia==nil {try await Task.sleep(nanoseconds:80_000_000)}
                        guard current(),let meta=self.openingMedia else{return}
                        if doc.matches(language:language,type:handoff.type,id:handoff.id,
                                       fps:meta.fps,duration:meta.duration,position:meta.position) {return}
                    } catch {continue}
                }
            })
        }
    }
    private func matchingOpeningCaption(at point:Double)->OpeningCaption? {
        guard let handoff,let meta=openingMedia,let choice=openingChoice,
              subtitleChoices.accepts(choice),
              PlaybackPreferences.subtitlesRequested(handoff:handoff.subtitleLanguage) else{return nil}
        return openingDocs.first{$0.matches(language:defaultSubtitleLanguage,type:handoff.type,id:handoff.id,
                                           fps:meta.fps,duration:meta.duration,position:point)}
    }
    private func useOpeningCaption(_ doc:OpeningCaption) {
        guard let url=OnlineSubtitle.safeURL(doc.row.url) else{return}
        if captionCache.count>=8 {captionCache.removeAll()}
        captionFailures[url]=nil;captionCache[url]=doc.text
        PlaybackDiagnostics.record(.tracks,["phase":"opening_caption","kind":doc.row.provider=="Stremio" ? "source":"opensubtitles","result":"ready"])
        cancelOpeningCaptions()
    }
    private func applyLateOpeningCaption() {
        guard openingChoice != nil,openingMedia != nil else{return}
        guard selectedSubtitle=="none",openingChoice==subtitleChoices.generation else {cancelOpeningCaptions();return}
        guard let doc=matchingOpeningCaption(at:position) else {
            if openingPending==0 {cancelOpeningCaptions()}
            return
        }
        guard hasLoaded,connected,ownsCurrentMedia,!loadPending,!loading,!checkingStream,!remotePreparing,
              !userSeeking,timeline.target==nil,timeline.queuedTarget==nil,!trackChangePending,
              subtitlePickTask==nil,subtitleRequest==nil,embeddedCaptionTask==nil,
              captionIsIndependent || (localProcessing && nativeEngine?.acceptsLiveText==true && nativeSelection?.subtitle=="none") ||
              (remoteConverted && canOfferRemote && !fastTextDisabled && !remoteSlots.urls.isEmpty && activeRemoteURL != nil)
              else{return}
        useOpeningCaption(doc)
        pickSubtitle(doc.row,automatic:true)
    }

    private func clearSubtitleChoices() {
        cancelOpeningCaptions()
        cancelStartupText()
        startupIssue=nil;subtitleBrowserIssue=nil
        replacementChoice=nil;replacementAttempt=nil
        subtitleSwitchFailed = false
        cancelAutomaticSubtitleTiming(clearAttempts:true)
        autoSyncBestSubtitle = nil; autoSyncUndo = nil
        independentCaptions.clearSource()
        subtitleChoices.invalidate(); subtitleSearchTask?.cancel(); subtitlePickTask?.cancel()
        embeddedCaptionTask?.cancel(); embeddedCaptionTask = nil; attemptedEmbeddedCaptions.removeAll()
        subtitlePlaybackWarning = nil
        subtitleSearchTask = nil; subtitlePickTask = nil
        onlineSubtitles = []; selectedOnlineSubtitle = nil; subtitleSearchBusy = false; subtitleDownloadBusy = false; subtitleIssue = nil
        subtitleSearchStamp = .distantPast // Preserve the provider cooldown across episodes.
        extractedCaptionText = nil; extractedCaptionKey = ""; extractedCaptionLanguage = "en"; exactASSDocument=nil;failedBufferedASS=nil
        cachedCaptionCatalog=nil
        subtitleDelay = 0; subtitleSourceFrameRate = nil; subtitleMeasuredScale = nil
        lastAppliedSubtitleDelay = 0; lastAppliedSubtitleScale = 1; pendingSubtitleDelay = nil
    }
    private var replacementChoice:UUID?
    private var replacementAttempt:UUID?

    private func tryExternalReplacement() {
        let choice=subtitleChoices.generation
        guard replacementChoice==choice,replacementAttempt != choice,selectedEmbeddedText,
              let media=prepared,let track=media.subtitles.first(where:{$0.key==selectedSubtitle}),
              let language=CastQualityPolicy.languageID(track.language),SubtitleAutoSync.usableLabel(track.label),
              let handoff,let source=selectedSource,hasLoaded,ownsCurrentMedia,connected,
              !loading,!checkingStream,!loadPending,!remotePreparing,!trackChangePending,
              !userSeeking,timeline.target==nil,timeline.queuedTarget==nil,
              subtitleRequest==nil,subtitlePickTask==nil,embeddedCaptionTask==nil,
              !captionIsIndependent,let engine=nativeEngine,engine.acceptsLiveText,
              nativeSelection?.subtitle=="none",loadedAudioKey==selectedAudio else{return}
        replacementAttempt=choice
        let token=sourceRequests.generation,stream=streamRequests.generation
        let fps=media.video?.frameRate ?? 0
        var local=sourceSubtitleOptions
        if let url=handoff.externalSubtitleURL,let lang=handoff.subtitleLanguage,
           OnlineSubtitle.safeURL(url) != nil {
            local.append(OnlineSubtitle(id:"handoff-"+String(contentDigest(url.absoluteString).prefix(16)),
                                        url:url,lang:lang,provider:"Stremio"))
        }
        subtitleDownloadBusy=true
        subtitlePreparation="Cerco sottotitoli esterni in "+SubtitleLanguage.name(language)+"…"
        subtitlePickTask=Task {
            @MainActor func current()->Bool {
                !Task.isCancelled && self.sourceRequests.accepts(token) && self.subtitleChoices.accepts(choice)
                    && self.streamRequests.accepts(stream) && self.nativeEngine===engine && self.ownsCurrentMedia
                    && self.selectedSubtitle==track.key && !self.trackChangePending && self.connected
            }
            defer {
                if !Task.isCancelled,sourceRequests.accepts(token),subtitleChoices.accepts(choice) {
                    subtitlePickTask=nil
                    subtitleDownloadBusy=false
                    applyPendingTrackChange()
                }
            }
            var seen=Set<URL>()
            for remote in [false,true] {
                guard current() else{return}
                if remote {
                    guard handoff.type != "series" || handoff.id.split(separator:":").count==3 else{break}
                    searchSubtitles()
                    await subtitleSearchTask?.value
                    guard current() else{return}
                }
                let rows=SubtitleCatalog.replacements(remote ? onlineSubtitles:local,language:language,
                    type:handoff.type,id:handoff.id,filename:source.filename,fps:fps)
                var tried=0
                for candidate in rows {
                    guard current(),tried<2 else{break}
                    guard let url=OnlineSubtitle.safeURL(candidate.url),seen.insert(url).inserted else{continue}
                    tried+=1
                    do {
                        let text:String
                        if let cached=captionCache[url] {text=cached}
                        else {text=try await WebVTTTimeline.fetch(url)}
                        let (count,last)=try await Task.detached(priority:.utility) {
                            let cues=try WebVTTTimeline.phrases(text)
                            return (cues.count,cues.map{$0.end}.max() ?? 0)
                        }.value
                        guard current(),!loading,!loadPending,!checkingStream,!userSeeking,
                              timeline.target==nil,timeline.queuedTarget==nil,subtitleRequest==nil,
                              engine.running,engine.acceptsLiveText,
                              SubtitleCatalog.usableReplacement(count:count,last:last,duration:duration,position:position)
                        else{continue}
                        if captionCache.count>=8 {captionCache.removeAll()}
                        captionCache[url]=text
                        subtitlePickTask=nil
                        PlaybackDiagnostics.record(.tracks,["phase":"caption_replacement","kind":remote ? "opensubtitles":"source","result":"ready"])
                        pickSubtitle(candidate,automatic:true)
                        return
                    } catch {continue}
                }
            }
            if current() {
                PlaybackDiagnostics.record(.tracks,["phase":"caption_replacement","result":"no_match"])
            }
        }
    }

    func searchSubtitles(refresh:Bool = false,automatic:Bool=false) {
        guard let handoff, let source = selectedSource, !subtitleSearchBusy else { return }
        if Date() < subtitleRetryAfter { return }
        if !refresh && Date().timeIntervalSince(subtitleSearchStamp) < 300 { return }
        subtitleSearchTask?.cancel(); subtitleSearchBusy = true; subtitleBrowserIssue = nil
        let sourceToken = sourceRequests.generation
        let filename = source.filename, size = source.behaviorHints?.videoSize, original = prepared?.directURL
        let queryName = automatic ? nil : filename
        subtitleSearchTask = Task {
            defer { if sourceRequests.accepts(sourceToken) { subtitleSearchBusy = false } }
            do {
                var hash = source.behaviorHints?.videoHash
                if hash == nil, let size, size >= 131072, size < 1 << 50, let original,
                   let reader = try? SubtitleRangeReader(url:original) {
                    defer { Task { await reader.close() } }
                    if let first = try? await reader.read(0,65536), let last = try? await reader.read(Int(size)-65536,65536) { hash = SubtitleCatalog.hash(first:first,last:last,size:size) }
                }
                try validateSource(sourceToken)
                let results = try await SubtitleCatalog.search(type:handoff.type,id:handoff.id,filename:queryName,size:size,hash:hash,fps:prepared?.video?.frameRate ?? 0)
                try validateSource(sourceToken)
                onlineSubtitles = results; subtitleSearchStamp = Date()
                PlaybackDiagnostics.record(.tracks,["phase":"catalog_ready","tracks":String(results.count),"kind":hash == nil ? "identity" : "file_hash"])
                if results.isEmpty { subtitleBrowserIssue = "OpenSubtitles non ha trovato versioni per questo contenuto." }
            } catch {
                guard !Task.isCancelled, sourceRequests.accepts(sourceToken) else { return }
                if case SubtitleCatalogError.limited(let seconds) = error { subtitleRetryAfter = Date().addingTimeInterval(Double(seconds)) }
                subtitleBrowserIssue = (error as? SubtitleCatalogError)?.localizedDescription ?? "Non riesco a contattare OpenSubtitles. Riprova tra poco."
                PlaybackDiagnostics.record(.error,["phase":"subtitle_catalog","kind":String(describing:type(of:error)),"code":String((error as NSError).code)])
            }
        }
    }
    func pickSubtitle(_ subtitle:OnlineSubtitle,automatic:Bool=false) {
        cancelOpeningCaptions()
        guard let url = OnlineSubtitle.safeURL(subtitle.url) else { return }
        let retained=retainedStartupIssue
        interruptPreparationForTrackChange()
        cancelAutomaticSubtitleTiming()
        automaticAppliedDelay = nil
        autoSyncBestSubtitle = nil; autoSyncUndo = nil
        directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt="";standardCaptions.cancelPreparation()
        subtitleChoices.invalidate(); let choice = subtitleChoices.generation, source = sourceRequests.generation
        // The selection changes only after the new file has downloaded. Until
        // then the previous choice, including its retry budget, still owns it.
        if let retained {reportStartupIssue(retained)}
        trackApplyTask?.cancel(); trackApplyTask = nil
        embeddedCaptionTask?.cancel(); embeddedCaptionTask = nil
        subtitlePickTask?.cancel(); subtitleDownloadBusy = true; subtitleBrowserIssue = nil
        subtitlePickTask = Task {
            defer {
                if !Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice) {
                    subtitlePickTask=nil
                    subtitleDownloadBusy=false
                    // A failed download keeps the previous text and still
                    // resumes an interrupted start or a queued audio change.
                    applyPendingTrackChange()
                }
            }
            do {
                let text:String
                if let cached=captionCache[url] {text=cached}
                else {text=try await WebVTTTimeline.fetch(url)}
                try validateSource(source); guard subtitleChoices.accepts(choice) else { throw CancellationError() }
                if captionCache.count >= 8 { captionCache.removeAll() }
                captionFailures[url] = nil; captionCache[url] = text; selectedOnlineSubtitle = subtitle; selectedSubtitle = "external"
                startupIssue=nil;subtitleIssue=nil;subtitlePlaybackWarning=nil;subtitleBrowserIssue=nil
                restoreSubtitleDelay()
                if !automatic {PlaybackPreferences.remember(audio:nil,subtitle:subtitle.lang)}
                PlaybackDiagnostics.record(.tracks,["phase":"subtitle_chosen","kind":subtitle.provider == "Stremio" ? "stremio" : "opensubtitles","subtitle":String(contentDigest(subtitle.id).prefix(8)),"codec":"webvtt"])
                queueAutomaticSubtitleTiming()
                if hasLoaded || loading || loadPending || checkingStream { trackIntent.enqueue() }
            } catch {
                guard !Task.isCancelled, sourceRequests.accepts(source), subtitleChoices.accepts(choice) else { return }
                subtitleBrowserIssue = (error as? SubtitleFetchError)?.localizedDescription ?? "Non riesco a scaricare questa versione dei sottotitoli. Controlla la connessione o scegline un’altra."
                var fields=PlaybackDiagnostics.errorFields(error,phase:"subtitle_download")
                fields["kind"]=subtitle.provider == "Stremio" ? "stremio":"opensubtitles"
                if case SubtitleFetchError.http(let status)=error { fields["status"]=String(status) }
                if case SubtitleFetchError.format=error { fields["result"]="format" }
                if case SubtitleFetchError.limit=error { fields["result"]="limit" }
                PlaybackDiagnostics.record(.error,fields)
            }
        }
    }
    enum AutoSyncResult {
        case applied(Double), alreadyAligned, noReference, noMatch, busy
    }
    private struct AutoSyncState: Equatable {
        let selection: SubtitleSyncSelection
        let online: OnlineSubtitle?
        let delay: Double
        let fps: Double?
        let scale: Double?
        let audio: String
    }
    private var autoSyncState: AutoSyncState {
        AutoSyncState(selection:subtitleSyncSelection,online:selectedOnlineSubtitle,delay:subtitleDelay,
                      fps:subtitleSourceFrameRate,scale:subtitleMeasuredScale,audio:selectedAudio)
    }
    private var autoSyncUndo:(before:AutoSyncState,after:AutoSyncState)?
    private var automaticSyncTask: Task<Void,Never>?
    private var automaticAttempts: Set<String> = []
    private struct AutomaticSubtitleSuggestion {
        let selection: SubtitleSyncSelection
        let url: URL
        let delay: Double
    }
    private var automaticSuggestion: AutomaticSubtitleSuggestion? {
        didSet { automaticSubtitleDelay = automaticSuggestion?.delay }
    }
    @Published private(set) var automaticSubtitleDelay: Double?
    @Published private(set) var automaticAppliedDelay: Double?
    private var automaticSwitch: (request:GCKRequest,before:AutoSyncState,after:AutoSyncState)?

    private var hasManualSubtitleTiming: Bool {
        guard subtitleDelay == 0, subtitleSourceFrameRate == nil, subtitleMeasuredScale == nil else { return true }
        guard let key = subtitlePreferenceKey else { return false }
        let defaults = UserDefaults.standard
        return defaults.object(forKey:key) != nil || defaults.object(forKey:key+".fps") != nil
            || defaults.object(forKey:key+".calibrationScale") != nil
    }

    private func cancelAutomaticSubtitleTiming(clearAttempts:Bool = false) {
        automaticSyncTask?.cancel(); automaticSyncTask = nil
        automaticSuggestion = nil
        if clearAttempts { automaticAttempts.removeAll(); automaticAppliedDelay = nil; automaticSwitch = nil }
    }

    private func queueAutomaticSubtitleTiming() {
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState != .serious,
              process.thermalState != .critical else { return }
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              automaticSyncTask == nil, !hasManualSubtitleTiming, selectedSubtitle == "external",
              let media = prepared, let url = externalSubtitleURL else { return }
        let option = selectedOnlineSubtitle ?? sourceSubtitleOptions.first { $0.url == url }
        let language = SubtitleLanguage.code(option?.lang ?? externalSubtitleLanguage)
        guard !["und","none","off",""].contains(language), SubtitleAutoSync.usableLabel(option?.title ?? ""),
              media.subtitles.contains(where: {
                  SubtitleLanguage.code($0.language) == language && CaptionTrack.isTextCodec($0.codec)
                      && SubtitleAutoSync.usableLabel($0.label)
              }), automaticAttempts.count < 12,
              automaticAttempts.insert(subtitleIdentity).inserted else { return }
        let selection = subtitleSyncSelection
        let cachedText = captionCache[url]
        automaticSyncTask = Task(priority:.utility) { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.automaticSyncTask = nil } }
            do {
                guard let donor = try await self.autoSyncReference(media,language:language),
                      !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
                let candidate: String
                if let text = cachedText ?? self.captionCache[url] { candidate = text }
                else { candidate = try await WebVTTTimeline.fetch(url) }
                let worker = Task.detached(priority:.utility) {
                    let reference = try WebVTTTimeline.phrases(donor)
                    let cues = try WebVTTTimeline.phrases(candidate)
                    return SubtitleAutoSync.automaticDelay(SubtitleAutoSync.match(reference:reference,candidate:cues))
                }
                let delay = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation()
                guard let delay, UIApplication.shared.applicationState == .active,
                      self.subtitleSyncSelection == selection, self.prepared?.directURL == media.directURL,
                      self.externalSubtitleURL == url, !self.hasManualSubtitleTiming else { return }
                self.automaticSuggestion = AutomaticSubtitleSuggestion(selection:selection,url:url,delay:delay)
                self.applyAutomaticSubtitleTimingIfSafe()
            } catch { /* Optional, never replaces the current playback on failure. */ }
        }
    }

    var canApplyAutomaticSubtitleSuggestion: Bool {
        guard let suggestion = automaticSuggestion else { return false }
        return suggestion.selection == subtitleSyncSelection && suggestion.url == externalSubtitleURL
            && canApplyAutoSync && !hasManualSubtitleTiming
    }

    private func applyAutomaticSubtitleTimingIfSafe() {
        guard let suggestion = automaticSuggestion, canApplyAutomaticSubtitleSuggestion,
              UIApplication.shared.applicationState == .active else { return }
        let before = autoSyncState
        if hasLoaded {
            guard loadedSourceInput == prepared?.directURL, loadedAudioKey == selectedAudio else { return }
            if captionIsIndependent {
                guard nativeSelection?.subtitle == nil || nativeSelection?.subtitle == "none" else { return }
                subtitleDelay = suggestion.delay
                syncIndependentCaptions()
            } else {
                // This helper can only switch a track already attached to this Cast LOAD.
                guard nativeEngine?.progressiveCaptions == nil,
                      applyLoadedSubtitleTrack(delayOverride:suggestion.delay) else { return }
                subtitleDelay = suggestion.delay
                if let request = subtitleRequest { automaticSwitch = (request,before,autoSyncState) }
            }
        } else {
            guard !ownsCurrentMedia else { return }
            subtitleDelay = suggestion.delay
        }
        automaticSuggestion = nil
        automaticAppliedDelay = suggestion.delay
        autoSyncUndo = (before,autoSyncState)
    }

    func applySuggestedAutomaticTiming() {
        guard let suggestion = automaticSuggestion, canApplyAutomaticSubtitleSuggestion else { return }
        let before = autoSyncState
        automaticSuggestion = nil
        setAutoSyncChoice(key:"external",online:selectedOnlineSubtitle,delay:suggestion.delay,fps:nil,scale:nil)
        automaticAppliedDelay = suggestion.delay
        autoSyncUndo = (before,autoSyncState)
    }

    private func finishAutomaticSwitch(_ request:GCKRequest,failed:Bool) -> Bool {
        guard let pending = automaticSwitch, pending.request == request else { return false }
        automaticSwitch = nil
        if failed, pending.after == autoSyncState {
            subtitleDelay = pending.before.delay
            automaticAppliedDelay = nil; autoSyncUndo = nil
        }
        return true
    }

    @Published private(set) var autoSyncBestSubtitle:OnlineSubtitle?
    var canUndoAutoSync:Bool { autoSyncUndo?.after == autoSyncState && canApplyAutoSync }
    private var canApplyAutoSync:Bool {
        guard prepared != nil, !busy, !episodeBusy, !loading, !loadPending, !checkingStream,
              !subtitleDownloadBusy, subtitleRequest == nil, (!hasLoaded || !trackChangePending),
              timeline.target == nil, timeline.queuedTarget == nil else { return false }
        return !hasLoaded || (ownsCurrentMedia && !userSeeking && subtitleSyncPlaybackTime != nil)
    }

    private func autoSyncReference(_ media:RDPreparedMedia,language:String) async throws -> String? {
        let embedded = media.subtitles.enumerated().filter { _, track in
            SubtitleLanguage.code(track.language) == language && CaptionTrack.isTextCodec(track.codec)
                && SubtitleAutoSync.usableLabel(track.label)
        }
        guard !embedded.isEmpty else { return nil }
        var referenceText:String?
        for (ordinal, track) in embedded.prefix(3) {
            if let cached = cachedCaptionCatalog, cached.0 == media.directURL,
               let metadata = try? cached.1.selected(ordinal:ordinal,vlcID:Int(track.key.dropFirst(4)),
                                                     language:track.language,codec:track.codec),
               metadata.isForced || !SubtitleAutoSync.usableLabel(metadata.title) { continue }
            if extractedCaptionKey == track.key, let extractedCaptionText { referenceText = extractedCaptionText; break }
            let key = CaptionDocumentCache.key(input:media.directURL,track:track.key)
            if let cached = completeCaptionCache.get(key) { referenceText = cached; break }
        }
        if referenceText == nil, let (ordinal,track) = embedded.first {
            referenceText = try? await CaptionExtractor.indexedAutoSyncReference(input:media.directURL,ordinal:ordinal,track:track)
        }
        try Task.checkCancellation()
        return referenceText
    }

    /// No donor audio decoding, whole-media fallback, or change on weak evidence.
    func autoSyncSubtitles(language rawLanguage:String) async throws -> AutoSyncResult {
        cancelAutomaticSubtitleTiming()
        let language = SubtitleLanguage.code(rawLanguage), initial = autoSyncState
        guard canApplyAutoSync, let media = prepared else { return .busy }
        func ensureCurrent() throws {
            try validateSource(initial.selection.source)
            guard initial == autoSyncState, media.directURL == prepared?.directURL else { throw CancellationError() }
        }
        let referenceText = try await autoSyncReference(media,language:language)
        try ensureCurrent()
        guard let referenceText else { return .noReference }
        let reference = try await Task.detached(priority:.utility) { try WebVTTTimeline.phrases(referenceText) }.value
        try ensureCurrent()
        guard reference.count >= 8 else { return .noReference }

        if onlineSubtitles.isEmpty {
            searchSubtitles()
            await subtitleSearchTask?.value
            try ensureCurrent()
        }
        let external = (selectedOnlineSubtitle.map { [$0] } ?? []) + sourceSubtitleOptions + onlineSubtitles
        var seen = Set<URL>()
        var candidates:[(OnlineSubtitle,URL,String?)] = []
        for option in external where SubtitleLanguage.code(option.lang) == language
            && SubtitleAutoSync.usableLabel(option.title) {
            guard let url = OnlineSubtitle.safeURL(option.url), seen.insert(url).inserted else { continue }
            candidates.append((option,url,captionCache[url]))
            if candidates.count == 3 { break }
        }
        if candidates.isEmpty { return .noMatch }

        // Send only URL and cached text to the utility tasks. No controller
        // access, source credentials, or data shared with a sync service.
        struct Evaluated:Sendable {
            let index:Int
            let text:String
            let match:SubtitleAutoSync.Match
        }
        let best = await withTaskGroup(of:Evaluated?.self,returning:Evaluated?.self) { group in
            for (index,candidate) in candidates.enumerated() {
                let (_,url,cached) = candidate
                group.addTask(priority:.utility) {
                    do {
                        try Task.checkCancellation()
                        let text:String
                        if let cached { text = cached } else { text = try await WebVTTTimeline.fetch(url) }
                        let cues = try WebVTTTimeline.phrases(text)
                        guard let match = SubtitleAutoSync.match(reference:reference,candidate:cues) else { return nil }
                        return Evaluated(index:index,text:text,match:match)
                    } catch { return nil }
                }
            }
            var matches:[Evaluated] = []
            for await match in group { if let match { matches.append(match) } }
            // Candidate order breaks ties; completion/network order never does.
            var winner:Evaluated?
            for match in matches.sorted(by:{ $0.index < $1.index }) {
                if let current = winner, !match.match.outranks(current.match) { continue }
                winner = match
            }
            return winner
        }
        try ensureCurrent()
        guard let best else { return .noMatch }
        guard canApplyAutoSync else { return .busy }
        let (option,url,_) = candidates[best.index]
        let sameTrack = selectedSubtitle == "external" && externalSubtitleURL == url
        if sameTrack && subtitleDelay == best.match.delay && subtitleTimeScale == 1 {
            autoSyncBestSubtitle = option
            return .alreadyAligned
        }
        if captionCache.count >= 8, captionCache[url] == nil { captionCache.removeAll() }
        captionCache[url] = best.text
        captionFailures[url] = nil
        setAutoSyncChoice(key:"external",online:option,delay:best.match.delay,fps:nil,scale:nil)
        autoSyncUndo = (initial,autoSyncState)
        autoSyncBestSubtitle = option
        return .applied(best.match.delay)
    }

    func undoAutoSync() {
        guard canUndoAutoSync, let undo = autoSyncUndo else { return }
        autoSyncUndo = nil
        autoSyncBestSubtitle = nil
        let previous = undo.before
        setAutoSyncChoice(key:previous.selection.key,online:previous.online,delay:previous.delay,
                          fps:previous.fps,scale:previous.scale)
    }

    private func setAutoSyncChoice(key:String,online:OnlineSubtitle?,delay:Double,fps:Double?,scale:Double?) {
        interruptPreparationForTrackChange()
        automaticAppliedDelay = nil
        subtitleChoices.invalidate()
        subtitlePickTask?.cancel(); subtitlePickTask = nil
        subtitleWindowTask?.cancel(); subtitleWindowTask = nil
        directCaptionTask?.cancel(); directCaptionTask = nil; directCaptionAttempt = ""
        // Keep any already registered URLs for the exact-variant fast path.
        subtitleIssue = nil; subtitlePlaybackWarning = nil
        selectedSubtitle = key; selectedOnlineSubtitle = online
        subtitleDelay = delay; subtitleSourceFrameRate = fps; subtitleMeasuredScale = scale
        // Auto Sync is session-only so existing saved manual values are intact.
        // Existing LOAD logic first tries an exact receiver track switch, then
        // falls back to one ordinary load with the current playback intent.
        if hasLoaded { trackIntent.enqueue() }
        applyPendingTrackChange()
    }

    private func restoreSubtitleDelay(fallback:Double = 0) {
        var storage=subtitlePreferenceKey
        let track=selectedEmbeddedText ? selectedSubtitle:(selectedSubtitle=="embedded" ? extractedCaptionKey:"")
        if let key=storage,track.hasPrefix("vlc_"),UserDefaults.standard.object(forKey:key)==nil,
           UserDefaults.standard.object(forKey:key+".calibrationScale")==nil {
            // Legacy preferences may exist only under the raw VLC identity.
            storage=subtitleKey(selection:track,identity:track)
        }
        let saved = storage.flatMap{UserDefaults.standard.object(forKey:$0) as? NSNumber}?.doubleValue
        subtitleDelay = SubtitleWindow.normalized(saved ?? fallback)
        subtitleSourceFrameRate = storage
            .flatMap { UserDefaults.standard.object(forKey:$0+".fps") as? NSNumber }
            .flatMap { SubtitleFrameRate.canonical($0.doubleValue) }
        subtitleMeasuredScale = storage
            .flatMap { UserDefaults.standard.object(forKey:$0+".calibrationScale") as? NSNumber }
            .map(\.doubleValue)
            .flatMap { (0.8...1.25).contains($0) ? $0 : nil }
    }
    var subtitleVideoFrameRate:Double? { prepared?.video.flatMap { SubtitleFrameRate.canonical($0.frameRate) } }
    var subtitleSuggestedFrameRate:Double? {
        let entry = selectedOnlineSubtitle ?? sourceSubtitleOptions.first { OnlineSubtitle.safeURL($0.url) == externalSubtitleURL }
        return entry?.fpsMilli.flatMap { SubtitleFrameRate.canonical(Double($0)/1000) }
    }
    var subtitleTimeScale:Double {
        if selectedSubtitle == "none" { return 1 }
        if let subtitleMeasuredScale { return subtitleMeasuredScale }
        return selectedSubtitle == "external" ? SubtitleFrameRate.scale(source:subtitleSourceFrameRate,video:subtitleVideoFrameRate) : 1
    }
    func changeSubtitleFrameRate(_ rate:Double?,at playbackTime:Double?) {
        guard selectedSubtitle == "external", subtitleVideoFrameRate != nil else { return }
        let canonical = rate.flatMap(SubtitleFrameRate.canonical)
        guard subtitleSourceFrameRate != canonical || subtitleMeasuredScale != nil else { return }
        let oldScale = subtitleTimeScale
        let newScale = SubtitleFrameRate.scale(source:canonical,video:subtitleVideoFrameRate)
        var delay = subtitleDelay
        if let playbackTime {
            guard let aligned = SubtitleFrameRate.anchoredDelay(at:playbackTime,delay:delay,from:oldScale,to:newScale) else {
                subtitleIssue = "Non riesco a mantenere questo punto con gli FPS scelti. Prova più vicino all’inizio del video."
                return
            }
            delay = aligned
        }
        subtitleSourceFrameRate = canonical
        subtitleMeasuredScale = nil
        if let key = subtitlePreferenceKey {
            UserDefaults.standard.removeObject(forKey:key+".calibrationScale")
            if let canonical { UserDefaults.standard.set(canonical,forKey:key+".fps") }
            else { UserDefaults.standard.removeObject(forKey:key+".fps") }
        }
        applyChangedSubtitleTiming(delay)
    }
    func applySubtitleCalibration(_ result:SubtitleCalibration.Result) {
        guard selectedSubtitle != "none" else { return }
        subtitleMeasuredScale = result.scale
        if let key = subtitlePreferenceKey { UserDefaults.standard.set(result.scale,forKey:key+".calibrationScale") }
        applyChangedSubtitleTiming(SubtitleWindow.normalized(result.delay))
    }
    func resendSyncSubtitles() {
        if captionIsIndependent { retryIndependentCaptions(); return }
        guard selectedSubtitle != "none", let time = subtitleSyncPlaybackTime, subtitleRequest == nil else { return }
        subtitleWindowTask?.cancel(); subtitleWindowTask = nil; subtitleIssue = nil
        loadedSignature = nil
        startPlayback(requestedPosition:time,autoplay:playWhenReady)
    }
    struct SubtitleSyncSelection: Equatable {
        let source:UUID
        let choice:UUID
        let track:String
        let key:String
    }
    var subtitleSyncSelection: SubtitleSyncSelection {
        let track = selectedSubtitle == "embedded" && !extractedCaptionKey.isEmpty ? extractedCaptionKey : subtitleIdentity
        return SubtitleSyncSelection(source:sourceRequests.generation,choice:subtitleChoices.generation,track:track,key:selectedSubtitle)
    }
    var subtitleSyncPlaybackTime: Double? {
        guard connected, !rejoinStatus.pending, !backgroundServiceStopped, hasLoaded, !loading, !loadPending,
              !checkingStream, timeline.target == nil, timeline.queuedTarget == nil, !userSeeking,
              ownsCurrentMedia, let client, let state = client.mediaStatus?.playerState,
              state == .playing || state == .paused else { return nil }
        return receiverClock.capture(relative:client.approximateStreamPosition(),loaded:true,suspended:false)
    }
    func subtitleSyncPhrases(for selection:SubtitleSyncSelection) async throws -> [SubtitleCue]? {
        guard selection == subtitleSyncSelection else { throw CancellationError() }
        let text:String
        if selectedSubtitle == "external", let url = externalSubtitleURL {
            if let cached = captionCache[url] { text = cached }
            else { text = try await WebVTTTimeline.fetch(url) }
        } else if selectedSubtitle == "embedded" {
            if let extractedCaptionText { text = extractedCaptionText }
            else if let embeddedSubtitleURL { text = try await WebVTTTimeline.fetch(embeddedSubtitleURL) }
            else { throw SubtitleFetchError.format }
        } else if selectedEmbeddedText, let prepared,
                  let ordinal = prepared.subtitles.firstIndex(where:{$0.key == selectedSubtitle}) {
            if loadedSubtitle == selectedSubtitle, let stream=nativeEngine?.progressiveCaptions {
                let available=try stream.phrases()
                if !available.isEmpty {return available}
                throw SubtitleFetchError.format
            }
            // Opening the phrase sheet is not permission to bypass the
            // index budget or to launch a parallel linear extraction.
            guard hasLoaded,preparingTextID==nil,startupRetry==nil,subtitlePickTask==nil else{return nil}
            let track = prepared.subtitles[ordinal]
            if let embeddedCaptionTask { await embeddedCaptionTask.value }
            try Task.checkCancellation()
            guard selection == subtitleSyncSelection else { throw CancellationError() }
            guard preparingTextID==nil,startupRetry==nil,subtitlePickTask==nil else{return nil}
            let cacheKey = CaptionDocumentCache.key(input:prepared.directURL,track:track.key)
            if extractedCaptionKey == track.key, let extractedCaptionText { text = extractedCaptionText }
            else if let cached = completeCaptionCache.get(cacheKey) { text = cached }
            else {
                let catalog = try await CaptionExtractor.catalog(prepared.directURL)
                try Task.checkCancellation()
                guard selection==subtitleSyncSelection,preparingTextID==nil,startupRetry==nil,subtitlePickTask==nil else{return nil}
                let selected = try catalog.selected(ordinal:ordinal,vlcID:Int(track.key.dropFirst(4)),language:track.language,codec:track.codec)
                text = try await CaptionExtractor.fullDocument(input:prepared.directURL,track:selected)
                try Task.checkCancellation()
                guard selection == subtitleSyncSelection else { throw CancellationError() }
                completeCaptionCache.put(text,key:cacheKey)
            }
        } else {
            return nil
        }
        try Task.checkCancellation()
        guard selection == subtitleSyncSelection else { throw CancellationError() }
        let work = Task.detached(priority:.userInitiated) { try WebVTTTimeline.phrases(text) }
        let cues = try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
        guard !cues.isEmpty else { throw SubtitleFetchError.format }
        try Task.checkCancellation()
        guard selection == subtitleSyncSelection else { throw CancellationError() }
        return cues
    }
    func changeSubtitleDelay(_ value:Double) {
        let delay = SubtitleWindow.normalized(value)
        guard delay != subtitleDelay else { return }
        applyChangedSubtitleTiming(delay)
    }
    private func applyChangedSubtitleTiming(_ delay:Double) {
        subtitleSwitchFailed = false
        cancelAutomaticSubtitleTiming()
        automaticAppliedDelay = nil
        autoSyncBestSubtitle = nil; autoSyncUndo = nil
        subtitleWindowTask?.cancel(); subtitleWindowTask = nil
        if directCaptionTask != nil {
            directCaptionTask?.cancel(); directCaptionTask = nil; directCaptionAttempt = ""
            standardCaptions.cancelPreparation()
            if embeddedCaptionTask == nil { subtitleDownloadBusy = false }
        }
        if startupRetry==nil {subtitleIssue = nil}
        subtitleDelay = delay
        if let key = subtitlePreferenceKey {
            UserDefaults.standard.set(subtitleDelay,forKey:key)
            // A nudge can be the first write to the canonical embedded key.
            if selectedEmbeddedText || selectedSubtitle=="embedded",let subtitleMeasuredScale {
                UserDefaults.standard.set(subtitleMeasuredScale,forKey:key+".calibrationScale")
            }
        }
        PlaybackDiagnostics.record(.tracks,["kind":"subtitle_delay","seconds":PlaybackDiagnostics.number(subtitleDelay)])
        applySubtitleTiming()
    }
    private func applySubtitleTiming(rebuildWindow:Bool = false) {
        guard !awaitingQualityChoice,!subtitleSwitchFailed,!remotePreparing,!remoteCaptionError else { return }
        if captionIsIndependent{syncIndependentCaptions();return}
        if selectedEmbeddedText,embeddedCaptionTask == nil,extractedCaptionKey == selectedSubtitle,
           extractedCaptionText != nil,!trackChangePending {
            applyReadyEmbeddedCaption()
            return
        }
        if selectedEmbeddedText,nativeSelection?.subtitle==selectedSubtitle,loadedSubtitle==selectedSubtitle {
            guard hasLoaded,!loading,!checkingStream,ownsCurrentMedia,timeline.target==nil,timeline.queuedTarget==nil,
                  lastAppliedSubtitleDelay != subtitleDelay else{return}
            // Frames already sent to the receiver contain the old captions.
            // Rebuild at the current clock so the new delay applies immediately.
            if rebuildWindow { load(preservePosition:true) }
            else { scheduleSubtitleWindowUpdate() }
            return
        }
        if nativeEngine?.progressiveCaptions != nil,loadedSubtitle==selectedSubtitle {
            guard hasLoaded,!loading,!checkingStream,lastAppliedSubtitleDelay != subtitleDelay else{return}
            if rebuildWindow {
                capturePosition();startPlayback(requestedPosition:lastGoodPosition,autoplay:playWhenReady)
            } else {scheduleSubtitleWindowUpdate()}
            return
        }
        if selectedEmbeddedText{
            guard hasLoaded,!loading,!checkingStream,embeddedCaptionTask == nil,extractedCaptionKey == selectedSubtitle,extractedCaptionText != nil else{return}
            applyReadyEmbeddedCaption();return
        }
        guard selectedSubtitle != "none", connected, !rejoinStatus.pending, ownsCurrentMedia,
              hasLoaded, !loading, !checkingStream, trackApplyTask == nil,
              embeddedCaptionTask == nil, subtitleRequest == nil, timeline.target == nil, timeline.queuedTarget == nil else { return }
        if !localProcessing,["external","embedded"].contains(selectedSubtitle){
            if applyLoadedSubtitleTrack(){return}
            guard rebuildWindow else { scheduleSubtitleWindowUpdate(); return }
            if remoteConverted,let url=activeRemoteURL,canOfferRemote {
                prepareRemotePlayback(reusing:url)
                return
            }
            prepareDirectCaption()
            if directCaptionReady || prepared.map({mediaCORS[$0.directURL] == false}) == true{load(preservePosition:true)}
            return
        }
        if ["embedded","external"].contains(selectedSubtitle),nativeEngine?.acceptsLiveText==true,
           let id=activeTextID,LiveTextSlots.pool.contains(id),loadedSubtitle==selectedSubtitle {
            if lastAppliedSubtitleDelay==subtitleDelay && lastAppliedSubtitleScale==subtitleTimeScale {return}
            if applyLoadedSubtitleTrack(){return}
        }
        if let nativeSelection, nativeSelection.external != externalSubtitleURL || nativeSelection.captionIdentity != subtitleIdentity {
            if rebuildWindow { load(preservePosition:true) }
            else { scheduleSubtitleWindowUpdate() }
            return
        }
        if selectedSubtitle.hasPrefix("vlc_") {
            if nativeEngine?.requiresOverlayRestart == true,lastAppliedSubtitleDelay != subtitleDelay {
                if rebuildWindow { load(preservePosition:true) }
                else { scheduleSubtitleWindowUpdate() }
                return
            }
            nativeEngine?.setBurnedSubtitleDelay(subtitleDelay); lastAppliedSubtitleDelay = subtitleDelay; return
        }
        if applyLoadedSubtitleTrack() { return }
        if rebuildWindow {
            capturePosition(); startPlayback(requestedPosition:lastGoodPosition,autoplay:playWhenReady)
        } else {
            scheduleSubtitleWindowUpdate()
        }
    }
    private func scheduleSubtitleWindowUpdate() {
        guard subtitleWindowTask == nil else { return }
        let selection = subtitleSyncSelection
        subtitleWindowTask = Task {
            try? await Task.sleep(nanoseconds:350_000_000)
            guard !Task.isCancelled else { return }
            subtitleWindowTask = nil
            guard selection == subtitleSyncSelection else { return }
            applySubtitleTiming(rebuildWindow:true)
        }
    }
    var canStartWithoutFailedText:Bool {
        playbackIssue != nil && playbackIssue == subtitlePlaybackWarning && selectedSubtitle != "none" &&
        connected && prepared != nil && !hasLoaded && !loading && !loadPending && !checkingStream &&
        !remotePreparing && !episodeAudioSelectionPending && !busy && !rejoinStatus.pending && wantsPlayback
    }
    func startWithoutFailedText() {
        guard canStartWithoutFailedText else{return}
        playbackIssue=nil;subtitleIssue=nil
        disableSubtitlesAndResume(automatic:true)
        if selectedSubtitle=="none" {
            subtitlePlaybackWarning="Sottotitoli disattivati per questa visione. La preferenza è conservata."
        }
    }
    func disableSubtitlesAndResume(automatic:Bool = false) {
        cancelOpeningCaptions()
        cancelRemotePreparation()
        directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt="";standardCaptions.cancelPreparation()
        if automatic {
            subtitlePlaybackWarning = "La traccia nel file ha bloccato la riproduzione. Il video è ripartito senza sottotitoli; puoi scegliere un’altra traccia. La tua lingua preferita è conservata."
        } else {
            PlaybackPreferences.remember(audio:nil,subtitle:"none")
            subtitlePlaybackWarning = nil
        }
        subtitleChoices.invalidate(); embeddedCaptionTask?.cancel(); embeddedCaptionTask = nil
        trackApplyTask?.cancel(); trackApplyTask = nil
        selectedSubtitle = "none"; subtitleDelay = 0; subtitlePickTask?.cancel(); subtitlePickTask=nil; subtitleDownloadBusy = false
        trackIntent = .none
        streamCheckTask?.cancel(); streamRequests.invalidate(); checkingStream = false
        loadTimeout?.cancel(); loadPending = false; loading = false; subtitleRequest = nil; pendingSubtitle = nil; pendingSubtitleDelay = nil
        nativeEngine?.setReceiverPaused(false)
        startPlayback(requestedPosition:lastGoodPosition,autoplay:playWhenReady)
        message = "Riprendo il video senza la traccia di sottotitoli che non si è avviata."
        PlaybackDiagnostics.record(.recovery,["phase":"subtitle_disabled","position":PlaybackDiagnostics.number(lastGoodPosition)])
    }
    func togglePlayback() { Task { _ = await handleCommand("toggle") } }
    private var captionIsIndependent:Bool{
        guard independentCaptions.enabled else{return false}
        if ["none","external","embedded"].contains(selectedSubtitle){return true}
        let codec=prepared?.subtitles.first(where:{$0.key==selectedSubtitle})?.codec.lowercased() ?? ""
        return CaptionTrack.isTextCodec(codec)
    }
    private func syncIndependentCaptions(){
        guard captionIsIndependent,let prepared else{return}
        independentCaptions.synchronize(input:prepared.directURL,tracks:prepared.subtitles,selected:selectedSubtitle,extractedKey:extractedCaptionKey,
            external:externalSubtitleURL,externalText:externalSubtitleURL.flatMap{captionCache[$0]},source:sourceRequests.generation.uuidString,
            position:timeline.target ?? lastGoodPosition,duration:prepared.duration,delay:subtitleDelay,timeScale:subtitleTimeScale)
    }
    func retryIndependentCaptions(){
        if let failure=failedBufferedASS,let prepared,selectedSubtitle=="embedded",
           sourceRequests.accepts(failure.source),subtitleChoices.accepts(failure.choice),
           selectedASSKey(in:prepared,selection:selectedSubtitle)==failure.key,
           !loading,!checkingStream,!loadPending,connected {
            failedBufferedASS=nil
            load(preservePosition:true)
            return
        }
        // Settings and the dashboard share the same cost and identity gate.
        // A second tap before the first task starts must not escalate a retry.
        if selectedEmbeddedText {
            guard canRetryEmbeddedText else{return}
            if startupRetry != nil {retryEmbeddedText();return}
        }
        if subtitleSwitchFailed {
            subtitleSwitchFailed = false
            subtitleIssue = nil; subtitlePlaybackWarning = nil
            if !applyLoadedSubtitleTrack() { load(preservePosition:true) }
            return
        }
        if let url=externalSubtitleURL { captionFailures[url]=nil;captionCache[url]=nil }
        if remoteCaptionError && canOfferRemote {
            prepareRemotePlayback(reusing:remoteConverted ? activeRemoteURL:nil)
            return
        }
        if !hasLoaded && !loading && !checkingStream && ["external","embedded"].contains(selectedSubtitle) {
            directCaptionAttempt="";subtitleIssue=nil;subtitlePlaybackWarning=nil
            load(preservePosition:true);return
        }
        if independentCaptions.enabled{independentCaptions.retry()}
        else if selectedEmbeddedText{subtitleChoices.invalidate();attemptedEmbeddedCaptions.remove(selectedSubtitle);beginEmbeddedTextPreparation()}
        else if !localProcessing,["external","embedded"].contains(selectedSubtitle){directCaptionAttempt="";subtitleIssue=nil;subtitlePlaybackWarning=nil;prepareDirectCaption()}
        else if let selectedOnlineSubtitle{pickSubtitle(selectedOnlineSubtitle)}
    }
    var supportsOriginalSubtitleStyle:Bool{independentCaptions.enabled}
    var preservesOriginalSubtitleStyle:Bool{ReceiverConfiguration.preserveASS}
    func setOriginalSubtitleStyle(_ value:Bool){UserDefaults.standard.set(value,forKey:"cast.subtitle.originalASS");applySubtitleAppearance()}
    private func receiverAllowsCachedText(_ id:Int?)->Bool {
        guard let id,let status=client?.mediaStatus,status.mediaSessionID==loadedMediaSessionID,
              let ids=status.activeTrackIDs else{return true}
        return ids.contains(where:{$0.intValue==id})
    }
    /// Only edit registered receiver tracks. Do not pause the producer, replace
    /// its URL, issue LOAD or touch the timeline for a text caption toggle.
    private func applyLoadedSubtitleTrack(delayOverride:Double? = nil) -> Bool {
        let delay = delayOverride ?? subtitleDelay
        guard subtitleRequest == nil else { return false }
        if nativeEngine?.progressiveCaptions != nil {
            return hasLoaded && ownsCurrentMedia && loadedAudioKey==selectedAudio && loadedSubtitle==selectedSubtitle && lastAppliedSubtitleDelay==delay
        }
        if hasLoaded,ownsCurrentMedia,!localProcessing,!forceLocalPlayback,let client,let prepared,loadedSourceInput==prepared.directURL,loadedAudioKey==selectedAudio,remoteConverted || mediaCORS[prepared.directURL] != false || selectedSubtitle=="none"{
            let ids:[NSNumber]
            if selectedSubtitle=="none"{ids=[]}
            else if let fast=fastTextID(delay:delay) {ids=[NSNumber(value:fast)]}
            else{
                guard standardCaptions.identity==subtitleIdentity,standardCaptions.peer==castSession?.device.ipAddress,
                      loadedDirectCaptionIdentity==subtitleIdentity,
                      let kind=selectedSubtitle=="embedded" ? 2:selectedSubtitle=="external" ? 1:nil,
                      let id=standardCaptions.identifier(kind:kind,delay:delay,timeScale:subtitleTimeScale),
                      loadedDirectCaptionURLs[id] != nil,
                      loadedDirectCaptionURLs[id]==standardCaptions.urls[id] else{return false}
                ids=[NSNumber(value:id)]
            }
            if loadedSubtitle==selectedSubtitle && lastAppliedSubtitleDelay==delay && lastAppliedSubtitleScale==subtitleTimeScale && activeTextID==ids.first?.intValue,receiverAllowsCachedText(activeTextID){return true}
            pendingTextID=ids.first?.intValue
            let request=client.setActiveTrackIDs(ids);subtitleRequest=request;request.delegate=self
            pendingSubtitle=selectedSubtitle;pendingSubtitleDelay=delay
            pendingSubtitleScale=subtitleTimeScale
            PlaybackDiagnostics.record(.tracks,["phase":"direct_text_switch","subtitle":selectedSubtitle])
            return true
        }
        guard hasLoaded, ownsCurrentMedia, let client, let prepared,
              let selection = nativeSelection, selection.input == prepared.directURL,
              selection.audio == selectedAudio, selection.subtitle == "none",
              let engine = nativeEngine, engine.running else { return false }
        let ids:[NSNumber]
        if selectedSubtitle == "none" { ids = [] }
        else if selectedSubtitle=="external",engine.acceptsLiveText,
                selection.captionIdentity != subtitleIdentity,
                let url=externalSubtitleURL,let text=captionCache[url],
                let id=engine.liveTextID(key:"external:"+contentDigest(text),text:text,delay:delay,scale:subtitleTimeScale) {
            ids=[NSNumber(value:id)]
            PlaybackDiagnostics.record(.tracks,["phase":"external_live_switch","code":String(id)])
        }
        else if selectedSubtitle == "embedded",engine.acceptsLiveText,
                (selection.captionIdentity != subtitleIdentity || (activeTextID == nil && loadedSubtitle=="embedded")),
                let text=extractedCaptionText,!extractedCaptionKey.isEmpty,
                let id=engine.liveTextID(key:extractedCaptionKey,text:text,delay:delay,scale:subtitleTimeScale) {
            ids=[NSNumber(value:id)]
            PlaybackDiagnostics.record(.tracks,["phase":"embedded_live_switch","subtitle":extractedCaptionKey,"code":String(id)])
        }
        else {
            guard selection.captionIdentity == subtitleIdentity else { return false }
            let kind = selectedSubtitle == "embedded" ? 2 : selectedSubtitle == "external" ? 1 : nil
            guard let kind, let id = engine.captionID(kind:kind,delay:delay,timeScale:subtitleTimeScale) else { return false }
            ids = [NSNumber(value:id)]
        }
        // Auto Sync verifies an override before committing it to the UI.
        // Comparing against the old UI delay would silently skip this edit.
        if loadedSubtitle == selectedSubtitle && lastAppliedSubtitleDelay == delay &&
           lastAppliedSubtitleScale == subtitleTimeScale && activeTextID == ids.first?.intValue,receiverAllowsCachedText(activeTextID) { return true }
        pendingTextID=ids.first?.intValue
        let request = client.setActiveTrackIDs(ids)
        subtitleRequest = request; request.delegate = self
        pendingSubtitle = selectedSubtitle; pendingSubtitleDelay = delay
        pendingSubtitleScale = subtitleTimeScale
        message = "Aggiorno i sottotitoli sulla TV…"
        PlaybackDiagnostics.record(.tracks,["phase":"text_switch","subtitle":selectedSubtitle,"position":PlaybackDiagnostics.number(position)])
        return true
    }
    func selectSubtitle(_ key:String) {
        cancelOpeningCaptions()
        let selected = key == extractedCaptionKey && extractedCaptionText != nil ? "embedded" : key
        if selected == selectedSubtitle {
            if selected=="embedded",subtitleSwitchFailed,hasLoaded,ownsCurrentMedia,
               let engine=nativeEngine,engine.acceptsLiveText,subtitleRequest==nil,
               !loading,!checkingStream,!trackChangePending {
                if let id=activeTextID {engine.retireLiveText(id)}
                activeTextID=nil
                subtitleSwitchFailed=false
                if !applyLoadedSubtitleTrack(){load(preservePosition:true)}
                return
            }
            // A failed automatic selection can remain highlighted without a
            // registered receiver track. An explicit tap retries that choice.
            guard selectedEmbeddedText, nativeEngine?.acceptsLiveText==true,
                  hasLoaded,ownsCurrentMedia,embeddedCaptionTask==nil,
                  !subtitleDownloadBusy,subtitleRequest==nil else{return}
            attemptedEmbeddedCaptions.remove(key)
            tracksChanged(audio:false)
            return
        }
        selectedSubtitle = selected
        subtitlePlaybackWarning = nil
        attemptedEmbeddedCaptions.remove(key)
        tracksChanged(audio:false)
    }
    private static func distinctAudioChoices(_ tracks:[RDTrack])->[RDTrack] {
        let byKey=Dictionary(grouping:tracks,by: {$0.key})
        return tracks.filter {!$0.key.isEmpty && byKey[$0.key]?.count==1}
    }
    func selectableEpisodeAudio(in media:RDPreparedMedia)->[RDTrack] {
        guard let choice=episodeAudioChoice else{return media.audio}
        guard sourceRequests.accepts(choice.source),sourceRevision==choice.revision,
              prepared?.directURL==choice.input,media.directURL==choice.input else{return []}
        return Self.distinctAudioChoices(media.audio)
    }
    func selectAudio(_ key:String) {
        if let choice=episodeAudioChoice {
            guard let prepared,sourceRequests.accepts(choice.source),sourceRevision==choice.revision,
                  prepared.directURL==choice.input,
                  Self.distinctAudioChoices(prepared.audio).contains(where:{$0.key==key}) else{return}
            // This resolves a question about this file, not a global preference
            // or another automatic Play (including after a disconnect).
            episodeAudioChoice?.selected=true
            selectedAudio=key
            if selectedSubtitle=="none",PlaybackPreferences.subtitlesRequested(handoff:handoff?.subtitleLanguage) {
                episodeIssue="La prossima puntata non offre i sottotitoli preferiti. Scegli una traccia o continua da Stremio."
                message="Traccia audio scelta. Controlla i sottotitoli prima di riprodurre."
            } else {
                episodeIssue=nil
                message="Traccia audio scelta. Premi Riproduci sulla TV."
            }
            return
        }
        guard key != selectedAudio else { return }
        selectedAudio = key
        tracksChanged(audio:true)
    }
    func tracksChanged(audio:Bool) {
        if audio,loadedSubtitle=="none",let reason=retainedStartupIssue {reportStartupIssue(reason)}
        if !audio,startupIssue != nil {startupIssue=nil;subtitleIssue=nil}
        interruptPreparationForTrackChange()
        subtitleSwitchFailed = false
        PlaybackDiagnostics.record(.tracks,["kind":audio ? "audio" : "subtitle","audio":selectedAudio,"subtitle":selectedSubtitle,"position":PlaybackDiagnostics.number(position)])
        if !audio {
            cancelAutomaticSubtitleTiming()
            automaticAppliedDelay = nil
            autoSyncBestSubtitle = nil; autoSyncUndo = nil
            PlaybackDiagnostics.record(.tracks,["phase":"subtitle_route","subtitle":selectedSubtitle,"codec":prepared?.subtitles.first(where:{$0.key==selectedSubtitle})?.codec ?? "external","kind":selectedEmbeddedText ? "text":selectedSubtitle.hasPrefix("vlc_") ? "overlay":"separate"])
            if let url=externalSubtitleURL { captionFailures[url]=nil }
        }
        guard let prepared, !busy else { return }
        trackIntent.enqueue()
        if audio { PlaybackPreferences.remember(audio:prepared.audio.first(where:{$0.key == selectedAudio}),subtitle:nil) }
        else {
            subtitleChoices.invalidate(); subtitlePickTask?.cancel(); subtitlePickTask=nil; subtitleDownloadBusy = false
            directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt="";standardCaptions.cancelPreparation()
            embeddedCaptionTask?.cancel(); embeddedCaptionTask = nil
            restoreSubtitleDelay()
            let language = selectedSubtitle == "none" ? "none" : selectedSubtitle == "external" ? externalSubtitleLanguage : selectedSubtitle == "embedded" ? extractedCaptionLanguage : prepared.subtitles.first(where:{$0.key == selectedSubtitle})?.language
            PlaybackPreferences.remember(audio:nil,subtitle:language)
        }
        trackApplyTask?.cancel()
        trackApplyTask = Task {
            if !audio && nativeEngine?.acceptsLiveText == true && (selectedEmbeddedText || selectedSubtitle=="embedded") { await Task.yield() }
            else if !remoteConverted {try? await Task.sleep(nanoseconds:400_000_000)}
            else if audio {try? await Task.sleep(nanoseconds:120_000_000)}
            guard !Task.isCancelled else { return }
            trackApplyTask = nil
            applyPendingTrackChange()
        }
    }
    private func applyPendingTrackChange() {
        // A track selection during LOAD/seek is an intent, not a disposable
        // callback. Use the latest audio and subtitle together after the receiver
        // is ready; a subtitle tap must not erase an earlier queued audio change.
        guard trackChangePending, trackApplyTask == nil, subtitlePickTask == nil,
              connected, !rejoinStatus.pending, !busy, !episodeBusy, !remotePreparing,
              !loading, !loadPending, !checkingStream, subtitleRequest == nil,
              timeline.target == nil, timeline.queuedTarget == nil else { return }
        if !hasLoaded {
            guard trackIntent.canStart(wantsPlayback:wantsPlayback,retryingFailure:playbackIssue != nil) else { return }
            trackIntent = .none;load(preservePosition:true);return
        }
        guard ownsCurrentMedia else { return }
        // A queued track edit can wake after the iPhone locks. Keep the
        // receiver-fed video and the latest pending choice until foreground;
        // the next owned status will apply it without racing the lock.
        guard trackIntent.canApplyToLoadedDelivery(
            foreground:UIApplication.shared.applicationState == .active,
            mediaServedByPhone:localProcessing) else { return }
        trackIntent = .none
        if loadedAudioKey != selectedAudio {
            if remoteConverted && !canOfferRemote {
                playbackIssue="La traccia scelta richiede il file originale. Verifico la compatibilità con la TV."
            }
            load(preservePosition:true); return
        }
        if remoteConverted,canOfferRemote {
            load(preservePosition:true);return
        }
        if captionIsIndependent, nativeSelection?.subtitle == nil || nativeSelection?.subtitle == "none" {
            syncIndependentCaptions(); return
        }
        if !captionIsIndependent,selectedSubtitle=="external",localProcessing,
           let engine=nativeEngine,engine.acceptsLiveText,nativeSelection?.subtitle=="none",
           let url=externalSubtitleURL {
            if captionCache[url] == nil {
                let source=sourceRequests.generation,choice=subtitleChoices.generation
                subtitleDownloadBusy=true
                subtitlePickTask=Task {
                    let text=await readCaption(url)
                    guard !Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice) else{return}
                    subtitlePickTask=nil
                    subtitleDownloadBusy=false
                    if text != nil,selectedSubtitle=="external",externalSubtitleURL==url {
                        trackIntent.enqueue()
                    } else if text == nil {
                        subtitlePlaybackWarning="Non riesco a leggere il sottotitolo esterno. Il video continua."
                    }
                    applyPendingTrackChange()
                }
            } else if !applyLoadedSubtitleTrack() {
                subtitlePlaybackWarning="Cambio rapido non disponibile. Il video continua. Puoi reinviare i sottotitoli dai controlli di sincronizzazione."
            }
            return
        }
        if !captionIsIndependent, selectedEmbeddedText {
            if let media=prepared,nativeEngine?.acceptsLiveText==true,
               let choice=media.subtitles.first(where:{$0.key==selectedSubtitle}),CaptionTrack.isTextCodec(choice.codec) {
                let primed=media.subtitles.firstIndex(where:{$0.key==selectedSubtitle}).map {
                    CaptionDocumentCache.startupKey(input:media.directURL,downloadID:media.downloadID,ordinal:$0,track:media.subtitles[$0])
                }
                let scanned=primed.flatMap { completeCaptionCache.get(CaptionDocumentCache.scanKey($0)) }
                let cached=scanned != nil || (primed != warmDocument?.cache && primed != menuCaptionKey &&
                    completeCaptionCache.get(CaptionDocumentCache.key(input:media.directURL,track:selectedSubtitle)) != nil)
                let indexed = !cached && RemoteTextStartup.indexCandidate(media,key:selectedSubtitle)
                beginEmbeddedTextPreparation(indexOnly:indexed,manualFallback:indexed)
                return
            }
            if usesStreamingTextOverlay || prepared.map({progressiveCaptionTrack(in:$0) != nil}) == true {load(preservePosition:true)}
            else {beginEmbeddedTextPreparation()}
            return
        }
        load(preservePosition:true)
    }
    private func progressiveCaptionTrack(in media:RDPreparedMedia) -> (ordinal:Int,track:RDTrack)? {
        // If the movie can go straight to the TV, extract only its text.
        // Do not turn the phone into an HLS server just to display captions.
        let model=castSession?.device.modelName
        if !forceLocalPlayback,mediaCORS[media.directURL] != false,
           CastReceiverVideoProfile(modelName:model).supportsOriginal(media,audioKey:selectedAudio,modelName:model) {return nil}
        guard !progressiveCaptionFailed,!captionIsIndependent,selectedEmbeddedText,
              CastReceiverVideoProfile(modelName:castSession?.device.modelName).supportsProgressiveCaptions,
              abs(subtitleDelay)<=3,
              let video=media.video,
              CastReceiverVideoProfile(modelName:castSession?.device.modelName).canCopy(video),
              video.isH264 || video.isHEVC,
              let ordinal=media.subtitles.firstIndex(where:{$0.key==selectedSubtitle}) else{return nil}
        let track=media.subtitles[ordinal]
        guard ["subrip","ass"].contains(CaptionTrack.canonicalCodec(track.codec)) else{return nil}
        return (ordinal,track)
    }
    private var usesStreamingTextOverlay:Bool {
        guard conversionApproved,!captionIsIndependent, selectedEmbeddedText, !streamingOverlayFailures.contains(selectedSubtitle),
              let track=prepared?.subtitles.first(where:{$0.key==selectedSubtitle}),CaptionTrack.isTextCodec(track.codec) else {return false}
        return progressiveCaptionFailed || !CastReceiverVideoProfile(modelName:castSession?.device.modelName).supportsProgressiveCaptions
    }
    private func selectedASSKey(in media:RDPreparedMedia,selection:String)->String? {
        let key=selection=="embedded" ? extractedCaptionKey:selection
        guard key.hasPrefix("vlc_"),media.subtitles.contains(where:{$0.key==key && CaptionTrack.canonicalCodec($0.codec)=="ass"}) else{return nil}
        return key
    }
    private var selectedEmbeddedText:Bool{
        guard selectedSubtitle.hasPrefix("vlc_"),let track=prepared?.subtitles.first(where:{$0.key==selectedSubtitle}) else{return false}
        return CaptionTrack.isTextCodec(track.codec)
    }
    /// Old versions cached by URL and VLC id alone. On the first load neither
    /// that cache nor an unproven in-memory document may preempt verification.
    private func prepareInitialCaption(in media:RDPreparedMedia) {
        guard !captionIsIndependent,selectedEmbeddedText,embeddedCaptionTask==nil,
              let ordinal=media.subtitles.firstIndex(where:{$0.key==selectedSubtitle}) else{return}
        let track=media.subtitles[ordinal]
        if let proof=exactASSDocument,sourceRequests.accepts(proof.source),subtitleChoices.accepts(proof.choice),
           proof.key==track.key,extractedCaptionKey==track.key,extractedCaptionText != nil {
            // Keep the exact, completed document from a manual retry on this source and choice.
            return
        }
        if startupRetry != nil || startupText != nil {
            extractedCaptionText=nil;extractedCaptionKey="";return
        }
        // Consult the verified document before choosing a remote or burn-in
        // route. A seek must not discard a completed track or repeat demux.
        let startupKey=CaptionDocumentCache.startupKey(input:media.directURL,downloadID:media.downloadID,ordinal:ordinal,track:track)
        if RemoteTextStartup.indexCandidate(media,key:track.key),
           CastQualityPolicy.languageID(track.language) != nil,SubtitleAutoSync.usableLabel(track.label),
           let ready=(warmDocument?.cache == startupKey ? warmDocument?.text:nil) ?? completeCaptionCache.get(startupKey) {
            warmDocument=(startupKey,ready)
            extractedCaptionText=ready;extractedCaptionKey=track.key;extractedCaptionLanguage=track.language
            if CaptionTrack.canonicalCodec(track.codec)=="ass" {
                exactASSDocument=(sourceRequests.generation,subtitleChoices.generation,track.key)
            }
            PlaybackDiagnostics.record(.tracks,["phase":"caption_ready_before_route","subtitle":track.key])
            promoteReadyEmbeddedText()
            return
        }
        guard hasLoaded else { extractedCaptionText=nil;extractedCaptionKey="";return }
        let key=CaptionDocumentCache.key(input:media.directURL,track:track.key)
        guard let cached=completeCaptionCache.get(key) else{return}
        extractedCaptionText=cached;extractedCaptionKey=track.key;extractedCaptionLanguage=track.language
        promoteReadyEmbeddedText()
    }
    private func promoteReadyEmbeddedText(){
        guard selectedEmbeddedText,extractedCaptionKey==selectedSubtitle,extractedCaptionText != nil else{return}
        let previousDelay=subtitleDelay;selectedSubtitle="embedded";restoreSubtitleDelay(fallback:previousDelay)
        if let key=subtitlePreferenceKey {
            UserDefaults.standard.set(subtitleDelay,forKey:key)
            if let subtitleMeasuredScale {UserDefaults.standard.set(subtitleMeasuredScale,forKey:key+".calibrationScale")}
        }
    }
    private var directCaptionReady:Bool{
        guard standardCaptions.identity==subtitleIdentity,standardCaptions.peer==castSession?.device.ipAddress,
              let kind=selectedSubtitle=="embedded" ? 2:selectedSubtitle=="external" ? 1:nil else{return false}
        return standardCaptions.identifier(kind:kind,delay:subtitleDelay,timeScale:subtitleTimeScale) != nil
    }
    private func prepareDirectCaption(){
        if remoteConverted,canOfferRemote,let url=activeRemoteURL {
            prepareRemotePlayback(reusing:url);return
        }
        guard !captionIsIndependent,!directCaptionReady,let prepared,let peer=castSession?.device.ipAddress,
              let kind=selectedSubtitle=="embedded" ? 2:selectedSubtitle=="external" ? 1:nil else{return}
        let identity=subtitleIdentity,delay=subtitleDelay,timeScale=subtitleTimeScale
        let key=contentDigest(prepared.directURL.absoluteString)+identity+peer+String(delay)+"/"+String(timeScale)
        guard directCaptionAttempt != key else{return}
        directCaptionTask?.cancel();standardCaptions.cancelPreparation();directCaptionAttempt=key
        let source=sourceRequests.generation,choice=subtitleChoices.generation
        subtitleDownloadBusy=true;subtitlePreparation="Collego i sottotitoli alla TV…"
        directCaptionTask=Task{
            defer{if sourceRequests.accepts(source),subtitleChoices.accepts(choice),directCaptionAttempt==key{directCaptionTask=nil;subtitleDownloadBusy=false}}
            do{
                let allowed:Bool
                if let cached=mediaCORS[prepared.directURL]{allowed=cached}
                else{allowed=await StandardCaptionHost.supportsDirectMedia(prepared.directURL)}
                try validateSource(source);try Task.checkCancellation()
                guard subtitleChoices.accepts(choice),subtitleIdentity==identity,subtitleDelay==delay,subtitleTimeScale==timeScale else{throw CancellationError()}
                if mediaCORS.count>=8{mediaCORS.removeAll()};mediaCORS[prepared.directURL]=allowed
                if allowed{
                    let text:String
                    if kind==2,let extractedCaptionText{text=extractedCaptionText}
                    else if let url=kind==1 ? externalSubtitleURL:embeddedSubtitleURL,let loaded=await readCaption(url){text=loaded}
                    else{throw CaptionFailure.network}
                    try validateSource(source);try Task.checkCancellation()
                    guard subtitleChoices.accepts(choice),subtitleIdentity==identity,subtitleDelay==delay,subtitleTimeScale==timeScale else{throw CancellationError()}
                    try await standardCaptions.prepare(text:text,kind:kind,identity:identity,delay:delay,peer:peer,localIP:EmbeddedMediaEngine.localAddress(to:peer),timeScale:timeScale)
                    try validateSource(source);try Task.checkCancellation()
                    subtitleIssue=nil;subtitlePlaybackWarning=nil
                }
                PlaybackDiagnostics.record(.tracks,["phase":"caption_route","mode":allowed ? "direct":"media_proxy"])
                guard subtitleDelay == delay, subtitleTimeScale == timeScale else { return }
                if hasLoaded,!loading,!checkingStream,!loadPending,timeline.target==nil,timeline.queuedTarget==nil{load(preservePosition:true)}
            }catch{
                guard !Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice),directCaptionAttempt==key else{return}
                subtitleIssue="Non riesco a collegare questi sottotitoli. Il video continua; puoi riprovare."
                subtitlePlaybackWarning=subtitleIssue
                PlaybackDiagnostics.record(.tracks,["phase":"direct_caption_failed","code":(error as? CaptionFailure).map{String(describing:$0)} ?? "network"])
            }
        }
    }
    var canTrySeparateText:Bool {
        selectedEmbeddedText && startupRetry==nil && !captionIsIndependent && hasLoaded && ownsCurrentMedia &&
        !subtitleDownloadBusy && !checkingStream && !loading && !loadPending &&
        subtitleRequest == nil && !trackChangePending && embeddedCaptionTask == nil &&
        timeline.target == nil && timeline.queuedTarget == nil &&
        (nativeEngine?.progressiveCaptions != nil || nativeSelection?.subtitle == selectedSubtitle)
    }
    func trySeparateText() {
        guard canTrySeparateText else { return }
        subtitleChoices.invalidate()
        subtitleSwitchFailed = false
        subtitlePlaybackWarning = nil
        beginEmbeddedTextPreparation()
    }

    private var startupRetry:CaptionStartupIssue.Retry? {
        guard let issue=startupIssue,subtitleChoices.accepts(issue.choice),selectedSubtitle==issue.key else{return nil}
        return issue.reason.retry
    }
    var canRetryEmbeddedText:Bool {
        guard selectedEmbeddedText,subtitleIssue != nil,!subtitleDownloadBusy,embeddedCaptionTask==nil,startupRetry != .unavailable else{return false}
        guard startupRetry == .manualScan else{return true}
        return subtitleIssue==startupIssue?.reason.message && subtitlePlaybackWarning==subtitleIssue
    }
    var canRetryCaptionIssue:Bool {
        subtitleIssue != nil && !subtitleDownloadBusy && (!selectedEmbeddedText || canRetryEmbeddedText)
    }
    func retryEmbeddedText() {
        guard canRetryEmbeddedText else{return}
        let bounded=startupRetry == .bounded
        let scanGroup=startupRetry == .manualScan
        cancelStartupText()
        if startupRetry==nil,remoteCaptionError {retryIndependentCaptions();return}
        subtitleChoices.invalidate();embeddedCaptionTask?.cancel();embeddedCaptionTask=nil
        cachedCaptionCatalog=nil;attemptedEmbeddedCaptions.remove(selectedSubtitle)
        beginEmbeddedTextPreparation(indexOnly:bounded,scanGroup:scanGroup)
    }
    private func beginAutomaticTextPreparation(in media:RDPreparedMedia,firstLoad:Bool) {
        guard selectedEmbeddedText,startupRetry==nil,let track=media.subtitles.first(where:{$0.key==selectedSubtitle}) else{return}
        if firstLoad {
            attemptedEmbeddedCaptions.insert(track.key)
            guard CastQualityPolicy.languageID(track.language) != nil,SubtitleAutoSync.usableLabel(track.label) else {
                reportStartupIssue(.track);return
            }
            guard RemoteTextStartup.indexCandidate(media,key:track.key) else {
                reportStartupIssue(.format);replacementChoice=subtitleChoices.generation;return
            }
        }
        beginEmbeddedTextPreparation(indexOnly:firstLoad)
    }
    private func beginEmbeddedTextPreparation(indexOnly:Bool=false,manualFallback:Bool=false,scanGroup:Bool=false){
        guard selectedEmbeddedText else{return}
        embeddedCaptionTask?.cancel();attemptedEmbeddedCaptions.insert(selectedSubtitle)
        let source=sourceRequests.generation,choice=subtitleChoices.generation
        embeddedCaptionTask=Task{
            guard !Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice) else{return}
            await extractSelectedTextTrack(indexOnly:indexOnly,scanGroup:scanGroup)
            if manualFallback,!Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice),
               selectedEmbeddedText,extractedCaptionKey != selectedSubtitle,startupRetry == .manualScan,
               nativeEngine?.acceptsLiveText != true {
                startupIssue=nil
                await extractSelectedTextTrack(indexOnly:false)
            }
            guard !Task.isCancelled,sourceRequests.accepts(source),subtitleChoices.accepts(choice) else{return}
            embeddedCaptionTask=nil
            flushQueuedSeek()
            if selectedEmbeddedText,extractedCaptionKey != selectedSubtitle,subtitleIssue != nil {
                replacementChoice=choice
                tryExternalReplacement()
            }
            if hasLoaded,!loading,!loadPending,!checkingStream,extractedCaptionKey==selectedSubtitle,extractedCaptionText != nil{
                applyReadyEmbeddedCaption()
            }
        }
    }
    private func applyReadyEmbeddedCaption() {
        guard extractedCaptionText != nil, extractedCaptionKey==selectedSubtitle,
              hasLoaded,!loadPending,!checkingStream,ownsCurrentMedia,
              timeline.target == nil,timeline.queuedTarget == nil,subtitleRequest == nil else { return }
        promoteReadyEmbeddedText()
        if nativeEngine?.acceptsLiveText==true,applyLoadedSubtitleTrack(){return}
        load(preservePosition:true)
    }
    private func captionCatalog(for input:URL,sourceToken:UUID) async throws -> CaptionCatalog {
        if let cached=cachedCaptionCatalog,cached.0==input{return cached.1}
        let catalog=try await CaptionExtractor.catalog(input)
        try validateSource(sourceToken)
        cachedCaptionCatalog=(input,catalog)
        return catalog
    }
    private func extractSelectedTextTrack(indexOnly:Bool=false,scanGroup:Bool=false) async {
        guard let prepared,let ordinal=prepared.subtitles.firstIndex(where:{$0.key==selectedSubtitle}) else{return}
        let track=prepared.subtitles[ordinal],selected=selectedSubtitle,token=sourceRequests.generation,choice=subtitleChoices.generation
        subtitleDownloadBusy=true;subtitleIssue=nil
        defer{if subtitleChoices.accepts(choice){subtitleDownloadBusy=false}}
        do{
            try Task.checkCancellation()
            let text:String
            let startupKey=CaptionDocumentCache.startupKey(input:prepared.directURL,downloadID:prepared.downloadID,ordinal:ordinal,track:track)
            let cacheKey=indexOnly ? startupKey
                                   : CaptionDocumentCache.key(input:prepared.directURL,track:selected)
            if indexOnly,menuCaptionKey==cacheKey,let warming=menuCaptionTask {
                await warming.value
                try Task.checkCancellation()
                try validateSource(token)
                guard subtitleChoices.accepts(choice),selectedSubtitle==selected else{throw CancellationError()}
            }
            if let warm=warmDocument,warm.cache==startupKey {
                text=warm.text
                PlaybackDiagnostics.record(.tracks,["phase":"caption_memory_hit","subtitle":selected])
            }
            else if let cached=completeCaptionCache.get(startupKey) ??
                (indexOnly ? nil : (completeCaptionCache.get(CaptionDocumentCache.scanKey(startupKey)) ?? completeCaptionCache.get(cacheKey))){
                text=cached
                PlaybackDiagnostics.record(.tracks,["phase":"full_caption_cache","subtitle":selected])
            }
            else if indexOnly {
                if recentlyUnindexed(cacheKey) {throw CaptionFailure.document}
                subtitlePreparation="Cerco i sottotitoli nell’indice del file…"
                text=try await CaptionExtractor.indexedStartupDocument(input:prepared.directURL,ordinal:ordinal,track:track)
                try validateSource(token);try Task.checkCancellation()
                completeCaptionCache.put(text,key:cacheKey)
            }
            else{
                subtitlePreparation="Leggo i sottotitoli dal file. Il video può continuare…"
                PlaybackDiagnostics.record(.tracks,["phase":"full_caption_request","subtitle":selected,"codec":track.codec])
                let catalog=try await captionCatalog(for:prepared.directURL,sourceToken:token)
                let actual=try catalog.selected(ordinal:ordinal,vlcID:Int(selected.dropFirst(4)),language:track.language,codec:track.codec)
                let progress:(Double)->Void = { [weak self] elapsed in
                    guard let self,self.sourceRequests.accepts(token),self.subtitleChoices.accepts(choice) else{return}
                    let seconds=Int(elapsed)
                    self.subtitlePreparation=seconds<8 ? "Preparo la traccia selezionata…":"Leggo la traccia selezionata · \(seconds) s. Il video può continuare."
                }
                if scanGroup {
                    let group=catalog.scanGroup(selected:actual,choices:prepared.subtitles)
                    PlaybackDiagnostics.record(.tracks,["phase":"caption_scan","tracks":String(group.count)])
                    let documents=try await CaptionExtractor.fullDocuments(input:prepared.directURL,tracks:group,progress:progress)
                    try validateSource(token);try Task.checkCancellation()
                    guard subtitleChoices.accepts(choice),selectedSubtitle==selected else{throw CancellationError()}
                    guard let primary=documents[actual.index] else{throw CaptionFailure.document}
                    text=primary
                    for alternate in group.dropFirst() {
                        guard let document=documents[alternate.index] else{continue}
                        let item=prepared.subtitles[alternate.ordinal]
                        let key=CaptionDocumentCache.startupKey(input:prepared.directURL,downloadID:prepared.downloadID,
                                                               ordinal:alternate.ordinal,track:item)
                        completeCaptionCache.put(document,key:CaptionDocumentCache.scanKey(key))
                    }
                    PlaybackDiagnostics.record(.tracks,["phase":"caption_scan_ready","tracks":String(documents.count)])
                } else {
                    text=try await CaptionExtractor.fullDocument(input:prepared.directURL,track:actual,skipIndex:recentlyUnindexed(startupKey),progress:progress)
                }
                try validateSource(token);try Task.checkCancellation()
                if let verified=try? catalog.startupTrack(ordinal:ordinal,track:track),
                   CaptionWarmPolicy.reusable(origin:verified.sourceStartTime,sameTrack:verified==actual,bytes:text.utf8.count),
                   RemoteTextStartup.indexCandidate(prepared,key:selected) {
                    let startup=startupKey
                    completeCaptionCache.put(text,key:startup)
                    if subtitleChoices.accepts(choice),selectedSubtitle==selected {
                        warmDocument=(startup,text)
                        missingCoverage=nil
                    }
                } else {
                    completeCaptionCache.put(text,key:cacheKey)
                }
                PlaybackDiagnostics.record(.tracks,["phase":"full_caption_selected","tracks":"1"])

            }
            try validateSource(token)
            guard !Task.isCancelled,subtitleChoices.accepts(choice),selectedSubtitle==selected else{throw CancellationError()}
            if CaptionTrack.canonicalCodec(track.codec)=="ass" {
                guard !(try WebVTTTimeline.phrases(text)).isEmpty else{throw CaptionFailure.document}
                exactASSDocument=(token,choice,selected)
            }
            extractedCaptionText=text;extractedCaptionKey=selected;extractedCaptionLanguage=track.language
            subtitlePlaybackWarning=nil
            PlaybackDiagnostics.record(.tracks,["phase":"full_caption_ready","subtitle":selected,"codec":track.codec,"bytes":String(text.utf8.count)])
        }catch{
            guard !Task.isCancelled,sourceRequests.accepts(token),subtitleChoices.accepts(choice),selectedSubtitle==selected else{return}
            if indexOnly {
                if ["coverage","index","limit","deadline","idle_timeout","index_budget"].contains(IndexedCaptionExtraction.failureCode(error)) {
                    let key=CaptionDocumentCache.startupKey(input:prepared.directURL,downloadID:prepared.downloadID,ordinal:ordinal,track:track)
                    missingCoverage=(key,Date())
                }
                reportStartupIssue(CaptionStartupIssue(error as? CaptionFailure))
            }
            else {
                if scanGroup {
                    startupIssue=nil
                    subtitleIssue="Lettura delle tracce non riuscita. Riprova solo quella selezionata. Potrebbe essere necessario leggere di nuovo il file intero."
                } else {
                    subtitleIssue="Non riesco a preparare questa traccia testuale. Il video continua. Puoi riprovare o scegliere i sottotitoli da Stremio e OpenSubtitles."
                }
                subtitlePlaybackWarning=subtitleIssue
            }
            PlaybackDiagnostics.record(.tracks,["phase":indexOnly ? "caption_index_failed":"full_caption_failed","subtitle":selected,"kind":String(describing:type(of:error)),"code":(error as? CaptionFailure).map{String(describing:$0)} ?? IndexedCaptionExtraction.failureCode(error)])
        }
    }
    func applySubtitleAppearance() {
        if captionIsIndependent{syncIndependentCaptions();return}
        subtitleStylePending = true
        subtitleStyleWork?.cancel()
        subtitleStyleWork = Task {
            try? await Task.sleep(nanoseconds:400_000_000)
            guard !Task.isCancelled else{return}
            subtitleStyleWork = nil
            applyPendingSubtitleAppearance()
        }
    }
    private func applyPendingSubtitleAppearance() {
        guard subtitleStylePending,subtitleStyleWork==nil,ownsCurrentMedia,let client,hasLoaded,
              !loading,!loadPending,!checkingStream,subtitleRequest==nil,
              timeline.target==nil,timeline.queuedTarget==nil else{return}
        subtitleStylePending = false
        let appearance=SubtitleAppearance.load()
        if let nativeSelection,nativeSelection.subtitle==selectedSubtitle,usesStreamingTextOverlay {
            if nativeSelection.appearance != appearance { load(preservePosition:true) }
        } else {
            client.setTextTrackStyle(appearance.castStyle)
        }
    }
    private var handoffStart:TimeInterval?
    private var sourceStart:TimeInterval?
    private var jumpStart:(time:TimeInterval,target:Double,kind:String)?
    private func recordLatency(_ phase:String,start:TimeInterval,actual:Double,target:Double?=nil) {
        var fields=["phase":phase,"seconds":PlaybackDiagnostics.number(ProcessInfo.processInfo.systemUptime-start),
                    "position":PlaybackDiagnostics.number(actual),"local":String(localProcessing)]
        if let target { fields["target"]=PlaybackDiagnostics.number(target) }
        PlaybackDiagnostics.record(.cast,fields)
    }
    func seek(to value: Double,fromSlider:Bool=false) {
        userSeeking=false
        lockScreen.refreshNextUpdate()
        PlaybackDiagnostics.record(.seek,["target":PlaybackDiagnostics.number(value),"position":PlaybackDiagnostics.number(position)])
        guard !backgroundServiceStopped,hasLoaded || loadPending || loading || seekRebuildPending, value.isFinite else { return }
        if bufferedResume != nil {finishCommand(false,refresh:false,flush:false,restorePump:false)}
        if let handoff {StremioSync.shared.suspendWatchSampling(type:handoff.type,videoID:handoff.id)}
        let localSeek=seekRebuildPending || localProcessing || checkingStream
        let target = PlaybackSeekIntent.clamped(value,duration:duration,local:localSeek)
        timeline.queue(at:target); position = target; lastGoodPosition = target
        let now=ProcessInfo.processInfo.systemUptime
        jumpStart=(now,target,fromSlider ? "slider_ready":"jump_ready")
        seekIntent.submit(now:now,settle:fromSlider ? 0:0.20)
        seekDispatchTask?.cancel();seekDispatchTask=nil
        seekRebuildPending=localSeek
        if seekRebuildPending && (checkingStream || loading || loadPending) {
            // A newer destination owns the next LOAD immediately. Cancellation
            // may finish later; its generation cannot publish or roll back us.
            streamRequests.invalidate()
            streamCheckTask?.cancel();streamCheckTask=nil
            let obsolete=loadRequest;loadRequest=nil
            loadTimeout?.cancel();loadTimeout=nil
            checkingStream=false;loading=false;loadPending=false;loadAccepted=false
            timeline.cancelActive()
            obsolete?.cancel()
            PlaybackDiagnostics.record(.seek,["phase":"superseded","target":PlaybackDiagnostics.number(target)])
        }
        updateActivity(status:"Caricamento")
        flushQueuedSeek()
    }
    // A rebuild must be able to enter startPlayback before consuming the destination.
    private var seekTransportReady:Bool {
        guard !backgroundServiceStopped,!loading,!loadPending,!checkingStream,
              commandContinuation == nil,subtitleRequest == nil,!remotePreparing,
              hasLoaded || seekRebuildPending else{return false}
        if seekRebuildPending || localProcessing {
            return connected && !rejoinStatus.pending && client != nil && prepared != nil &&
                !episodeAudioSelectionPending && (embeddedCaptionTask == nil || selectedEmbeddedText)
        }
        return true
    }
    private func flushQueuedSeek() {
        guard !backgroundServiceStopped,seekIntent.pending,seekDispatchTask == nil,timeline.queuedTarget != nil,
              seekTransportReady else{return}
        let sourceToken = sourceRequests.generation
        let seekToken=seekIntent.generation
        seekDispatchTask = Task {
            if let delay=seekIntent.delay(for:seekToken,now:ProcessInfo.processInfo.systemUptime),delay>0 {
                do{try await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))}catch{return}
            }
            guard !Task.isCancelled,sourceRequests.accepts(sourceToken),seekIntent.accepts(seekToken) else{return}
            guard seekTransportReady,
                  let target = timeline.consumeQueued() else { seekDispatchTask = nil; return }
            seekIntent.dispatched(seekToken)
            timeline.begin(at:target)
            if seekRebuildPending || localProcessing {
                seekRebuildPending=false;seekDispatchTask=nil
                startPlayback(requestedPosition:target,autoplay:playWhenReady,explicitSeek:true)
                return
            }
            timeline.beginRemoteSeek(at:target)
            let streamToken=streamRequests.generation
            let sessionID=loadedMediaSessionID
            if remoteConverted,let id=loadedMediaSessionID, id>0 {
                progress.reset()
                remoteSeekWatch=(streamRequests.generation,seekToken,id)
            }
            var success = false
            let directFirst = !connected
            if directFirst && !localProcessing { success = await directCommand("seek:\(target)") }
            guard !Task.isCancelled,sourceRequests.accepts(sourceToken),seekIntent.accepts(seekToken) else{return}
            if !success && connected { success = await performActivityCommand("seek:\(target)") }
            guard !Task.isCancelled,sourceRequests.accepts(sourceToken),seekIntent.accepts(seekToken) else{return}
            // SDK ACK only acknowledges delivery. Probe before retrying, including
            // when the ACK itself was lost. Never retry a newer film or destination.
            if !directFirst && success {
                for delay in [0,500,1000,2000,3000] {
                    guard timeline.awaitingRemoteSeek else {break}
                    if delay>0 {
                        do {try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000)} catch {return}
                    }
                    guard !Task.isCancelled,sourceRequests.accepts(sourceToken),seekIntent.accepts(seekToken) else{return}
                    guard timeline.awaitingRemoteSeek,streamRequests.accepts(streamToken),
                          sessionID==loadedMediaSessionID,connected,ownsCurrentMedia else {break}
                    client?.requestStatus()
                }
            }
            if !directFirst && timeline.awaitingRemoteSeek && !localProcessing &&
                streamRequests.accepts(streamToken) && sessionID==loadedMediaSessionID &&
                !backgroundServiceStopped && !loadPending && !checkingStream && ownsCurrentMedia {
                PlaybackDiagnostics.record(.seek,["phase":"seek_retry","target":PlaybackDiagnostics.number(target)])
                _ = await directCommand("seek:\(target)")
            }
            guard !Task.isCancelled,sourceRequests.accepts(sourceToken),seekIntent.accepts(seekToken) else{return}
            if timeline.awaitingRemoteSeek,streamRequests.accepts(streamToken),sessionID==loadedMediaSessionID {
                remoteSeekWatch=nil;timeline.cancelActive();jumpStart=nil
                if let actual=lastConfirmedPosition {position=actual;lastGoodPosition=actual}
                message = "La TV non ha confermato lo spostamento. Puoi riprovare."
                PlaybackDiagnostics.record(.seek,["phase":"seek_unconfirmed","target":PlaybackDiagnostics.number(target)])
                updateActivity(status:playing ? "In riproduzione":"In pausa")
                client?.requestStatus()
            }
            seekDispatchTask = nil
            flushQueuedSeek()
        }
    }
    func stopPlayback() {
        clearUpcomingEpisode()
        let source = sourceRequests.generation
        if !hasLoaded,expectedContentID == nil,remotePreparing || trackIntent == .resumeStartup {
            endPlayback()
            return
        }
        Task {
            guard sourceRequests.accepts(source) else { return }
            let stopped = await handleCommand("stop")
            guard !stopped,sourceRequests.accepts(source) else { return }
            endPlayback()
        }
    }
    private func endPlayback() {
        independentCaptions.stop()
        if ownsCurrentMedia { client?.stop() }
        resetPlayback(); sourceResume = nil; hasLoaded = false; playing = false; message = "Riproduzione interrotta."
    }
    private func backgroundProcessingExpired() {
        guard localProcessing || checkingStream else { return }
        samplePlaybackEnergy()
        playbackEnergy.end()
        clearUpcomingEpisode()
        // User cancellation or system expiration must not spawn another job.
        backgroundServiceStopped=true
        savePlaybackPosition(phase:"background_expired")
        if let confirmed=lastConfirmedPosition {
            lastGoodPosition=confirmed;position=confirmed
            if episodeAudioChoice==nil,let positionKey {
                UserDefaults.standard.set(confirmed,forKey:positionKey);UserDefaults.standard.set(Date(),forKey:positionKey+".updated")
            }
        }
        controlRequests.invalidate();finishCommand(false)
        intentCorrectionRequest?.cancel();intentCorrectionRequest=nil;intentCorrection=nil;playbackIntent.reset()
        streamRequests.invalidate();loadedStreamGeneration=nil
        wantsPlayback=false;reconnectTask?.cancel();reconnectTask=nil;rejoinStatus.reset()
        streamCheckTask?.cancel();streamCheckTask=nil;checkingStream=false
        seekDispatchTask?.cancel();seekDispatchTask=nil
        seekIntent.cancel();seekRebuildPending=false
        loadTimeout?.cancel();loadPending=false;loading=false;loadRequest=nil
        if ownsCurrentMedia {_ = client?.pause()}
        independentCaptions.stop();stopCaptionDelivery();stopLocalProcessing()
        hasLoaded=false;playing=false;timeline.reset()
        lockScreen.clear(reason:"background_expired")
        playbackIssue="La trasmissione in background è stata interrotta da iOS o dai controlli di sistema. La posizione è conservata."
        message="Premi Riproduci per riprendere dal punto conservato."
    }
    private func stopLocalProcessing() {
        bufferedASSBinding=nil
        nativeEngine?.stop(); nativeEngine = nil; nativeEngineGeneration=nil; nativeSelection = nil
        localProcessing = false; CastActivityCommands.usesLocalStream = false
    }
    private func stopCaptionDelivery(){
        cancelMenuCaption()
        warmDocument=nil
        // A delayed RD response, picker download or debounce must not issue
        // another LOAD after Stop, completion or a handoff to other media.
        cancelRemotePreparation()
        trackApplyTask?.cancel(); trackApplyTask=nil; trackIntent = .none
        subtitleChoices.invalidate(); subtitlePickTask?.cancel(); subtitlePickTask=nil
        subtitleRequest=nil; pendingSubtitle=nil; pendingSubtitleDelay=nil
        cancelAutomaticSubtitleTiming()
        automaticSwitch = nil
        subtitleWindowTask?.cancel(); subtitleWindowTask = nil
        directCaptionTask?.cancel();directCaptionTask=nil;directCaptionAttempt=""
        embeddedCaptionTask?.cancel();embeddedCaptionTask=nil;attemptedEmbeddedCaptions.removeAll()
        remoteSlots.stop();remotePlan=nil;activeTextID=nil;pendingTextID=nil
        standardCaptions.stop();loadedDirectCaptionURLs=[:];loadedDirectCaptionIdentity=""
        subtitleDownloadBusy=false
    }
    @discardableResult private func recoverPlayback(allowVideoConversion:Bool = true, forceLocalOnDirectFailure:Bool = true,
                                                    transportOnly:Bool = false,rejectedHLSAnchor:PacketCopyResume? = nil) -> Bool {
        guard prepared != nil,wantsPlayback else { return false }
        let hlsFailure = !transportOnly && nativeEngine?.progressiveCaptions != nil
        let separateRetry = hlsFailure && CaptionHLSRetry.shouldRetry(failed:!progressiveCaptionFailed,
            sameSource:nativeSelection?.input == prepared?.directURL && nativeSelection?.captionIdentity == subtitleIdentity,
            embedded:selectedEmbeddedText,separate:captionIsIndependent,overlay:usesStreamingTextOverlay,
            extracting:embeddedCaptionTask != nil,
            available:extractedCaptionKey == selectedSubtitle && extractedCaptionText != nil)
        let alreadyPending=recovery.pending
        guard recovery.request(captionFallback:separateRetry) else {
            if recovery.reportExhaustion() {
                PlaybackDiagnostics.record(.recovery,["phase":"exhausted","attempt":String(recovery.attempts),
                    "mode":hlsFailure ? "hls":remoteConverted ? "remote":localProcessing ? "local":"direct"])
            }
            return false
        }
        if hlsFailure {
            progressiveCaptionFailed=true
            if separateRetry {
                cancelStartupText()
                startupIssue=nil
                let videoOnly = recovery.attempts == recovery.limit
                if !videoOnly {attemptedEmbeddedCaptions.remove(selectedSubtitle)}
                PlaybackDiagnostics.record(.tracks,["phase":"caption_hls_retry","subtitle":selectedSubtitle,
                                                     "mode":videoOnly ? "video_only":"separate"])
            }
        }
        if selectedEmbeddedText,nativeSelection?.subtitle==selectedSubtitle,let engine=nativeEngine {
            switch CaptionRouteRecovery.forInterruption(transportOnly:transportOnly,normalized:engine.usesNormalizedOverlayInput) {
            case .preserve: break
            case .trySeparateText:
                overlayNormalizedResult="receiver_error";streamingOverlayFailures.insert(selectedSubtitle)
            case .tryNormalized:
                overlayOriginalResult="receiver_error";normalizedOverlayTracks.insert(selectedSubtitle)
            }
        }
        if !alreadyPending,!separateRetry,allowVideoConversion,localProcessing,localFallbackLevel < 2 { localFallbackLevel += 1 }
        if !localProcessing && forceLocalOnDirectFailure {
            forceLocalPlayback=true
            if remoteConverted {
                activeRemoteURL=nil;remoteConverted=false
                if selectedSubtitle != "none" {
                    subtitlePlaybackWarning="La TV non ha avviato il video remoto. Provo il file originale con i sottotitoli selezionati."
                }
            }
        }
        PlaybackDiagnostics.record(.recovery,["phase":"queued","attempt":String(recovery.attempts),"position":PlaybackDiagnostics.number(lastConfirmedPosition ?? lastGoodPosition),"connected":String(connected)])
        if !connected { reconnectControls() }
        _ = resumePendingRecovery(rejectedHLSAnchor:alreadyPending || transportOnly ? nil : rejectedHLSAnchor)
        return true
    }
    @discardableResult private func resumePendingRecovery(rejectedHLSAnchor:PacketCopyResume? = nil) -> Bool {
        if let status=client?.mediaStatus,blocksAutomaticWorkForTerminal(status) {return false}
        guard !awaitingQualityChoice,wantsPlayback,prepared != nil,client != nil,!rejoinStatus.pending,
              recovery.begin(connected:connected,blocked:checkingStream || loading || loadPending || subtitleRequest != nil) else { return false }
        playbackEnergy.addRecovery()
        transportRetries=recovery.attempts
        PlaybackDiagnostics.record(.recovery,["phase":"restart","attempt":String(recovery.attempts),"kind":timeline.target == nil && timeline.queuedTarget == nil ? "confirmed":"requested"])
        loadPending = false; loading = false; loadTimeout?.cancel(); loadRequest = nil; hasLoaded = false
        lastGoodPosition = timeline.consumeQueued() ?? timeline.target ?? lastConfirmedPosition ?? lastGoodPosition
        progress.reset()
        message = "Ripristino il flusso sulla TV…"
        startPlayback(requestedPosition:lastGoodPosition,autoplay:playWhenReady,rejectedHLSAnchor:rejectedHLSAnchor,
                      videoOnlyRetry:recovery.attempts > recovery.limit)
        return true
    }
    func setVolume(_ value: Double) { castSession?.setDeviceVolume(Float(min(1,max(0,value)))) }
    func unmuteDevice() { castSession?.setDeviceMuted(false) }
    func openControls() { if connected { GCKCastContext.sharedInstance().presentDefaultExpandedMediaControls() } }
    private func requestFields(_ request:GCKRequest,phase:String) -> [String:String] {
        let kind=request == loadRequest ? "load":request == subtitleRequest ? "subtitle":request == commandRequest ? "command":request == intentCorrectionRequest ? "intent":"obsolete"
        return ["phase":phase,"kind":kind,"request":String(request.requestID),"action":request == commandRequest ? commandAction:kind,"generation":String(streamRequests.generation.uuidString.prefix(8))]
    }
    func requestDidComplete(_ request: GCKRequest) {
        PlaybackDiagnostics.record(.load,requestFields(request,phase:"ack"))
        if request == intentCorrectionRequest { intentCorrectionRequest=nil;intentCorrection=nil;return }
        if request == subtitleRequest {
            let automatic = finishAutomaticSwitch(request,failed:false)
            activeTextID=pendingTextID;pendingTextID=nil
            loadedSubtitle = pendingSubtitle
            if let delay = pendingSubtitleDelay { lastAppliedSubtitleDelay = delay; lastAppliedSubtitleScale = pendingSubtitleScale }
            subtitleRequest = nil; pendingSubtitle = nil; pendingSubtitleDelay = nil
            subtitleIssue = nil; message = "Richiesta sottotitoli accettata dalla TV."; flushQueuedSeek()
            verifyRemoteText()
            if trackChangePending { applyPendingTrackChange(); return }
            if automatic { return }
            if loadedSubtitle != selectedSubtitle, trackApplyTask == nil, embeddedCaptionTask == nil,
               !loading, !checkingStream, timeline.target == nil, timeline.queuedTarget == nil {
                load(preservePosition:true)
            } else { applySubtitleTiming() }
            return
        }
        if request == commandRequest {
            // Wait for this exact PLAY to be accepted and for two real clock samples.
            if var resume=bufferedResume {
                guard let client,bufferedResumeScope(client)==resume.scope,controlRequests.accepts(resume.control) else {
                    finishCommand(false,refresh:false);return
                }
                resume.accepted=true
                bufferedResume=resume
                if client.mediaStatus?.playerState == .playing,resume.witness.recentMovement(at:ProcessInfo.processInfo.systemUptime) {
                    finishCommand(true)
                }
            } else {finishCommand(true)}
            return
        }
        if request == loadRequest { standardCaptions.acknowledge();loadAccepted = true; message = "Attendo l’avvio sulla TV…"; loadRequest = nil }
    }
    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        var fields=requestFields(request,phase:"cast_request");fields["code"]=String(error.code)
        PlaybackDiagnostics.record(.error,fields)
        if request == intentCorrectionRequest { intentCorrectionRequest=nil;intentCorrection=nil;playbackIntent.reset();return }
        if request == subtitleRequest {
            failSubtitleSwitch(request); return
        }
        if request == commandRequest { finishCommand(false); return }
        if request == loadRequest {
            if rejoinStatus.pending { loadRequest = nil; return }
            if !GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession() {
                loadRequest = nil; castConnectionLost(); return
            }
            let rejectedAnchor=error.code==30 ? reuseRejectedHLSAnchor():nil
            clearLoadRequest()
            if nativeEngine?.progressiveCaptions != nil,
               recoverPlayback(allowVideoConversion:false,rejectedHLSAnchor:rejectedAnchor){return}
            if advanceAutoplaySource() || recoverPlayback(allowVideoConversion:false) { return }
            message = "Errore Cast \(error.code): il formato non è stato riprodotto dopo l’adattamento automatico."
            playbackIssue = message; updateActivity(status:"Apri l’app per riprovare")
        }
    }
    func request(_ request: GCKRequest, didAbortWith abortReason: GCKRequestAbortReason) {
        var fields=requestFields(request,phase:"cast_abort");fields["code"]=String(abortReason.rawValue)
        PlaybackDiagnostics.record(.command,fields)
        if request == intentCorrectionRequest { intentCorrectionRequest=nil;intentCorrection=nil;playbackIntent.reset();return }
        if request == subtitleRequest {
            failSubtitleSwitch(request); return
        }
        if request == commandRequest { finishCommand(false); return }
        if request == loadRequest {
            if rejoinStatus.pending { loadRequest = nil; return }
            if !GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession() {
                loadRequest = nil; castConnectionLost(); return
            }
            clearLoadRequest()
            message = "Impossibile verificare l’avvio. Riprova: la posizione è conservata."
            updateActivity(status: "Apri l’app per riprovare")
        }
    }
    func refreshSystemControls() {
        lockScreen.refreshNextUpdate()
        updateActivity(status:playing ? "In riproduzione":"In pausa")
    }
    private func systemCommand(_ command:String) async -> Bool {
        let lease=CastBackgroundLease(name:"TV control")
        defer {lease.end()}
        if !wantsPlayback && !hasLoaded {
            guard !busy,!loading,CastDirectControl.hasSavedSession else {return false}
            return await CastDirectControl.perform(command)
        }
        // The TV may have been paused from its own remote while iOS slept.
        // Query the live receiver state. Never retry a toggle blindly.
        if command=="toggle",hasLoaded,!loading,!checkingStream,!loadPending,
           UIApplication.shared.applicationState != .active,CastDirectControl.hasSavedSession {
            controlRequests.invalidate();playbackIntent.reset()
            intentCorrectionRequest?.cancel();intentCorrectionRequest=nil;intentCorrection=nil
            lockScreen.refreshNextUpdate()
            let success=await directCommand("toggle")
            if !success {client?.requestStatus()}
            return success
        }
        return await handleCommand(command)
    }

    private func handleCommand(_ command:String) async -> Bool {
        lockScreen.refreshNextUpdate()
        PlaybackDiagnostics.record(.command,["kind":command,"connected":String(connected),"local":String(localProcessing),"position":PlaybackDiagnostics.number(position)])
        if backgroundServiceStopped {
            if command == "play" || command == "toggle" {playWhenReady=true;load(preservePosition:true);return true}
            if command == "stop" {endPlayback();return true}
            return command == "pause"
        }
        if let target = CastWire.seekTarget(command,current:timeline.queuedTarget ?? lastGoodPosition,duration:duration,step:PlaybackPreferences.seekStep()) {
            seek(to:target,fromSlider:command.hasPrefix("seek:")); return true
        }
        var action = command
        if ["play","pause","toggle"].contains(command) {
            let wantsPlay=command == "toggle" ? !playWhenReady : command == "play"
            if wantsPlay,bufferedResume != nil {return false}
            intentCorrectionRequest?.cancel();intentCorrectionRequest=nil;intentCorrection=nil
            playWhenReady=wantsPlay
            playbackIntent.request(playWhenReady); controlRequests.invalidate()
            action = playWhenReady ? "play" : "pause"
            if !wantsPlay,bufferedResume != nil {finishCommand(false,refresh:false,flush:false,newPause:true)}
        }
        if loading || loadPending || checkingStream {
            switch command {
            case "play","pause","toggle": return true
            case "stop": endPlayback(); return true
            default: return false
            }
        }
        let sourceToken = sourceRequests.generation
        let controlToken = controlRequests.generation
        let isTransport = action == "play" || action == "pause"
        let canUseDirect = !localProcessing || ["toggle","play","pause","stop"].contains(command)
        if action=="play",UIApplication.shared.applicationState == .active,let client,
           let state=client.mediaStatus?.playerState,state == .paused || state == .buffering,
           let scope=bufferedResumeScope(client) {
            // A dispatched scoped PLAY is never retried over the direct socket.
            return await performActivityCommand(action,localResume:scope)
        }
        if canUseDirect && (UIApplication.shared.applicationState != .active || !connected) {
            if await directCommand(action) { return true }
        }
        guard sourceRequests.accepts(sourceToken), !isTransport || controlRequests.accepts(controlToken) else { return false }
        if await performActivityCommand(action) { return true }
        // Never replay an obsolete pause/play over the direct socket after
        // a newer button press or a delayed SDK timeout.
        guard sourceRequests.accepts(sourceToken), !isTransport || controlRequests.accepts(controlToken) else { return false }
        return canUseDirect ? await directCommand(action) : false
    }
    private func directCommand(_ command:String) async -> Bool {
        let sourceToken = sourceRequests.generation
        let streamToken=streamRequests.generation
        let controlToken = controlRequests.generation
        let seekToken=seekIntent.generation
        let isSeek=command.hasPrefix("seek:")
        let success = await CastDirectControl.perform(command,offset:streamOffset,originalDuration:localProcessing ? duration : nil) { [weak self] position,duration,playing in
            guard let self,self.sourceRequests.accepts(sourceToken),self.streamRequests.accepts(streamToken),
                  !self.backgroundServiceStopped,self.hasLoaded,!self.checkingStream,!self.loadPending else{return}
            guard self.seekIntent.accepts(seekToken) else {return}
            let accepted = isSeek
                ? self.timeline.observeRemoteSeek(reported:position,ready:true,fresh:true)
                : self.timeline.observe(position,ready:true)
            if accepted && self.timeline.queuedTarget == nil {
                self.position=position; self.lastGoodPosition=position; self.lastConfirmedPosition=position
            }
            if duration > 0 { self.duration = duration }
            if self.controlRequests.accepts(controlToken), self.playbackIntent.accepts(playing) {
                self.playing = playing; self.playWhenReady = playing
                self.nativeEngine?.setReceiverPaused(!playing)
            }
            self.updateActivity(status:playing ? "In riproduzione" : "In pausa",fromDirectControl:true)
        }
        guard sourceRequests.accepts(sourceToken),streamRequests.accepts(streamToken) else { return false }
        if success && command == "stop" {
            if let positionKey,let saved=UserDefaults.standard.object(forKey:positionKey) as? NSNumber {
                lastGoodPosition=saved.doubleValue;lastConfirmedPosition=lastGoodPosition
            }
            hasLoaded=false;playing=false;resetPlayback();message="Riproduzione interrotta."
        }
        return success
    }
    private func bufferedResumeScope(_ client:GCKRemoteMediaClient)->BufferedResumeScope? {
        guard connected,!rejoinStatus.pending,!backgroundServiceStopped,hasLoaded,!loadPending,!checkingStream,
              GCKCastContext.sharedInstance().sessionManager.hasConnectedCastSession(),
              localProcessing,let session=castSession,client===self.client,ownsCurrentMedia,
              let engine=nativeEngine,engine.running,!engine.failed,engine.diagnosticMode == .copy,
              engine.progressiveCaptions == nil,let stream=nativeEngineGeneration,
              loadedStreamGeneration==stream,streamRequests.accepts(stream),let id=loadedMediaSessionID,id>0,
              client.mediaStatus?.mediaSessionID==id else{return nil}
        return .init(session:ObjectIdentifier(session),client:ObjectIdentifier(client),engine:ObjectIdentifier(engine),
                     source:sourceRequests.generation,stream:stream,mediaID:id)
    }
    private func performActivityCommand(_ command: String,localResume:BufferedResumeScope?=nil) async -> Bool {
        let sourceToken = sourceRequests.generation
        let controlToken=controlRequests.generation
        let transport = command == "play" || command == "pause" || command == "toggle"
        if client == nil || !connected { reconnectControls(immediate:true) }
        for _ in 0..<20 {
            guard !Task.isCancelled,sourceRequests.accepts(sourceToken),
                  !transport || controlRequests.accepts(controlToken) else{return false}
            if client != nil { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !Task.isCancelled,sourceRequests.accepts(sourceToken),
              !transport || controlRequests.accepts(controlToken) else { return false }
        if command == "stop" {
            guard connected,ownsCurrentMedia,client != nil else {return false}
            endPlayback();return true
        }
        guard !loadPending, !checkingStream, commandContinuation == nil else { return false }
        guard let client, ownsCurrentMedia else {
            if !connected { message = "Ricollego i controlli alla TV…" }
            return false
        }
        let request: GCKRequest
        switch command {
        case "play":
            if let localResume {
                guard UIApplication.shared.applicationState == .active,
                      bufferedResumeScope(client)==localResume,playWhenReady,
                      let status=client.mediaStatus,status.playerState == .paused || status.playerState == .buffering,
                      status.streamPosition.isFinite,status.streamPosition>=0,
                      let engine=nativeEngine else{return false}
                bufferedResume=(localResume,controlToken,false,BufferedResumeWitness(start:status.streamPosition,now:ProcessInfo.processInfo.systemUptime))
                // The receiver cannot transition from BUFFERING until we give it bytes.
                // This opens only the producer of the already-dispatched delivery.
                engine.setReceiverPaused(false)
            }
            request = client.play()
        case "pause": request = client.pause()
        case "stop": endPlayback(); return true
        case "toggle": request = playWhenReady ? client.play() : client.pause()
        case let value where value == "back" || value == "forward" || value.hasPrefix("seek:"):
            let current = timeline.target ?? lastGoodPosition
            guard current.isFinite, current >= 0 else { return false }
            guard var target = CastWire.seekTarget(command,current:current,duration:duration,step:PlaybackPreferences.seekStep()) else { return false }
            if localProcessing {timeline.begin(at:target)} else {timeline.beginRemoteSeek(at:target)}
            position = target; lastGoodPosition = target
            updateActivity(status:"Caricamento")
            if localProcessing {
                if duration > 0 { target = min(target,max(0,duration-1)) }
                startPlayback(requestedPosition:target,autoplay:playWhenReady)
                await streamCheckTask?.value
                guard sourceRequests.accepts(sourceToken) else { return false }
                return loadPending || (ownsCurrentMedia && abs(position-target) < 2)
            }
            let opts = GCKMediaSeekOptions()
            opts.interval = max(0, duration > 0 ? min(target, duration) : target)
            request = client.seek(with: opts)
        default: return false
        }
        return await withCheckedContinuation { continuation in
            commandAction=command;commandGeneration=controlRequests.generation
            commandContinuation = continuation; commandRequest = request; request.delegate = self
            PlaybackDiagnostics.record(.command,requestFields(request,phase:"send"))
            if let localResume {
                bufferedResumeProbe=Task { [weak self] in
                    for _ in 0..<2 {
                        do {try await Task.sleep(nanoseconds:750_000_000)} catch {return}
                        guard !Task.isCancelled,let self,self.bufferedResume?.scope==localResume,
                              self.controlRequests.accepts(controlToken),self.bufferedResumeScope(client)==localResume else{return}
                        client.requestStatus()
                    }
                }
            }
            commandTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: localResume == nil ? 8_000_000_000 : 5_000_000_000)
                guard !Task.isCancelled else { return }
                self?.finishCommand(false)
            }
        }
    }
    private func finishCommand(_ success: Bool,refresh:Bool=true,flush:Bool=true,restorePump:Bool=true,newPause:Bool=false) {
        guard let continuation = commandContinuation else { return }
        let resume=bufferedResume
        bufferedResume=nil
        bufferedResumeProbe?.cancel();bufferedResumeProbe=nil
        if let resume,!success,restorePump,let client,bufferedResumeScope(client)==resume.scope,
           newPause || controlRequests.accepts(resume.control),
           let state=client.mediaStatus?.playerState {
            if newPause || state == .paused || state == .buffering {
                nativeEngine?.setReceiverPaused(true)
                if !newPause {playWhenReady=false}
            }
            if !newPause {message="Ripresa non confermata dalla TV. La posizione è conservata."}
        }
        if !success,let generation=commandGeneration,controlRequests.accepts(generation) { playbackIntent.reset();intentCorrection=nil }
        commandGeneration=nil;commandAction="none"
        commandContinuation = nil; commandRequest = nil
        commandTimeout?.cancel(); commandTimeout = nil
        continuation.resume(returning: success)
        if success && refresh { updateStatus() }
        if flush {flushQueuedSeek()}
    }
    private func resetPlayback(preserveAutoplay:Bool=false) {
        cancelOpeningCaptions()
        jumpStart=nil;sourceStart=nil
        fastTextDisabled=false;triedPreferredRemote=false
        conversionApproved=false;awaitingQualityChoice=false;remoteConverted=false;activeRemoteURL=nil;remoteCaptionError=false
        samplePlaybackEnergy()
        playbackEnergy.end()
        clearUpcomingEpisode()
        backgroundServiceStopped=false
        syncStremioProgress(force:true)
        if !preserveAutoplay{episodeAutoplay=nil}
        work?.cancel();work=nil;busy=false
        episodeRequest=UUID();episodeBusy=false
        userSeeking=false
        sourceRevision = UUID()
        stopCaptionDelivery()
        independentCaptions.clearSource();loadedAudioKey="";loadedSourceInput=nil
        processingDetail = "Automatico"
        sourceRequests.invalidate(); streamRequests.invalidate(); controlRequests.invalidate(); playbackIntent.reset()
        recovery.reset();progress.reset();confirmedChoice=nil;intentCorrection=nil
        transferCheckpoint=nil
        intentCorrectionRequest?.cancel();intentCorrectionRequest=nil
        wantsPlayback = false; reconnectTask?.cancel(); reconnectTask = nil; rejoinStatus.reset()
        lockScreen.clear()
        seekDispatchTask?.cancel(); seekDispatchTask = nil
        seekIntent.cancel();seekRebuildPending=false
        streamCheckTask?.cancel(); streamCheckTask = nil; checkingStream = false; playbackIssue = nil
        subtitleStyleWork?.cancel();subtitleStyleWork=nil;subtitleStylePending=false
        directCaptureTask?.cancel(); directCaptureKey = nil; CastDirectControl.clear()
        capturePosition()
        stopLocalProcessing(); forceLocalPlayback = false; localFallbackLevel = 0; progressiveCaptionFailed=false;streamingOverlayFailures.removeAll()
        normalizedOverlayTracks.removeAll();overlayOriginalResult=nil;overlayNormalizedResult=nil
        captionCache.removeAll(); captionFailures.removeAll()
        if episodeAudioChoice==nil,let positionKey,
           let saved=timeline.checkpoint(lastGood:lastGoodPosition,confirmed:lastConfirmedPosition),saved>0 {
            UserDefaults.standard.set(saved,forKey:positionKey)
        }
        episodeAudioChoice=nil
        lastConfirmedPosition=nil;remoteSeekWatch=nil
        positionKey = nil; lastPersistedPosition = nil; lastPositionSave = .distantPast
        finishCommand(false)
        loadTimeout?.cancel(); loadPending = false; loading = false; loadAccepted = false; loadRequest = nil; bufferingSince = nil; clearBufferingConnectionNotice()
        expectedContentID = nil; loadedSignature = nil; loadedSubtitle = nil; loadedStreamGeneration = nil;loadedMediaSessionID=nil
        receiverClock.load(offset:0)
        subtitleRequest = nil; pendingSubtitle = nil
        UserDefaults.standard.removeObject(forKey: "cast.session.content")
        UserDefaults.standard.removeObject(forKey: "cast.session.positionKey")
        UserDefaults.standard.removeObject(forKey: "cast.session.duration")
        lastGoodPosition = 0; position = 0; duration = 0
        timeline.reset(); playWhenReady = true; playing = false; transportRetries = 0
        updateStatusTimer()
    }
    private func updateActivity(status: String,fromDirectControl:Bool=false) {
        if wantsPlayback && (hasLoaded || loadPending || localProcessing) {
            let waiting=loading || timeline.target != nil || timeline.queuedTarget != nil ||
                (!fromDirectControl && (bufferingSince != nil || rejoinStatus.pending || !connected))
            lockScreen.update(title:displayTitle,device:deviceName,position:lastGoodPosition,duration:duration,playing:playing,loading:waiting,local:localProcessing)
        }
    }
}







