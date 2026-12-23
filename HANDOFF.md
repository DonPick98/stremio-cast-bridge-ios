## Classic 1.0.0 RC 1 (127) · test/classic-1-0-rc · base 126 0806f51

CB-005/006/007/010/023 · IMPLEMENTATO_DA_VERIFICARE. Avvio concorrente Stremio e OpenSubtitles. Lingua, episodio, FPS e battute rispetto alla durata e alla ripresa. Scelta manuale e Off prioritari. Fallback interno quando consentito.
CB-004/019 · Tentativo automatico RD con budget condiviso di 6 s per selezione e sonde, richiesta manuale invariata. CB-009/025/027 · Conferma differita e posizione conservata se il salto è pendente. CB-016 · Rilascio asincrono delle risorse e isolamento delegate. CB-035 · Probabile anomalia della singola sorgente secondo il proprietario, da riaprire se riproducibile su altri file. Conservare il test audio.
Verificare il pacchetto in Actions e su iPhone con Chromecast 3 e Google TV. Avvio, lingua, salti, blocco e riconnessione su due ore, senza perdita di sincronia o cambi di lingua. Canale Classic, nessuna pubblicazione automatica su questo ramo.

## Classic 0.8.26 (126) · test/classic-126 · CB-035 / CB-004 / CB-027

Base 125 a9528c3. IMPLEMENTATO_DA_VERIFICARE per la conferma del salto remoto. Il tempo stimato non conferma più un SEEK. Richieste di stato limitate, secondo percorso su sessione attiva e ripristino dell'ultimo punto confermato in caso di mancata risposta. La causa audio di CB-035 resta IN_ANALISI. CB-005 controllo locale su indice e tracce multiple. Su iPhone controllare salto a 600 s, ritorno a 90 s, pausa, salti rapidi, sottotitoli e ripresa a schermo bloccato. Confrontare voce e fotogramma e verificare seek_retry e seek_unconfirmed. Nessuna pubblicazione sul canale stabile.

## Classic 0.8.26 (125) · candidata per aggiornamento dalla 124

Avvio rapido, salti, controlli multimediali e sostituzione dei sottotitoli integrati. Collaudo fisico ancora da effettuare.

## Classic 124 · cd083f4 · modifiche locali da verificare

CB-005 / CB-006 / CB-019. Prova del 20 dicembre, 17:37–17:38 UTC. Limite indice, doppio errore FFmpeg -5 e stallo dopo nuovo LOAD per una traccia esterna. Il codice locale riusa gli URL WebVTT riservati in Copy e cerca una sostituzione nella lingua della traccia integrata dopo un errore. Prima Stremio, poi OpenSubtitles tramite add-on. Verificare su Google TV caption_replacement, external_live_switch e local_caption_get nella stessa sessione, senza nuovo LOAD. Controllare testo a schermo, sincronia, errore di rete, cambio manuale, traccia spenta e cambio episodio durante la ricerca. Controlli locali sulle espressioni regolari e sulla sintassi. Eseguire SubtitleCatalogTests.swift e compilare su macOS. Nessuna pubblicazione o aggiornamento del registro remoto.

## Classic 0.8.26 (124) · candidata per aggiornamento dalla 123 · CB-005 / CB-019 / CB-028

HLS progressivo HEVC su Google TV, codec dal master FFmpeg, segmentazione sui fotogrammi chiave, controllo degli errori di lettura e nuova chiave cache. Prove desktop ClassicHEVCStartup, EmbeddedCaptionBatch, IndexedCaptionTests e campione in tempo reale senza indice superate. Verificare su iOS il master privato, la disponibilità dei log di FFmpegKit, la ripresa a 29:35, le battute a cavallo dei segmenti e il ritorno a Copy. Registro remoto da aggiornare.

## fix/embedded-caption-batch · base Classic 123 (6321802) · patch locale

CB-005 / CB-028 / CB-019 · IMPLEMENTATO_DA_VERIFICARE · Da riportare nella issue #1.
20 dicembre, 16:56:10 UTC. HLS rifiutato, Copy avanza, testo non attivo dopo errore indice alle 16:56:24.
Preferire Copy su Google TV con HEVC copiabile e testo integrato quando serve adattare il file. Verificare hevc_text_copy, caption_index_failed e il codice specifico, poi Riprova sottotitoli dal file, caption_scan_ready e cambio traccia senza nuovo LOAD. Controllare le battute sulla TV, anche dopo seek. In caso di errore di gruppo, il successivo tentativo manuale usa solo la traccia richiesta.
Test locale python3 Tests/EmbeddedCaptionBatch.py con FFmpeg desktop su MKV senza Cues, MP4 e WebM. Quattro tracce per file. Test indicizzati Node e git diff --check. Verificare test Swift, FFmpeg iOS e dispositivo. Nessuna IPA pubblicata.
## Classic 0.8.26 (123) · test/classic-1-0 · candidato

CB-004 / CB-019 · patch e1e29c9 · CB-038 · aggiornamento Classic 122 → 123 tramite SideStore. Verificare su dispositivo dopo la pubblicazione.

## Classic 122 · fix/cast-stall-122 · base e2bd615 · modifica locale

CB-004 / CB-019 · P1 · IMPLEMENTATO_DA_VERIFICARE · Da riportare nella issue #1.
Sessione 20 dicembre, 16:29:43–16:30:26 UTC. Timeout RD, copy fermo per 11,95 s,
LOAD HLS codice 30, doppio esaurimento. La causa dello stallo copy resta incerta.
CastController ripete una sola volta la verifica RD automatica scaduta, poi usa
il percorso originale al secondo timeout. PlaybackRecoveryState ammette un solo
tentativo aggiuntivo senza testo per il primo errore HLS idoneo e deduplica
l'esaurimento. ProgressiveCaptionStream verifica init e primo frammento.
LocalStreamProxy registra Range numerico e byte accettati dallo stack di rete,
che non provano la decodifica sulla TV.

Superati Tests/ClassicHEVCStartup.py, Tests/ProgressiveHLSCaptionTests.mjs
senza browser e git diff --check. Nessun nuovo errore nel confronto sintattico
Swift con tree-sitter. Mancano compilazione Xcode, test Swift e prova fisica.
Ripetere da 29:36 con seconda traccia AC3 e testo integrato su Google TV.
Verificare avanzamento oltre 60 s anche a schermo bloccato, audio e posizione,
un solo recupero aggiuntivo senza testo e al massimo un exhausted per ciclo.
Controllare proxy_request, proxy_response, proxy_close e hls_start.
Nessuna nuova build distribuita.

## Classic 0.8.26 (122) · test/classic-1-0 · c883625

- [ ] CB-038 · P1 · IMPLEMENTATO_DA_VERIFICARE · Aggiornamenti Classic
  La 121 interrogava releases/latest, limitato alla stabile 89. La 122 Classic usa le prerelease classic-N tra le ultime 20 pubblicazioni, con controllo di build, versione, manifest, URL, digest e bundle. Rinvio per singola build. Passaggio a SideStore in primo piano a riproduzione ferma. Installare una volta la 122 senza disinstallare la precedente. Per la prossima prova verificare 122 → build superiore, rinvio, ripresa, preferenze conservate e conferma in SideStore.
  [CI](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50638097253) build e media-tests superati. Job di pubblicazione saltato perché attivato dopo avvio della run. [Prima prerelease](https://github.com/DonPick98/stremio-cast-bridge-ios/releases/tag/classic-122) pubblicata con Scripts/classic-release.py sulla IPA dei test. Verificati GET anonima e SHA256 2a9bfc34c096a7730e81da074272c870dc60a8555b608a561842af3b5b00cfc6. Latest stabile v0.8.26 invariata.
  CAST_CLASSIC_PRERELEASES=enabled abilita la pubblicazione dopo entrambi i job verdi. Incrementare il numero in progetto e workflow a ogni nuova build. Mai riutilizzare un tag. Il ramo deve restare sulla revisione in prova fino alla pubblicazione. Non includere materiale privato. Verificare il primo job automatico sulla prossima build.

## Classic 0.8.26 (121) · test/classic-1-0 · 634667f

[CI e IPA non firmata](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50623800751) superate. SHA256 857341CB5AC45665F5860697B0730AF3C374FEA1E8D78D2A580EF6E499DDD7F3. Test MKV superato anche con il JS estratto dal pacchetto. UI del laboratorio e tempi sulla TV da verificare.

- [ ] CB-005 / CB-007 / CB-014 · P1 · IMPLEMENTATO_DA_VERIFICARE
  Prima della scelta di trasporto, il controller cerca il WebVTT verificato per sorgente, lingua e traccia (caption_ready_before_route). Se il telefono è in primo piano e lo stato energetico lo consente, il dialogo di conversione anticipa la lettura indicizzata del testo. Nessuna scansione completa speculativa. I420 resta possibile a cache fredda per salti HEVC con testo sovrapposto e il costo per fotogramma rimane invariato. Verificare su Chromecast 3 il primo testo visibile, la posizione a 37 minuti, la lingua dopo due cambi, il numero di LOAD e il consumo.
- [ ] CB-004 / CB-019 · IMPLEMENTATO_DA_VERIFICARE
  La sonda Range del telefono tratta 401, 403 e 416 come inconcludenti. La TV può provare la propria GET. 404, 410 e risposte di errore HTML/JSON riconosciute conservano il recupero automatico. Non è confermata la causa degli stalli RD storici.
- [x] CB-037 · P1 · VERIFICATO · Riproducibilità MKV
  Ripristinata la ricerca limitata nel sorgente TypeScript. La CI rigenera il JS su Node 24.14.0 e verifica che non cambi. Ripristinati IndexedCaptionNativeTests, RemoteCaptionSlotTests e ResolverTests. Verifica locale con node Scripts/bundle-mkv-extractor.mjs e node Tests/IndexedCaptionTests.mjs. Stesso testo su campione senza SeekHead con 66.948 byte letti su 8.389.226.
- Laboratorio facoltativo recuperato da R8 101 (2ccd284). Dal menu, a riproduzione ferma, scegliere Prova senza Chromecast. Misura l’estrazione locale di due battute MKV senza SeekHead. Controlla inoltre il campione HEVC 1080p con due tracce AAC e le battute WebVTT separate. Esportazione JSON manuale. Nessuna dipendenza dal ricevitore R8. Tempi su campione locale distinti dai tempi di rete e visualizzazione sulla TV.

## Classic 0.8.26 (120) · test/classic-1-0

- [ ] CB-004 / CB-019 · P1 · IMPLEMENTATO_DA_VERIFICARE
  Nei campioni Streamer 111 e 112 il lettore entra in kStarting e aggiorna la durata, senza prova di decodifica prima del recupero. Il rifiuto della sessione HLS locale successiva è un evento separato. Non è dimostrato un guasto Real-Debrid.
  Con una nuova playlist RD, rd_segment controlla dal telefono fino a 512 byte del segmento alla posizione prevista, con timeout risorsa di 1,5 s. Solo HTTPS sullo stesso host, senza credenziali API o redirect. ts e mp4 identificano firme, non garantiscono la decodifica o l’accesso dalla TV. denied ed error_body interrompono il tentativo automatico. skipped e inconclusive lasciano provare la TV, inclusi master, segmenti cifrati, intervalli di byte e altri host.
  Timeout nominale di LOAD automatico RD ridotto da 20 a 10 s. load_timeout distingue no_session e no_progress. load_idle_error intercetta un errore senza metadati dopo ACK solo per una sessione già osservata sul contenuto atteso. Verificare anche la ricezione di uno stato tardivo della sessione precedente.
- [ ] CB-005 · P1 · IMPLEMENTATO_DA_VERIFICARE
  Chromecast 3 è il riferimento. Su H.264 compatibile fino a 1080p privilegiare copia se serve il percorso locale e verificare avc_index_copy con testo MKV indicizzabile. Confrontare con 119 da zero e in ripresa a 37 minuti, misurando separatamente tempo al primo fotogramma, prima frase visibile e numero di LOAD. Controllare anche audio alternativo, riproduzione diretta e conversione RD esplicita. Lo Streamer è solo un controllo preliminare.

## Classic 0.8.26 (119) · test/classic-1-0 · ead6fb6

- [ ] CB-005 / CB-007 · P1 · IMPLEMENTATO_DA_VERIFICARE
  In assenza dei riferimenti SeekHead, il lettore MKV cerca Tracks, Tags e Cues saltando per dimensione fino a 16 elementi del segmento. Restano necessari tempi, identità e copertura verificabili. Un indice senza battute sufficienti non autorizza la pubblicazione parziale. Sul campione ASS senza SeekHead il test locale legge 66.948 byte su 8.389.226 e restituisce lo stesso testo. La prova WebVTT a 2220,083 s copre battuta passata, in corso e futura.
  Dopo una lettura completa la cache di avvio accetta solo la traccia confermata anche dai controlli di avvio, con origine entro 50 ms da zero e testo entro 1 MiB. La chiave include URL, download, posizione e identità della traccia. Provare una seconda selezione e un salto, verificando lingua, primo testo visibile e continuità del video. URL cambiati possono richiedere nuova estrazione.
  PGS, VobSub e DVB riconosciuti anche con alias e riempimento del codice. Controllare sul dispositivo la sovrimpressione dopo un salto e il ritorno al video senza sottotitoli. Le immagini richiedono ancora elaborazione video.
- [ ] CB-014 · IMPLEMENTATO_DA_VERIFICARE
  Per 90 s si evita una nuova ricerca dell’indice dopo un errore index o coverage durante il precaricamento della stessa traccia. La prima scansione completa può richiedere tempo e dati. Confrontare con 118 sullo stesso file.

## Classic 0.8.26 (118) · test/classic-1-0 · 9b2dd68

- [ ] CB-005 / CB-007 · P1 · IMPLEMENTATO_DA_VERIFICARE
  Durante la riproduzione locale stabile con slot WebVTT e senza sottotitoli attivi, la 118 prova una volta per sorgente a preparare la traccia testuale preferita idonea. Conserva un solo documento completo fino a 1 MiB in memoria. Il menu può anticipare il tentativo. La scelta manuale resta disponibile. Tracce grafiche, indice mancante, lingua non riconosciuta e cache fredda possono richiedere altro tempo.
  Confrontare sulla stessa scena una traccia esterna e una integrata con dialogo attivo. Registrare separatamente selezione, caption_memory_hit, local_caption_get e prima frase visibile. Ripetere dopo salto a 37 minuti, cambio lingua e disattivazione. Controllare che la sessione video resti la stessa e il testo precedente scompaia. Un GET da solo non prova la visualizzazione.
- [ ] FT-007 / CB-014 · IMPLEMENTATO_DA_VERIFICARE
  Per HEVC oltre 1080p fino a 3840×2160 compatibile con copia, con testo MKV candidato alla lettura indicizzata e avvio locale idoneo, verificare uhd_index_copy. Il controllo preliminare non garantisce un indice valido. Nessuna estensione della sovrimpressione rawvideo al 4K.
  Dopo i primi 2 MiB la lettura HEVC ad alta risoluzione può arrivare a 256 KiB. Confrontare con 117 a parità di rete, sorgente e durata, misurando scritture per MiB, buffering, temperatura e batteria scollegata. Il precaricamento richiede primo piano e condizioni energetiche favorevoli. Nessuna stima di autonomia dai test sintetici.
  Test ripetibile con node Tests/UHDTextCopyTests.mjs e FFmpeg con x265. Verifica 48 fotogrammi decodificati Main10, 3840×1604, AAC 6→2 e due testi distinti su file sintetico. La prova CLI è separata dalla verifica iPhone e TV.

## Classic 0.8.26 (117) · test/classic-1-0 · 8d31fe3

- [ ] CB-021 · P1 · IMPLEMENTATO_DA_VERIFICARE · Sequenza video dopo il salto con sottotitoli sovrapposti
- [ ] CB-005 · P1 · IMPLEMENTATO_DA_VERIFICARE · Testo visibile nel campione sintetico. Resta il collaudo del cambio rapido sul ricevitore reale.

[IPA unsigned e test Classic](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50556609721) · [simulatore finale](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50556593148) · [riferimento 116](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549735650).

Filmato sintetico HEVC 1920×1080 a 24000/1001 fps, seconda traccia EAC3 a 440 Hz, testo ASS tra 6 e 9 s. Salto a 3,25 s. I numeri indicano il primo fotogramma e il totale decodificato.

| Configurazione | 116 | 117 con I420 locale | Esito 117 |
|---|---|---|---|
| baseline | 73 / 213 | 79 / 210 | Superato |
| software | 73 / 212 | 79 / 210 | Superato |
| clock | 73 / 213 | 79 / 210 | Superato |
| software-clock | 73 / 213 | 79 / 210 | Superato |
| libass, controllo | 79 / 210 | 79 / 210 | Superato |

EmbeddedMediaEngine e AudioRepairPipe spostano la decodifica HEVC prima di VLC per questa classe di salti. FFmpeg elimina il preroll e passa fotogrammi I420 su loopback. VLC non forza più una seconda frequenza. La distinzione software/default riguarda le opzioni VLC a valle, non due diversi decoder HEVC. Il percorso dell’app usa il clock fine. Restano esclusi 4K, formati a cadenza variabile, oltre 24,01 fps, PGS, copia diretta, WebVTT e il secondo tentativo normalizzato. L’ingresso grezzo richiede circa 75 MB/s interni nel caso 1080p24. Verificare su dispositivo consumo, temperatura, fluidità prolungata, resa colore e salti ripetuti. Nessun test TV effettuato per la 117.

[Prima prova](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50553679423) e [correzione della cadenza](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50555115168). Il verificatore richiede tutte le nove uscite, sequenza, tono e pixel prima, durante e dopo il testo. Per I420 richiede anche il conteggio esatto. FFV1, sperimentale, conserva 209 fotogrammi consecutivi entro la tolleranza preesistente. Non è attivo nella release.

IPA SHA256 581D98477999E4E82F342FA6D24F1545A50FD9BD4F58CF8A5ADC830DB0561042. Restano aperti i controlli fisici del checkpoint 116. Nessuna release stabile.

## Classic 0.8.26 (116) · test/classic-1-0 · 0c0e451

Priorità al cambio dei sottotitoli integrati con video in riproduzione. [Build 115](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50548984509) e [116](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549681642) superate. IPA 116 unsigned, SHA256 BA457914B70CF5C24BDD9A038BA30D2B9D597F0624621CCA032CBFD279B2BC98.

- [ ] CB-005 / CB-006 / CB-007 / CB-012 · P1 · IMPLEMENTATO_DA_VERIFICARE. In copia locale MKV con tracce testuali compatibili, aprire il menu avvia una lettura limitata dell’indice per una sola lingua preferita. La selezione può riusare il risultato. CastController e LocalStreamProxy distinguono ACK, trasferimento WebVTT e ID attivo. Un secondo tocco dopo errore può assegnare un ID nuovo. Il segnale local_caption_get=sent indica la scrittura HTTP sul collegamento, senza garantire la resa sullo schermo. Verificare anche menu chiuso senza scelta, cambio rapido, annullamento, file senza indice, lingua alternativa e passaggio ai sottotitoli esterni. PGS esclusi dal cambio rapido.
- [ ] CB-004 / CB-019 · P1 · IMPLEMENTATO_DA_VERIFICARE. PlaybackProgressMonitor anticipa le richieste di stato in primo piano per il buffering locale entro il primo secondo dopo il caricamento. Soglia di 10 s con conferme fresche. Test sintetici a 327, 381 e 399 ms, pausa e campioni obsoleti. Restano da misurare il comportamento su rete lenta e il tempo reale di ripresa.
- [ ] CB-036 · P2 · IMPLEMENTATO_DA_VERIFICARE. La [regressione Linux](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50548841222) riportava un conflitto sui progressi offline. StremioLibraryMerge confronta i valori come JSON tipizzato (85f7eae). [Suite superata](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549042427), incluse modifiche remote, booleani e campi mancanti. Verificare con account di prova la sincronizzazione senza sovrascrivere progressi concorrenti.
- [ ] CB-035 · P1 · IN_ANALISI. Nessuna nuova evidenza sul primo file. Il test di estrazione MKV locale ha letto 66 924 byte su 8 389 226 in 79 ms, contro 2 199 ms per la lettura completa. Misura sintetica su Windows, separata dalla verifica audio e dai tempi reali della TV.

Altre suite superate su GitHub Actions nel corso del lavoro: [sottotitoli](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50548704263), [header](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50548838848), [background](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549681194), [aggiornamento](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549733260). I test Classic includono ora il server WebVTT locale e le cinque suite Node con FFmpeg Linux. Nessuna pubblicazione stabile. Registro canonico nella [issue #1](https://github.com/DonPick98/stremio-cast-bridge-ios/issues/1).

[Simulatore iPhone, prova HEVC con salto a 3,25 s](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50549735650). Solo libass supera il controllo di identità dei 210 fotogrammi attesi. Baseline, software, clock e software-clock non lo superano. Il workflow richiede almeno una variante alternativa valida. Nessuna modifica automatica del motore di produzione. Non equivale al collaudo WebVTT sulla TV.

## 2026-12-19 · Classic 0.8.26 (114) · test/classic-1-0

- [ ] CB-005 / CB-006 / CB-007 · P1 · IMPLEMENTATO_DA_VERIFICARE · Cambio rapido dei sottotitoli integrati
- [ ] CB-012 · P2 · IMPLEMENTATO_DA_VERIFICARE · Registrazione e richiesta della traccia

[113, 236cf8e](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50512555911) e [114, 8538e4b](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/50513527013) hanno superato test Swift, build iOS e controllo IPA unsigned. Provare direttamente la 114. [Contesto e prove precedenti](https://github.com/DonPick98/stremio-cast-bridge-ios/issues/1#issuecomment-7870836221).

CastController ed EmbeddedMediaEngine registrano otto URL WebVTT per flusso locale in copia con testo MKV compatibile. LiveTextSlots assegna un URL distinto per traccia, ritardo e scala. La selezione manuale prova prima cache e indice. Una volta pronto il documento, embedded_live_switch e text_switch segnalano il percorso senza nuovo LOAD. La prima estrazione può richiedere tempo. Esauriti gli slot resta il percorso precedente. PGS esclusi. La CI verifica la logica di recupero e isolamento degli ID, non la resa sul ricevitore.

Prova fisica ancora necessaria. Riprendere HEVC alla posizione 38:43, scegliere testo integrato, disattivare, riattivare e cambiare lingua. Verificare testo alla prima battuta utile, sessione Cast invariata e assenza di interruzioni. Controllare nuovamente dopo seek e con sottotitoli esterni. Se una traccia evidenziata manca, ritoccarla e raccogliere caption_local_load, full_caption_ready, embedded_live_switch e text_switch. Non dedurre visibilità dal solo ACK.

## Verifica locale da main b811c0a · 0.8.26 (89) · fix/castbridge-validation

FT-007 / CB-005 / CB-006 / CB-007 restano da collaudare su iPhone e Chromecast con CC1AD845. Nessuna IPA prodotta. Nessun deploy.

- [ ] CB-033 · P1 · Slot WebVTT duplicati · IMPLEMENTATO_DA_VERIFICARE
- [ ] CB-034 · P2 · Decodifica WebVTT nel servizio opzionale · IMPLEMENTATO_DA_VERIFICARE

**CB-033** · Analisi del codice in Sources/CaptionHTTPServer.swift. Due bind simultanei della stessa chiave possono superare il controllo prima della sospensione e consumare due URL. Nessuna riproduzione fisica. Assegnazione per chiave nella coda seriale del server. Tests/RemoteCaptionSlotTests.swift ora richiede un solo ID per coppia simultanea, cinque tracce dopo un GET anticipato e rifiuto della sesta valida. Eseguire build-ios su macOS e provare cambi rapidi, pausa, blocco e ripresa sulla TV verificando posizione, audio e testo.

**CB-034** · SubtitleService/worker.mjs. Test locale con byte FF riproduceva un’eccezione di decodifica. Ora HTTP 400, caricamento e lettura CRLF invariati. Quattro test Node superati con database simulato. Da verificare sul runtime Worker con D1 di prova.

Linux · build Receiver e 14 test superati. Superati DecoderTrialVerifierTests, FrameIdentityTests, IndexedCaptionTests, ProgressiveHLSCaptionTests e VideoQualityAuditTests. Fixture MKV locale con due frame, 66820 byte letti su 8389226. Swift controllato solo sintatticamente con tree-sitter sui due file modificati. Nessuna modifica alle build R8.
# 0.8.26 (89) · Cast Bridge

Migliora la preparazione dei sottotitoli nella lingua scelta e mantiene il video separato dalle scansioni delle tracce. Il collaudo sul vecchio Chromecast resta da fare.

# 0.8.25 (86) · FT-007 / CB-011 · fix/castbridge-reliability-75

Base 85 3ad81ba6. Chromecast senza telecomando. Profilo prudente per nome generico, H.264 High 4.1 a 1080p30 o 720p60, profili distinti per terza generazione e Ultra. Priorità al diretto, poi Real-Debrid automaticamente su sorgenti e tracce compatibili senza dipendere da preferenze precedenti. Comandi per singolo film e lingua mantenuti. Telecomando automatico se autorizzato da iOS. Nessuna richiesta di elaborazione prolungata, restano le attività UIKit brevi. Test di instradamento, profili, mancato secondo tentativo e compatibilità generica errata. Da verificare su iPhone e Chromecast reale dopo blocco e cambio tracce.

# 0.8.24 (85) · FT-007 · fix/castbridge-reliability-75

Base 84 5a6c566b. Avvio Real-Debrid facoltativo quando la TV non può leggere il video direttamente. Cambio audio con piano temporaneo per account e file, URL verificato prima del LOAD. Sul ricevitore standard si dichiarano sei URL WebVTT monouso. Ogni lingua e sincronizzazione viene elaborata su richiesta. Nessun riuso di URL già richiesti dalla TV per un altro documento. Esaurimento o incompatibilità consentono il percorso precedente. Test di rete loopback e resolver simulato. Verificare su TV reale tracce esterne e incorporate, ritorno a una lingua precedente, cambio audio da pausa e sotto blocco, tempi e consumi.

# 0.8.23 (84) · FT-005 · fix/castbridge-reliability-75

Base 83 0a367dc2. Con PAL e Classic installati, il link generico poteva aprire PAL. Rilevamento e installazione usano esclusivamente altstore-classic://install per Classic 2.2+, con preferenza salvata invariata. Prima installazione della correzione da My Apps → + in Classic. Test su schema, plist, preferenze e link. Da verificare su iPhone con PAL e Classic insieme.

# 0.8.22 (83) · FT-007 · fix/castbridge-reliability-75

Base 82 45107536. Opzioni di riproduzione permette di avviare Real-Debrid o tornare al file originale. Su più tracce serve una corrispondenza univoca di lingua e una playlist HLS valida prima del cambio. L’URL si riusa solo per lo stesso audio e file. Audio con lingua duplicata o non identificata resta sul percorso originale. L’API non garantisce il contenuto sonoro delle varianti. Test offline per cambio lingua, errori playlist e sottotitoli di testo. Da provare su TV con account reale, pausa e cambio audio, sottotitoli incorporati ed esterni.

# 0.8.21 (82) · FT-005 · fix/castbridge-reliability-75

Base 81 66d16235. Rilevamento AltStore Classic e SideStore in primo piano e prima del passaggio allo store. Preferenza persistente in Aggiornamenti e nell’avviso. Automatico dà priorità ad AltStore. Se manca lo store scelto non aprire automaticamente un altro. Test su selezione e link. Verificare su iPhone con entrambi gli store, AltServer raggiungibile, firma, estensione e dati dopo aggiornamento.

# 0.8.20 (81) · FT-005 · fix/castbridge-reliability-75

Base 80 3f18f3d4. Controllo attivo in assenza di scelta esplicita, all’apertura e in primo piano con intervallo minimo di 90 secondi tra verifiche riuscite. Avviso e apertura SideStore dopo 10 secondi solo a riproduzione ferma. Rinvio per versione per 24 ore anche al passaggio a SideStore. Firma e installazione da verificare su dispositivo fisico.

# 0.8.19 (80) · FT-005 · fix/castbridge-reliability-75

Base 79 a71dc167. Pubblicazione automatica dopo test e build su push al ramo corrente o main. Per una nuova release incrementare MARKETING_VERSION e CURRENT_PROJECT_VERSION su entrambi i target. Il tag vX.Y.Z è immutabile. Il job verifica i digest prima di rendere visibili IPA e cast-bridge-update.json. Verificare su iPhone l’aggiornamento in-place da 79 con SideStore conservando dati ed estensione.

# Candidata 0.8.18 (79) · CB-011 · fix/castbridge-reliability-75

Base 78 f20ce419. Telecomando Live Activity facoltativo da iOS 17, controlli Play/Pausa e Stop aggiungibili da iOS 18. Comandi fuori app con controllo della sessione TV e verifica di Stop. Nessun nuovo timer o audio fittizio. Verificare su iPhone con estensione installata, altra app aperta e blocco prolungato, pausa da telecomando fisico, Stop, cambio contenuto e consumi. Nessuna garanzia dopo chiusura forzata.

# Candidata 0.8.17 (78) · FT-007 · fix/castbridge-reliability-75

Base 77 7fe4addf. Real-Debrid solo su scelta esplicita, audio singolo verificato. Il video resta remoto anche cambiando sottotitoli testuali. Preparazione WebVTT sull’iPhone prima di LOAD, blocco se manca l’ID selezionato. Riuso URL per cambi e sincronizzazione. Verifica GET dopo 15 s, che non dimostra la visibilità a schermo. Tracce bitmap e audio multiplo restano nel percorso originale/locale. Provare SRT/ASS, Stremio, OpenSubtitles, ritardo, cambio durante pausa e blocco iPhone. Confermare su TV la compatibilità CORS del manifest reale e la ricezione del testo, inclusi seek e rientro.

# Candidata 0.8.16 (77) · FT-007 · fix/castbridge-reliability-75

Base 76 e35202df. Prima il file originale se il ricevitore può riprodurlo con la traccia richiesta, poi copia video e adattamento audio. Conservare il catalogo VLC. Il nome di una variante RD non dimostra equivalenza. Vietata ricodifica video automatica senza scelta. La conversione locale si autorizza solo per la sorgente corrente. Opzione remota alta solo su richiesta per audio singolo confermato e sottotitoli spenti. Il cambio di traccia rivaluta il file originale. Controllare AV1 su Google TV Streamer, WebM, HEVC con doppio audio, PGS, ASS, selezione rapida e ripresa. Verificare anche la variante HLS RD reale, la continuità con schermo bloccato e i consumi A/B. CB-001/005/014/019 e FT-003 restano da collaudare.

# Candidata 0.8.15 (76) · fix/castbridge-reliability-75

Estende la 75 (38b7a0e3). CB-005/007: alternativa visibile nel menu rapido, una riga per traccia pronta. CB-008: ignora Play/Pausa superati durante riconnessione e prima del fallback diretto. CB-014/019: Auto Sync automatico sospeso in risparmio energetico o forte pressione termica, messaggi duplicati al proxy evitati, cronologia HLS ridotta solo dietro la TV sopra 192 MiB. Test Swift su 130 segmenti, cinque ritardi e un salto di sequenza. Verificare su TV anche pausa lunga, streaming ad alto bitrate, controllo remoto a schermo bloccato e ripresa. La produzione HLS può ancora raggiungere il tetto di 256 MiB in pausa prolungata. Verificare la visibilità del testo, non solo il successo del comando.

# Candidata 0.8.14 (75) · fix/castbridge-reliability-75

Base a6401ff7. CB-001/014: elaborazione prolungata opzionale, disattivata per default. Controlli di sistema separati dal lettore locale in modalità diretta. Verificare anche la sospensione dell’app e il rientro durante riproduzione diretta, inclusi i comandi da blocco schermo e l’avvio episodio successivo.
CB-005/006/007: documenti in cache prima della conversione, comando per tentare il testo separato durante HLS o sovrimpressione, limite per le risposte Cast e riprova esplicita. CB-014/019: playlist interna di 60 frammenti, clock cumulativo conservato, polling ridotto.
Collaudo fisico aperto. Provare cambio rapido, salto indietro, pausa, ripresa e sottotitoli visibili dopo oltre 60 frammenti. Confrontare con 74 a parità di rete e sorgente. Nessun contenuto personale nei log.

---

# Candidata 0.8.13 (74) · Auto Sync in automatico

Estende la 73 con un tentativo conservativo per traccia esterna e sorgente.
Riferimento testuale interno nella stessa lingua; ignora scarti inferiori
a 0,7 s e le calibrazioni utente. Nessuna ricerca automatica di altre
versioni, ricodifica, o servizio remoto di sincronizzazione. La correzione
automatica non chiama LOAD sul Cast in corso: usa il canale indipendente o
una variante già registrata. Per altri casi propone la correzione nel menu.
Collaudo hardware ancora da fare.

---

# Candidata 0.8.12 (73) · Auto Sync

Auto Sync nel selettore dei sottotitoli: cerca un riferimento incorporato
nella stessa lingua e classifica al massimo tre versioni usando battute
distintive. Usa prioritariamente un testo già pronto; l'alternativa accetta
solo estrazione MKV indicizzata a clock verificato, con budget di 8 MiB e
senza scansione lineare. Corregge lo scarto costante, non la deriva o i
montaggi diversi. Non usa trascrizione, servizi Auto Sync a pagamento o
modifiche al ricevitore. Rimangono i comandi manuali e Annulla.

La correzione è per la sessione, senza sovrascrivere valori manuali salvati.
Il Cast può usare la traccia già registrata o il suo normale percorso di
caricamento. Verificare su TV: traccia selezionata e realmente leggibile,
offset noto prima e dopo un salto, pausa conservata, annullamento e fonte
cambiata durante l'analisi. Nessuna dichiarazione di collaudo fisico.

---

# Candidata 0.8.11 (72) · Fonti e lavoro evitabile

FT-006 locale: tag “Video compatibile” nella lista Fonti, stimato dai metadati
già disponibili rispetto al ricevitore connesso. Audio, sottotitoli e scelta
del percorso effettivo non cambiano. Fonti ambigue non ricevono il tag.

CB-014: il produttore FFmpeg segnala il completamento al posto del polling
ogni 100 ms; annullamento e notifiche obsolete sono separati. Test energetico
fisico ancora necessario. Non è un rilascio, non sostituisce la verifica dei
sottotitoli sull'hardware, non chiude il test di backpressure della build 70.
Vedi Docs/ENERGY.md per la procedura A/B.

---

# Candidata 0.8.7 (68) · Tracce integrate e salti

CB-033/034 riaperti dalla prova fisica 67. Un file HEVC/AC-3 5.1 parte con sovrimpressione, poi un salto a 539,325 s produce un MP4 senza traccia video nella variante normalizzata. Il percorso video successivo riparte, mentre l’estrazione veloce della traccia riporta `track` e la scansione completa rimane in corso. L’utente segnala anche battute in anticipo su altre sorgenti. Il log non misura l’anticipo.

La candidata conserva il GOP precedente per la sovrimpressione normalizzata e usa il timestamp del fotogramma chiave per allineare il clock Cast. Il salto può riprendere dal fotogramma chiave precedente mentre il flusso viene ricostruito. Il catalogo FFmpeg verifica l’ordinale del testo, evita le collisioni con gli ID VLC e accetta le varianti linguistiche regionali o ISO equivalenti. ASS, MOV_TEXT e altri formati testuali compatibili passano al renderer comune attraverso SubRip. L’estrazione completa usa il clock relativo all’inizio del file anche nei contenitori con origine diversa da zero.

Accettazione CI: SRT/ASS, MP4 con MOV_TEXT, MKV HEVC/AC-3 con GOP lungo, traccia alternativa della stessa lingua, salto fuori keyframe e confronto prima/durante/dopo la battuta. Nessun pacchetto da proporre all’utente prima del controllo della candidata. Il caso esatto su Chromecast resta da provare.

---

# 0.8.6 (67) · Aspetto dei sottotitoli integrati

CB-033, prova fisica positiva per la 66. Il tentativo VLC originale ha restituito `unsupported_vlc3` con header senza video. Il percorso FFmpeg seguito da VLC ha caricato il video sulla TV e l’utente conferma che i sottotitoli si vedono. La scadenza iOS in background è avvenuta dopo una pausa e resta distinta dalla resa dei sottotitoli.

CB-034 · La 66 mostra testo troppo grande e non rispetta le preferenze globali nella sovrimpressione sulla TV. La 67 imposta le preferenze sul renderer VLC e applica dimensione, colore, sfondo, contorno e carattere. ASS/SSA usa la traccia testuale convertita durante la lettura per applicare lo stile globale. Verifica prevista con SRT/ASS selezionati su MKV 1080p/E-AC-3 5.1, due stili e controllo prima, durante e dopo la battuta su simulatore. Resta la prova su Chromecast reale.

Le variazioni rapide dell’aspetto si accumulano e vengono applicate dopo LOAD/seek per evitare di ricreare lo stesso flusso. Il ritardo manuale della sovrimpressione usa un unico riavvio dalla posizione corrente dopo il debounce, perché i fotogrammi già in coda contengono il vecchio ritardo. Il collaudo aggiunge un SRT con ritardo di 1,5 s dopo un salto.

Stremio ricava il titolo e ordina gli episodi quando mette in coda un aggiornamento dal clock confermato. I campioni del ricevitore continuano ad alimentare il tempo di visione senza ripetere queste operazioni a ogni campione.

Su Linux, l’estrazione progressiva della seconda traccia ASS dopo seek ha prodotto la battuta attesa e AAC stereo. Nel percorso FFmpeg → VLC con una sorgente H.264/E-AC-3/ASS e un salto a 3,25 s, la battuta, il segnale audio e il marcatore video sintetici sono comparsi rispettivamente a 2,753 s, 2,755 s e 2,794 s nel flusso risultante. Due stili FreeType e un ritardo SRT di 1,5 s hanno superato la verifica dei fotogrammi. La prova Linux usa l’encoder software e l’esperimento non misura tempi o prestazioni del Chromecast.

Su simulatore iPhone tutte le sei prove nuove della sovrimpressione sono passate in due esecuzioni consecutive. SRT e ASS passano da 17 a 44 pixel per le impostazioni del test. I controlli confermano colore, sfondo, seconda traccia dopo un salto e ritardo SRT di 1,5 s. La prova `captionSync` del percorso separato WebVTT ha ricevuto e verificato l’intero video al secondo giro, dopo la lettura incompleta del primo. Il primo giro ha passato la prova HTTPS, che al secondo ha restituito `CB204` sulla sorgente pubblica di test. La suite completa è in ripetizione sullo stesso sorgente. [Primo test nativo](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47358551787/job/145129536978) · [Secondo test nativo](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47358551787/job/145148647632)

IPA unsigned della 67 dal prodotto `3fe8b28`. Il commit di compilazione `60ffb2a` modifica solo l’etichetta del runner. L’IPA è arm64, con app ed estensione 0.8.6 (67), ricevitore Google CC1AD845 e parser Matroska verificati. 69.737.457 byte, SHA-256 `04a617659c703cd727700985d2afd8a8f2631e9245adad4cf5f0724468769726`. I test iOS di regressione Stremio, inclusa la coda offline, sono passati. [Archivio IPA](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47361563883/artifacts/15856770516)

Verificata anche l’IPA arm64 prodotta dal runner ARM sullo stesso sorgente. Controlli Linux passati per indice Matroska, HLS progressivo, seek a freddo e `SubtitleService`. Le verifiche di qualità rieseguite sui file del simulatore passano in 10 casi su 10. Il confronto con la sequenza di riferimento rigenerata conferma 210 fotogrammi consecutivi dopo un salto del campione HEVC/E-AC-3. Il terzo job nativo ARM è stato annullato senza runner disponibile. La ripetizione Intel si è fermata al linker del simulatore: il pacchetto FFmpegKit contiene `ios-arm64` e `ios-arm64-simulator`, senza slice `x86_64`. Il pacchetto per iPhone include il framework arm64. Resta il collaudo della 67 sul Chromecast dell’utente. [Build ARM dell’IPA](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47358550840/artifacts/15856079871) · [Test nativo Intel](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47371148848/job/145174076124)

---

# 0.8.5 (66) · Secondo percorso di sovrimpressione

La prova fisica della 65 mostra un tentativo di codifica, un solo caricamento sulla TV e 122 secondi in modalità `copy`. Il percorso di sovrimpressione non è arrivato sulla TV. Il log disponibile comincia dopo il tentativo e non consente di distinguere un problema di ingresso VLC da un problema di decodifica, codifica o inizializzazione dell’uscita. Il ripiego aveva già raggiunto `caption_index_fallback code=limit` dopo 12,115 secondi e il log non mostra un documento completo.

CB-005/028 e candidata CB-033. Prima della scansione integrale l’app può ora riprovare facendo leggere e rimultiplexare il file remoto a FFmpeg. VLC riceve via loopback il video, solo l’audio selezionato convertito in AAC e la traccia ASS/SRT richiesta. Se il ripiego funziona, i salti successivi riusano quella modalità. Gli esiti originali e normalizzati restano nei campioni periodici della diagnostica, anche dopo la scadenza degli eventi iniziali.

La suite nativa sul simulatore iPhone è passata sul commit `4f23b66`. Con due MKV sintetici H.264 1080p a 23,976 fps ed E-AC-3 5.1, l’ispezione dei fotogrammi dopo un salto ha confermato la battuta attesa della seconda traccia ASS o SRT e l’assenza di testo nei due punti di controllo. Sono passati entrambi i percorsi, con lettura VLC diretta e con preparazione FFmpeg. Resta il collaudo con il file e il Chromecast dell’utente. [Test nativi](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47350745656/job/145102207757)

IPA unsigned della 66 dal commit `4f23b66`, 69.737.590 byte, SHA-256 `33c29f078225e3dc5601bac62dfc16d3716d9724cd9714b9aaf6883f2cda454f`. Verificati app ed estensione arm64, versione 0.8.5 (66), ricevitore Google CC1AD845 e risorsa del parser Matroska. [Archivio IPA](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47350740311/artifacts/15849959386)

---

# 0.8.4 (65) · Sottotitoli visibili sui Chromecast classici

La prova fisica della 64 su un ricevitore classificato `classic` ha mostrato una barra gialla con la durata dei segmenti disponibili, assenza della traccia SRT su TV e arresto dell’orologio a 10,423 s. Il recupero ha ripreso il video in copia, mentre l’estrazione del testo è ricaduta nella scansione completa. Dopo lo stallo è anche scaduto il task iOS in background. I log non identificano la causa esatta della mancata attivazione del testo nel ricevitore.

CB-005/028 e candidata CB-033. Sui profili classici l’app ora usa la sovrimpressione di ASS e SRT durante la lettura del file e dichiara alla TV un flusso MP4 con la durata residua dell’episodio. Questo percorso usa la codifica H.264 sull’iPhone mentre la traccia è selezionata. Su Chromecast Ultra e Google TV resta disponibile HLS, con sovrimpressione come ripiego. Se la preparazione della sovrimpressione fallisce l’app torna al percorso WebVTT precedente. Resta la prova sulla TV dei sottotitoli, della barra e del comportamento a schermo bloccato.

Su simulatore iPhone, la suite nativa è passata. Per due MKV sintetici H.264/E-AC-3 5.1, le immagini decodificate dopo un salto hanno mostrato la seconda traccia ASS o SRT durante la battuta attesa e sono rimaste senza scritte nei due punti di controllo. [Test nativi](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47342173885/job/145072462487)

IPA unsigned della 65 dal commit `8c6e6f4`, 69.733.952 byte, SHA-256 `a83f04266d2e21e69d3d7fe632615bc8d70130d4ee915cc1bf92c5cfb166055b`. Verificati app ed estensione arm64, versione 0.8.4 (65) e ricevitore Google CC1AD845. [Archivio IPA](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47342169413/artifacts/15847062625)

---

# 0.8.3 (64) · Sottotitoli progressivi integrati

La build 64 prova HLS con il ricevitore Google CC1AD845 per le tracce Matroska ASS/SSA e SRT compatibili. Il video resta in copia quando il profilo Chromecast lo consente. Il muxer FFmpeg produce i frammenti multimediali e un registro sottotitoli durante una singola lettura. Il server iOS pubblica solo intervalli completi, con WebVTT anche per le finestre senza battute. Le tracce già in cache, le altre combinazioni e gli errori HLS seguono il percorso precedente. Un salto riavvia l’elaborazione dalla posizione richiesta e la correzione manuale resta disponibile sulle battute già lette.

La validazione iOS della build 64 ha avviato il produttore HLS usato dall’app e ha letto la prima battuta dal server HTTP locale nella finestra pronta dopo 4,59 secondi. Passati anche il segmento silenzioso, il controllo dei tempi della battuta successiva, i 35 scenari dei codec, i 10 controlli della qualità, i cinque scenari del proxy e 65,7 secondi in background. Per CB-005/028 e la candidata CB-033 resta il collaudo con Chromecast fisico. [Simulatore iPhone](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47317727810/job/144988952565)

IPA unsigned della build 64 dal commit `dfbb3fc`, 69.728.290 byte, SHA-256 `da8a74a9f589ae9e068fc156ece4a67ad6ec8ae911963758dca9c2c24d1bd039`. Verificati app ed estensione arm64, versione 0.8.3 (64), ricevitore Google CC1AD845 e bundle JavaScript corrispondente al sorgente. [Build per iPhone](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47317722879)

---

# 2026-12-04 · Sottotitoli progressivi HLS e indice Matroska

Lavoro su CB-005/028 e sulla candidata CB-033 da `3e6cf27`. Il parser indicizzato scarta oggi gli eventi di durata esplicitamente zero dopo aver verificato tutti i blocchi. Una durata assente o incoerente richiede ancora il ripiego FFmpeg. Alcuni muxer omettono la durata di una battuta di lunghezza zero. Il test iOS controlla in quel caso il documento recuperato da FFmpeg, senza attribuire il risultato al parser indicizzato.

Il prototipo `Tests/ProgressiveHLSCaptionTests.mjs` usa un singolo processo FFmpeg e copia video e audio. Pubblica i segmenti WebVTT seguendo l’avanzamento della playlist video, comprese le finestre senza battute. In Chromium con hls.js, ASS e SRT senza `NUMBER_OF_FRAMES` hanno mostrato la prima battuta durante la lettura del file e la battuta corretta dopo un salto. Il test verifica anche che una ripartenza a 7,25 secondi conservi il fotogramma chiave a 7,00 secondi e una battuta al timestamp originale di 9,00 secondi. Il prototipo usa un input sintetico di 12 secondi con H.264, AAC e fotogrammi B e include una variante con fotogrammi chiave distanti cinque secondi. In un secondo campione di 130 secondi, il primo testo WebVTT e i primi due segmenti video erano disponibili dopo 1,86 secondi di lettura in tempo reale.

Google Cast considera dinamiche le playlist senza `EXT-X-ENDLIST` e limita i salti durante lo streaming al materiale disponibile fino a tre durate di segmento dalla fine. Nella prova in Chromium il primo segmento WebVTT era pronto in 1,84–1,95 secondi, la prima battuta compariva in 2,68–2,75 secondi e la finestra iniziale di quattro segmenti era pronta in 3,86–3,95 secondi. I tempi osservati in Chromium non misurano il Chromecast. [Profilo HLS di Google Cast](https://developers.google.com/cast/docs/media/streaming_protocols)

Su Apple Silicon, la build e l’avvio dell’app nel simulatore sono riusciti. Il FFmpeg incluso nell’app ha generato il primo segmento video HLS e la prima battuta WebVTT a 1,68 secondi, prima della fine della lettura. Passati il ripiego ASS, le sei prove delle finestre sottotitoli, la sincronizzazione, 35 scenari codec su 35, 10 controlli qualità su 10 e 65 secondi in background. Esito complessivo della suite negativo per un `CB204` nel quinto scenario esistente del proxy con una sorgente di prova HTTPS. Gli altri quattro scenari del proxy sono riusciti. La stessa sorgente ha restituito HTTP 206 da Linux. Il runner Intel ha usato un SDK precedente all’API `BGContinuedProcessingTask` già richiesta dall’app e si è fermato in compilazione. [Log Apple Silicon](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47307067271/job/144952698977)

Il collaudo con il ricevitore Google CC1AD845 deve ancora confermare avvio, cambio traccia, salti oltre il materiale già pronto e continuità con iPhone bloccato. Il percorso HLS rimane nel collaudo e non è attivo nella riproduzione normale della build.

---

# 2026-12-04 · Collaudo dei sottotitoli integrati nella build 63

Baseline `feat/subtitle-phrase-sync` a `3e6cf27`, Cast Bridge 0.8.2 (63). Rispetto al commit `88bcd68` dell’IPA cambia solo la documentazione. Lavoro collegato a CB-005 e CB-028 per estrazione e latenza, e alla candidata CB-033 per la visibilità sulla TV.

- Su Linux il bundle JavaScript dell’app ha estratto due battute ASS e due SRT da un MKV con indice e conteggi coerenti. La prova di latenza del repository ha letto 328.074 byte su 8.389.226 e ha recuperato entrambe le battute ASS. Passati anche i 14 test del ricevitore sperimentale, separato dal ricevitore Google usato dalla build 63.
- Lo stesso contenuto rimultiplexato senza `NUMBER_OF_FRAMES` ha riprodotto il rifiuto `count` su entrambe le tracce. Il demux FFmpeg locale ha recuperato testo e tempi originali. Una traccia ASS con una battuta di durata nulla ha riprodotto il rifiuto `coverage`. Il codice iOS assegna 120 secondi a FFmpeg. Il ripiego SRT via HTTP su Linux ha impiegato 0,10 secondi senza limite di banda e ha superato la soglia dei 120 secondi a 8 KiB/s con un file sintetico di 2.502.741 byte.
- Il filtro FFmpeg usato per i sottotitoli grafici PGS ha impresso la seconda traccia nel video sintetico solo durante la battuta attesa, sia dall’inizio sia con un salto a 3,25 secondi. Controllo eseguito sui fotogrammi prodotti da FFmpeg su Linux.
- Ripetuta con successo la [prova HTTP del server WebVTT](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46205232924/attempts/2) per tutte le 21 varianti annunciate e i tempi calibrati. Se le frasi compaiono già in «Allinea da una frase», l’estrazione ha prodotto un documento. Per la candidata CB-033 rimane da verificare che il ricevitore Google attivi e mostri la traccia sulla TV, anche dopo un salto di posizione.
- L’[app compilata e avviata nel simulatore iPhone](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/47297018314/job/144918961924) ha superato la verifica delle 42 varianti WebVTT prima del primo caricamento Cast e le prove di sovrimpressione testuale su H.264 e VP8. Il test di integrazione si è fermato con `Indexed captions: coverage` sul campione ASS con un evento a durata nulla. In quel punto il test chiama direttamente l’estrattore indicizzato e non percorre il ripiego FFmpeg usato dall’app. La matrice dei codec e il background previsti successivamente non sono stati completati in questa esecuzione. Il `TypeError` del verificatore video è successivo all’interruzione del test nativo, con la matrice assente dal resoconto.

---

# 0.8.2 (63) · Visibilità dei sottotitoli e calibrazione manuale

FT-006 e segnalazione di regressione a partire dalla 62, candidata CB-033. Nell'interfaccia si legge il testo ma sulla TV non compare. Possibile incompatibilità del ricevitore standard con le tracce dichiarate prima che la risorsa esista. Si torna a registrare soltanto tracce testuali con un file o renderer pronto. I ritardi già registrati restano attivabili senza LOAD. Gli altri vengono preparati prima di ricaricare dalla posizione corrente. L'icona di ricarica nella schermata ripropone i sottotitoli alla TV. La causa precisa e la resa visiva richiedono una verifica sul Chromecast utilizzato.

Pausa e ripresa riusano i controlli Cast. Manuale in alto a destra apre una misurazione di cinque battute riconoscibili. La prima fissa l'origine della misurazione. Si tocca «Segna inizio» quando comincia ogni battuta mostrata, con campioni distanziati di almeno 12 secondi. Una stima robusta di offset e pendenza tollera un campione impreciso, scarta gruppi incoerenti e conserva la velocità se la deriva non è distinguibile dall'errore di tocco. La correzione si applica dopo il quinto segno e viene salvata per la traccia.

I test Swift della timeline coprono uno scarto fisso, una deriva con un errore di tocco e coppie da rifiutare. [Build e regressioni iPhone](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46205181023) riuscite. Nella [prova HTTP](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46205232924) tutte le 21 tracce pubblicate hanno restituito HTTP 200 con testo e la traccia selezionata ha restituito i tempi calibrati attesi. IPA sul commit `88bcd68` verificata, 69.680.075 byte e SHA-256 `2be64a75b459716970a69feed1c8b801aac74da270ebb6d97990453c8104308e`. L'API del registro GitHub è bloccata dall'ambiente. Da collaudare su iPhone e Chromecast con la traccia che risulta invisibile nella 62.

---

# 0.8.2 (62) · Ritocchi senza ricarica e compensazione FPS

FT-006. La schermata della build 61 si applica in diretta. Questa build riserva nello stesso LOAD 24 tracce di sincronizzazione aggiuntive per la traccia testuale, da riempire al bisogno con URL immutabili. Le regolazioni note e quelle che trovano uno slot libero usano EDIT_TRACKS_INFO, nel percorso diretto e nel proxy locale. A slot esauriti, o con alcuni sottotitoli grafici impressi sul video, si usa la procedura di ricarica dalla posizione corrente.

La correzione FPS è opzionale per le tracce esterne. Propone gli FPS della versione dei sottotitoli se presenti e permette di indicarli manualmente. Ridimensiona i tempi e i timestamp WebVTT in linea usando FPS sottotitoli / FPS video e mantiene come riferimento il punto TV. I tempi di tracce incorporate o prive di una correzione scelta restano originali. Test Swift locali di centratura, ricampionamento e allocazione immutabile passati. [Prova HTTP delle varianti registrate](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46202838052) e [build iPhone con regressioni](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46202774367) riuscite. IPA verificata sul commit `7b18fb3`, 69.666.321 byte, SHA-256 `3a143b1fb96f6b15c699cc521d3c3e952dabcf8fce9ba80eb9303a971c95fe2f`. Resta il collaudo su iPhone e Chromecast. Aggiornamento del registro annotato qui poiché l’API GitHub è bloccata dall’ambiente.

---

# 0.8.2 (61) · Sincronizzazione sottotitoli immediata

FT-006, rifinitura della sincronizzazione visuale sul branch `feat/subtitle-phrase-sync`. Tocco su una frase e pulsanti ±0,5 s / ±0,1 s applicano e salvano subito il ritardo. Gli aggiornamenti Cast si accodano alla richiesta in corso. Le modifiche rapide che richiedono una nuova finestra si accorpano prima di rigenerarla. La ricerca con lente è sempre in basso per le tracce testuali.

La centratura segue il clock della TV con il ritardo applicato, anche sulle prime e ultime righe. La ricerca la sospende. Scorrere a mano esce dalla centratura e il pulsante di posizione la riattiva. Il test Swift della timeline è passato, inclusi ritardo positivo/negativo, salti e pause tra frasi. Resta la verifica dell'interazione su iPhone e Chromecast reali. L'API GitHub è bloccata nell'ambiente, perciò il registro è annotato qui.

---

# 0.8.2 (60) · Sincronizzazione sottotitoli da una frase

Branch `feat/subtitle-phrase-sync` da `b7667f4`. Nuova voce proposta per il registro: FT-006, sincronizzazione visuale. Dalla selezione sottotitoli o da Opzioni tracce si apre l'elenco della traccia attiva. Le frasi mantengono i timestamp originali. La ricerca ignora maiuscole, accenti e spazi multipli. È possibile fissare il punto TV prima di cercare. Il tap allinea la fine della frase scelta al clock originale del ricevitore. Il ritardo resta in bozza finché non si preme Applica.

Regolazione disponibile a ±0,5 e ±0,1 s, entro ±300 s. Il ricevitore standard conserva al massimo 21 varianti per traccia. Gli scatti piccoli intorno al centro usano gli ID già registrati. Un valore fuori dalle varianti attuali ricentra il set con la procedura esistente e conserva la posizione. Le tracce grafiche hanno solo la regolazione numerica.

Test Swift locali di WebVTT, ricerca, allineamento e ID al decimo passati. [Build e regressioni iPhone 46200329498](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46200329498) riuscite sul commit `97067be`. IPA verificata, 69.630.006 byte, SHA-256 `425e6c9e18ddfe05298c4cc11e7940ede54604e9fd86e9a273a666a515782b29`, versione 0.8.2 (60) di app ed estensione, senza firma. Resta il collaudo su iPhone e Chromecast reali con tracce testuali esterne e incorporate. L'aggiornamento del registro richiede l'API GitHub, bloccata nel cloud.

---

# 0.8.1 (59) · Continuità Cast e attività in background · 2026-11-27

Branch `fix/background-battery-20261127` da `8e7ad98`. CB-001/002/004/009/014 implementati da verificare. Il distacco del mittente Cast conserva il produttore locale e la posizione confermata. La riconnessione attende uno stato recente del ricevitore. Mantiene il flusso se è ancora attivo, riprende lo stesso percorso se la TV conferma che è vuota e rispetta lo stop o un altro contenuto. I tentativi di connessione rallentano fino a una volta al minuto in background.

Il polling a riposo in background è disattivato. Una sessione diretta attiva viene controllata ogni 5 s mentre lavora in background. Il flusso locale conserva il controllo a 1 s. La batteria viene monitorata durante la sessione e le scritture di posizione e del progresso di sistema vengono saltate quando i valori sono invariati. Queste modifiche riducono attività periodica e scritture duplicate. Il consumo effettivo resta da misurare sullo stesso iPhone, con stessa sorgente e uguale durata, a schermo bloccato.

Regressioni Swift locali della politica di riconnessione e polling passate. Il commit applicativo è `dd71037c7e34555af8038f65f91a4544225340d8`. [Build iPhone 46009213346](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46009213346) riuscita, inclusi test di regressione e packaging. IPA 69.526.145 byte, SHA-256 `a3f1fbf9f7a32482729559be314dacdd767287c84bcde0e153b4f09f97a84d9e`. Verificate versione e build di app ed estensione, assenza di firma e ricevitore `CC1AD845`.

[Validazione nativa 46009213106](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46009213106): build simulatore, controlli di sistema, callback di sospensione Cast e 5/5 scenari gateway passati. Il controllo `captionSync` è fallito e la suite si è fermata prima di matrice e background.

Nella [prova mirata 46019778449](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/46019778449/job/140576104399) lo step `Verify transfer, pause, resume and cleanup in background` è riuscito. La sonda richiede il simulatore in background, almeno 60 secondi di trasferimento, pausa, ripresa e rilascio del motore. Lo step successivo di restituzione del JSON è fallito, perciò il job risulta fallito nel complesso e la durata esatta non è disponibile nel workspace.

Da convalidare su iPhone e Chromecast per cambio app, blocco prolungato, interruzione con recupero, posizione e pause. Il consumo richiede un confronto sulla stessa sorgente, distinguendo cast diretto e conversione locale. L'API GitHub restituisce 403 da questo ambiente. Gli esiti di CB-001/002/004/009/014 sono riportati qui per il registro condiviso.

---

# 0.8.1 (58) · Efficienza, continuità e sottotitoli · 2026-11-18

Candidata iPhone da `757e767d1fa954b9df45ad199e3625ca5694fc5b` su `fix/cast-energy-background`. Build unsigned e regressioni [44370789658](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/44370789658) passate. L'IPA ha 69.521.927 byte e SHA-256 `29368c479b68eeb405e509c7a376d4991bedefdfec4f736c4b2d76db68e3069a`. Verificati build 58 di app ed estensione, assenza di firma e provisioning per entrambe, `CC1AD845`, modalità `audio` e `processing`, bundle JS con licenza MIT. [Artifact CI](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/44370789658/artifacts/14459710978)

- **CB-014/019.** Modello Cast e codec guidano diretto, copia/remux o conversione. L'HEVC compatibile resta originale anche nel percorso che converte AAC multicanale in stereo. Il validatore fMP4 controlla sample entry e set di parametri HEVC. La fixture FFmpeg locale conserva i 24 pacchetti video byte per byte. I modelli ambigui usano il profilo classico. Il ranking H.264 orienta i tentativi senza cambiare una scelta manuale. Polling FFmpeg consolidato e sync Stremio accorpata. La diagnostica copiata include i campioni di batteria, temperatura, percorso e lavoro per sessione.
- **CB-005/006/010/017, storico CB-028.** Le durate indicizzate incomplete o incoerenti attivano il fallback FFmpeg. Le battute SubRip a durata nulla vengono isolate nell'estrazione. Le tracce testuali note possono essere aggiunte al primo caricamento del flusso locale e attivate quando pronte senza riavviare il produttore. Le varianti di ritardo locali vengono renderizzate su richiesta. Verificati test del proxy su CORS, richiesta anticipata e disponibilità tardiva. La corsa ASS a doppio lettore è sostituita da indice con limiti e fallback sequenziale. Riconosciuti PGS, DVD e DVB. Il semplice buffering non disabilita più la traccia.
- **CB-001/002/004/009/021.** Regressioni del ciclo di vita e typecheck dei controlli passati su [44370147550](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/44370147550). La patch successiva che ha prodotto l'IPA aggiorna il riferimento CORS. Il run nativo esteso dello SHA IPA è [44370789763](https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/44370789763). Vai al run per l'esito effettivo.

Stato IMPLEMENTATO_DA_VERIFICARE per i comportamenti cambiati. Restano il confronto energetico e termico 57/58 e la visione a schermo spento su iPhone/Chromecast reali. Il decoder VideoToolbox della ricodifica completa è disponibile nei test e l'abilitazione di produzione richiede misure su dispositivo. Per il video compatibile con CORS mancante resta attivo il remux locale. L'inoltro HTTP Range trasparente rimane un intervento separato.

---

# Verifica elenco addon — CB-032, 2026-11-06

IPA57 consegnata inchat; audit e build42196047379 passati, CB-031 IMPLEMENTATO_DA_VERIFICARE sul dispositivo. Nuova indagine sul soloComet inStremio: aperta sorgente del sito esistente bcc9ae0648741e55b82068d46994fcab9cc4e225, Siteappgprj_6ae4994e5e088191a83a4d06571ea4e9 versione13 pubblica, URLinvariato. Nessun edit/deploysito necessario eseguito.

Fatto: config.addons è cifrato nel link personale del sito; il Keychain nell’app non cambia quel link installato inStremio. Il codice interroga tutti i provider configurati e aggiunge una voce fallback per provider fallito/vuoto. Testsource-parity6/6 PASSATI (dueprovider, URLcondivisi,190fonti,limiti,risoluzione). Prova sintetica aggiuntiva: linkentrambi conTorrentio503 produceproviders[comet,torrentiofallback]; linkcreato soloComet produce[comet]. Nessuna richiesta upstream reale, nessun link/credenzialeutente acquisito.

Ipotesi piùprobabile: addoninstallato soloComet/vecchia configurazione o vista/cacheStremio; non diagnosticato con certezza senza descrizione del suo addon. Istruzione: sul sito inserire entrambi i linkpersonali, modalitàCastBridgeiPhone; prima installazione controllare «Configurato conTorrentio eComet», sostituire vecchioChromecastBridge inStremio. Entrare nell’app perconfigurareTorrentio nonmodifica l’addon giàinstallato. CB-032 IN_ANALISI fino al riscontro; non dichiarare unfixSite o cheIPA57 cambi elencoStremio.

Limite verifica: tentativo suitebridge+parity 25/26, unico testminificazione noneseguibile per rolldown assente; non è evidenza di bugmotore. Suiteparity isolata6/6 e prova mirata dueconfigurazioni passate. Nessun pacchettoSite, publish, browser o modifica audience/URL eseguiti. Storico sotto.

---

# IPA57 — compatibilità configurazioneComet, 2026-11-06

Prodotto58890dc0c3cfd18d97294b03491fc2d4ffe7cb6c, branchfix/menus-stremio-sync-20261106, PR10 draft. BuildiPhone/regressioni42196047379 SUCCESSO, job127819441095. HandoffTests: Torrentio normale/lite/stremio, Cometlegacy/moderno/base64URL/precedenza/malformed/assenzaRD/hostestraneo PASSATI. Nessun link/chiave personale acquisito, nessuna APIaccountRD usata. Utente conferma pannello nell’app e linkcopiati dagliaddon giàconfigurati inStremio.

CB-031 IMPLEMENTATO_DA_VERIFICARE. ParserComet56 accettava solo debridServices; upstream supporta ancora debridService/debridApiKey.57 segueprecedenza: arraynonvuoto prioritario, altrimenti legacy; arraymalformato rifiutato, HTTPS/host/regexchiavi invariati. Erroriparsing prefissatiTorrentio/Comet e distinti da validitàaccountRD. Nessunsalvataggio prima di validare tutti gli input. Formato effettivo utente non acquisito: difettolegacy provato, causa esatta da confermare con57. Workaround: configurare soloTorrentio/campoCometvuoto e usare fontiTorrentio. Vecchi linkpersonali vanno riprovati, niente rigenerazionechiave richiesta.

IPA0.8.1(57), app+estensione57 unsigned senza LC_CODE_SIGNATURE/profilo/firma propria, audio+processing/CC1AD845, risorsaJS e MITcompleto auditati.69499211byte; SHA2562eb64fed11db87a1a87ba11fc0f18db81a69cf59f67ad422839d717af3e87060. Artifact13491959244, run42196047379, ZIPdigest225b33105c37b79a4a630c015e3d5a0aa0497d73a4546e05b7f5bfc638307aca. Salvata perconsegna. Motore/menu/sync56 preservati; nessun merge/release.

Nuova segnalazione durante confezionamento57: nell’elenco sorgenti Stremio compaiono soloComet, Torrentio assente. È il percorso add-on/sito, distinto dal Keychainapp. Da indagare mantenendo progettoURL/visibilità correnti. Nessuna diagnosi certa ancora; non dichiarare che57 corregga l’elencoStremio. Verificare sorgente sito e aggancio provider, errori/fallback/filtri senza esporre configurazioni personali. Storico sotto.

---

# IPA56 — menu stabili e syncStremio verificata, 2026-11-06

Branch fix/menus-stremio-sync-20261106 da50eaf14f, PR10 draft. Menu55/860348cc: build42181327977 SUCCESSO. Prodotto56 f09b7e6d1aa9b41e9bca5af7774b0ad5c940bdd1; docae31daa8; buildiPhone/regressioni42182955539 SUCCESSO. Enginevideo/audio/caption54 invariato, salvo hook di sospensione del campionamentoStremio prima di seek/preparazione.

Riscontro utente: «Funzionano benissimo!!!» sulla54, CB-028 VERIFICATO perfunzionalità/attesa percepita; nessun tempo preciso misurato. CB-029 licenze completoMIT preservato. Replica nativa54 esatta42178072267 FALLITA: singolo quality-h2642997 eof=false/transportError=-1001.40codec+6captiondecode, first-load e backgroundoffscreen passati. Conservare distinta dalla suite runtime42177019979 SUCCESSO. Non attribuire il timeout a un cambiamento motore56; resta nelle voci trasporto/video esistenti.

CB-030 IMPLEMENTATO_DA_VERIFICARE: snapshot immutabile creato al tap, List equatable senza osservazioneCastController nel selettore aperto; righe/audio/subtitles ferme durante tick/estrazione. Entrambi ingressi rapidi/opzioni corretti; sourceRevision invalida/dismissa scelte obsolete. Azioni secondarie dopo dismiss, apertura sempre1tap. Build55 e56 compilano; nessuna prova fisica di scroll ancora ricevuta.

FT-004 IMPLEMENTATO_DA_VERIFICARE: fonti ufficiali Core3417c2e7 e Web55d8b334 confermano callbackposition→ExternalPlayerProgressChanged→libraryItem. Uso diretto del clock TV inCastBridge. Tempo guardato da movimento confermato/uptime, statusripetuti/pausa/seek esclusi, >70% oppure fine naturale; offset resta attuale alla soglia,0alla fine. Crediti cumulativi/sessione e ricevute persistenti; journal pre-PUT, readback primaACK, recupero di risposta persa/processkill e coalescenza che conserva invio attivo. Retrymetadata/appartenenza libreria freschi, conflitti conservativi; nessunCAS possibile. Modifiche al massimo ogni15s quando cambiano, pause/background/stop forzati; reteoffline pending protetta. Retrymanuale rispetta429.

Login esplicito «Collega e sincronizza» attiva sync. Accountgiàcollegato con syncspenta resta spento dopo upgrade: banner nelplayer «Attiva sincronizzazione Stremio». PreferenzeStremio mostrano pending e ultima verifica. Password non salvata, tokenKeychain, niente APIaccount reale eseguita nei test. Prova necessaria: attivazione se serve, progressodopo15s/pausa/uscita, serververificato e UIStremio ricaricata, soglia/fineepisodio, offline2episodi, conflittoaltrodevice.

Test56 passati: watchthreshold70%, pausa/statusripetuti/seek/suspend, bitfieldserie, legacyqueue, journalserialize/coalescenza, singolocredito, APIGet/Put/readbackcorretto e rifiuto success:true senzapersistenza; altre regressioni delbuild passate. I testAPI sono URLProtocol sintetici, non account reale. Docs/STREMIO_SYNC.md aggiornato. UIscroll e syncaccount da confermare, non considerarli già verificati.

IPA0.8.1(56), app+estensione56 unsigned senza LC_CODE_SIGNATURE/profilo/firma propria; audio+processing/CC1AD845, risorsaJS e MITcompleto auditati.69499525byte; SHA2568b94f1f5bf295f00336487875e8a69d464c54cd5c5a24403dbfd7a4434b3b723. Artifact13485783396, run42182955539, ZIPdigest19a8d22ddc3fa21fd692ce80e718d82bce4776f887756dfe05e921819c929580. Scaricata/auditata perconsegna inchat.55 è intermedia non consegnata;56 include entrambipatch. Nessun merge/release/Sites; prossimo passo collaudo dispositivo/account. Storico sotto.

---

# IPA54 candidata disponibile — CB-028/029, 2026-11-06

Pacchetto efbad5d1d6f6e1dbc1d6e5c84cc8979b439fe52b; runtime 5fb3e1cb358f25b006f697e024135dd6de4f25aa. Branch fix/captions-background-20261105, PR #9 draft. Build iPhone/regressioni finale42178072342 SUCCESSO; precedente42177019998 SUCCESSO. Lifecycle42177019965 SUCCESSO. Suite nativa runtime42177019979 SUCCESSO: beforeFirstLoad/consumedRejected/stoppedRejected/videoPreserved=true,42 varianti corrette con offset1.25 e ritardo30.5; ASS indicizzato/16SSA passati e background offscreen65.043s con pausa/ripresa/stop puliti. Replica automatica42178072267 sul solo commento licenza IN_CORSO, distinta dal test runtime passato. 53 nativa42139358480 SUCCESSO confermato.

CB-028 IMPLEMENTATO_DA_VERIFICARE: testo embedded completato durante engine.start incluso nel primo LOAD del candidato. Guardie source/stream/audio/sottotitoli/seek prima della promozione; nessuna sospensione fino alla pubblicazione. Proxy installa documenti su barriera breve della propria coda, preserva produttore caldo/URL/offset/ritardo e rifiuta dopo GET media o stop. HEAD non consuma. Fallimento testo conserva video e fallback esistente. Test HTTP/CORS/HEAD/consumato/stop passati nella build; prova nativa offset1.25/ritardo30.5 PASSATA nella suite completa42177019979.

IPA effettiva0.8.1(54), app+estensione54 unsigned (Mach-O senza LC_CODE_SIGNATURE, nessun profilo/firma propria), audio+processing, receiver CC1AD845, risorsaJS e MIT completo verificati.69438953byte; SHA25640b0f9f0f2153a69fc78ca647a7dc991c08b88f02f6181b933c657f23f29aba5. Artifact13484008030, run42178072342; ZIPdigest c4a2546fc49a1c2496bf4c7946532f1efe37c288fc1091635d2be8fe333db847. Scaricata, auditata e consegnata inchat come candidata.

CB-029 VERIFICATO: audit del primo artifact54 ha trovato solo attribuzione cortaMIT. Ora bundler include LICENSE completo nel commentoJS, riproducibilità byte-per-byte confermata. Il codice eseguito dall’IIFE è identico a5fb3e1cb; nessuna modifica di playback. L’annotazione storica53 «licenzeMIT incluse» era troppo ampia. L’artifact intermedio13482814846 non è quello consegnato. Firma preesistente nel framework ffmpegkit vendorizzato distinta dalla firma app/estensione, entrambe assenti.

Hardware53/54 ancora da misurare: Preferenze→Memoria locale→Svuota cache sottotitoli, RIAPRIRE puntata (per eliminare documento inRAM), scegliere seconda traccia inglese. caption_index_ready distingue fastpath; caption_first_load conferma un solo caricamento iniziale con testo. Nessun tempo TV promesso, nessun merge/release/Sites. Esito runtime nativo recuperato e PASSATO. Prossimo passo: misura hardware senza cache sulla stessa traccia; preservare i fallback e i vincoli di background. Storico sotto.

---

# IPA53 candidata disponibile — CB028 latenza, 2026-11-06

Prodotto94e2c740bc055c59a5bec925947d694b2a983088, branchfix/captions-background-20261105,
PR9draft. BuildiPhone/regressioni42139358470 SUCCESSO. Runtimefunzionale353a9232;
94e2c740 cambia solo fixture/testbenchmark (numero frame del muxer nativo), non
il codice prodotto. TestSDK/lifecycle42133853266 SUCCESSO sul ramo latenza.

IPA effettiva0.8.1(53), app/estensione53, unsigned, audio+processing/CC1AD845,
risorsaMKVSubtitleExtractor.js e licenzeMIT incluse.69432627byte,
SHA256 38e66e493092fcf00f232ad852a0d842f797e42ef9fde9d524089f258df4dedc.
Artifact13468280746, ZIPdigest sha256:cd13fd9904c68241d4cf4f6c0f68411a821c02dc0d8a4f66ca593b66d3e1b47b,
run42139358470. File scaricato/auditato e disponibile inchat come candidata.
Nativa completa sulla sorgente esatta42139358480 IN_CORSO: recuperare esito e
non dichiararla passata prima della conferma. Nessun collaudo hardware53.

Utente: seconda traccia inglese visibile su52 dopo56s. Risoluzione53:
-IndicizzazioneMKV (upstreamMIT cryguy/mkv-subtitle-extractor dbe77e997de9d305d2b45b237352a3dec51b5bb5),
Cues+blocchi verificati controNUMBER_OF_FRAMES dellaTrackUID, niente documenti
parziali. Headercluster VINT variabili supportati; batch≤256KiB, limiti perread/byte/
requests/tempo,206/ContentRange/size/validator e HTTPSredirect prima delbody.
-URLSessionDataDelegate perblocchi, bridgebinarioBase64 versoJavaScriptCore;
FFmpeg completo52 parte in parallelo, primo documento valido vince/cancellaaltro.
-Descrizioni originali conservate, preferenza sulle labelespliciteForced/Signs/Songs
se esiste alternativa stessa lingua; scelta manuale invariata. Nessuna deduzione
forced dal numero cue. Codecvideo/receiver/OpenSubtitles/account invariati.

Misure controllate: fixtureMatroskavalida8389226byte,328074byte letti/6requests,
prime/ultimecue verificate. Throttledserverlocale1655ms intero vs133ms indicizzato.
CLIJavaScriptCore finale: locale0.054s, HTTP0.034s (prima5.55s), suite0.197s con
badRange/200/cambiofile/oversize/troncamento e cancellationprima/inflight passati.
Non sono tempi della puntata privata. TestHTTP anteriore0.1sNode è distinto dal
percorso nativo; non usare il numero come promessa su iPhone/TV.

Failure intermedie2a192/7dc (42133853361/42136639560): fixture dichiarava7ma
muxer iOS ha omesso la battuta durata0, lasciando6pacchetti e6Cues. Exportfile
verificato conFFprobe e parser: con ilsolo tagcorretto6 il fastpath riesce. In94
gate invariato, statistica fixture corretta; nessun falsoPASSretroattivo.
Difetto separato upstreamassumeva headerclusteruguali: corretto e provato con
MKVvero2cluster diversi, stessi testi/tempiFFmpeg. Varianti superate annullate.

CB028 IMPLEMENTATO_DA_VERIFICARE. Per misurare: Preferenze→Memoria locale→Svuota
cache sottotitoli, riaprire stessa puntata e scegliere seconda traccia; escludere
anche il documento ancora inRAM durante una sessione giàattiva. Log sicuro
caption_index_attempt/ready/fallback con secondi/byte/requests/codici distingue
fastpath dafallback. Se indice mancante/incompleto resta lettura completa52;
il fallback non attende un timeout sequenziale. Nessun tempo fisso promesso,
nessun merge o releasepubblica. Checkpoint sotto storici.

---

# Candidata53 — priorità latenza sottotitoli (CB028), 2026-11-06

Utente conferma seconda traccia inglese visibile sulla52 dopo56secondi. Non più
un fallimento generale di conversione/consegna; prima traccia ancora non identificata.
Base28aa3b2 (checkpoint recuperato), codice52 preservato come fallback.

Nuovo estrattore indicizzato MKV: upstream cryguy/mkv-subtitle-extractor MIT,
commitdbe77e997de9d305d2b45b237352a3dec51b5bb5, sorgenti+bundler offline conservati.
AdapterJavaScriptCore/URLSession bounded; accettaASS/SSA connumeroCues/blocks uguale
alla statistica NUMBER_OF_FRAMES della TrackUID corretta; noContentEncodings,
noindiceparziale come documento completo. Richieste206/ContentRange/size/validator
verificate prima delbody, HTTPSredirectguard, max1MiB/range32MiB/2048requests/12s.
Il demuxFFmpeg completo parte in parallelo: vince il primo documento validato,
perdente cancellato; fallback non aspetta la scadenza del percorso rapido.
ConversioneASS52 invariata. Nessuna modifica video/receiver/account.

TestNode fixture8.389.176byte:295.148byte letti/4richieste, cue iniziale e finale,
indiceincompleto/statisticaerrata/range200 rifiutati. Serverlocale throttled:
1.613ms lettura intera vs103ms indicizzata; misura sintetica, non puntata privata.
TestJSC nativoCLI+URLProtocol e MKV reale con motoreapp aggiunti; CI da acquisire.
App/estensione53. Nome originale tracce visibile anche dopo promozione;
preferenza automatica evita labelespliciteForced/Signs/Songs se esiste alternativa
stessalingua; selezionemanuale e unicaForced conservate. Non dedurre forced da5cue.

Nessuna IPA53 ancora dichiarata pronta. Resta necessario collaudo stessa puntata
secondatraccia con tempo reale, seek, blocco/cambioapp. Non promettere tempi fissi.
CB028 IN_CORSO. Nessun merge/main o releasepubblica. Checkpoint sotto storici.

---

# IPA52: sottotitoli ancora assenti su TV — CB028 RIAPERTO (2026-11-06)

Nessuna nuova IPA o correzione hardware dichiarata. Prodotto52 resta74748b2;
HEAD documentazione4a0a598 prima di questo checkpoint. Suite esatta52
42120072440 ora SUCCESSO, distinta dalla prova hardware ancora fallita.

Nuovo log utente23:05:51→23:07:38UTC: catalogo16SSA, conversione completata
23:07:00.386 con3720byteASS/5eventi/dropped0 e454byteVTT. Promozioneembedded,
secondoLOAD daoffset265.600, clockvideo procede. Nessun erroreconversione.
Questo non dimostra completezza né visibilità della traccia suTV. Cinquecue
potrebbero essere forced/signs, una traccia sparsa corretta o estrazione interrotta.
Non scegliere una causa senza prova; nessun HTTPfetch/ack di attivazione texttrack
né intervallo cue nel log attuale.

Risposta utente al tipo traccia: Inglese-nelfile. Difetti accertati nel codice:
PlaybackPreferences.subtitle sceglie tracks.first per lingua senza distinguere
forced/full; trackLabel omette RDTrack.label e mostra lingua/numero soltanto;
embeddedSubtitleLabel perde anche il numero e descrizione originale dopo
promoteReadyEmbeddedText. CaptionCatalog ignora disposition.forced/default.
Questi difetti possono scegliere/nascondere una traccia sparse, ma non provano
che questa sia la causa del file privato. OffsetVTT viene correttamente ribasato
inEmbeddedMediaEngine.start; selectedembedded attiva kind2 conIDpresente.
Proxy serveVTT conCORS; manca evidenza del fetch effettivo in questo caso.

Prossimo passo hardware minimo: scegliere un'altra voce Inglese-Traccia…-nelfile,
diversa dalla prima e dall'alias estratto, attendere preparazione; verificare
visibilità. Evitare un'altra build a tentativi senza questo riscontro. Se fallisce
servono metadati sanitizzati forced/default+intervallo/countcue, stato GET VTT e
activeTrackIDs sul ricevitore; eventualmente sample originale autorizzato senza
credenziali. Poi correggere scelta automatica e nomi preservando selezione manuale,
lingua e OpenSubtitles. Nessuna scelta silenziosa basata solo sul numero5cue.
Issue1 riaperta con evidenze; nessun codice prodotto cambiato in questa analisi.

---

# IPA52 pronta — CB028 implementato, collaudo file privato richiesto

Prodotto74748b2a503188748fe03950e7be7fa7a1f59f83; branch fix/captions-background-20261105,
PR9 draft. Build iPhone/regressioni42120072427 SUCCESSO. Suite nativa completa
42118240017 su bdd3f160 SUCCESSO: independentCaptions.passed=true,
degenerateASS=true, sixteenSSA=true, complete/batch, font/CORS/cancellazione,
matrice codec/qualità/overlay e background65s con offscreen=true PASSATI.
Confronto bdd3f160→74748b2 verificato: solo licenza inclusa nel bundle e fixture/test
unitario (tempi centisecondi per portabilità FFmpegCLI); nessuna differenza nel
codice prodotto, CaptionFFmpeg/SubtitleDocument/integrazione nativa invariati.
La ripetizione automatica42120072440 sulla sorgente74748b2 è IN_CORSO e non
viene dichiarata passata. Non serve attendere una duplicazione per certificare
nuovamente il codice prodotto identico; recuperare comunque l'esito al prossimo giro.

IPA effettiva0.8.1(52), app/estensione52, unsigned, audio+processing,
CC1AD845, attribuzione Subtitle Edit presente nel bundle. 69381613byte,
SHA256 9fffa9d92bc300c51e418bd8457b210efc6c0f33ed81d3283c344c63c7945832.
ZIPartifact13458581190, digest sha256:9d2d62d16965de52c9f76c6ed3ff230af81262d99d23da85d40ff142d13935f6,
run42120072427, fino2026-11-12. IPA scaricata, verificata e resa disponibile inchat.

CorrezioneCB028: per ASS/SSA demux originale copy→parser eventi Swift adattato
Subtitle Edit MIT→WebVTT. Isola durate0/clock invalidi/commenti/disegni,
conserva dialogo/overlap/virgole, escape del testo e serializzazione dei tempi.
Nessun VTT incompleto servito come completo. Errori empty/document distinti da
exitFFmpeg; conteggi conversione senza testo/URL privati. SRT/WebVTT esterni,
codecvideo, receiver, seek50 e features49 preservati. UI/accountStremio invariati.

Limite: il difetto WebVTT è riprodotto con una fixture; causa esatta del file privato
utente non provata. CB028 IMPLEMENTATO_DA_VERIFICARE, riaperto dalla prova51.
Prossimo passo: stessa puntata/traccia su iPhone/TV e diagnostica2min se fallisce;
nessun risultato hardware52 dichiarato. Primo51 esatto42106877735 rimaneFAILURE
per offscreen simulatore, distinto dal nuovo successo nativo52. Nessun merge o
release pubblica. Checkpoint seguenti storici.

---

# Candidata52 — CB028 riaperto dopo prova hardware51

Base df38ad5, branch fix/captions-background-20261105, PR9 draft. IPA51 fallisce
ancora: catalogo16tracce riuscito, errore process successivo senza exit-code.
Non attribuire il caso originale a una causa non ancora provata.

Riproduzione concreta locale FFmpeg6.1.1: ASS con evento durata0 e \\N\\N
produce WebVTT non valido pur con exit0. Validazione51 scarta l'intera traccia.
Nuovo percorso: demux ASS/SSA originale (-c:s copy, -f ass), parser Swift
text-only adattato dal trattamento eventi Subtitle Edit (MIT, licenza inDocs),
poi WebVTT. Scarta commenti/disegni/durate0 ed eventi non interpretabili, isola
le anomalie per evento, conserva overlap/virgole, ordina i tempi, escapeHTML e
linee non vuote per evitare delimitatori VTT nel payload. Nessun parser generico
VTT reso permissivo; altri codec/media/receiver/OpenSubtitles invariati.
Diagnostica distingue exit FFmpeg, output vuoto, documento invalido e conteggi
conversione; nessun testo/URL privato. Dimensione/timeout/cancellazione conservati.
Test unitari e demux nativo suMKV con ASS problematico aggiunti. App/estensione52.

Prima suite esatta51 42106877735: caption indipendenti/sixteenSSA PASSATI,
righe audio/video decoder PASSATE; workflow FAILURE perché simulatore non entra
in offscreen (comando openurl fallito, background.offscreen=false). Non è un
passaggio della prova background né una regressione caption dimostrata.
Parent51 42106360183 resta SUCCESSO distinto. Non indebolire le asserzioni.

CI52 da acquisire; nessuna IPA52 dichiarata pronta. File privato originale
non disponibile: prova iPhone/TV specifica necessaria, CB028 IN_CORSO. Non toccati
accountStremio/altrefeatures. Non fare merge/main o pubblicazione release.

---

# IPA51 pronta — priorità SSA, CB027/028 (2026-11-05)

Prodotto620f7544e840cbeff128b425e650a80d0dd95d5a; branch fix/captions-background-20261105,
PR9 draft. Build iPhone42106877628 e policy/SDK42106877504 SUCCESSO.
Suite nativa completa42106360183 su6db6d31 SUCCESSO: sixteenSSA=true,
independentCaptions.passed=true, documenti completi/font/CORS/cancellazione,
gate video/audio/caption,35codec/qualità/background passati. CaptionFFmpeg,
CaptionModel e CaptionIntegrationValidation sono identici tra6db6d31 e620f754.
Unica differenza prodotto620: prima registrazione job quando l'handoff inizialmente
inactive diventa foreground. Questa parte compilata/testata SDK sul prodotto.
La ripetizione della suite completa sulla sorgente esatta42106877735 è IN_CORSO;
recuperarne esito nella prossima sessione. Non confondere fonti dei risultati.

IPA effettiva verificata: app/estensione0.8.1(51), unsigned, audio+processing,
receiverCC1AD845,69374568byte. SHA256
e1809e67f19a7b6017fb6fed0ed60ae8abefe6fb45f58238b74f3c34eecdc3ca.
ZIPartifact13452947597, digest ZIP sha256:d74fc911feedf4aa8aca8398d3f751363241dae6baefe48779d2a1ad2c035b00.
Download https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/42106877628/artifacts/13452947597
Fino2026-11-12; IPA estratta e resa disponibile nella chat.

SSA: header-only prima dell'analisi video, estrazione scelta isolata dalle alternative,
riconnessione HTTP temporanea bounded, exit code/state senza URL/log grezzi e retry
della stessa traccia daUI. TestCLI6.1.1 HTTPS503→success e403 senza retry passati,
distinti dal backend nativo. Originale privato con16SSA/HEVC4K non acquisito:
CB028 resta IMPLEMENTATO_DA_VERIFICARE, nessuna promessa che quel file sia risolto.
BG: consegna confermata per segmenti e residuo ricalcolato dopo seekback, clock
vecchi esclusi, rollback riallineato e diagnostica unità/ultimo progresso.
CB027 IMPLEMENTATO_DA_VERIFICARE hardware; progresso fermo prima della scadenza
è provato nel codice50, la causa precisa dell'expiry di iOS resta un'ipotesi.
Nessun heartbeat fittizio, rinnovo automatico, nuovo receiver o pagamento.
Fix50 e features49 preservati. Nessun merge su seek/feature/fix/main.
Registro issue1 aggiornato. Checkpoint seguenti storici.

---

# Candidata51 — priorità SSA e progresso background (CB027/028)

Base db3f114 / IPA50, branch fix/captions-background-20261105. Due riscontri:
-16SSA/HEVC2160: fallimenti probe/proccess prima del testo; causa originale non
ancora provata. Catalogo header-only con fallback analizzato, scelta singola
anziché batch alternativo, recupero HTTP temporaneo bounded, codici d'uscita
sanitizzati e retry della stessa traccia visibile senza cambiare sorgente.
-Seek2061→556: BackgroundPlaybackWork ignorava le posizioni sotto start1952 e
pubblicava progresso fermo. Ora conta consegna confermata per segmento, rebase
non guadagna unità e aggiorna lavoro residuo; clock vecchi/preparazione esclusi.
Rollback riallinea l'anchor precedente. Log completed/total/tempo da ultimo
progresso a cadenza snapshot e prima di expiry. Nessun heartbeat fittizio,
nessun rinnovo automatico dopo expiry, posizione originale50 preservata.

Test previsti: regressioni tempi reali e16SSA, vero backend iOS/probe/estrazione,
SDK e buildiPhone. App/estensione51. Da acquisire risultati prima della consegna;
nessuna IPA51 ancora dichiarata. Il file privato non è stato acquisito e un test
sintetico non certifica quel caso, né la causa precisa della scadenza di iOS.
Nessuna finestra VTT parziale servita come documento completo. Receiver gratuito,
OpenSubtitles e decoder invariati. SyncStremio non modificata: login separato
dal toggle, come documentato nella issue1. Nessun account reale usato.

---

# IPA50 pronta — CB025/026, 2026-11-05

Sorgente prodotto750ad1d06c8c6e708a21c571e96797931170dc3e; branch fix/seek-burst-20261105, PR8 draft.
Build iPhone/regressioni42101551169 SUCCESSO, lifecycle/API42101551139 SUCCESSO.
Nuove regressioni per tempi reali della raffica, intent superati/stop e offset.
Pipeline codec48 invariata; non rieseguita la matrice nativa completa.

IPA effettiva verificata localmente: app/estensione0.8.1(50), unsigned,
audio+processing, receiverCC1AD845. 69375547byte,
SHA256 6d4874d3b3a219318cd3af8bb75aebcad7584384e4b3851e52e1a4a99c2fc8f5.
ZIPartifact13448728918, digest ZIP sha256:b53471f696e7e8a846d501be21bd1a18b32ec32d446ddcd9dbd08f32d671d02a.
Download https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/42101551169/artifacts/13448728918
Artifact fino2026-11-12; IPA estratta e resa disponibile nella chat.

CB025/026 IMPLEMENTATO_DA_VERIFICARE su iPhone/TV: 4tap+30→+120 e cambio
direzione durante prepare/LOAD, pausa/stop, tracce e ripresa dopo expiry.
Nessun candidato preparato superato deve inviare LOAD. Un LOAD già inviato al
ricevitore non può essere retroattivamente annullato con certezza: il nuovo
target non attende più che quel LOAD raggiunga PLAYING prima di prepararsi.
L’offset posseduto dal LOAD sopravvive all’encoder; sospensione/nonloaded escludono
capture e callback tardive. Nessun nuovo job automatico dopo expiry; la causa
della scadenza di sistema non è dimostrata. Features49 preservate.
Registro issue1 aggiornato, nessun merge su feature/fix/main compiuto.
Checkpoint sotto storici; non dichiarare collaudo fisico50 o consumi migliorati.

---

# Candidata50 — seek rapidi e timeline dopo expiry (CB025/026)

Base446ea0d / IPA49, branch fix/seek-burst-20261105. Riscontro hardware49:
4tapforward2124.859→2244.859, ma LOADintermediooffset2184.859 e solo dopo
nuova preparazione2244.859; expiry poi salva0.850 relativo al posto di2123.731.
Non attribuire la causa di continued_expired a RAM o a un fatto non provato.

Patch: debounce trailing300ms con generazione intent, cancellazione prepare/LOAD
locali superati, guardia prima di installare il candidato e completamenti obsoleti
esclusi. Il dispatch locale non attende più il primo LOAD/conferma per elaborare
l'ultimo target. Play/pausa e tracce mantenuti. Offset originale posseduto dal LOAD
ricevitore, non dall'encoder; capture escluso durante sospensione/nonloaded e
callback trasporto obsolete escluse. Nessun nuovo job automatico dopo expiry.

Test policy con tempi reali della raffica, cambio direzione e nuove richieste
mentre prepare/LOAD precedenti sono attivi, invalidazione/stop e mapping originale
alla ripresa. CI regressioni/API e buildiPhone da acquisire. App/estensione50.
Pipeline codec e decoder invariati; nuova prova iPhone/TV indispensabile.
Registro canonico issue1; nuove funzioni49 preservate, nessun merge sufix/main.

---

# IPA49 compilata — selettore episodi e attesa autoplay, 2026-11-05

Sorgente prodotto40dfd8eba5d3e44cd3e8f4efc944849d2e49d1ef.
Branch feature/episode-picker-20261105, PR7 draft verso fix/playback-recovery-20261103.
Build iPhone e regressioni42059128287 SUCCESSO; lifecycle/API iOS42059128067 SUCCESSO.
Artifact IPA13430746684, ZIP68772212byte, digest ZIP
sha256:3fcfb7a2e86b402f76f9447a6fa6db95e6ee9524eab59813b4fa813c887b818a.
Download: https://github.com/DonPick98/stremio-cast-bridge-ios/actions/runs/42059128287/artifacts/13430746684
Disponibile fino2026-11-12. Estrarre CastRemote-unsigned.ipa dal pacchetto ZIP.
Non confondere il digest ZIP con quello dell'IPA interna. Nessun audit binario
aggiuntivo effettuato; packaging e controlli previsti nel workflow passati.

App/estensione impostate0.8.1(49) nel progetto. FT001/002/003 implementate da verificare:
selettore stagione/puntata, countdown0/5/10/15s (default0), Avvia ora/Annulla.
La riproduzione manuale annulla anch'essa l'attesa; in background serve lease valida.
Tutte le regressioni build passate, incluso Stremio/offline, lingue/caption,
cataloghi, preferenze/reset, resolver, hosting e receiver. Nessun nuovo collaudo
di queste feature su iPhone/TV. Pipeline media48 invariata; non rieseguita la
suite nativa dei codec in questa iterazione. Nessun merge su fix/main compiuto.
L'utente conferma background e controlli iOS nella versione già in uso, fps finora:
preservare quei riscontri senza estenderli ai nuovi passaggi episodio.
Registro canonico issue1 aggiornato; restano contesto origine, personalizzazione
restante, sync/account e updater stabile/in-place. Checkpoint sotto storici.

---

# Iterazione49 — selezione puntata e attesa autoplay (FT-001/002/003)

Base prodotto 05b8bed / IPA48, branch feature/episode-picker-20261105.
L'utente conferma ora continuità in background, fps rilevati finora e ritorno
dei controlli iOS. Non equivale a ogni scenario di interruzione/recupero né
alla chiusura del probe intermittente CB024. Preservati Now Playing nativo,
receiver CC1AD845 e pipeline media48. Nessuna nuova ActivityKit personalizzata.

Nuovo: elenco stagioni/puntate dal catalogo validato esistente, selezione diretta
anche fra stagioni usando la stessa preparazione transazionale della navigazione.
Nessun episodio inventato; speciali secondo preferenza. Puntata corrente marcata.
Attesa autoplay facoltativa 0/5/10/15s, default immediato conservato; si attiva solo
alla fine confermata e per il prossimo episodio già ammesso dalla policy esistente.
Avvia ora/Annulla, deadline monotona, token invalidato prima dell'avvio e su reset,
stop, cambio fonte/episodio o ritorno a Stremio. Lease UIKit limitata per l'attesa;
alla scadenza annulla, nessun rinnovo o garanzia background illimitato.
Disattivare autoplay annulla l'attesa. Le modifiche alla durata valgono dal
passaggio successivo. Codec, fps, qualità e preferenze tracce invariati.

Test policy: destinazioni valide/stessa serie, buchi, invalidi, ritardo/default/reset,
wake tardivo e contesto cambiato. CI regressioni e build iPhone da acquisire;
non dichiarare IPA49 pronta prima della build. App/estensione impostate49.
Restano collaudo due episodi e picker su iPhone/TV, contesto origine app/web,
tema/accessibilità/profili conversione, sync account e updater stabile/in-place.
Registro canonico issue1. Gli altri checkpoint sotto sono storici.

---

# Candidata48 — gate testo passato; correggere fallback VP8 troncato

18fef57/42017281562/artifact13409969866: gate testo integrato bounded PASSATO
210frame, identità79..90, audio440Hz/stereo, delay+0.5s e cleanup. Tutte35 righe
matrice e6pixel-caption PASSATE; background65.039s/7.87MB e controlli PASSATI.
Suite complessiva FAIL al quality vp82997: timeout -1001 e soli102/120frame,
WebM incompleto. Non era un semplice ritardo da ignorare. Gate seek e quality
successivi al decodecheck non eseguiti in CI: verificare senza abbassare soglie.

Nuovo: softwareVP8 passa anch'esso a FFmpeg/libvpx, con drain encoder e EOF
esplicito. Mantiene Vorbis192k/stereo; preferisce libvorbis se disponibile, altrimenti
encoder Vorbis nativo con flag experimental esplicito. Encoder disponibili letti
via API C pubblica della versione pinned, senza ipotesi sulla build. Il gate testo
ora copre anche VP8 con clock, audio, pixel e cleanup. Nessuna nuova IPA pronta;
47 resta ultima consegnata. Serve nuova suite prima di promozione/IPA48.

---

# Candidata48 — rendering testo FFmpeg/libass con documenti bounded

Prototipo locale iOS ca0aa416 /42015146268/artifact13409701754: libass PASSA gate
rigoroso con210frame/210, prime identità79..90, gap42ms. Le quattro varianti VLC
sul backend video non hanno completato prepare (nessun confronto frame lì);
i risultati VLC affidabili restano ddbeb9b con basebackend. Non attribuire a
sola microprecisione la soluzione. CLI locale: anche VTT completo, stile e delay
+0.5s passati (pixel quiet/on/quiet) con210frame e timeline corretta.

48 usa il backend LGPL video pinned v0.11.2, SHA772310d94274a5721e302960bc3f6aab706115409cb03dd2839d67fd4f718891.
Primo percorso FFmpeg anche per testo integrato. Prima estrae/cache documento
completo1MiB con timeout120s, catalogo2MiB e font bounded12MiB/8file; selezione
convalida indice/codec/lingua. Renderer riceve soltanto file VTT/font locali privati;
nessuna riapertura URL remoto nel filtro. Rispetta stile e shift timeline/delay,
con riavvio e cache-key aggiornata per modifiche delay. Directory rimossa dopo
rilascio backend, anche stop/errori. Percorsi sidecar/OpenSubtitles restano.

Nuovo gate text-overlay: identità completa, testo negli intervalli attesi con
+0.5s, tono440Hz/stereo e cleanup. Suite nativa completa sul branch test; NON
promuovere a fix o consegnare48 prima di gate estesi. IPA47 resta ultima consegnata.
Il gate seek originale non è allentato. Default receiver invariato, nessun deploy.

---

# CB009/021 — nessuna variante VLC supera il gate, prova libass locale

Esperimento ddbeb9b /42012879991/artifact13407854195: baseline e decoder software
212frame, gap125.125ms, prime identità73,73,77,77; clock fine elimina duplicati
ma conserva73,75,77 prima del target79, gap83.416ms. Quattro output catturati,
nessuno passa checkOverlaySeek: nessuna variante attivata in produzione.
Nativo47/42010715495 concluso FAIL allo stesso seek; background65.036s/8.26MB,
probe23.976 e controlli nativi passati, artifact13406869574. IPA47 invariata.

Seconda prova: workflow seek-probe richiede CAST_ENGINE_ASS_TEST=1 solo durante
pod install; Podfile normale continua a usare il backend base originale. Variante
LGPL video v0.11.2 con SHA256 del release asset verificato, per libass. Nuovo
trial usa soltanto fixture locale sintetica con subtitles filter e seek FFmpeg,
riporta timeline originale al renderer prima di ribasare. NON è una funzione
remota pronta: serve poi estrazione locale bounded/cache/fonti/font/style/delay,
licenze distribuite e gate estesi prima della produzione. Nessuna nuova IPA48.

---

# CB009/021 — esperimento seek isolato, prodotto invariato

Da a5f8fb2 / IPA47. Nuovo workflow seek-probe sul branchtest confronta baseline,
decoder VLC software, clock encoder microsecondi senza filtro fps e combinazione.
Opzioni attivate esclusivamente CAST_ENGINE_TESTING. Nessuna modifica alla IPA47
né attivazione di queste opzioni in release. Quattro output sintetici con identità
di frame; checkOverlaySeek rigoroso esistente senza soglie modificate. Catturare
seek-trial-checks.json e log; successo job richiede un candidato che superi il gate,
ma non sostituisce la suite di accettazione produzione e i test audio/sottotitoli.
Non dichiarare correzione prima di risultati e validazione estesa del vincitore.
Nativo47/42010715495 ancora in corso alla ripresa. Registro commento6655856545.

---

# IPA47 pronta — episodi Stremio integrati

Commit ccbdc0e1494b09b032c91fa7e1321ec3c59f8722, branchfix e PR2 draft.
PR5 risulta integrata per avanzamento del branchfix. iPhone42010715581 SUCCESSO;
policy/SDK42010715369 e documenti sottotitoli42010715354 PASSATI. Artifact13406658794
estratto: app ed estensione0.8.1(47), receiverCC1AD845, audio+processing e namespace
BG verificati. Stremio-Core.txt incluso nel bundle, identico al notice MIT.
IPA unsigned33540315byte, SHA256
38416c171159efe7fdb402a6e2b912a2a7b8081f6c2dfa53e006bd238b283fcd,
CastBridge-0.8.1-47-unsigned.ipa disponibile nella chat. Nessun ID privato qui.

Comprende ottimizzazioni46 + parser titoli/name e ordine speciali Stremio + blocco
autoplay stagione regolare→speciali. Entro speciali e manuale conservati. Test
passati; FT001/002 da collaudare sulla serie reale, supporto ancora IMDb/Cinemeta.
Nativo47/42010715495 ancora in corso al checkpoint: acquisire risultato/artifact.
Ultimo completo46: offscreen65.184s/probe23.976/decodertrial passati, FAIL seek
212/210frame e125.125ms. CB009/021 restano aperti, pipeline media invariata in47.
Nessuna garanzia di consumo/buffering/continuità fisica da test simulatore.

Residui di sviluppo: contesto origine app/scheda/PWA nel contratto handoff;
personalizzazione tema/accessibilità, eccezioni e profili conversione; canale
release stabile per updater. Sync account e installazione SideStore in-place da
collaudare. Ranking sorgenti, salto10/15/30/60s, cache clear e priorità sottotitoli
interni/esterni/solo esterni già presenti (inventario issue aggiornato).
Priorità successiva: CB009/021 seek, poi fonti sottotitoli originali e collaudo
background/buffering/energia su iPhone+TV. Non chiudere quei criteri senza prove.

---

# Iterazione47 — episodi compatibili Stremio e confine speciali

Base6591e9d, include patch120adda parser e ordine speciali, test42009722543 passati.
Nuovo: autoplay da stagione regolare non entra negli speciali; navigazione manuale
conservata e autoplay speciale→speciale consentito con data trascorsa. Stremio Core
next_video è il riferimento, senza importare tutto il runtime Rust. La politica
conservativa per data assente resta invariata. Licenza MIT aggiunta alle risorse
app della IPA. App/estensione47. Test nuovi, build iPhone/native ancora da eseguire.
Ultima IPA consegnata46; non dichiarare47 pronta prima di acquisirla. Registro
issue1 commento avvio47; FT001/002 restano da collaudare con sorgente reale.
CB009/021 seek, CB014 energia, CB001 background fisico ancora aperti.

---

# FT-001 — patch Stremio Core verificata nei test, commit120adda

Workflow42009722543 SUCCESSO: alias name/titolo assente/priorità title, ordine
speciali, navigazione, policy/diagnostica e typecheck SDK. Issue #1 aggiornata.
Patch in PR separata dal branch test verso fix, draft; non ancora nella IPA46
energetica. Prima della nuova IPA aggiornare build oltre46. Collo di bottiglia
reale Cinemeta/rete e fonte utente da collaudare; non dichiarare risolto il suo
caso. Autoplay con data assente resta conservativo; bingeGroup già implementata.

---

# FT-001 — compatibilità Stremio Core, in verifica

Confronto con Stremio/stremio-core 3417c2e7: Video accetta name come alias di
title e titolo mancante. Il nostro decode sintetizzato richiedeva title per ogni
voce, invalidando tutto il catalogo anche con un solo episodio senza titolo.
Parser Swift ora compatibile; ordinamento stagione zero in fondo come upstream.
Attribuzione/licenza MIT in ThirdPartyNotices/Stremio-Core.txt. Test sintetici per
alias, assenza titolo e ordine speciali. Da eseguire CI; nessuna prova della fonte
privata né garanzia che il suo errore di rete/catalogo sia risolto. Stessa bingeGroup
già usata per la sorgente successiva; non importato l'intero core Rust.

IPA46 resta la candidata energetica già compilata: questa patch successiva va
verificata prima di incorporarla in una nuova IPA. Mantenere confronto A/B 45/46.

---

# Build 46 pronta — CB-014 implementato, consumo fisico da verificare

Commit prodotto: 9127bddf7f0368761ed6eab6505f4fc1835833af, PR #2 draft.
Build iPhone 41993979997 e policy/SDK 41993980048: SUCCESSO. IPA unsigned
CastBridge-0.8.1-46-unsigned.ipa, 33537710 byte, SHA256
 aeb1c479ffe662b197847dc2683ab5bb3c724fdf297441f0531c499b4dc81d56.
App ed estensione 0.8.1 (46); background audio/processing e namespace BG verificati.
File disponibile nella chat; nessun identificatore privato da pubblicare qui.

Nativo 41993979995: compilazione/regressioni passate, report completo raccolto
(artifact 13399957680). H264 offscreen 65.184s / 7536313 byte, pausa/ripresa e
cleanup PASSATI. Now Playing, sessione primaria e rilascio preparazione PASSATI.
sourceCadenceProbe: 23.976023976 fps, fixed=true, PASSATO sul backend incorporato.
Trial decoder: entrambi 96 frame, identità e tempi corretti, SSIM 1. CPU processo
simulatore 5.726s baseline / 4.073s richiesta VT: dato esplorativo, ordine fisso,
non misura batteria e non prova hardware. Decoder della IPA resta invariato.
Suite nativa complessiva FAIL al difetto preesistente seek: 212/210 frame,
gap 125.125ms, identità iniziali 73,73,77,77 invece 79. CB-009/021 ancora aperti;
nessun gate allentato. Il fallimento non riguarda le policy energetiche nuove.

CB-014 IMPLEMENTATO_DA_VERIFICARE; issue #1 aggiornata con codice, prove e limiti.
Prossimo passo: confronto fisico 45/46 stesso video/tracce/rete/durata e schermo,
conferma pausa/seek/cambio app/blocco e nessun lavoro dopo stop. Nessun risparmio
percentuale o correzione del seek dichiarati. Vedere Docs/ENERGY.md.

---

# CB014 — ottimizzazioni batteria build46, 2026-11-05

Ridotti gli aggiornamenti ridondanti Now Playing (2s foreground / 10s background),
con pubblicazione immediata per comandi, seek, stato, tracce e lifecycle. Il clock
nativo avanza autonomamente. Timer salute invariato 1s con tolleranza 100ms.
Diagnostica ordinaria raggruppata 2s; errori, recuperi e flush lifecycle immediati;
nessuna riscrittura di dati invariati. Contatore writes per lancio, non I/O fisico.
Nessun cambiamento a qualità, codec, frame, soglie recupero o sessione audio.

VideoToolbox decoder soltanto CAST_ENGINE_TESTING: confronto sintetico 4s contro
baseline, CPU processo/simulatore, identità 96 frame NTSC, gap <=1.5 frame e SSIM
>=0.98. Decoder prodotto invariato. Test locale CLI dei gate passato per controllo
valido, frame mancante respinto e decoder sperimentale indisponibile. Workflow YAML
/shell validi. Policy/diagnostica Swift e build iPhone/native ancora da eseguire.
Raccolta evidenze anche in errore simctl; apertura Safari limitata a 20s senza
saltare l'asserzione offscreen. Vedere Docs/ENERGY.md per limiti e protocollo A/B.

Issue1 CB014 IN_CORSO. Archivio esatto corpo precedente verificato nel commento
6652854175 prima di accorciare la sola cronologia. Non dichiarare risparmio batteria
senza confronto reale iPhone. Ultima IPA consegnata resta45 finché46 non compilata.
CB009/021 seek ancora aperti: il gate rigoroso preesistente resta invariato.

---

# Audit batteria CB014 — 2026-11-05, nessuna modifica prodotto

Segnalazione privata di consumo da verificare mediante confronto A/B.
Non pubblicare screenshot o metriche personali della schermata Batteria.
Audit349e37a: H264VTencoder giàpresente, decoderVT nonrichiesto esplicitamente.
Profilare decodificahardware controsoftware evalidateframe/subtitle/background;
non assumere accelerazione semprepiùefficiente (copie/formati possono costare).
Timerstato1s senzataleranza, monitor50/100ms e flushlog300ms: candidati a batching
prima di abbassare qualità o indebolire recuperi. Packetcopy/fonti compatibili e
sottotitoli separati giàprioritari. Misurare stesso telefono/sorgente/durata/rete,
schermobloccato/altreapp/temperatura, A/Benergia e attivitàresidua dopoStop.
Nessun codice prodotto cambiato o risparmio verificato qui. CB014IN_ANALISI,
issuecomment6652335647 e relativo dettaglio aggiornati; corpoissue65205char,
archiviare con verifica prima della prossima append lunga preservando storia.

Nativo45/41916741542 ora conclusoFAIL: compilazione/regressioni passate, poi
CoreSimulator errore405/NSPOSIX60 aprendoexample.com pertestoffscreen; nessun
artifactraccolto. Non interpretare comeasserzionefpsfallita, ma sourceCadenceProbe
/matrice45 nonverificabili daquelrun. Commento6652369269. Serve retryjobfallito e
raccoltaevidenze anche quando simctlopenurl fallisce. Nativo44resta ultimo report
completo: controlli/configaudio eH264background PASSATI, distinto seek125msfallito.
UltimaIPAconsegnata45 noncambiata. Nessuna nuovaIPA o ottimizzazionebatteria.

---

# IPA45 pronta — framerate e player nativo, 2026-11-04

Sorgente349e37ade48e5a71be8f4e0795facbc773e8e1e8, branchfix ePR2 draft.
iPhone41916741549 SUCCESSO, artifact13365990544 estratto/verificato: app e
estensione0.8.1/build45, receiverCC1AD845, backgroundaudio+processing e namespaceBG.
IPA unsigned33533340byte,SHA256f09f626f6b253d26caba656d59cc0ab60ea2e4b739c8cb0bc78bc4d10af22cc4,
CastBridge-0.8.1-45-unsigned.ipa disponibile nella chat perSideStore. Include44.
Nessun identificatore privato della chat necessario nel repository pubblico.

Policy/SDK41916478271 PASSATI sulla logica/parser3e3f129; unica modifica dopo
349e37a rendeCFR soltanto il capfps giàprevisto. CLI6.1.1 fixtureHEVCprobe24000/1001;
H264software48/48frame/2s a24000/1001, cap60→30 produce60frame/2s. Build45 app
completa passata. Nativo45/41916741542 in corso: acquisire sourceCadenceProbe
(reale backend HEVC1080NTSC), matrice e gate esterni. Non attribuire questi test
locali al codificatore iPhone né dichiarare FPS/scatti della fonteprivata risolti.

Native44/41913763082: systemMediaControls,systemMediaSessionNonMixable,
preparationAudioMixesAfterClear tuttiTRUE; H264offscreen65.096s/7.34MB PASSATO,
pausa/ripresa/cleanup. Run complessivoFAIL al gateVLCseek212/210frame,125.125ms,
identitàiniziali73,73,77,77 invece79. Nessuna sogliaallentata. CB009/021 aperto.
CB011 e nuova patchFPS IMPLEMENTATO_DA_VERIFICARE suhardware. Ricaricare stessa
fonte: guardare metadata cadence ffprobe/fps/status eFPSUI; provare fluidità,
seek/tracce/background e player nativo (senza vecchiaActivityKitcustom).
Screenshot segnala anche catalogoepisodi indisponibile, FT001/002 ancora aperto.

Questo checkpoint sul branchtest evita unnuovo buildmain solo documentale;
integrare dopo nativo45 conHEADfresco. Issue1 resta canonica, prossima append
richiede archiviare partecronologia (corpo vicino limite65k), senza perdere storia.

---

# Framerate VLC mancante — build45 candidata, 2026-11-04

Nuova segnalazione: fpsnonrilevati perHEVC1080 e lievi scatti. UIzero non prova
FFmpeg30fps: percorsoH264 usa già passthrough.45 aggiunge FFprobe bounded solo
conmetadataVLC invalidi, razionaliavg/r, compatibilitàcodec/dimensioni, primaV
noncover, cancellazione/8s/8MiB, niente scaninterofile. Dati aUI eVideoFormat,
nessunCFRVLC seavg/nominale mancano o discordano. GOP2s arrotondato48 a23.976,
60 a29.97. Nuova policytest e proberealeHEVC1080NTSC per libreriainclusa.
Docs/VIDEO_CADENCE.md. Caso privato non acquisito: FPS e fluiditàTV da collaudare.
CB012/019/021 aperti, gateframeidentity/seek invariato. Preservare44nativeplayer.

IPA44 già pronta e salvata:app/estensione44, iPhone41913762920 SUCCESSO,
33524997byte,SHA256a1aae4f9f39eeeaf190648dd90cd439367d38abf31c1ce7b516117b2286fad59,
IPA disponibile nella chat. Consegna finale45 può sostituirla
se la nuova build è pronta; non dichiarare testhardware o IPA45 prima di averla.
Nativo44/41913763082 prosegue (cancel-in-progressfalse);45 si accoda. SDK/audio
44 passati41913225071/41913762952, probeLockScreen runtime ancora da acquisire.

---

# IPA44 consegnabile — player nativo iOS, 2026-11-04

Sorgente9ec71a96dff312bd536e9308e9577eb25158e7bd su branchfix e PR2 draft.
iPhone41913762920 SUCCESSO, artifact13363183457 estratto: app eLiveActivity44,
0.8.1, audio+processing/BGnamespace/receiverCC1AD845 verificati. IPA33524997byte,
SHA256a1aae4f9f39eeeaf190648dd90cd439367d38abf31c1ce7b516117b2286fad59.
FileCastBridge-0.8.1-44-unsigned.ipa salvato perSideStore:
IPA disponibile nella chat. Non sostituire il link con43.

SDK/policy41913225071 e41913762952 PASSATI.44 appcompilata con vere dipendenze;
checkrapidoMediaPlayer/AVAudioSession/ActivityKit controSDK iOS16.1 usa solo
helperVLCimmutato stub, non prova visibilitàLockScreen. Nativo44/41913763082 in
corso alcheckpoint; leggere risultati, in particolare systemMediaSessionNonMixable
preparationAudioMixesAfterClear/systemMediaControls e background.44 pulisce custom
pregresse e non ne crea più; BGjob di sistema resta distinto, nessuna garanzia
che iOS mostri sempre questo player quando altre app riproducono audio.

Native43/41910000713 concluso: H264offscreen65.128s PASSATO,7798457byte,
1966080byte dopo50s, pause/resume ecleanup riusciti. Run globaleFAIL al gate seek
VLC:212/210frame,gap125.125ms, immagini73,73,77,77 prima di79. Non allentare gate.
CB011 IMPLEMENTATO_DA_VERIFICARE, ancora necessaria prova fisica delplayer nativo,
progressoscrubbabile/pausa/salti, vecchia scheda scomparsa e servizioBG preservato.
CB009/021 distinto aperto. Questo checkpoint solo branchtest per evitare nuove
buildmain inutili mentre nativo44 gira: integrare dopo risultati confreshHEAD.

---

# Player nativo iOS — build44 candidata, 2026-11-04

CB011 riaperto da screenshot43: scheda progressoBG presente, vecchia ActivityKit
custom ancora mostrata e playerNowPlaying assente. Causa concreta nel codice:
CastAudioSession sempre.mixWithOthers; AppleWWDC2022/110338 richiede categoria
nonmixable per eligibilityNowPlaying. Non basta pubblicare metadata. La causa
non è la schedaBG in sé. Non pubblicare screenshot o suoi titoli/notifiche.

44: ownernow_playing anche conproducerlocale, categoria.playback nonmixable
prima di metadata; worker solo preparazione restamixable e torna tale alclear.
VecchieActivity custom chiuse all'avvio pertipoCastActivityAttributes; nessuna
nuova richiestaActivityKit, rimosse UIduplicata e opzioneinattiva. Il vecchio
bundlewidget rimane per compatibilità aggiornamenti, non viene riattivato.
Scheda BGContinuedProcessing di iOS43 conservata: non è il player multimediale.
Audio altrui può essere interrotto attivando una sessione primaria; iOS può dare
il player a un'altra app quando ne parte l'audio. Collaudare cambioapp/interruzioni.

Verifiche44: nativeprobe aggiunge assertcategoria nonmixable/metadata/seek e
ritorno mixable dopo clear conworker vivo. FastSDK typecheck classeproduzione
contro vere APIUIKit/AVFAudio/MediaPlayer/ActivityKit (soloVLChelper stub non
modificato), oltre a regressioni43. Non equivale alla visibilitàsuLockScreen.
Build44 e collaudo fisico da acquisire. Nativo43/41910000713 prosegue: workflow
nativo ora cancel-in-progressfalse conserva la cattura in corso e accoda44.
Policy/typecheckcompletoSDK iOS16.1 PASSATI41913225071; solo helperVLC invariato
stub nelcheckrapido, nessuna visibilitàLockScreen dichiarata.

---

# IPA43 pronta per collaudo background — 2026-11-04

Codice390685200eb596b1e04b5411197497bd9a23faa0 integrato in
fix/playback-recovery-20261103, PR2 draft. iPhone41910000846 SUCCESSO,
artifact13361499222: app e LiveActivity0.8.1/build43 verificate, receiverCC1AD845,
UIBackgroundModesaudio+processing, BGpermessoapp.example.castbridge.*.
IPA33535961byte, SHA25658cd10235dbb246fa137e1ef00ae1f206b3d784b0637d1d495bd6c82c46af1f6.
App senza firma/provisioning; pronta perSideStore, salvata come
CastBridge-0.8.1-43-unsigned.ipa, IPA disponibile nella chat.

Policy e veri adapterSDK passati41909937728 e41910000770. Regressioni della build
complete passate (caption/serie/Stremiomock/resolver/hosting). Nativo43/41910000713
ancora in corso al checkpoint; verificare esito reale senza cancellarlo con push
main di documentazione. Questo aggiornamento HANDOFF resta sul branchtest:
riportarlo al branchfix quando nativo43 termina. Nessuna prova hardware43.

Nativo42/41905267348: compilato/eseguito, reportcopia offscreen65.127s PASSATO
(7.67MB/byte tardivi1.84MB/pausa-ripresa/cleanup), poi gate esternoseek fallito:
212/210frame, gap125.125ms e immagini73,73,77,77 invece di79 iniziale. Gate invariato.
Il probe43 ora codifica H264vero; non confondere i due tipi di test.

Prossimo passo: installare43 conSideStore e ripetere stesso videoHEVC1080/AAC6ch,
esterni e PGS, cambio app e blocco10min. Leggere continued_submitted/active o
unavailable e background_lease_expired/continued_expired; verificare avanti TV,
recupero limitato, annullamento UI/stop senza riavvii, seek/tracce e consumi.
Controllare namespaceBG nel plist dopo firma se continued_unavailable. BGtask non
promette accessoVT/GPU indefinito: nessun entitlementGPU aggiunto. CB001/004/019
IMPLEMENTATO_DA_VERIFICARE; CB009/021 seek/cadenza resta aperto e distinto.

---

# Background locale e cadenza — build43 candidata, 2026-11-04

Prova fisica41: FFmpegAVERROR_EXTERNAL 323ms dopo background nonostante helper
attivo; retryH26441 parte e prepara nuovo flusso ma manca confermaTV nel log.
CB001/004/019 aperti; scatti non dimostrati dal solo fps di produzione. CB009/021
seek125ms/identitàframe resta aperto. Dettagli in Docs/BACKGROUND_PLAYBACK.md.

43 aggiunge BGContinuedProcessingTask iOS26+ per invio locale finito avviato in
foreground, progresso confermato TV, stessa richiesta nei recuperi/seek/cambi
traccia, ID univoco/callback tardive escluse, fail senza coda. UI di sistema può
annullare: ferma lavoro e conserva posizione, nessun rinnovo automatico. Nessun
entitlementGPU aggiunto o garanzia di continuità VT. Audio + leaseUIKit esplicita
coprono transizione; tutte le lease preparazione e syncStremio chiudono nella
scadenza prima della cancellazione. Probe65s ora H264reale, non solo copia.
Workflowbackground: regressioni policy + typecheck veri adapterSDKiOS. Build43 e
prova fisica ancora da acquisire, non dichiarare risolto da compilazione.

42 build iPhone41905267593 SUCCESSO; nativo41905267348 in corso mentre si prepara
43 nel branch test/background-processing-20261104. Non cancellare il run42 con
pushfix prematuro; poi fastforward al candidato43. Nessuna IPA42 consegnata.

---

# Consegna IPA41 e verifica42 — 2026-11-04

Su richiesta di correggere l'interruzione38, consegnata IPA0.8.1(41) per prova
viaSideStore: build41901395190 SUCCESSO, artifact13359572581, app/estensione41
verificate, 33520353byte, SHA256c3d1f5afd964c8a6ce7552aa20d5cd8e8b42254858dadba96df4995cff5cdf32.
Sorgente41 12ef7f8a44ec1be6e08525c4bea5078df6529457. Include Torna39 e priorità40.
Non dichiarare risolto il guastoVideoToolbox: manca prova iPhone/Chromecast reale.

Nativo41/41901395026 eseguito: FAIL al gate seek125.125ms con primi frame
73,73,77,77,79,81,81 controattesi79,80,83,84…; non è un nuovo errore del decoder
H264 delcaso38 né prova di guarigione background. Test precedenti e statistiche
normalizzatore eseguiti, decodifica40/captionpixel6 passati; gate non abbassato.

42 12ec7374bd6d0b2bbaff9dae8ec1663c95e7b41a integrata nel branchfix dopo41.
Header41905267933 e caption41905267587 SUCCESSO; iPhone41905267593 e nativo
41905267348 ancoraQUEUED senza step alcheckpoint20:23UTC. NessunaIPA42.
Questo checkpoint documentale è sul branchtest per non cancellare i run42 in
coda con una scrittura doc-only sul branchfix. Dopo i run, riportare nel branchfix
insieme alle relative evidenze. La issue1 è la fonte canonica dello stato.

Prossimo risultato necessario: ripetere caso38 passando adaltraapp con41; attendere
build42, leggereeventuali header_validation e verificare preservazione posizione.
Causaoriginaria/backend e rifiutoWebM restano aperti; niente promesse di attività
inRAM garantita o esecuzione continua dopo la fine di questo turno.

---




---

## Checkpoint storico dal ramo main (3 novembre 2026)

Prima di riprendere il progetto, leggere [AGENTS.md](AGENTS.md) e il
[registro canonico dei problemi, issue #1](https://github.com/DonPick98/stremio-cast-bridge-ios/issues/1).
Il registro contiene 13 voci iniziali con evidenze, priorità, criteri di accettazione
e istruzioni per aggiornarle durante ogni sessione. Il numero delle voci può crescere:
consultare sempre la issue corrente.

Baseline analizzata: **0.7.1 (18)** sul branch **native/embedded-media-engine**,
commit **1e1965632597594ab6a6574f70732ba3e9d15560**. Il branch main è ancora
basato sulla **0.7.0 (17)**. Verificare versione e HEAD attuali prima di lavorare.

L'utente segnala interruzioni durante il normale uso di altre app, sottotitoli
integrati non funzionanti, errore con esterni della fonte e scomparsa dei controlli.
Il log del 2026-11-03 mostra una perdita della sessione con uscita FFmpeg -32,
recupero ritardato e quattro preparazioni overlay fallite per vlc_3. OpenSubtitles
funziona. La causa iniziale dell'interruzione e il codec di vlc_3 restano da accertare.

Questa attività ha salvato diagnosi e istruzioni di continuità: **non ha applicato
correzioni funzionali né eseguito un nuovo collaudo fisico**. Aggiornare gli stati
nella issue quando viene implementata o verificata una correzione.

---

### Classic · avvio, salti e blocco schermo (locale, da collaudare)
Build 123, handoff → primo PLAYING 50,896 s, connessione → PLAYING 26,217 s.
Avvio rapido Google TV privilegia Copy per HEVC compatibile con testo integrato.
Misurare handoff_playing, source_playing, jump_ready e slider_ready con TV reale.
Tests/LocalCopyTiming.py misura solo la decodifica locale con FFmpeg.
Verificare pausa e ripresa tramite Now Playing con Face ID coperto, anche dopo
una pausa prolungata, e la convivenza con audio di altre app. I controlli
della Live Activity restano soggetti all’autenticazione di iOS.
