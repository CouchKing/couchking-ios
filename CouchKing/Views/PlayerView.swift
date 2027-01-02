import SwiftUI
import AVKit
import CoreImage
import QuartzCore
#if os(macOS)
import AppKit
#endif

// Player — Android PlayerActivity parity: /webplay remux fallback (initial open + mid-play
// stall), resume (local → server → mid-play reconcile), Skip Intro / Skip Recap with handled
// latches + 2s tail exclusion + slide-in, multi-stinger after-credits with the floor rule and
// the one-time toast, learned credits point, Next-Up card + prefetch-next from the REAL
// episode list (season-crossing), autoplay-next, ranked subtitle tracks + side panel, audio
// picker (audioLang default), speed, aspect cycle, seek-step controls, in-player episode
// panel, stats overlay, branded loading screen, live mode, progress heartbeat (instant
// start-stamp, 30s beats, 90s pushes, zombie guard), mark-watched-on-finish with
// credits-from-subtitles, "Are you still watching?".
struct PlayerView: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) var dismiss
    @Environment(\.ckClose) var ckClose
    /// Leave the player: the Mac's in-window overlay closes through its host; elsewhere the
    /// system cover dismisses.
    func close() { if let ckClose { ckClose() } else { dismiss() } }
    let initialRequest: PlayRequest
    @State private var reqOverride: PlayRequest?
    /// The episode currently loaded. Next-Up swaps this IN PLACE (see reloadInPlace) instead
    /// of presenting a second PlayerView on top — that stacking was why hitting ✕ left the
    /// previous player still open, and two live players fighting over the audio session /
    /// PiP / orientation is the most likely "crashes every time" culprit.
    var request: PlayRequest { reqOverride ?? initialRequest }
    @State var player = AVPlayer()
    @State var windows = PlayerWindows()
    @State var posMs = 0
    @State var durMs = 0
    @State var shuttleLevel = 0            // stepped FF/RW scan: -3..3, 0 = normal (AJ Oct 11)
    @State var shuttleTimer: Timer? = nil
    let shuttleRates = [10_000, 40_000, 120_000]   // ms advanced per second of scan
    @State var subCues: [SubCue] = []
    @State var currentCue = ""
    // ---- watched tracking + account heartbeat (Android PlayerActivity ticker) ----
    @State var sessionStartMs = 0     // where this sit-down began (resume point)
    @State var beatCount = 0
    @State var lastBeatPos = -1       // zombie guard: only a MOVING position beats
    @State var vodMiss = 0            // consecutive "no slot" beat answers (3 = kicked)
    @State var vodKicked = false      // device limit took the slot mid-play → alert + close
    @State var pauseStart: TimeInterval = 0   // when the current continuous pause began; 0 = playing
    @State var startStamped = false
    @State var firstReported = false
    @State var finishedHandled = false
    // ---- "Are you still watching?" — 2 input-less auto-advances arm the modal ----
    @State var epTouched = false
    @State var epOpenedAt = Date()    // when this episode started in this sitting (idle-episode rule)
    @State var cutReopens = 0         // reopens after the stream ended short of the real end
    @State var lastCutMs = -1         // where the last of those happened
    @State var goodTicks = 0          // quarter seconds of clean play since then
    @State var pausedAt: Date?        // when Pause was pressed
    @State var subsDone = false       // every line of the chosen subtitles is here (the last one is really the last)
    @State var lastHover = CGPoint(x: -100, y: -100)   // Mac pointer
    @State var showStillWatching = false
    @State var showReport = false
    @State var timeObserver: Any?
    @State var observers: [NSObjectProtocol] = []
    @State var rate: Float = 1.0      // playback speed (Android speed picker)
    @State var audioGroup: AVMediaSelectionGroup?
    @State var audioOpts: [AVMediaSelectionOption] = []   // multi-audio picker
    @State var audioNames: [String] = []                  // what the menu calls them (TrackNames)
    // ---- skip latches (Android *Handled): never re-show after skipping / crossing ----
    @State var introHandled = false
    @State var recapHandled = false
    @State var acDismissed = false   // Dismiss on the after-credits pill (AJ Oct 15)
    @State var lastTickPos = 0        // seek-discontinuity detection
    // ---- after-credits ----
    @State var stingerToastShown = false
    @State var toast = ""
    // ---- next-up ----
    @State var nextReq: PlayRequest?  // prefetched (5 min before the end)
    @State var nextEp: Episode?
    @State var showNextUp = false
    @State var nextUpDismissed = false
    // ---- subtitles ----
    @State var subTracks: [[String: Any]] = []
    @State var subIndex = -1          // -1 = off
    @State var subByHand = false      // the viewer chose a subtitle track (or Off) in this play
    @State var caps = CapsWatch()     // built-in subtitles that turn out to be all capitals (PlayerView+CapsSubs)
    @State var showSubPanel = false
    @State var flash = ""
    // ---- misc UI ----
    @State var scaleMode = "fit"
    @State var showStats = false
    @State var stats = ""
    @State var showEpisodes = false
    @State var mvFull: Meta?                     // the channel picked full screen in Multiview
    @State var showMultiviewFromPlayer = false   // ⊞ from the live player's control bar (every platform)
    @State var firstFrame = false
    @State var failed = false
    @State var remuxed = false
    /// The absolute position the current remux session started at — the HLS clock restarts
    /// near 0 there, so every reported time is remuxBaseMs + player clock (web state.offset).
    @State var remuxBaseMs = 0
    /// a seek requested before the item was .readyToPlay — applied the moment it is
    @State var pendingSeekMs = -1
    @State var seeking = false   // remux reopen / buffering a seek → keep loading card, not black
    /// in-flight player.seek calls — `seeking` must NOT clear while one is pending:
    /// timeControlStatus can read .playing DURING a seek, so the tick dropped the held
    /// frame ≤250ms in, the layer sat black, and the buffer guard re-raised the card ~1s
    /// later — the "hold" was a blink then black then the loading card
    @State var pendingSeeks = 0
    /// Last on-screen frame, frozen over a seek/remux reopen so the screen never looks dead
    /// (AJ Oct 4 "hold the last frame during seeks"). Captured via AVPlayerItemVideoOutput —
    /// AVPlayerLayer blanks on replaceCurrentItem, this covers the gap until first new frame.
    @State var heldFrame: CGImage?
    @State var holdOut: AVPlayerItemVideoOutput?
    /// Newest frame stashed by the 250ms tick — captureHold's fallback when the on-demand
    /// copy misses, so a held frame is ALWAYS available (at worst 250ms old)
    @State var lastPixelBuffer: CVPixelBuffer?
    @State var holdDry = 0           // ticks since the output last produced a buffer
    @State var seekClearTicks = 0    // dead-output fallback: release the hold after ~2.5s
    static var holdBeaconSent = false
    /// How many player screens are on screen right now — the foreground-return "Who's
    /// watching?" re-ask (Netflix-style sessions, Android 2.0.257) skips while one is open,
    /// so backgrounding mid-watch / PiP / background audio never yanks the picker in.
    static var openCount = 0
    @State var subOffsetMs = 0   // manual subtitle sync nudge (per sit-down)
    @State var openResumeMs = 0  // the resume target while the open is still settling
    @State var bufferTicks = 0   // consecutive 250ms ticks spent buffering
    /// Episode list fetched at open when the request came without one (CW resume etc.) —
    /// the Episodes button/panel and next-up need it no matter how playback started.
    @State var fetchedEpisodes: [Episode] = []
    var allEpisodes: [Episode] { request.episodes.isEmpty ? fetchedEpisodes : request.episodes }
    /// Title logo fetched when the request's meta came bare (list metas carry no logo) —
    /// the loading screen shows the show/movie's graphic title like Android.
    @State var titleLogo: String? = nil
    @State var titleBackdrop: String? = nil
    @State var serverAhead = 0        // mid-play reconcile: another device's position
    // ---- placeholder / "not yet available" clip (IOS_CONTRACTS §5) ----
    @State var placeholder = false
    @State var placeholderPoll: Task<Void, Never>?
    @State var placeholderStat: Task<Void, Never>?   // /tbstat real-progress poll (Dec 7)
    @State var liveNow = ""                          // what is on this channel right now
    @State var phPct = -1                            // download percent behind phStat (-1 = none)
    @State var phStat = ""                           // live "Caching — 43% · 2.1 MB/s · ~90s" line
    @State var ph4kFail = false                      // the 4K copy can't be had: say so once when the 1080p copy starts
    @State var phReady = false                       // tbstat says ready → list poll goes fast
    @State var swapped: [String: Any]?   // the real stream once it lands
    // ---- notice clips: short server MESSAGE videos 302-served on the episode's own url ----
    // ck-toomany (~24s device limit) / ck-notreleased (20s) / ck-unaired / ck-nostream. The
    // stream list usually tags these (ckBlocked / ⏳ names) but one can land UNTAGGED when the
    // slot/state flips between the list fetch and the press — the duration tripwire (a 3-90s
    // file where a real episode/movie was expected) catches those so the clip's clock never
    // becomes the episode's progress (same family as the Oct 5 placeholder-clock-as-resume bug).
    @State var notice = false            // a message clip is looping in place of the episode
    @State var noticeConfirmed = false   // the redirect probe actually saw a notice file in the chain
    @State var noticeCleared = false     // tripwire fired but the chain was clean (a real short video) — stand down for good
    @State var noticePoll: Task<Void, Never>?
    static let noticeMarks = ["_downloading", "ck-toomany", "ck-notreleased", "ck-unaired", "ck-nostream", "ck-expired", "ck-noplan"]
    @State var planNote: PlanKind?       // the clip is a plan message (ck-toomany / ck-expired / ck-noplan): its card covers it
    // ---- /webplay/probe (IOS_CONTRACTS §4) ----
    @State var probeInfo = ""
    @State var probedDurMs = 0   // true media duration from /webplay/probe (the remux HLS playlist only reports what's transcoded)
    @State var subxTask: Task<Void, Never>?
    @State var subxFrom = 0
    // ---- Picture-in-Picture + our own transport (the AVPlayerLayer surface has no native controls) ----
    @StateObject var pip = PiPModel()
    @State var playing = false
    @State var controlsVisible = true
    // measured on screen, so captions clear the controls whatever their size (Dec 29)
    @State var barH: CGFloat = 0            // the bottom controls
    @State var titleH: CGFloat = 0          // the title lines on top of them (iPhone / iPad)
    @State var stageH: CGFloat = 0          // the whole overlay
    @State var hideTask: Task<Void, Never>?
    @State var scrubbing = false
    @State var scrubMs: Double = 0
    @State var volume: Double = 1          // desktop volume slider
    @State var speedMenu = false           // desktop / TV speed picker
    @State var audioMenu = false           // TV audio sheet
    @State var liveFav = false             // Live TV: ★ this channel
    // ---- native engine (iPhone / iPad): plays the original file where AVPlayer can't —
    // see PlayerView+Native.swift. nativeOn = it is the one playing right now. ----
    @State var nativeEngine: NativeEngine?
    @State var nativeOn = false
    @State var nativeFailed = false        // the engine gave up on this title → remux instead
    @State var nativeTimer: Timer?
    @State var nativeAudio: [NativeTrack] = []
    @State var nativeWaitTicks = 0
    @State var liveScoreTask: Task<Void, Never>?   // lock-screen score for the live game on this channel (iPhone)
    @State var nowPlaying = NowPlayingBridge()   // lock-screen card + buttons while the engine plays
    @State var selfTestTicks = 0
    @State var selfTestStep = 0
    @State var selfTestAt: Date?
    @State var selfTestSkips: [Int] = []
    // ---- anime (PlayerView+Anime.swift): "sub" = Japanese audio + English subtitles, "dub" = English audio ----
    @State var animeMode: String?          // nil = not anime
    @State var animeSubs: String?          // "en" = on because Japanese is spoken; "en" / "off" picked by hand in a film; nil = the usual
    @State var animeHand = false           // subtitles were chosen by hand in this film
    @State var handAudio: String?          // the audio language picked by hand in this sitting
    // ---- a dead copy: move to another one (PlayerView+Anime.swift) ----
    @State var deadKey = ""                // the copy the errors below belong to
    @State var deadPos = 0
    @State var deadErrs = 0                // fatal errors in a row with no 5 s of picture between them
    @State var lastSameRetry: Date?        // when this same copy was last opened again by itself
    @State var netRetried = false          // the one extra go at the same copy after a connection error
    @State var netWaits = 0
    @State var netWaiting = false          // waiting for the connection before the same copy is opened again
    @State var deadFor = ""                // the film / episode the two below belong to
    @State var deadCopies: Set<String> = []   // copies that failed (or were tried) in this sitting
    @State var failovers = 0               // other copies tried for it: two at most
    @State var failingOver = false
    @State var retriedKey = ""             // Retry was pressed on this copy already
    @State var resumedAt: Date?            // back from a long pause / sleep: the same copy first, always
    @State var lastTickAt: Date?
    @State var stopped = false
    @State var afterOpenFlash = ""         // said once the picture of the copy that took over is up
    @State var lastSeekAt: Date?
    // ---- the once-a-second clock (PlayerView+Anime.swift): slot beat, real pause state, stall watchdog ----
    @State var beatTicks = 0
    @State var secTimer: Timer?
    @State var secCount = 0
    @State var stallSecs = 0
    @State var clipAsking = false          // asking what a 30 s / 5 min clip really is before treating it as "getting ready"
    @State var nextBlock: PlanKind?        // why the next episode can't start (plan ended, every device in use)
    // ---- a live channel that fails ----
    @State var liveRetries = 0
    @State var liveFailAt: Date?
    @State var liveTried: Set<String> = []
    @State var liveFixing = false
    // remote / keyboard focus (Apple TV: the Firestick-style "controls hidden → arrows seek")
    enum PFocus: Hashable { case picture, skip, skipDismiss, play, seek, ctrl(String), upNext, upDismiss, keep, guide, caption(Int) }
    @FocusState var pfocus: PFocus?

    var isLive: Bool { request.meta.type == "tv" }
    /// The url actually playing (the real file after a placeholder hot-swap), always carrying
    /// `&d=<device id>` on /tbplay/ · /play/ urls so the server knows WHICH device holds the slot.
    var playURL: URL {
        if let u = swapped?["url"] as? String, let url = URL(string: u) { return API.withDevice(url) }
        return API.withDevice(request.url)
    }

    /// The episode the player last opened: the page behind it lands there after Next.
    static var lastEpisode: (show: String, season: Int, episode: Int)?

    init(request: PlayRequest) { self.initialRequest = request }
    // legacy call sites (movie stream list) still hand us a bare url
    init(url: URL, meta: Meta) {
        self.initialRequest = PlayRequest(url: url, meta: meta, season: nil, episode: nil)
    }

    var body: some View {
        ZStack {
            // GUIDE V3 corner player (Android PlayerActivity showFullGuide): ONE surface whose
            // frame is either the whole screen or ~38%-width top-right while the live guide
            // overlay is up — the SAME AVPlayerLayer just resizes (no re-prepare, no surface
            // churn). The modifier chain is identical in both states so SwiftUI keeps the
            // UIView's identity; only the values move.
            GeometryReader { geo in
                let corner = cornerVideoRect(geo.size)
                PlayerSurface(player: player, gravity: gravity, pip: pip)
                    .frame(width: corner?.width ?? geo.size.width,
                           height: corner?.height ?? geo.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: corner == nil ? 0 : 10))
                    .position(x: corner?.midX ?? geo.size.width / 2,
                              y: corner?.midY ?? geo.size.height / 2)
                    .animation(.easeOut(duration: 0.22), value: corner)
                // the native engine's picture sits over the (empty) AVPlayer layer while it plays
                if let eng = nativeEngine, eng.ready {
                    NativeSurface(engine: eng)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        .opacity(nativeOn ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            // tap on the picture = show/hide the controls (buttons above keep their own taps).
            // On Apple TV this layer is the remote's landing spot while the controls are hidden:
            // select shows them, left/right seek by the seek step, up/down show the controls.
            pictureCatcher
            #if os(tvOS)
            if !firstFrame && !failed { tvLoading }
            else if seeking && !failed, nativeOn { ProgressView().tint(.white).scaleEffect(1.6).allowsHitTesting(false) }
            else if seeking && !failed, let hf = heldFrame { seekHold(hf) }
            if placeholder { placeholderBanner }
            tvOverlay
            // GUIDE V3 in-player overlay (Android showFullGuide / Firestick parity, AJ Nov 15)
            if showGuideOverlay { tvGuideOverlay.transition(.opacity) }
            if showNextUp, let ep = nextEp { tvNextUp(ep) }
            if showStillWatching { tvStillWatching }
            #elseif os(macOS)
            if !firstFrame && !failed { loadingScreen }
            else if seeking && !failed, nativeOn { ProgressView().tint(.white).scaleEffect(1.2).allowsHitTesting(false) }
            else if seeking && !failed, let hf = heldFrame { seekHold(hf) }
            if placeholder { placeholderBanner }
            deskOverlay
            if showNextUp, let ep = nextEp { deskNextUp(ep) }
            if showStillWatching { deskStillWatching }
            #else
            if !firstFrame && !failed { loadingScreen }
            else if seeking && !failed {
                // seek within the same title: freeze the last frame (+ small spinner), only
                // fall back to the big loading card when no frame was captured
                // (the native engine keeps its own last picture up — just the spinner)
                if nativeOn { ProgressView().tint(.white).scaleEffect(1.2).allowsHitTesting(false) }
                else if let hf = heldFrame { seekHold(hf) } else { loadingScreen }
            }
            if placeholder { placeholderBanner }
            if !showGuideOverlay { overlay }
            if showNextUp, let ep = nextEp { nextUpCard(ep) }
            if showStillWatching { stillWatchingCard }
            #endif
            if failed { errorCard }
            if showReport {
                ReportProblemCard(ctx: "Player — \(request.meta.name) @ \(posMs/60000)m\((posMs/1000)%60)s",
                                  dismiss: { showReport = false })
                    .environmentObject(session)
            }
            #if os(iOS)
            if showSubPanel { subSidePanel.transition(.move(edge: .trailing)) }
            // drawn inside the player: a sheet covers the whole screen sideways, iOS then told the player it was
            // gone, and it stopped, reloaded and started a paused video (test crew, Dec 29)
            if showEpisodes, !allEpisodes.isEmpty { phoneEpisodes.transition(.move(edge: .bottom)) }
            if showGuideOverlay { phoneGuide.transition(.opacity) }
            #endif
        }
        .background(.black)
        // any tap during an episode = someone's there → the idle chain resets
        .simultaneousGesture(TapGesture().onEnded { epTouched = true })
        #if os(iOS)
        // GUIDE V3: swipe DOWN on the live picture opens the guide overlay (the Guide button
        // on the transport bar does the same). Vertical-dominant drags only, live mode only.
        .simultaneousGesture(DragGesture(minimumDistance: 50).onEnded { g in
            guard ckUseGuideV3, isLive, !showGuideOverlay, firstFrame,
                  g.translation.height > 80,
                  abs(g.translation.width) < abs(g.translation.height) else { return }
            openGuideOverlay()
        })
        #endif
        #if os(tvOS)
        // ⏯ on the open guide = ★ the cursored channel, from its name cell (AJ Nov 15; long-press OK does it too)
        .onPlayPauseCommand { if showGuideOverlay { ovProxy.view?.dpadFav() } else { togglePlay() } }
        .onExitCommand { tvBack() }   // Menu peels one layer: guide → panels → next-up → controls → exit
        .onChange(of: skipKey) { k in if !k.isEmpty { pfocus = .skip } }   // skip pill takes focus
        #endif
        #if os(macOS)
        .background { deskKeys }
        .onContinuousHover { phase in
            // only a pointer that really MOVED: the controls fading out under a still one counted as a
            // move, and brought them (and the pointer) straight back (Dec 29)
            if case .active(let at) = phase, abs(at.x - lastHover.x) + abs(at.y - lastHover.y) > 1 {
                lastHover = at
                if !controlsVisible { controlsVisible = true }
                scheduleHide()
            }
        }
        #endif
        .onAppear { PlayerView.openCount += 1; Task { await start() } }
        #if os(iOS) || os(tvOS)
        .task(id: request.meta.id) { await loadLiveFav() }
        #endif
        .task(id: request.meta.id) { await liveNowLoop() }   // what's on this channel, under its name
        .onDisappear { PlayerView.openCount = max(0, PlayerView.openCount - 1); stop() }
        // the app is leaving the screen (or quitting): the spot is saved now, not at the next half-minute
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in saveSpotNow() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in saveSpotNow(push: false) }
        #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in saveSpotNow() }
        #endif
        // device limit took the slot mid-play (another device started) — stop and say so,
        // the VOD version of Live TV's mid-stream cutoff (AJ Oct 16 "playing on both")
        .planCover(Binding(get: { vodKicked ? (session.beatWhy == "device" ? PlanKind.device : PlanKind.many) : nil }, set: { if $0 == nil { vodKicked = false } }),
                   onClose: { close() })
        .planCover($planNote, onClose: { close() })
        // subtitles: Mac and Apple TV draw their own panel in the overlay. A second one used to open as a
        // sheet on top of it (Dec 28).
        #if os(macOS)
        // ⊞ Multiview from the live player (iPhone parity): the desktop's 4-up grid as a large
        // sheet over the paused channel; closing it carries on with what was playing
        .sheet(isPresented: $showMultiviewFromPlayer, onDismiss: {
            Platform.keepAwake(true)
            afterMultiview()
        }) {
            MultiviewView(seed: request.meta, onFull: { mvFull = $0 }).environmentObject(session)
        }
        // in-player episode list (the iPhone panel: ✓, progress bar, Playing badge, blur)
        .sheet(isPresented: $showEpisodes) {
            EpisodePanel(meta: request.meta, episodes: allEpisodes,
                         currentId: posKey()) { ep in
                showEpisodes = false
                epTouched = true
                Task { await playEpisode(ep, idle: 0) }
            }
            .environmentObject(session)
            .frame(minWidth: 760, idealWidth: 900, minHeight: 300, idealHeight: 320)
        }
        #endif
        #if os(tvOS)
        // ⊞ Multiview from the live player (iPhone parity); MENU in the grid comes back here
        .fullScreenCover(isPresented: $showMultiviewFromPlayer, onDismiss: {
            Platform.keepAwake(true)
            afterMultiview(); showControls()
        }) {
            MultiviewView(seed: request.meta, onFull: { mvFull = $0 }).environmentObject(session)
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showMultiviewFromPlayer, onDismiss: {
            // the grid unlocked rotation and the screen-awake hold on its way out — take
            // both back and carry on with the channel that was playing
            Platform.lockLandscape(true); Platform.keepAwake(true)
            afterMultiview()
        }) {
            MultiviewView(seed: request.meta, onFull: { mvFull = $0 })
        }
        #endif
    }

    var gravity: AVLayerVideoGravity {
        switch scaleMode {
        case "fill": return .resize
        case "zoom": return .resizeAspectFill
        default: return .resizeAspect
        }
    }

    /// Multiview closed. Full screen on one of its channels = that channel in THIS player, so leaving goes
    /// to the guide and never back to the splits (AJ Dec 28); otherwise carry on with what was playing.
    func afterMultiview() {
        let m = mvFull; mvFull = nil
        if let m, m.id != request.meta.id { Task { await switchLive(m) } }
        else { player.play(); playing = true; scheduleHide() }
    }

    /// Where the live video sits while the guide is up (nil = full screen): Apple TV top-right, iPhone and
    /// iPad wherever PhoneGuide puts its picture. Full-screen coordinates, safe area ignored.
    func cornerVideoRect(_ size: CGSize) -> CGRect? {
        #if os(iOS)
        guard showGuideOverlay else { return nil }
        return PhoneGuide.picture(size)
        #elseif os(tvOS)
        // Android showFullGuide: 400×225dp top-right = 800×450pt at the 1dp = 2pt TV scale
        guard showGuideOverlay else { return nil }
        let w = min(size.width * 0.42, 800)
        return CGRect(x: size.width - w - 48, y: 48, width: w, height: w * 9 / 16)
        #else
        return nil
        #endif
    }

    // MARK: overlay

    /// The frozen last frame + a small spinner over a seek reload — the picture "pauses"
    /// instead of going black or flashing the big loading card (AJ Oct 4).
    func seekHold(_ hf: CGImage) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Image(decorative: hf, scale: 1)
                .resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            ProgressView().tint(.white).scaleEffect(1.4)
        }
    }

    /// Branded loading screen (Android buildLoadingScreen): show/channel art pulsing until
    /// the first frame lands.
    var loadingScreen: some View {
        // The TITLE's logo art, else the title NAME big — never the full poster, never the
        // CouchKing brand mark (AJ Sep 30, both directions).
        CKStage(art: request.meta.background ?? titleBackdrop,
                logo: request.meta.logo ?? titleLogo, name: request.meta.name,
                episode: episodeLine, quality: request.quality,
                status: isLive ? "Tuning" : (failingOver ? "Finding another copy…" : ""))
    }

    /// "S1 E3 · Occam's Razor" — empty for movies and live.
    var episodeLine: String {
        guard let s = request.season, let e = request.episode else { return "" }
        let n = allEpisodes.first { $0.season == s && $0.episode == e }?.name ?? ""
        return "S\(s) E\(e)" + (n.isEmpty ? "" : " • \(n)")
    }
    /// The line under the title: the episode, or what is on this channel right now.
    var underTitle: String { isLive ? liveNow : episodeLine }

    /// Keeps `liveNow` right while a channel is up. Uses the guide already in memory (55 s cache
    /// in LiveTV), and only reads it again every 5 minutes.
    func liveNowLoop() async {
        guard isLive else { liveNow = ""; return }
        let id = request.meta.id.replacingOccurrences(of: "cklive:", with: "")
        let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""
        var ch: LiveChannel?
        var n = 0
        while !Task.isCancelled {
            if n % 10 == 0, case .ok(let g) = await LiveTV.guide(session, region: region) {
                ch = (g.channels + g.favChannels).first { $0.id == id }
            }
            guard !Task.isCancelled else { return }
            liveNow = ch?.now(LiveTV.nowMs())?.t ?? ""
            n += 1
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// Android-style center transport: back-step, big play/pause, forward-step in the MIDDLE
    /// of the screen (AJ: "can't play pause in the middle of the screen or skip 10 secs").
    var centerCluster: some View {
        HStack(spacing: 44) {
            if !isLive && !placeholder && !notice {
                // TAP = ±step every time; HOLD = Netflix scan; taps then change speed (AJ Oct 11)
                let step = session.pref("seekStep", 10)
                SeekButton(icon: shuttleLevel < 0 ? "backward.fill" : "gobackward",
                           label: shuttleLevel < 0 ? "\(shuttleRates[abs(shuttleLevel) - 1] / 1000)×" : "\(step)",
                           action: {
                               if shuttleLevel != 0 { shuttleStep(-1) }
                               else { epTouched = true; seek(ms: max(0, posMs - step * 1000)); scheduleHide() }
                           }, onHold: { shuttleStep(-1) })
            }
            Button { togglePlay(); scheduleHide() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 42, weight: .bold))   // just the icon, no circle (AJ Dec 28)
                    .frame(width: 68, height: 68)
                    .contentShape(Rectangle())
                    .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(playing ? "Pause" : "Play")
            .focused($pfocus, equals: .play)
            if !isLive && !placeholder && !notice {
                let step = session.pref("seekStep", 10)
                SeekButton(icon: shuttleLevel > 0 ? "forward.fill" : "goforward",
                           label: shuttleLevel > 0 ? "\(shuttleRates[abs(shuttleLevel) - 1] / 1000)×" : "\(step)",
                           action: {
                               if shuttleLevel != 0 { shuttleStep(+1) }
                               else { epTouched = true; seek(ms: posMs + step * 1000); scheduleHide() }
                           }, onHold: { shuttleStep(+1) })
            }
        }
    }

    @ViewBuilder var overlay: some View {
        ZStack {
        if controlsVisible && !failed && firstFrame && !placeholder { centerCluster.transition(.opacity) }
        VStack {
            if controlsVisible { topBar.transition(.opacity) }
            if showStats {
                Text(stats).font(.system(size: 11, design: .monospaced))
                    .padding(8).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            }
            Spacer()
            if !toast.isEmpty {
                Text(toast).font(.subheadline)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.7), in: Capsule())
                    .transition(.opacity)
            }
            if !flash.isEmpty {
                Text(flash).font(.caption.bold())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.accent.opacity(0.85), in: Capsule())
                    .transition(.opacity)
            }
            if serverAhead > 0 {
                Button {
                    let p = serverAhead; serverAhead = 0; epTouched = true
                    seek(ms: p); flashLabel("Jumped to \(clock(p))")
                } label: {
                    Text("Another device is at \(clock(serverAhead)) — jump there")
                        .font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.white.opacity(0.92), in: Capsule()).foregroundStyle(.black)
                }
            }
            if !currentCue.isEmpty && !cueBeside {
                #if os(iOS)
                SubtitleText(text: currentCue, base: SubtitleText.base(UIScreen.main.bounds.size))
                    .minimumScaleFactor(0.4)     // only ever used while the controls are up
                    .frame(maxHeight: controlsVisible ? cueRoomAbove : nil, alignment: .bottom)
                    .padding(.bottom, controlsVisible ? 8 : subBottomPad)
                #else
                SubtitleText(text: currentCue)
                    .padding(.bottom, subBottomPad)
                #endif
            }
            // the skip pill never hides with the controls (seek steps live in the center now)
            HStack(spacing: 10) {
                Spacer()
                skipButton
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            .animation(.easeOut(duration: 0.25), value: skipKey)
            .padding(.horizontal, 20)
            .padding(.bottom, (controlsVisible ? 8 : 24) + (showNextUp ? 104 : 0))   // above the Up Next card
            if controlsVisible { transportBar.ckHeight { barH = $0 }.transition(.opacity) }
        }
        #if os(iOS)
        // iPhone: there is no room between the middle buttons and the title for a line of text (it was
        // drawn across Play), so the caption goes beside the title, right above the time line
        if !currentCue.isEmpty && cueBeside {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                SubtitleText(text: currentCue, base: SubtitleText.base(UIScreen.main.bounds.size))
                    .minimumScaleFactor(0.4)
                    .frame(maxWidth: stageW * 0.36, maxHeight: cueRoomBeside, alignment: .bottom)
                    .padding(.bottom, barH - titleH)
            }
            .allowsHitTesting(false)
        }
        #endif
        }
        .ckHeight { stageH = $0 }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
    }

    // ---- GUIDE V3 corner-player guide (Android PlayerActivity showFullGuide, Nov 7): the
    // full guide as an overlay while the SAME live video keeps playing top-right. Tap the
    // playing channel or the corner video = fullscreen; tap another channel = retune in place
    // (the guide stays up for back-to-back hops); swipe down = fullscreen. Shared with the
    // Apple TV in-player guide (AJ Nov 15 — Firestick parity). ----
    #if os(iOS) || os(tvOS)
    @State var showGuideOverlay = false
    @State var ovGuide = LiveGuide()
    @State var ovNow = LiveTV.nowMs()
    @State var ovDayStart = 0
    #endif
    #if os(tvOS)
    @State var ovProxy = GuideCanvasProxy()   // d-pad bridge into the drawn canvas (Nov 15)
    @State var backToFsAt: Double = 0         // when BACK last closed the guide → quick 2nd BACK exits (Android v4.1)
    @State var backExitHinted = false         // one-shot "BACK again to leave" flash per session
    #endif

    #if os(iOS) || os(tvOS)
    func openGuideOverlay() {
        guard isLive else { return }
        hideTask?.cancel()
        controlsVisible = false
        ovNow = LiveTV.nowMs()
        ovDayStart = LiveTV.dayStart(0, now: ovNow)   // today, floored to the half hour
        withAnimation(.easeOut(duration: 0.22)) { showGuideOverlay = true }
        #if os(tvOS)
        pfocus = .guide   // the guide focus surface owns the remote (arrows → canvas cursor)
        #else
        Platform.lockPortrait()   // the guide is an upright page: picture on top, channels under it
        #endif
    }
    func closeGuideOverlay() {
        withAnimation(.easeOut(duration: 0.22)) { showGuideOverlay = false }
        #if os(tvOS)
        // back to the plain fullscreen picture (Android hideFullGuide: no controller pop)
        hideTask?.cancel(); controlsVisible = false; pfocus = .picture
        #else
        Platform.lockLandscape(true)
        controlsVisible = true
        scheduleHide()
        #endif
    }
    /// Is this channel already a favorite? Asked on every tune: the star used to start empty each time.
    func loadLiveFav() async {
        guard isLive else { return }
        let id = request.meta.id.replacingOccurrences(of: "cklive:", with: "")
        let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""
        guard case .ok(let g) = await LiveTV.guide(session, region: region), !Task.isCancelled else { return }
        ovGuide = g
        liveFav = g.favs.contains(id)
    }
    /// The player's own star button.
    func toggleLiveFav() {
        let id = request.meta.id.replacingOccurrences(of: "cklive:", with: "")
        if let ch = ovGuide.channels.first(where: { $0.id == id }) ?? ovGuide.favChannels.first(where: { $0.id == id }) {
            ovToggleFav(ch); return
        }
        guard LiveTV.favGate(id) else { return }
        if LiveTV.lookOnly(session) { favRefused(); return }
        liveFav.toggle()
        let on = liveFav
        flashLabel(on ? "★ Added to favorites" : "Removed from favorites")
        Task {
            if await LiveTV.setFav(session, id: id, on: on) { return }
            if liveFav == on { liveFav = !on; flashLabel("Couldn't save that favorite") }   // not saved: the star goes back
        }
    }
    /// No favorites without Live TV (AJ Dec 31): the star stays put and the player says why, the
    /// way a channel hop does (its plan card closes the player, so here it is the label).
    func favRefused() { flashLabel(PlanKind.live.words.title) }
    /// ★ from the overlay guide: patch the local + LiveTV caches so the star and the
    /// ★-Favorites re-sort land instantly, then POST the desired state (LiveTVView pattern).
    func ovToggleFav(_ ch: LiveChannel) {
        guard LiveTV.favGate(ch.id) else { return }   // 1.2s per-channel double-fire guard (Nov 14)
        if LiveTV.lookOnly(session) { favRefused(); return }
        let on = !ovGuide.favs.contains(ch.id)
        let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""
        let put: (Bool) -> Void = { on in
            ovGuide.favs.removeAll { $0 == ch.id }
            ovGuide.favChannels.removeAll { $0.id == ch.id }
            if on { ovGuide.favs.append(ch.id); ovGuide.favChannels.append(ch) }
            // ★-ing what's PLAYING from the guide keeps the player's Favorite control honest (Nov 15)
            if ch.id == request.meta.id.replacingOccurrences(of: "cklive:", with: "") { liveFav = on }
            LiveTV.patchFav(profile: LiveTV.profile(session), region: region, id: ch.id, on: on, channel: ch)
        }
        put(on)
        flashLabel(on ? "★ Added to favorites" : "Removed from favorites")
        Task {
            if await LiveTV.setFav(session, id: ch.id, on: on) { return }
            if ovGuide.favs.contains(ch.id) == on { put(!on); flashLabel("Couldn't save that favorite") }   // not saved: the star goes back
        }
    }
    /// Overlay guide fetch + 30s clock tick — shared by the iPhone overlay and the tvOS one.
    func ovGuideLoop() async {
        let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""
        if case .ok(let g) = await LiveTV.guide(session, region: region) { ovGuide = g }
        while !Task.isCancelled {   // clock tick: now-line, live tints, detail progress
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            ovNow = LiveTV.nowMs()
            let ds = LiveTV.dayStart(0, now: ovNow)   // a guide left open rolls to the current half hour
            if ds != ovDayStart { ovDayStart = ds }
        }
    }
    #endif

    #if os(iOS)
    var phoneGuide: some View {
        PhoneGuide(guide: ovGuide, now: ovNow,
                   playing: request.meta.id.replacingOccurrences(of: "cklive:", with: ""),
                   playingName: request.meta.name, tuning: !firstFrame, broken: failed, flash: flash,
                   onTune: { ch in
                       if ch.meta(ovNow).id == request.meta.id { closeGuideOverlay() }   // what's playing = full screen
                       else { Task { await switchLive(ch) } }                            // the guide stays up
                   },
                   onFav: { ovToggleFav($0) },
                   onClose: { closeGuideOverlay() })
            .task { await ovGuideLoop() }
    }
    #endif

    /// Channel zap without leaving the player (Android mini-guide tune) — platform-shared
    /// so the v3 guide overlay and any tvOS caller can retune in place.
    func switchLive(_ ch: LiveChannel) async { await switchLive(ch.meta(LiveTV.nowMs())) }
    func switchLive(_ m: Meta) async {
        guard let base = session.addonBase() else { return }
        let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        // Live TV left the plan while this was playing: the channel hop says so, nothing is asked for
        var no = await LiveTV.noPlay(session)
        var r: [String: Any]?
        if no == nil {
            r = try? await API.json("/stream/tv/\(m.id).json?u=\(u)", base: base)
            if let r { no = PlanKind.liveNo(r, ended: session.isExpired) }
        }
        if no != nil { flashLabel(PlanKind.live.words.title); player.play(); playing = true; return }
        guard let r,
              let st = (r["streams"] as? [[String: Any]])?.first(where: { ($0["url"] as? String)?.isEmpty == false }),
              let us = st["url"] as? String, let url = URL(string: us) else {
            flashLabel("No feed for \(ckCleanChannelName(m.name))"); player.play(); playing = true; return
        }
        await reloadInPlace(PlayRequest(url: url, meta: m, season: nil, episode: nil))
    }

    /// Right-side captions strip (Android live-captions panel) — narrow, so you can still
    /// watch while picking a track. Full style options behind the ⚙︎.
    #if os(iOS)
    @State private var subLook = false
    #if os(iOS)
    /// The episode list along the bottom of the picture. A tap on the picture closes it.
    var phoneEpisodes: some View {
        VStack(spacing: 0) {
            Color.black.opacity(0.35).contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showEpisodes = false }; scheduleHide() }
            EpisodePanel(meta: request.meta, episodes: allEpisodes, currentId: posKey(), inPlayer: true,
                         onClose: { withAnimation(.easeOut(duration: 0.2)) { showEpisodes = false }; scheduleHide() }) { ep in
                showEpisodes = false
                epTouched = true
                Task { await playEpisode(ep, idle: 0) }
            }
            .id(posKey())   // the next episode swaps in place: the highlight and the scroll follow
            .frame(height: 236)
            .background(Theme.bg.opacity(0.96).ignoresSafeArea())
        }
        .environment(\.colorScheme, .dark)
    }
    #endif

    var subSidePanel: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Subtitles").font(.subheadline.bold())
                    Spacer()
                    Button { subLook = true } label: { Image(systemName: "textformat.size") }
                    Button { withAnimation { showSubPanel = false } } label: { Image(systemName: "xmark") }
                }
                .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 12)
                Divider().overlay(Theme.card2)
                // sync nudge: shift every cue ±0.5s — mis-timed subs for a given release are
                // fixable on the spot (the offset rides the session, resets per title)
                HStack(spacing: 10) {
                    Text("Sync").font(.caption).foregroundStyle(.secondary)
                    Button { subOffsetMs -= 500; flashLabel("Subs \(subOffsetMs >= 0 ? "+" : "")\(Double(subOffsetMs) / 1000)s") } label: { Image(systemName: "minus.circle") }
                    Text(String(format: "%+.1fs", Double(subOffsetMs) / 1000)).font(.caption.monospacedDigit())
                    Button { subOffsetMs += 500; flashLabel("Subs \(subOffsetMs >= 0 ? "+" : "")\(Double(subOffsetMs) / 1000)s") } label: { Image(systemName: "plus.circle") }
                }
                .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8)
                Divider().overlay(Theme.card2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        subRow("Off", on: subIndex < 0) { userPickSub(-1) }
                        let names = TrackNames.subs(subTracks)
                        ForEach(subTracks.indices, id: \.self) { i in
                            subRow(names[i], on: subIndex == i) { userPickSub(i) }
                        }
                    }
                }
            }
            .frame(width: 260)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.82))
        }
        .sheet(isPresented: $subLook) { SubtitleLookSheet() }   // no detents — landscape dismisses medium sheets
    }

    func subRow(_ label: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack {
                Text(label).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .foregroundStyle(on ? Theme.accent : .white)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    #endif

    /// Close · Ends · PiP · AirPlay · more (subtitles / audio / speed / aspect / episodes / stats).
    var topBar: some View {
        HStack(spacing: 8) {
            Button { close() } label: {
                Image(systemName: "xmark").font(.title3.bold()).padding(10)
                    .contentShape(Rectangle())
                    .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
            }
            Spacer()
            // "Ends 9:47 PM" — hidden in live mode (rolling HLS duration lies) and while a
            // placeholder clip loops. Android ticker.
            if durMs > 1000 && !isLive && !placeholder && !notice {
                Text(endsText).font(.caption).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            Spacer()
            // Picture-in-Picture pop-out (top corner, next to AirPlay)
            if PiPModel.supported && !nativeOn {
                Button { epTouched = true; pip.toggle(); scheduleHide() } label: {
                    Image(systemName: pip.active ? "pip.exit" : "pip.enter").font(.title3).padding(10)
                        .contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
                }
                .disabled(!pip.possible && !pip.active)
                .opacity(pip.possible || pip.active ? 1 : 0.4)
                .accessibilityLabel(pip.active ? "Exit picture in picture" : "Picture in picture")
            }
            if !Platform.isTV && !nativeOn {
                AirPlayButton()
                    .frame(width: 40, height: 40)
                    .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
            }
        }
        .padding()
    }

    /// Play/pause + scrubber with elapsed / remaining — replaces the native AVPlayerViewController
    /// controls the layer surface doesn't have. Live mode: play/pause + LIVE badge, no scrubber.
    var transportBar: some View {
      VStack(spacing: 8) {
        if !placeholder && !notice {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.meta.name).font(.headline).lineLimit(1)
                if !underTitle.isEmpty {
                    Text(underTitle).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.8), radius: 4)
            .frame(maxWidth: subIndex >= 0 && cueBeside ? stageW * 0.22 : .infinity, alignment: .leading)   // the caption sits beside it
            .frame(maxWidth: .infinity, alignment: .leading)
            .ckHeight { titleH = $0 }
            .padding(.horizontal, 20).allowsHitTesting(false)
        }
        HStack(spacing: 10) {
            if isLive {
                CKLiveTag()
                Spacer()
            } else if durMs > 0 && !placeholder && !notice {
                let shown = scrubbing ? Int(scrubMs) : posMs
                Text(clock(shown)).font(.caption.monospacedDigit()).foregroundStyle(.white)
                #if os(tvOS)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.3))
                        Capsule().fill(Theme.accent)
                            .frame(width: g.size.width * CGFloat(Double(shown) / Double(max(durMs, 1))))
                    }
                }
                .frame(height: 8)
                #else
                Slider(value: Binding(get: { scrubbing ? scrubMs : Double(posMs) },
                                      set: { scrubMs = $0 }),
                       in: 0...Double(max(durMs, 1)),
                       onEditingChanged: { editing in
                           if editing {
                               scrubbing = true; scrubMs = Double(posMs); hideTask?.cancel()
                           } else {
                               scrubbing = false; epTouched = true
                               seek(ms: Int(scrubMs), rough: true); scheduleHide()
                           }
                       })
                    .tint(Theme.accent)
                #endif
                Text("-" + clock(max(0, durMs - shown))).font(.caption.monospacedDigit()).foregroundStyle(.white)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        // Android's bottom button row: Captions · Audio · Speed · Aspect · Episodes · Stats —
        // labeled buttons on the bar, no hidden "…" menu (AJ: "there is 3 dots… I hate it").
        #if !os(tvOS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // NEXT EPISODE, always on the bar for a series (AJ Dec 26 "no next episode
                // button in player") — the Next-Up card only appears in the last minute, so
                // there was no way to skip ahead. Same season-crossing nextEp the card uses.
                if !isLive, request.season != nil, let nx = nextEp {
                    barButton("Next episode", "forward.end.fill") {
                        playNextByHand(nx)
                    }
                }
                if !isLive && !subTracks.isEmpty {   // live never shows subtitle controls
                    barButton("Captions", "captions.bubble") { showSubPanel = true; hideTask?.cancel() }
                }
                if nativeOn {
                    if nativeAudio.count > 1 {
                        Menu {
                            ForEach(Array(zip(nativeAudio, nativeAudioNames)), id: \.0.id) { t, label in
                                Button((t.id == nativeAudioSelected ? "✓ " : "") + label) { pickNativeAudio(t) }
                            }
                        } label: { barLabel("Audio", "waveform") }
                    }
                } else if audioOpts.count > 1 {
                    Menu {
                        ForEach(audioOpts.indices, id: \.self) { i in
                            Button(audioName(i)) {
                                userPickAudio(i)
                            }
                        }
                    } label: { barLabel("Audio", "waveform") }
                }
                if !isLive {
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                        Button { setRate(Float(r)) } label: {
                            Text(rate == Float(r) ? "✓ \(r, specifier: "%g")×" : "\(r, specifier: "%g")×")
                        }
                    }
                } label: { barLabel(rate == 1 ? "Speed" : String(format: "%g×", rate), "speedometer") }
                }
                barButton("Screen", "aspectratio") { cycleScale() }
                if request.season != nil && !allEpisodes.isEmpty {
                    barButton("Episodes", "list.bullet.rectangle") { showEpisodes = true; hideTask?.cancel() }
                }
                #if os(iOS)
                if isLive {
                    barButton("Guide", "list.bullet.below.rectangle") {
                        openGuideOverlay()
                    }
                    if session.canStream {
                        // ⊞ MULTIVIEW lives in the player now (AJ: "they can do it from the
                        // player") — opens the grid with this channel already in the first tile
                        barButton("Multiview", "square.grid.2x2") {
                            player.pause(); playing = false
                            showMultiviewFromPlayer = true; hideTask?.cancel()
                        }
                    }
                    barButton(liveFav ? "Favorited" : "Favorite", liveFav ? "star.fill" : "star") { toggleLiveFav() }
                }
                #endif
                // Restart = play from the very beginning (AJ Oct 11 "everyone wants a restart button")
                if !isLive && !placeholder && !notice {
                    barButton("Restart", "arrow.counterclockwise") {
                        shuttleStop(resume: false)
                        seek(ms: 0); engPlay(); playing = true; scheduleHide()
                    }
                }
                if !isLive { barButton("Stats", "chart.bar") { showStats.toggle() } }
                // 🛟 end of the controls row (AJ Oct 17): report a problem right where it's
                // happening — the title + position attach automatically
                barButton("Report", "exclamationmark.bubble") { showReport = true; hideTask?.cancel() }
            }
            .padding(.horizontal, 20)
        }
        #endif
      }
        .padding(.bottom, 24)
    }

    /// One labeled pill on the transport bar (Android's labeled control buttons).
    func barLabel(_ label: String, _ icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 13))
            Text(label).font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(.black.opacity(0.5), in: Capsule())
        .foregroundStyle(.white)
    }
    func barButton(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: { barLabel(label, icon) }
    }

    /// The picture itself: tap (phone/Mac) toggles the controls. On Apple TV it is focusable while
    /// the controls are hidden — select shows them, left/right seek (Firestick remote), up/down
    /// bring the controls back.
    @ViewBuilder var pictureCatcher: some View {
        #if os(tvOS)
        // Firestick: hidden controller → OK = play/pause, any arrow shows the controller.
        // Under the guide overlay it must NOT be focusable or it steals the arrows (Nov 15).
        Color.clear
            .ignoresSafeArea()
            .focusable(!controlsVisible && !showGuideOverlay)
            .focused($pfocus, equals: .picture)
            .onTapGesture { epTouched = true; togglePlay(); showControls() }
            .onMoveCommand { _ in epTouched = true; showControls() }
        #elseif os(macOS)
        // desktop: click the video = play/pause (and close any open menu)
        Color.clear.contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture {
                if speedMenu || showSubPanel || showStats || audioMenu { speedMenu = false; showSubPanel = false; showStats = false; audioMenu = false }
                else { togglePlay() }
                controlsVisible = true; scheduleHide()
            }
        #else
        Color.clear.contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture { toggleControls() }
        #endif
    }

    // ---- Netflix-style stepped FF/RW shuttle (AJ Oct 11) ----
    // Each press of the center back/forward buttons steps the scan one level (▶ ▶▶ ▶▶▶);
    // the opposite direction steps back down; play/OK resumes right where the scan sits.
    // The scan only moves the TIMELINE preview (posMs) — ONE seek fires on resume, because
    // remuxed seeks past the transcode edge reopen the ffmpeg session.
    func shuttleStep(_ dir: Int) {
        guard !isLive, !placeholder, !notice else { return }
        epTouched = true
        let lvl = max(-3, min(3, shuttleLevel + dir))
        if lvl == 0 { shuttleStop(resume: true); return }
        if shuttleLevel == 0 { engPause(); playing = false }
        shuttleLevel = lvl
        let n = abs(lvl)
        flashLabel(String(repeating: lvl > 0 ? "▶" : "◀", count: n) + "  \(shuttleRates[n - 1] / 1000)×")
        showControls(); hideTask?.cancel()   // controls stay up while scanning
        shuttleTimer?.invalidate()
        shuttleTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                guard shuttleLevel != 0 else { return }
                let step = shuttleRates[abs(shuttleLevel) - 1] / 4 * (shuttleLevel > 0 ? 1 : -1)
                var p = posMs + step
                if p <= 0 { p = 0 }
                if durMs > 0 && p >= durMs - 4000 { p = durMs - 4000 }
                posMs = p
                if p == 0 || (durMs > 0 && p >= durMs - 4000) { shuttleStop(resume: true) }
            }
        }
    }

    func shuttleStop(resume: Bool) {
        shuttleTimer?.invalidate(); shuttleTimer = nil
        guard shuttleLevel != 0 else { return }
        shuttleLevel = 0
        if resume { seek(ms: posMs, rough: true); engPlay(); playing = true; scheduleHide() }
    }

    func remoteSeek(_ dir: Int) {
        guard !isLive, !placeholder, !notice else { showControls(); return }
        let step = session.pref("seekStep", 10) * 1000
        seek(ms: max(0, posMs + dir * step))
        flashLabel(dir < 0 ? "⟲ \(step / 1000)s" : "⟳ \(step / 1000)s")
    }

    func showControls() {
        controlsVisible = true
        #if os(tvOS)
        pfocus = (isLive || placeholder || notice) ? .play : .seek   // Firestick focuses the time bar
        #endif
        scheduleHide()
    }

    func togglePlay() {
        epTouched = true
        // while the shuttle is scanning, ANY play/pause = "play from where I am" (AJ Oct 11)
        if shuttleLevel != 0 { shuttleStop(resume: true); return }
        if engPaused {
            let away = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
            pausedAt = nil
            if away > 60 { resumedAt = Date() }   // a long pause: whatever fails next, the SAME copy is tried first
            // a converted stream is let go by the server after a while: carry on from this exact spot on a
            // fresh one instead of running out of picture a minute later, with the subtitles off (Dec 29)
            if remuxed, !nativeOn, !request.offline, !placeholder, !notice, away > 75 { playRemux(fromMs: posMs) }
            else { engPlay() }     // AVPlayer resumes at defaultRate, so the chosen speed sticks
            playing = true
        } else {
            engPause()
            pausedAt = Date()
            playing = false
        }
        scheduleHide()
    }

    /// Tap the picture: show the controls (and re-arm the auto-hide), or hide them.
    func toggleControls() {
        epTouched = true
        if controlsVisible {
            hideTask?.cancel(); controlsVisible = false
            #if os(tvOS)
            pfocus = .picture
            #endif
        } else { showControls() }
    }

    /// Controls fade out 4s after the last interaction while playing; they stay while paused
    /// or scrubbing.
    func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            #if os(tvOS)
            try? await Task.sleep(for: .seconds(5))      // Firestick controller timeout
            #elseif os(macOS)
            try? await Task.sleep(for: .seconds(3))      // desktop mouse-idle
            #else
            try? await Task.sleep(for: .seconds(4))
            #endif
            guard !Task.isCancelled else { return }
            if playing && !scrubbing && !showSubPanel && !showEpisodes && !speedMenu && !audioMenu {
                controlsVisible = false
                #if os(macOS)
                NSCursor.setHiddenUntilMouseMoves(true)
                #endif
                #if os(tvOS)
                if pfocus != .skip && pfocus != .skipDismiss { pfocus = .picture }
                #endif
            }
        }
    }

    /// Subtitle position pref: normal / raised / high (Android applySubtitle position).
    /// Free height between the middle buttons and the bottom controls, less Skip and Up Next.
    var cueRoomAbove: CGFloat {
        max(44, stageH / 2 - 38 - barH - 24 - (skipKey.isEmpty ? 0 : 50) - (showNextUp ? 104 : 0))
    }
    /// A screen too low for a caption above the title (an iPhone on its side): it goes beside the title.
    var cueBeside: Bool {
        guard Platform.isPhone, controlsVisible, barH > 0, stageH > 0 else { return false }
        return stageH / 2 - 38 - barH < 110
    }
    var cueRoomBeside: CGFloat { max(36, stageH / 2 - 26 - (barH - titleH)) }
    private var stageW: CGFloat {
        #if os(iOS)
        return UIScreen.main.bounds.width
        #else
        return 1920
        #endif
    }
    /// The same for subtitles the native engine draws itself: how far up they must sit while the controls
    /// show (share of the screen's height), and the largest size that still fits under the middle buttons.
    var nativeCueLift: (raise: Double, maxScale: Double) {
        guard controlsVisible, barH > 0, stageH > 0 else { return (0, 9) }
        #if os(tvOS)
        let edge = max(0, (1080 - stageH) / 2)
        let up = barH - TV.dp(32) + edge
        return (Double(up / 1080), Double((540 - TV.dp(30) - up) / 1080) / (32.0 / 720 * 1.25 * 3))
        #elseif os(macOS)
        return (Double(max(150, barH - 28) / stageH), 9)
        #else
        let full = UIScreen.main.bounds.height
        let edge = max(0, full - stageH) + 4        // the strip under the buttons (home bar)
        let up = (cueBeside ? barH - titleH : barH + 12) + edge
        let room = cueBeside ? cueRoomBeside : cueRoomAbove
        return (Double(up / full), Double(room / full) / (38.0 / 720 * 1.25 * (cueBeside ? 2 : 3)))
        #endif
    }

    var subBottomPad: CGFloat {
        switch session.pref("subPos", 0) {
        case 2: return 90
        case 1: return 48
        default: return 8
        }
    }

    @ViewBuilder var menuItems: some View {
        if !subTracks.isEmpty {
            Button { showSubPanel = true } label: { Label("Subtitles", systemImage: "captions.bubble") }
        }
        if audioOpts.count > 1 {
            Menu {
                ForEach(audioOpts.indices, id: \.self) { i in
                    Button(audioName(i)) {
                        userPickAudio(i)
                    }
                }
            } label: { Label("Audio", systemImage: "waveform") }
        }
        Menu {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                Button { setRate(Float(r)) } label: {
                    Text(rate == Float(r) ? "✓ \(r, specifier: "%g")×" : "\(r, specifier: "%g")×")
                }
            }
        } label: { Label("Speed", systemImage: "speedometer") }
        Button { cycleScale() } label: { Label("Aspect: \(scaleMode.capitalized)", systemImage: "aspectratio") }
        if request.season != nil && !allEpisodes.isEmpty {
            Button { showEpisodes = true } label: { Label("Episodes", systemImage: "list.bullet.rectangle") }
        }
        Button { showStats.toggle() } label: { Label(showStats ? "Hide stats" : "Stats", systemImage: "chart.bar") }
    }

    /// The pill currently offered (drives the slide-in animation).
    var skipKey: String {
        if let s = skipState { return s.0 }
        return ""
    }

    /// Recap before intro (precedence), handled latches, 2s tail exclusion, then after-credits
    /// stingers with the floor rule and "(1/2)" sequential labels (Android ticker ~L694-740).
    var skipState: (String, Int)? {
        let tail = 2000
        if windows.recapFrom > 0, !recapHandled, posMs >= windows.recapFrom, posMs < windows.recapTo - tail {
            return ("Skip Recap", windows.recapTo)
        }
        if windows.introFrom > 0, !introHandled, posMs >= windows.introFrom, posMs < windows.introTo - tail {
            return ("Skip Intro", windows.introTo)
        }
        guard durMs > 0, !windows.afterCredits.isEmpty, !acDismissed else { return nil }
        let stingers = windows.afterCredits.filter { $0.count >= 1 && $0[0] > 0 }.sorted { $0[0] < $1[0] }
        let finish = finishPointMs(durMs)
        for (i, st) in stingers.enumerated() {
            let start = st[0]
            let prevEnd = i > 0 ? (stingers[i - 1].count > 1 ? stingers[i - 1][1] : stingers[i - 1][0]) : 0
            let floor = max(finish, max(start - 90_000, prevEnd))
            if posMs >= floor, posMs < start - 1000 {
                let label = stingers.count > 1 ? "After credits (\(i + 1)/\(stingers.count)) ▶" : "After credits ▶"
                return (label, start)
            }
        }
        return nil
    }

    /// "Getting this ready…" card while the placeholder clip loops (Android placeholder
    /// branch) — brand logo + explicit "from the beginning" promise (AJ Oct 5).
    var placeholderBanner: some View {
        CKStage(art: request.meta.background ?? titleBackdrop,
                logo: request.meta.logo ?? titleLogo, name: request.meta.name, episode: episodeLine,
                status: phStat.isEmpty ? "Getting this ready" : phStat,
                note: "It starts by itself, from the beginning.", percent: phPct)
            .allowsHitTesting(false)   // taps still bring up the close button
    }

    @ViewBuilder var skipButton: some View {
        if placeholder || notice { EmptyView() }
        else if let st = skipState {
            // Dismiss beside Skip hides the pill for the rest of this window, like the
            // next-up card's Dismiss (AJ Oct 15). Focus still lands on Skip on appear.
            HStack(spacing: 8) {
                SkipPill(text: st.0, focus: $pfocus) {
                    epTouched = true
                    if st.0 == "Skip Recap" { recapHandled = true }
                    if st.0 == "Skip Intro" { introHandled = true }
                    seek(ms: st.1)
                }
                Button {
                    epTouched = true
                    dismissSkip(st.0)
                } label: {
                    Text("Dismiss").font(.subheadline.bold())
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                }
                .focused($pfocus, equals: .skipDismiss)
            }
        }
    }

    func dismissSkip(_ label: String) {
        if label == "Skip Recap" { recapHandled = true }
        else if label == "Skip Intro" { introHandled = true }
        else { acDismissed = true }
    }

    /// The Next-Up picture: the episode's own; the show's art when it has none, when it won't load, or when
    /// unwatched pictures are hidden (a sharp picture that gives nothing away, instead of a blur).
    func nextPicture(_ ep: Episode, _ empty: Color) -> some View {
        let hide = !session.isWatched(ep.id) && session.pref("blurUnwatched", false)
        let art = [request.meta.background, titleBackdrop, request.meta.poster].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let own = hide ? "" : (ep.thumb ?? "")
        return AsyncImage(url: URL(string: own.isEmpty ? art : own)) { ph in
            if let img = ph.image { img.resizable().aspectRatio(contentMode: .fill) }
            else if ph.error != nil, !own.isEmpty, !art.isEmpty {
                AsyncImage(url: URL(string: art)) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { empty }
            } else { empty }
        }
    }

    /// Next-Up card (Android showNextUpCard): picture, title,
    /// Play / Dismiss. Shown by time-remaining OR crossed credits point; never interrupts.
    func nextUpCard(_ ep: Episode) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                HStack(spacing: 12) {
                    nextPicture(ep, Theme.card)
                    .frame(width: 120, height: 68).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Next up").font(.caption).foregroundStyle(.secondary)
                        Text("S\(ep.season) E\(ep.episode) • \(ep.name)").font(.subheadline.bold()).lineLimit(2)
                        HStack(spacing: 8) {
                            Button {
                                playNextByHand(ep)
                            } label: {
                                Text("Play").font(.caption.bold()).padding(.horizontal, 14).padding(.vertical, 6)
                                    .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
                            }
                            Button("Dismiss") { epTouched = true; showNextUp = false; nextUpDismissed = true }
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .background(Theme.panel.opacity(0.95), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: 360)
            }
            .padding(.trailing, 16).padding(.bottom, controlsVisible ? 120 : 24)
        }
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    /// "Are you still watching?" in the loading screen's look: the show's art and logo, what is
    /// next, two buttons. No answer for 5 minutes = playback stops and the player exits.
    func stillStage<B: View>(@ViewBuilder _ buttons: () -> B) -> some View {
        var next = ""
        if let n = nextEp { next = "Up next: S\(n.season) E\(n.episode)" + (n.name.isEmpty ? "" : " • \(n.name)") }
        return CKStage(art: request.meta.background ?? titleBackdrop, logo: request.meta.logo ?? titleLogo,
                       name: request.meta.name, status: "Are you still watching?", note: next, ring: false,
                       extra: AnyView(VStack(spacing: 16) { HStack(spacing: 14) { buttons() }; CKStopsIn() }.padding(.top, 8)))
    }
    func keepWatching() {
        showStillWatching = false
        if let ep = nextEp { Task { await playEpisode(ep, idle: 0) } } else { close() }
    }
    var stillWatchingCard: some View {
        stillStage {
            stillPill("Keep watching", Theme.accent) { keepWatching() }
            stillPill("I'm done", Color(red: 0.17, green: 0.15, blue: 0.29).opacity(0.85)) { close() }
        }
    }
    private func stillPill(_ t: String, _ fill: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.headline).foregroundStyle(.white).lineLimit(1)
                .frame(width: 158, height: 50).background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Player error handling (Android onPlayerError): remux once, then Retry / Close.
    var errorCard: some View {
        VStack(spacing: 14) {
            Text("⚠️").font(.system(size: 36))
            Text(isLive ? "This channel isn't playing right now" : "This one won't play right now").font(.title3.bold())
            Text(isLive ? "Try another one from the guide, or give it a minute." : "Press Retry to try again.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Retry") { retryPressed() }
                    .font(.headline).padding(.horizontal, 22).padding(.vertical, 10)
                    .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
                Button("Close") { close() }.foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.75))
    }

    // "Ends" clock — remaining runtime (÷ speed) added to now (Android ends-at readout).
    var endsText: String {
        let remain = Double(max(0, durMs - posMs)) / 1000.0 / Double(max(0.1, rate))
        let f = DateFormatter(); f.timeStyle = .short
        return "Ends \(f.string(from: Date().addingTimeInterval(remain)))"
    }

    func clock(_ ms: Int) -> String {
        let s = ms / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    func flashLabel(_ text: String) {
        withAnimation { flash = text }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if flash == text { withAnimation { flash = "" } }
        }
    }

    /// Playback speed (Android showSpeedPicker) — defaultRate keeps it across pause/play (iOS 16+).
    func setRate(_ r: Float) {
        rate = r
        if let n = native { n.setRate(r) }
        player.defaultRate = r
        if native == nil, player.timeControlStatus == .playing { player.rate = r }
        flashLabel(String(format: "%g×", r))
    }

    /// Aspect cycle fit → fill → zoom, persisted per profile (Android cycleScale / scaleMode).
    func cycleScale() {
        let order = ["fit", "fill", "zoom"]
        let i = order.firstIndex(of: scaleMode) ?? 0
        scaleMode = order[(i + 1) % order.count]
        session.setPref("scaleMode", scaleMode)
        flashLabel("Aspect: \(scaleMode.capitalized)")
    }

    // MARK: lifecycle

    func start() async {
        if !isLive, let s = request.season, let e = request.episode {
            Self.lastEpisode = (show: request.meta.id, season: s, episode: e)
        } else { Self.lastEpisode = nil }
        // keep-screen-on while playing (Android FLAG_KEEP_SCREEN_ON fix, Sep 18)
        Platform.keepAwake(true)
        #if os(iOS)
        if !showGuideOverlay { Platform.lockLandscape(true) }   // a channel picked in the upright guide keeps it upright
        #endif
        PlaybackAudio.activate()   // .playback: sound on silent, in background, in the PiP window
        _ = NetPath.shared         // knows by the first hiccup whether there is a connection at all
        startClock()
        animeBegin(request.anime, keep: request.resumeAtMs != nil)
        startLiveScore()           // iPhone, Live TV only: the game on this channel → the Lock Screen
        scaleMode = session.pref("scaleMode", "fit")
        // PRE-PLAY slot check (AJ Oct 16 "I don't want a stream, just the banner"): the list
        // can pass while the slot is free and the slot be taken before the press — the play
        // URL then serves the too-many message CLIP. Ask at the press instead: "no slot" →
        // the banner, and the player never opens the clip.
        if !isLive, !request.placeholder, !request.offline, await session.beat() == false {
            vodKicked = true
            return
        }
        if !isLive {
            // OFFLINE PLAY: no /player/resume — the intro/credits windows captured at
            // download time ride the request's streamWindows instead (Android offlinePlay:
            // the extras replace the serverState fetch), and no slot beat was taken above.
            if !request.offline {
                windows = await PlayerWindows.fetch(session: session, id: request.meta.id,
                                                    season: request.season, episode: request.episode)
            }
            // chapter windows riding on the stream object override /player/resume (Android
            // `windows` intent extra)
            if let sw = request.streamWindows, sw.hasWindows { windows.adopt(sw) }
        }
        player.allowsExternalPlayback = true   // native AirPlay — sends the real video to the TV
        placeholder = request.placeholder
        if placeholder { startPlaceholderPoll(); startPlaceholderStat() }   // Dec 23: this path showed no %/speed
        else if !isLive && !request.offline { Task { await probeMedia() } }
        // resume: local positions map first (synced), server pos as fallback — never in live mode
        // or on a placeholder clip
        var resume = 0
        if !isLive && !placeholder && !request.fromStart {   // Start from beginning: no saved spot, here or on the server
            // left in its last few minutes = finished: it starts over (web and Android rule). The same
            // rule the Play / Resume buttons read, so their label matches what happens here
            let local = session.savedSpot(posKey())
            resume = max(local, windows.resumeMs)
        }
        // another copy taking over from one that died: exactly where that one stopped
        if !isLive, !placeholder, let at = request.resumeAtMs { resume = max(0, at) }
        let r0 = resume
        openResumeMs = r0
        // KNOWN-BAD CONTAINER: don't waste up to 12s waiting for AVPlayer to fail on an MKV —
        // open it where it can play, at the resume point: the native engine on the original
        // file (iPhone / iPad, downloads included), else the /webhls remux (AJ: "playing and
        // skipping around should be smooth").
        let isMkv = request.url.path.lowercased().hasSuffix(".mkv")
        let knownBad = request.offline ? (nativeAllowed && Self.nonAVContainer(request.url))
                                       : (isMkv || (nativeAllowed && Self.nonAVContainer(request.url)))
        if !isLive, !placeholder, knownBad {
            openBest(fromMs: r0)
            if r0 > 0 { sessionStartMs = r0 }
            subTracks = rankSubtitles(request.subtitles)
            await loadSubtitles()
            await mergeV3Subs()
            await fetchMetaExtras()
            nextEp = request.offline ? nil : computeNextEpisode()
            return
        }
        let item = AVPlayerItem(url: playURL)   // playURL = request.url + &d=<device id>
        player.replaceCurrentItem(with: item)
        observeItem(item)
        // audio: the audioLang pref picks the default track (Android audioLang), English fallback
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            let opts = group.options
            // a show this profile picked an audio language for opens in it; else the global pref
            let want = Lang.canon(audioLangWanted)
            let match = { (o: AVMediaSelectionOption, code: String) -> Bool in o.ckLang == code }
            var pick: AVMediaSelectionOption? = nil
            if want != "any" {
                pick = opts.first { match($0, want) } ?? opts.first { match($0, "en") }
                    ?? opts.first { $0.displayName.lowercased().contains("english") }
            }
            if let pick { item.select(pick, in: group) }
            await MainActor.run {
                audioGroup = group; audioNames = []; audioOpts = opts
                animeTracksKnown(opts.map(\.ckLang))
            }
            guard opts.count > 1 else { return }
            let names = await TrackNames.audio(opts, asset: item.asset)
            await MainActor.run { if audioOpts == opts { audioNames = names } }
        }
        // DON'T seek a not-ready item (the resume/fast-forward "stuck & crash" bug — seeking an
        // AVPlayerItem whose status is still .unknown, esp. an MKV AVPlayer can't even open,
        // hangs the surface). Wait for readiness, THEN seek+play; a container AVPlayer can't
        // open goes .failed → the /webhls remux opened AT r0 (no seek needed there).
        Task { @MainActor in
            for _ in 0..<120 {                       // up to ~12s
                if item.status == .readyToPlay {
                    // the same 15 s the Resume label uses (it was 2 minutes here: "Resume · from 1:10" began at 0:00)
                    if (r0 > 15_000 || (request.resumeAtMs != nil && r0 > 0)) && !remuxed {
                        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                            player.seek(to: CMTime(seconds: Double(r0) / 1000, preferredTimescale: 1000),
                                        toleranceBefore: .zero, toleranceAfter: .zero) { _ in c.resume() }
                        }
                        sessionStartMs = r0
                    }
                    player.play()
                    return
                }
                if nativeOn || player.currentItem !== item { return }   // something else took over meanwhile
                if item.status == .failed { if isLive { liveFailed() } else if !remuxed { openBest(fromMs: r0) }; return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if nativeOn || player.currentItem !== item { return }
            if isLive { liveFailed() }              // a channel is never sent down the film conversion route
            else if !remuxed { openBest(fromMs: r0) }    // never became ready → last resort
        }
        // position ticker drives skip buttons + subtitle cues + the account heartbeat
        ensureAVTicker()
        // LIVE: no subtitle tracks ever (Android 2.0.251/258 parity) — the player's own
        // legible selection is forced off in observeItem, and no track list = no Captions UI
        subTracks = isLive ? [] : rankSubtitles(request.subtitles)
        await loadSubtitles()
        await mergeV3Subs()
        // next episode from the REAL episode list (season-crossing, no e+1 guessing).
        // OFFLINE: no next-up — advancing would resolve a NETWORK stream mid-"offline" play
        // (Android parity: downloaded plays are self-contained)
        await fetchMetaExtras()
        nextEp = request.offline ? nil : computeNextEpisode()
    }

    /// Fill in what a bare PlayRequest lacks: the episode list (CW resume has none — the
    /// Episodes button vanished) and the title LOGO for the loading screen (list metas
    /// carry no logo; Android always shows the graphic title).
    func fetchMetaExtras() async {
        guard !isLive, !placeholder, !request.offline else { return }
        if (request.meta.logo ?? "").isEmpty || (request.meta.background ?? "").isEmpty || (request.season != nil && request.episodes.isEmpty) {
            let m = await Catalog.fullMeta(session: session, type: request.season != nil ? "series" : "movie",
                                           id: request.meta.id)
            if titleLogo == nil, let lg = m["logo"] as? String, !lg.isEmpty { titleLogo = lg }
            if titleBackdrop == nil, let bg = m["background"] as? String, !bg.isEmpty { titleBackdrop = bg }
            if request.season != nil, fetchedEpisodes.isEmpty {
                fetchedEpisodes = (m["videos"] as? [[String: Any]] ?? []).compactMap(Episode.init)
            }
        }
    }

    func observeItem(_ item: AVPlayerItem) {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        // frame tap for the seek-hold snapshot (plain HLS, never FairPlay — always allowed)
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(out)
        // REQUIRED activation: an attached output doesn't necessarily deliver until asked
        // (Apple samples always call this) — without it hasNewPixelBuffer can stay false
        // forever and no frame was ever captured (AJ Oct 5 "STILL doesn't hold")
        out.requestNotificationOfMediaDataChange(withAdvanceInterval: 0.25)
        holdOut = out
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                object: item, queue: .main) { _ in
            Task { @MainActor in onEnded() }
        })
        // mid-play stall (Android onPlayerError): hand the same position to the remux once
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                                object: item, queue: .main) { _ in
            Task { @MainActor in onError() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemNewErrorLogEntry,
                                                                object: item, queue: .main) { _ in
            Task { @MainActor in if item.status == .failed { onError() } }
        })
        // LIVE: never captions (Android 2.0.258 "live captions can never render") — AVPlayer
        // auto-selects an embedded 608/708 caption track when the system's accessibility
        // captioning is on. Force the legible selection OFF, and once more at readiness:
        // the automatic selection lands when the item becomes ready and would override an
        // earlier nil. VOD subtitles (our own cue overlay) are untouched.
        if isLive {
            Task {
                guard let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
                item.select(nil, in: g)
                for _ in 0..<40 {   // up to ~10s for readiness; live items start fast
                    if item.status == .readyToPlay { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                item.select(nil, in: g)
            }
        }
    }

    /// AVPlayer's 4Hz position ticker — added once, however playback got onto AVPlayer.
    func ensureAVTicker() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 40),
                                                      queue: .main) { t in
            Task { @MainActor in tick(remuxBaseMs + Self.safeMs(t.seconds)) }
        }
    }

    @State var errorRetried = false
    func onError() {
        if nativeOn { return }   // a late AVPlayer notification after the engine took over
        if failingOver || netWaiting || stopped { return }
        if isLive { liveFailed(); return }   // retune / the next feed / the plan card — never the film route
        if !remuxed { openBest(fromMs: posMs); return }
        // the server's conversion of this copy failed: the same copy once more, then another copy
        // (not the failure a quick second jump causes by itself — that one is the reopen just below)
        let jumped = lastSeekAt.map { Date().timeIntervalSince($0) < 5 } ?? false
        if !jumped, copyDied(net: Self.connectionError(player.currentItem?.error)) { return }
        if !errorRetried {
            // a fast double-seek kills the previous transcode session mid-handshake and the
            // player reports failure — one silent reopen at the same spot rescues it
            errorRetried = true
            playRemux(fromMs: posMs)
            Task { try? await Task.sleep(for: .seconds(6)); errorRetried = false }
            return
        }
        if failover() { return }
        failed = true
    }


    /// NaN/∞-safe CMTime→ms (Int(NaN) is a Swift runtime CRASH — currentTime() on a torn-down
    /// or failed item returns invalid time; this was the "crashes when I try to play" bug).
    nonisolated static func safeMs(_ seconds: Double) -> Int { seconds.isFinite ? Int(seconds * 1000) : 0 }

    nonisolated static let holdCtx = CIContext(options: nil)
    /// Snapshot the frame currently on screen into heldFrame (best-effort, never throws the
    /// seek off course) — called right BEFORE a seek/reopen tears the picture down.
    func captureHold() {
        if nativeOn { return }   // the engine holds its own last picture through a seek
        // if after everything there's STILL no frame to hold, the app phones home WHY —
        // one [seekhold] beacon per run (server TG-dedups 6h/model) ends the build-guessing
        defer { if heldFrame == nil { beaconHold() } }
        guard let item = player.currentItem, item.status == .readyToPlay,
              let out = holdOut else { return }
        // the output's own clock maps "what's on screen right now" better than currentTime,
        // and the copy itself is the authoritative test (hasNewPixelBuffer false-negatives);
        // when both copies miss, fall back to the tick's rolling stash (≤250ms old)
        var t = out.itemTime(forHostTime: CACurrentMediaTime())
        if !t.isValid { t = item.currentTime() }
        guard let pb = (t.isValid ? out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) : nil)
                ?? out.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
                ?? lastPixelBuffer
        else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if let cg = Self.holdCtx.createCGImage(CIImage(cvPixelBuffer: pb),
                                               from: CGRect(x: 0, y: 0, width: w, height: h)) {
            heldFrame = cg
        }
    }

    /// Field diagnostic for "doesn't hold the frame": reports exactly which link is empty.
    /// Mid-play only — captureHold also runs on the initial-open remux fallback where no
    /// frame can exist yet (that false-fired the first beacon).
    func beaconHold() {
        guard firstFrame, !Self.holdBeaconSent else { return }
        Self.holdBeaconSent = true
        let st = player.currentItem?.status.rawValue ?? -1
        let info = "[seekhold] \(CrashGuard.buildTag) remuxed=\(remuxed) out=\(holdOut != nil) stash=\(lastPixelBuffer != nil) dry=\(holdDry) status=\(st)"
        Task {
            let model = API.deviceModel + " " + ProcessInfo.processInfo.operatingSystemVersionString
            _ = try? await API.postJSON("/tvapp/crash",
                                        body: ["v": Session.appVer + " " + CrashGuard.buildTag, "model": model, "trace": info])
        }
    }

    func posKey() -> String {
        if let s = request.season, let e = request.episode { return "\(request.meta.id):\(s):\(e)" }
        return request.meta.id
    }

    // MARK: ticker

    func noteTick() {
        let nowAt = Date()
        if let last = lastTickAt, nowAt.timeIntervalSince(last) > 60 { resumedAt = nowAt }
        lastTickAt = nowAt
    }

    func tick(_ ms: Int) {
        // the clock stood still for over a minute (the Mac or Apple TV slept): same rule as a long pause
        noteTick()
        if shuttleLevel != 0 { return }   // the scan owns posMs — don't let the clock fight it
        // a jump still on its way: the player reports the OLD spot until it lands, and a second quick tap
        // on +10 used to start from there
        let ms = !nativeOn && pendingSeeks > 0 ? posMs : ms
        // a seek requested while the item was loading — apply it now that frames flow
        if !nativeOn, pendingSeekMs >= 0, !remuxed {
            // (until it is ready the clock reads 0: the spot being gone to stays the spot)
            guard let it = player.currentItem, it.status == .readyToPlay else { return }
            let t = pendingSeekMs; pendingSeekMs = -1
            player.seek(to: CMTime(seconds: Double(t) / 1000, preferredTimescale: 1000),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        // keep the hold-frame output AWAKE: AVPlayerItemVideoOutput suspends buffer delivery
        // after ~1s without a poll, so a capture attempted only at seek time always came back
        // nil (the "doesn't hold the frame" bug). Poll at 4Hz AND stash the newest buffer —
        // captureHold then always has a frame no older than 250ms even if the on-demand
        // copy misses (dormancy restart, FairPlay edge, race with the seek teardown).
        if !nativeOn, let out = holdOut, let it = player.currentItem, it.status == .readyToPlay {
            let t = it.currentTime()
            if out.hasNewPixelBuffer(forItemTime: t),
               let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                lastPixelBuffer = pb
                holdDry = 0
                // FRAME-PROOF clear: drop the held frame only when a REAL new frame exists
                // behind it. timeControlStatus goes .playing (and the seek completion fires)
                // BEFORE the first post-seek frame decodes — clearing on those left the bare
                // layer BLACK for the 1-2s the segment takes (AJ Oct 5 "just black in between")
                if seeking, pendingSeeks == 0, player.timeControlStatus == .playing { seeking = false }
            } else if playing {
                // playing but no buffers flowing = the output suspended (or never started) —
                // re-request delivery every ~2s until frames arrive
                holdDry += 1
                if holdDry % 8 == 4 { out.requestNotificationOfMediaDataChange(withAdvanceInterval: 0.25) }
            }
        }
        if firstFrame, !afterOpenFlash.isEmpty {
            let words = afterOpenFlash
            afterOpenFlash = ""
            withAnimation { flash = words }
            Task { try? await Task.sleep(for: .seconds(4)); if flash == words { withAnimation { flash = "" } } }
        }
        let prev = lastTickPos
        let nowPlaying = !engPaused
        if nowPlaying != playing {
            playing = nowPlaying
            if !nowPlaying { hideTask?.cancel(); controlsVisible = true }   // paused → controls stay up
        }
        posMs = ms
        lastTickPos = ms
        if nativeOn {
            // the engine keeps its last picture up through seeks and stalls: no held frame,
            // just the first-picture latch and a spinner while it waits on data
            if !firstFrame, engRunning { firstFrame = true; seeking = false; scheduleHide() }
            if firstFrame {
                if engWaiting {
                    bufferTicks += 1
                    if bufferTicks >= 3 { seeking = true }
                    // 15 seconds with nothing arriving = that connection is gone: open it again right here
                    if bufferTicks >= 60, cutReopens < 2, !request.offline, !placeholder, !notice {
                        cutReopens += 1; goodTicks = 0
                        openNative(fromMs: posMs)
                        return
                    }
                } else { bufferTicks = 0; seeking = false }
            }
        } else {
        if !firstFrame, player.rate > 0, ms > 0 { firstFrame = true; seeking = false; scheduleHide() }
        else if seeking, pendingSeeks == 0, player.timeControlStatus == .playing {
            // frame-proof clear lives in the keep-alive above; this is only the fallback for
            // a dead output — don't hold the frozen frame hostage forever, release after ~2.5s
            seekClearTicks += 1
            if seekClearTicks >= 10 { seeking = false; seekClearTicks = 0 }
        } else { seekClearTicks = 0 }
        // mid-play buffering (seek landing, remux catching up): >0.75s of waiting shows the
        // loading card instead of a black surface (AJ: "black screen 5-10s before it plays")
        if firstFrame, player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            bufferTicks += 1
            if bufferTicks >= 3 && !seeking { seeking = true }
        } else { bufferTicks = 0 }
        }
        // a minute of clean play and the retries start over: they were counted for the whole episode, so a
        // third hiccup two hours in ended it
        if cutReopens > 0 { if engRunning { goodTicks += 1; if goodTicks >= 240 { cutReopens = 0; goodTicks = 0 } } }
        let cueMs = ms - subOffsetMs
        // never draw episode-timed cues over the waiting/notice clip (AJ Dec 7 "why do i
        // see subtitles playing but it says caching") — gating the draw beats clearing
        // subCues, which an async track load could silently refill mid-wait
        currentCue = (placeholder || notice || !firstFrame) ? ""
            : (subCues.first(where: { cueMs >= $0.from && cueMs <= $0.to })?.text ?? "")
        // seek discontinuity (Android onPositionDiscontinuity / pendingIntroFrom): jumping back
        // BEFORE a window re-arms its latch; crossing a window's end without skipping latches it
        if abs(ms - prev) > 3000 {
            if windows.introFrom > 0 && ms < windows.introFrom { introHandled = false }
            if windows.recapFrom > 0 && ms < windows.recapFrom { recapHandled = false }
            // an embedded track streamed from `t` has nothing before it — re-stream on a big seek back
            if subIndex >= 0, subIndex < subTracks.count, let idx = subTracks[subIndex]["embedded"] as? Int,
               ms < subxFrom {
                subCues = []
                streamEmbedded(index: idx, track: subIndex, fromMs: max(0, ms - 30_000))
            }
        }
        if windows.introTo > 0 && prev < windows.introTo && ms >= windows.introTo { introHandled = true }
        if windows.recapTo > 0 && prev < windows.recapTo && ms >= windows.recapTo { recapHandled = true }
        if isLive || placeholder { return }
        // NOTICE-CLIP TRIPWIRE: a "real" VOD open whose file turns out to be 3-90s long is a
        // server message clip (29-31s / 295-305s = the WAITING clip's signature → full
        // placeholder mode instead). Checked BEFORE the heartbeat ever sees a duration, so
        // the clip's clock can't reach progress/watched/next-up even when detection raced.
        if !notice, !noticeCleared, !request.offline {
            let d = nativeOn ? (native?.snapshot().durMs ?? 0)
                  : (remuxed ? probedDurMs : Self.safeMs(player.currentItem?.duration.seconds ?? .nan))
            if d > 0 { noticeCheck(d) }
        }
        if notice || clipAsking || placeholder { return }
        heartbeat()
        stingerNudge()
        nextUpTick()
        if showStats && beatCount % 2 == 0 { updateStats() }
    }

    /// One-time "🎬 This movie has a scene during/after the credits" ~4 min before the first
    /// stinger (Android stinger nudge ~L778-785).
    func stingerNudge() {
        guard !stingerToastShown, request.season == nil,
              let first = windows.afterCredits.compactMap({ $0.first }).min(), first > 0,
              posMs >= first - 240_000, posMs < first - 200_000 else { return }
        stingerToastShown = true
        withAnimation { toast = "🎬 This movie has a scene during/after the credits" }
        Task {
            try? await Task.sleep(for: .seconds(6))
            withAnimation { toast = "" }
        }
    }

    /// Prefetch the next episode's stream 5 min out (instant advance) and show the Next-Up
    /// card by time-remaining or once the credits point is crossed.
    func nextUpTick() {
        guard durMs > 0, request.season != nil, let ep = nextEp else { return }
        let remain = durMs - posMs
        if nextReq == nil && remain <= 300_000 { Task { await prefetchNext(ep) } }
        // card pops where the credits START, not early (AJ Oct 15 "right at the end
        // almost"): real signal (last sub cue → learned clicks) used as-is — the server
        // already biases learned clicks 30s early, so the old client +30s stacked into
        // "minutes early". No signal at all = 10s before file end (was effectively 90s).
        // Watched-marking (finishPointMs with its 90s default) is untouched. The 60s
        // floor scales down so sub-90s episodes (Bluey Minisodes) can still show the card.
        // +10s: pop BEFORE the content ends (AJ Oct 16 "10 seconds before the episode is
        // over" — the learned next-click median is measured after people sat through some
        // credits, so the signal alone runs late). No signal = 60s before file end.
        // The lead itself, NOT the watched mark (Dec 29): that one is capped at 92% of the episode, so on an
        // hour-long show the card came up minutes before Android's.
        let lead = creditsLead(durMs)
        let cardLead = min(lead.map { max($0, 0) + 10_000 } ?? 60_000, 180_000)
        if !showNextUp && !nextUpDismissed && remain > 0 && remain <= cardLead && posMs > min(60_000, durMs / 2) {
            withAnimation { showNextUp = true }
        }
    }

    /// Android ticker parity: instant start-stamp (the moment playback starts, stamp + push
    /// so other devices resume-target immediately), first report ~20s in then every 30s,
    /// local resume bar every 30s, account blob every 90s — all gated on a MOVING position
    /// (the zombie guard: a stick frozen "playing" for 26h must never pin CW everywhere).
    func heartbeat() {
        if let n = native { let d = n.snapshot().durMs; if d > 0 { durMs = d } }
        else if remuxed { if probedDurMs > 0 { durMs = probedDurMs } }
        else if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { durMs = Int(d * 1000) }
        // this runs on every tick, four a second: everything below counts SECONDS (it used to count ticks, so
        // progress went up every 7 s, the account every 22 s — four times what was meant)
        beatTicks += 1
        guard beatTicks % 4 == 0 else { return }
        beatCount += 1
        // never track progress on the "getting this ready" loop — its clock was being saved
        // as the EPISODE's position (local + server), so the real file resumed minutes in
        // (AJ Oct 5 "3 minutes into the getting-ready screen = show starts at 3 minutes")
        // progress/position tracking only while actually PLAYING — the "getting this ready" loop's
        // clock must never save as the episode's position (AJ Oct 5 "3 min into ready = starts at 3 min")
        guard !placeholder, !notice, engRunning, durMs > 0, !finishedHandled else { return }
        if !startStamped {
            startStamped = true
            savePos(max(posMs, 500), durMs, push: true)
        }
        let moved = posMs != lastBeatPos
        if !firstReported && posMs >= 20_000 {
            firstReported = true
            session.reportProgress(id: request.meta.id, season: request.season,
                                   episode: request.episode, pos: posMs, dur: durMs)
        } else if beatCount % 30 == 0 && moved {
            session.reportProgress(id: request.meta.id, season: request.season,
                                   episode: request.episode, pos: posMs, dur: durMs)
        }
        if beatCount % 30 == 0 && posMs >= 1000 && moved {
            lastBeatPos = posMs
            savePos(posMs, durMs, push: false)   // local bar; the blob rides the 90s push
        }
        if beatCount % 90 == 0 && moved {
            session.push()
            Task { await reconcileServer() }
        }
    }

    /// Mid-play resume conflict (Android start() server-state block): if another device is
    /// >60s AHEAD on this same episode, offer the jump instead of silently overwriting it.
    func reconcileServer() async {
        let w = await PlayerWindows.fetch(session: session, id: request.meta.id,
                                          season: request.season, episode: request.episode)
        // started over on purpose: the old spot on the server is not "another device ahead"
        if !request.fromStart, w.resumeMs > posMs + 60_000, w.resumeMs < durMs { serverAhead = w.resumeMs }
        // MARKER RE-POLL (Oct 16, AJ's Landman E10): the analyzer often publishes
        // intro/recap windows DURING the first viewer's watch — adopt them when the
        // initial fetch came back empty, so the pills still appear mid-episode.
        if !windows.hasWindows && w.hasWindows { windows.adopt(w) }
    }

    /// Stats overlay (Android updateStats): resolution / fps / dropped frames / bitrate.
    func updateStats() {
        if let n = native {
            stats = n.statsLine() + "  native"
            if !probeInfo.isEmpty { stats += "\n" + probeInfo }
            return
        }
        guard let item = player.currentItem else { return }
        let size = item.presentationSize
        var fps = 0.0
        if let track = item.tracks.first(where: { $0.assetTrack?.mediaType == .video }) {
            fps = Double(track.currentVideoFrameRate)
        }
        let log = item.accessLog()?.events.last
        let dropped = log?.numberOfDroppedVideoFrames ?? 0
        let kbps = Int((log?.observedBitrate ?? 0) / 1000)
        stats = String(format: "%.0f×%.0f  %.1f fps  dropped %d  %d kbps  ",
                       size.width, size.height, fps, dropped, kbps) + (remuxed ? "remux" : "direct")
        if !probeInfo.isEmpty { stats += "\n" + probeInfo }
    }

    /// Save position ("pos|dur|ts") + keep the Continue Watching entry fresh (with the ts the
    /// server sorts by) and the scoped cw: add stamp so removals merge across devices.
    func savePos(_ pos: Int, _ dur: Int, push: Bool) {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        var ps = session.pstate()
        var positions = ps["positions"] as? [String: Any] ?? [:]
        positions[posKey()] = "\(pos)|\(dur)|\(now)"
        ps["positions"] = positions
        var cw = ps["continue"] as? [[String: Any]] ?? []
        var entry = request.meta.dict
        entry["ts"] = now
        if let i = cw.firstIndex(where: { $0["id"] as? String == request.meta.id }) {
            cw.remove(at: i)
        } else {
            var added = ps["addedTs"] as? [String: Any] ?? [:]
            added["cw:" + request.meta.id] = now
            ps["addedTs"] = added
        }
        cw.insert(entry, at: 0)
        ps["continue"] = Array(cw.prefix(100))   // cut to 12, older shows left the row and came back with the sync
        // per-title last-episode pointer — resume-on-tap lands on the right episode.
        // cwlastts = WHEN this pointer was chosen (Nov 3, parity w/ TV 2.0.245): the merge
        // favors the most recently chosen episode, so going back to an older one sticks.
        if request.season != nil {
            var cwlast = ps["cwlast"] as? [String: Any] ?? [:]
            cwlast[request.meta.id] = posKey()
            ps["cwlast"] = cwlast
            var cwts = ps["cwlastts"] as? [String: Any] ?? [:]
            cwts[request.meta.id] = now
            ps["cwlastts"] = cwts
        }
        session.setPstate(ps, push: push)
    }

    /// How long before the file's end the credits start, best sign first (Android currentLeadMs); nil = no sign.
    func creditsLead(_ dur: Int) -> Int? {
        // a named end-credits chapter in the served file = EXACT content end (Oct 16). One earlier than 85%
        // of the runtime is a wrong guess, not credits (Android Oct 22)
        let exact = windows.creditsAt < dur && windows.creditsAt >= dur * 85 / 100 ? dur - windows.creditsAt : -1
        if windows.creditsAt > 0, (10_000...600_000).contains(exact) { return exact }
        // the last spoken line, once the whole subtitle file is here (a half-arrived one ends anywhere)
        let lastCue = subsDone ? (subCues.map(\.to).max() ?? 0) : 0
        let subsLead = lastCue > 0 ? dur - lastCue - 2000 : -1
        if (15_000...300_000).contains(subsLead) { return subsLead }
        // server `credits` is a LEAD (ms remaining at the family's next-clicks), not an
        // absolute position — treating it as one pushed the card to the 80% floor = a flat
        // 3-min-early pop whenever learned credits existed (Oct 16, Android parity)
        if windows.credits > 0 { return min(max(windows.credits + 5_000, 20_000), 240_000) }
        return nil
    }

    /// Position where the episode is "basically over" (credits rolling): last subtitle cue
    /// + 2s when plausible (15s–5min lead) → learned credits from /player/resume → 90s
    /// default, floored at 80% of the runtime (Android finishPointMs/currentLeadMs).
    func finishPointMs(_ dur: Int) -> Int {
        let lead = creditsLead(dur) ?? 90_000
        // CAP (AJ Sep 28, parity w/ TV 2.0.123): finished by 90% (movies) / 92% (shows) so a
        // long-credits movie marks watched + leaves Continue Watching without sitting through credits.
        let cap = dur * (request.season != nil ? 92 : 90) / 100
        return min(max(dur - max(lead, 0), dur * 80 / 100), cap)
    }

    /// NOT watched if you barely played it: starting near the top + <2 min played is never
    /// a finish (the false-watched@4% fix) — the only legit short sit-down is a real
    /// resume near the end (sessionStart ≥ 2min).
    var qualifiesWatched: Bool {
        durMs > 0 && posMs >= finishPointMs(durMs) &&
        (posMs - sessionStartMs >= 120_000 || sessionStartMs >= 120_000)
    }

    /// Mark watched + clear resume (with pos: tombstone so the clear survives the union
    /// merge). Movies also leave Continue Watching — shows stay ("watched E5" still means
    /// "resume the series").
    /// byHand = they pressed Next: done with this episode wherever it was (Android rule).
    func finishEpisode(byHand: Bool = false) {
        guard !finishedHandled, qualifiesWatched || (byHand && !placeholder && !notice && !isLive) else { return }
        finishedHandled = true
        let now = Int(Date().timeIntervalSince1970 * 1000)
        var ps = session.pstate()
        var positions = ps["positions"] as? [String: Any] ?? [:]
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let key = posKey()
        positions.removeValue(forKey: key)
        removed["pos:" + key] = now
        ps["positions"] = positions
        var ids = ps["watchedIds"] as? [String] ?? []
        if request.season != nil {
            if !ids.contains(key) { ids.append(key) }
            added["wt:" + key] = now
            // advance Continue Watching to the next episode with a fresh (blank) bar when we know it
            // — parity w/ TV 2.0.126 (AJ Sep 28): resume the NEXT episode, not replay the finished one.
            if let nx = nextEp {
                var cwl = ps["cwlast"] as? [String: Any] ?? [:]
                cwl[request.meta.id] = "\(request.meta.id):\(nx.season):\(nx.episode)"
                ps["cwlast"] = cwl
                var cwt = ps["cwlastts"] as? [String: Any] ?? [:]
                cwt[request.meta.id] = now; ps["cwlastts"] = cwt   // without it other devices kept the finished episode
            }
            // WATCHED SHELF (parity w/ TV 2.0.126): a show earns Library→Watched only when the
            // episode just finished is the LAST one that exists (nothing after it) — handles
            // 7/8-with-finale-pending and jumping in mid-series. Uses the cached episode list.
            // Shelf AND gold eye on every poster of the show, like Android.
            var list = allEpisodes
            if list.isEmpty { list = (MetaCache.shared.cached(request.meta.id) ?? []).compactMap(Episode.init) }
            if !list.isEmpty {
                // more of this season still to come = not finished: no eye, stays in Continue Watching (AJ Dec 29)
                // no date = not out, so it never counts as aired (a list without any dates is taken as it is)
                let dated = list.contains { $0.airMs > 0 }
                let eps = list.filter { $0.season > 0 && ((!$0.unaired && ($0.airMs > 0 || !dated)) || $0.season == request.season) }.map { ($0.season, $0.episode) }
                    .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
                let cs = request.season ?? 0, ce = request.episode ?? 0
                if eps.last.map({ $0.0 == cs && $0.1 == ce }) == true {
                    if !ids.contains(request.meta.id) { ids.append(request.meta.id) }
                    added["wt:" + request.meta.id] = now + 1   // own stamp: the episode keeps its mark if the show's comes off
                    var wt = ps["watchedTitles"] as? [[String: Any]] ?? []
                    if !wt.contains(where: { $0["id"] as? String == request.meta.id }) {
                        wt.insert(request.meta.dict, at: 0)
                    }
                    ps["watchedTitles"] = wt
                    session.setEpBoost(request.meta.id, 0)   // caught up: nothing new until the next one airs
                }
            }
        } else {
            if !ids.contains(request.meta.id) { ids.append(request.meta.id) }
            added["wt:" + request.meta.id] = now
            var wt = ps["watchedTitles"] as? [[String: Any]] ?? []
            if !wt.contains(where: { $0["id"] as? String == request.meta.id }) {
                wt.insert(request.meta.dict, at: 0)
            }
            ps["watchedTitles"] = wt
            var cw = ps["continue"] as? [[String: Any]] ?? []
            cw.removeAll { $0["id"] as? String == request.meta.id }
            ps["continue"] = cw
            removed["cw:" + request.meta.id] = now
            session.clearServerResume(id: request.meta.id)
        }
        ps["watchedIds"] = ids
        ps["addedTs"] = added
        ps["removedTs"] = removed
        session.setPstate(ps)
        session.reportProgress(id: request.meta.id, season: request.season,
                               episode: request.episode, pos: posMs, dur: durMs)
    }

    func playRemux(fromMs: Int) {
        // OFFLINE: the remux lane is a SERVER transcode — there is no server for a local file.
        // An MKV AVPlayer can't open lands here and surfaces the error card instead of
        // hitting /webhls with a file:// url (the Downloads tab warns on MKV up front).
        guard !request.offline else { if nativeOn { nativeStandDown() }; failed = true; return }
        guard !API.serviceBase.isEmpty else { if nativeOn { nativeStandDown() }; failed = true; return }
        let b64 = API.b64url(playURL.absoluteString)
        // /webhls, NOT /webplay: AVFoundation can't consume the piped fragmented-MP4 remux
        // (the exact reason the HLS lane exists — ck-web routes iOS the same way). 302 →
        // event playlist, video stream-copied, audio → AAC.
        guard let remux = URL(string: API.serviceBase + "/webhls?u=\(b64)&t=\(fromMs / 1000)") else { return }
        if nativeOn { nativeStandDown() }   // the remux is AVPlayer's — the engine lets go first
        ensureAVTicker()
        captureHold()
        remuxed = true; seeking = true
        pendingSeeks = 0   // the reopen replaces the item; stale completions must not pin `seeking`
        remuxBaseMs = fromMs
        // the remux really begins at the KEYFRAME at-or-before fromMs (t=873 → 868.2) — snap
        // the clock base to the real start (same /webplay/start snap the web player does) or
        // subtitles + position drift by up to a whole GOP after every seek/fallback.
        Task { @MainActor in
            if let r = try? await API.json("/webplay/start?u=\(b64)&t=\(fromMs / 1000)"),
               let real = r["start"] as? Double, real.isFinite {
                remuxBaseMs = Int(real * 1000)
            }
        }
        let item = AVPlayerItem(url: remux)
        player.replaceCurrentItem(with: item)
        observeItem(item)
        player.play()
        Task {
            try? await Task.sleep(for: .seconds(8))
            // (only while this is still the item on screen: a retry or another copy has its own check)
            if item.status == .failed, player.currentItem === item, !failingOver, !netWaiting, !stopped {
                if !failover() { failed = true }
            }
        }
    }

    /// rough = dragging the bar or a big jump: land on the nearest picture that shows at once. A tap on ±10 or
    /// a Skip button lands exactly.
    func seek(ms: Int, rough: Bool = false) {
        let target = max(0, ms)
        lastSeekAt = Date()
        if let n = native {
            // the original file: a seek is one range request, wherever it lands
            posMs = target
            n.seek(ms: target, rough: rough)
            return
        }
        // asking for the exact frame makes AVPlayer decode its way there; half a second either way is instant
        let tol = CMTime(seconds: rough ? 3 : 0.4, preferredTimescale: 1000)
        if remuxed {
            // inside what ffmpeg has ALREADY transcoded → instant in-playlist seek; only a
            // jump beyond the live edge reopens the session at the target (web parity)
            let local = target - remuxBaseMs
            let transcoded = Int(((player.currentItem?.duration.seconds ?? 0).isFinite
                                  ? (player.currentItem?.duration.seconds ?? 0) : 0) * 1000)
            if local >= 0 && transcoded > 0 && local < transcoded - 4000 {
                captureHold()
                seeking = true   // segment fetch can take a second+ — held frame, not black (AJ)
                pendingSeeks += 1
                player.seek(to: CMTime(seconds: Double(local) / 1000, preferredTimescale: 1000),
                            toleranceBefore: tol, toleranceAfter: tol) { _ in
                    Task { @MainActor in pendingSeeks = max(0, pendingSeeks - 1) }
                }
                posMs = target
                return
            }
            playRemux(fromMs: target)
            posMs = target
            return
        }
        // seeking a not-ready item does nothing and can wedge playback — stash it and apply
        // when the item is ready (handled in the open loop / status poll)
        guard let item = player.currentItem, item.status == .readyToPlay else {
            pendingSeekMs = target; posMs = target; return
        }
        if abs(target - posMs) > 4000 { captureHold(); seeking = true }   // big jump → held frame, not black
        posMs = target
        pendingSeeks += 1
        player.seek(to: CMTime(seconds: Double(target) / 1000, preferredTimescale: 1000),
                    toleranceBefore: tol, toleranceAfter: tol) { _ in
            Task { @MainActor in pendingSeeks = max(0, pendingSeeks - 1) }
        }
    }

    // MARK: subtitles

    /// Ranked track list (Android subtitleOptions): English-best-first, up to 12.
    func rankSubtitles(_ subs: [[String: Any]]) -> [[String: Any]] {
        func score(_ s: [String: Any]) -> Int {
            let lang = (s["lang"] as? String ?? "").lowercased()
            let name = (s["name"] as? String ?? s["id"] as? String ?? "").lowercased()
            var sc = 0
            if lang.hasPrefix("en") || name.contains("english") { sc += 100 }
            // in-video tracks are cut for the exact file being played = best sync — list
            // them above the external OpenSubtitles entries (matches Android's ordering)
            if s["embedded"] != nil || s["nsid"] != nil { sc += 10 }
            // SDH/EMBEDDED-FIRST default (AJ Oct 22, reverses Sep 3): the release's own SDH
            // track ranks TOP (embedded SDH > embedded plain > external plain > external SDH)
            if name.contains("sdh") || name.contains("hearing") { sc += (s["embedded"] != nil || s["nsid"] != nil) ? 5 : -5 }
            if name.contains("forced") { sc -= 20 }
            if TrackNames.isCommentary(s) { sc -= 30 }   // never the one that comes on by itself
            // Japanese is being spoken (anime): the full translation, not the track that only covers signs and songs
            if animeSubs == "en", name.range(of: "sign|song|forced|karaoke", options: .regularExpression) != nil { sc -= 40 }
            return sc
        }
        // Android 2.0.13 filtering: ENGLISH only, forced hidden — every language shown only
        // when no English exists at all (the picker was listing the whole foreign pile).
        func isEnglish(_ s: [String: Any]) -> Bool {
            let lang = (s["lang"] as? String ?? "").lowercased()
            let name = (s["name"] as? String ?? "").lowercased()
            return lang.hasPrefix("en") || lang.contains("english") || name.contains("english")
        }
        func isForced(_ s: [String: Any]) -> Bool {
            ((s["name"] as? String ?? "") + (s["lang"] as? String ?? "")).lowercased().contains("forced")
        }
        // a show whose remembered subtitle language isn't English keeps that language in the
        // list too (and on top), so the memory has something to pick on every episode
        let want = Lang.canon(subLangWanted)
        let mine: (([String: Any]) -> Bool) = { want != "off" && want != "en" && !want.isEmpty && Self.subTrackLang($0) == want }
        let subs = TrackNames.unique(subs)
        let english = subs.filter { (isEnglish($0) || mine($0)) && !isForced($0) }
        let pool = english.isEmpty ? subs.filter { !isForced($0) } : english
        return Array(pool.sorted { score($0) + (mine($0) ? 200 : 0) > score($1) + (mine($1) ? 200 : 0) }.prefix(12))
    }

    /// OpenSubtitles v3 extras (Android Ck.v3Subs): the default subtitle service Android
    /// always queries — without it the iOS picker missed the whole "English (OpenSubtitles
    /// N)" list (AJ: "I don't have the same English srt options like on Android"). English
    /// only, capped at 12, deduped against addon-delivered subs, 1.5s so it can never
    /// delay first frame.
    func mergeV3Subs() async {
        // OFFLINE: only the .srt files saved at download time exist — never the network list
        guard !isLive, !placeholder, !request.offline else { return }
        let id = request.season != nil ? "\(request.meta.id):\(request.season!):\(request.episode ?? 1)" : request.meta.id
        let kind = request.season != nil ? "series" : "movie"
        // plain await with a 6s request timeout — the old 1.5s watchdog RACE cancelled the
        // fetch on any cold DNS/TLS handshake, so the OpenSubtitles list usually never
        // arrived ("where's open subtitles… subtitles always off"). This runs after first
        // frame; it delays nothing.
        var extra: [[String: Any]] = []
        var about: [String: [String: Any]] = [:]   // url → the file's own name / release, for the menu
        if let u = URL(string: "https://opensubtitles-v3.strem.io/subtitles/\(kind)/\(id).json") {
            var rq = URLRequest(url: u); rq.timeoutInterval = 6
            if let (d, _) = try? await URLSession.shared.data(for: rq),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let subs = j["subtitles"] as? [[String: Any]] {
                for o in subs where (o["lang"] as? String) == "eng" {
                    guard let su = o["url"] as? String, !su.isEmpty else { continue }
                    var info: [String: Any] = [:]
                    for (key, from) in [("file", "subtitleFileName"), ("rel", "movieReleaseName"),
                                        ("fmt", "releaseFormat"), ("grp", "releaseGroup")] {
                        if let v = o[from] as? String, !v.isEmpty { info[key] = v }
                    }
                    about[su] = info
                    if extra.count < 12 { extra.append(["url": su, "lang": "eng"].merging(info) { a, _ in a }) }
                }
            }
        }
        guard !extra.isEmpty else { return }
        // the addon's own list is cut from this same feed: its "English 2 … 11" get their real names
        for i in subTracks.indices {
            if let u = subTracks[i]["url"] as? String, let info = about[u] { subTracks[i].merge(info) { a, _ in a } }
        }
        let have = Set(subTracks.compactMap { $0["url"] as? String })
        let fresh = TrackNames.unique(extra).filter { !have.contains($0["url"] as? String ?? "") }
        if !fresh.isEmpty {
            subTracks = Array((subTracks + fresh).prefix(24))
            if subIndex < 0, subsWanted, subTracks.count == fresh.count { pickSub(defaultSubIndex()) }
        }
    }

    func loadSubtitles() async {
        guard subsWanted, !placeholder, !isLive else { subIndex = -1; return }
        if subTracks.isEmpty, !request.offline, let base = session.addonBase(), !isLive {
            // the addon attaches ranked subtitle files to each stream response — refetch the
            // stream list for this item and take this stream's list
            let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let type = request.season != nil ? "series" : "movie"
            if let r = try? await API.json("/stream/\(type)/\(posKey()).json?u=\(u)", base: base),
               let streams = r["streams"] as? [[String: Any]],
               let mine = streams.first(where: { $0["url"] as? String == request.url.absoluteString }) ?? streams.first,
               let subs = mine["subtitles"] as? [[String: Any]] {
                subTracks = rankSubtitles(subs)
            }
        }
        guard !subTracks.isEmpty else { return }
        pickSub(defaultSubIndex())
    }

    /// Apply a track live (Android applySubtitle): -1 = off; flashes the label.
    func pickSub(_ i: Int) {
        subIndex = i
        guard i >= 0, i < subTracks.count else {
            native?.selectSub(nil)
            subCues = []; subsDone = false; currentCue = ""; flashLabel("Subtitles off"); return
        }
        let t = subTracks[i]
        flashLabel("Subtitles: \(TrackNames.subs(subTracks)[i])")
        subxTask?.cancel(); subxTask = nil; subsDone = false
        // a track inside the file, drawn by the native engine itself (text or picture subs)
        if let sid = t["nsid"] as? Int {
            subCues = []; currentCue = ""
            native?.selectSub(sid)
            return
        }
        native?.selectSub(nil)
        if let idx = t["embedded"] as? Int {
            subCues = []
            streamEmbedded(index: idx, track: i, fromMs: max(0, posMs - 30_000))
            return
        }
        Task {
            guard let surl = t["url"] as? String, let u = URL(string: surl),
                  let data = try? await URLSession.shared.data(from: u).0 else { return }
            // many sub files are NOT UTF-8 (latin-1/windows-1252 SRTs are everywhere) —
            // a strict utf8 decode returned nil and the track silently showed NOTHING
            // while the same stream's subs worked on Android ("iPhone is nada", AJ)
            guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .windowsCP1252)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? String(data: data, encoding: .utf16) else { return }
            if subIndex == i { subCues = SubCue.parse(text); subsDone = true }
        }
    }

    /// Embedded subtitle track via /webplay/subx (IOS_CONTRACTS §4): ffmpeg live-converts to
    /// WebVTT on the file's absolute clock, streamed progressively — cues are appended as
    /// blocks arrive so the first lines show within seconds.
    func streamEmbedded(index: Int, track: Int, fromMs: Int) {
        guard !API.serviceBase.isEmpty,
              let url = URL(string: API.serviceBase + "/webplay/subx?u=\(API.b64url(playURL.absoluteString))&i=\(index)&t=\(fromMs / 1000)")
        else { return }
        subxFrom = fromMs
        subxTask?.cancel(); subsDone = false
        subxTask = Task {
            var req = URLRequest(url: url); req.timeoutInterval = 600
            guard let res = try? await URLSession.shared.bytes(for: req) else { return }
            let bytes = res.0
            var block: [String] = [], whole = false
            do {
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    if line.isEmpty {
                        let cues = SubCue.parse(block.joined(separator: "\n"))
                        block = []
                        if !cues.isEmpty { await MainActor.run { if subIndex == track { subCues += cues } } }
                    } else { block.append(line) }
                }
                whole = true
            } catch { }
            let tail = SubCue.parse(block.joined(separator: "\n"))
            if !tail.isEmpty { await MainActor.run { if subIndex == track { subCues += tail } } }
            if whole, !Task.isCancelled { await MainActor.run { if subIndex == track { subsDone = true } } }
        }
    }

    /// GET /webplay/probe → duration / codecs / embedded text-subtitle streams (§4). Embedded
    /// tracks join the addon's ranked list; the codec line feeds the stats overlay.
    func probeMedia() async {
        guard !API.serviceBase.isEmpty,
              let r = try? await API.json("/webplay/probe?u=\(API.b64url(playURL.absoluteString))"),
              (r["duration"] as? Double ?? Double(r["duration"] as? Int ?? 0)) > 0 else { return }
        let dur = r["duration"] as? Double ?? Double(r["duration"] as? Int ?? 0)
        if let cont = r["container"] as? String, cont.contains("matroska"),
           !remuxed, !nativeOn, !firstFrame, !isLive {
            openBest(fromMs: max(posMs, openResumeMs))
        }
        probeInfo = "\(r["vcodec"] as? String ?? "?") / \(r["acodec"] as? String ?? "?") · \(Int(dur / 60)) min"
        probedDurMs = Int(dur * 1000)
        if remuxed { durMs = probedDurMs }
        // the native engine reads the file's own subtitle tracks itself — no server extraction
        if nativeOn { return }
        var added: [[String: Any]] = []
        for s in r["subs"] as? [[String: Any]] ?? [] {
            guard let i = s["i"] as? Int else { continue }
            let rawLang = (s["lang"] as? String ?? "").lowercased()
            let rawTitle = s["title"] as? String ?? ""
            // Fully-untagged in-mux text track (TrollHD-style WEB-DLs): it's the release's own
            // English subs cut for THIS file (best sync), but the English filter in
            // rankSubtitles was dropping it — leaving only external subs timed for a
            // different cut (AJ Oct 12, Gilmore Girls S1E7 "subs don't line up").
            let untagged = (rawLang.isEmpty || rawLang == "und") && rawTitle.isEmpty
            let lang = untagged ? "eng" : (rawLang.isEmpty ? "und" : rawLang)
            var name = "Embedded · " + (untagged ? "English (in-video)" : (rawTitle.isEmpty ? lang : rawTitle))
            if s["forced"] as? Bool == true || s["forced"] as? Int == 1, !name.lowercased().contains("forced") { name += " (forced)" }
            if s["hi"] as? Bool == true || s["hi"] as? Int == 1, !name.lowercased().contains("sdh") { name += " (SDH)" }
            added.append(["lang": lang, "name": name, "embedded": i])
        }
        guard !added.isEmpty else { return }
        subTracks = Array(rankSubtitles(subTracks + added).prefix(12))
        // nothing picked yet (no addon subs) → the best embedded track becomes the default
        if subIndex < 0, subsWanted, !subTracks.isEmpty { pickSub(defaultSubIndex()) }
    }

    // MARK: placeholder hot-swap (IOS_CONTRACTS §5)

    static let uhdFailText = "4K isn’t working. Playing the 1080p copy."

    /// Re-request the stream list every ~18s while the clip loops; the first non-placeholder
    /// stream is hot-swapped in and the normal UI comes back.
    /// Live caching numbers while the waiting clip loops (Dec 7, AJ "a real caching time,
    /// legit, not fake"): the resolver's /tbstat mirror of the stream url returns honest
    /// %/speed/ETA straight off TorBox telemetry. "ready" flips the 18s list poll to 3s.
    func startPlaceholderStat() {
        placeholderStat?.cancel()
        let us = playURL.absoluteString
        // members play the ADDON form (/tbplay/<key>/<hash>) — mirrored at /tbstat
        let statUrl = us.contains("/tbplay/") ? us.replacingOccurrences(of: "/tbplay/", with: "/tbstat/")
                    : us.contains("/tb/") ? us.replacingOccurrences(of: "/tb/", with: "/tbstat/") : ""
        guard !statUrl.isEmpty else { return }
        placeholderStat = Task {
            while !Task.isCancelled, placeholder {
                if let su = URL(string: statUrl),
                   let (data, _) = try? await URLSession.shared.data(from: su),
                   let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let st = j["state"] as? String ?? ""
                    let pct = Int((j["pct"] as? Double) ?? Double(j["pct"] as? Int ?? 0))
                    let eta = (j["etaSec"] as? Int) ?? -1
                    let spd = (j["speedBps"] as? Int) ?? 0
                    let spdTxt = spd >= 50_000 ? String(format: " · %.1f Mbps", Double(spd) * 8 / 1_000_000) : ""
                    let etaTxt = (1...89).contains(eta) ? " · about \(eta)s left"
                               : (90...1800).contains(eta) ? " · about \((eta + 30) / 60) min left" : ""
                    // 4K RULE (AJ Dec 30, same as the website): a 4K copy that is still coming is
                    // waited for, and the screen says so instead of "finding a faster copy". When it
                    // can't be had the screen says that too, then the 1080p copy plays.
                    let uhd = j["uhd"] as? Bool == true, uhdFail = j["uhdFail"] as? Bool == true
                    let line: String
                    if uhd, ["caching", "stalled", "starting", "rescuing"].contains(st) {
                        line = "4K is still getting ready" + (pct > 0 ? " · \(pct)%" : "") + spdTxt + etaTxt
                    } else if uhdFail, st != "ready", st != "finishing" {
                        line = Self.uhdFailText
                    } else {
                    switch st {
                    case "ready":    line = "Starting"
                    case "rescuing": line = "Trying a better copy"
                    case "stalled":  line = "Finding a faster copy"
                    case "caching":  line = eta > 1800
                        ? "Finding a faster copy"
                        : "\(pct)%" + spdTxt + etaTxt
                    case "finishing": line = "Almost there"   // downloaded, CDN processing (Android 2.0.317)
                    case "starting": line = "Starting"
                    default:         line = ""
                    }
                    }
                    await MainActor.run {
                        if uhdFail { ph4kFail = true }
                        phStat = line
                        phPct = st == "ready" || st == "finishing" ? 100 : (st == "caching" || st == "stalled") ? pct : -1
                        if st == "ready" && !phReady {
                            phReady = true
                            // same-breath swap (Android 2.0.316): don't ride out the list
                            // poll's 18s sleep — restart it so the real stream swaps in now.
                            startPlaceholderPoll()
                        }
                    }
                    // near the finish, tighten the poll (Android 2.0.316: 5s → 2s at
                    // pct ≥ 85 or eta ≤ 20) so "ready" lands the moment it's true.
                    let nearDone = (st == "caching" && (pct >= 85 || (1...20).contains(eta))) || st == "finishing"
                    try? await Task.sleep(for: .seconds(nearDone ? 2 : 3))
                } else {
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    func startPlaceholderPoll() {
        placeholderPoll?.cancel()
        placeholderPoll = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(phReady ? 2 : 18))
                guard !Task.isCancelled, let base = session.addonBase(), !request.streamPath.isEmpty else { return }
                let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                guard let r = try? await API.json(request.streamPath + "?u=\(u)", base: base),
                      let list = r["streams"] as? [[String: Any]] else { continue }
                let there = list.filter { !PlayRequest.isPlaceholder($0) && ($0["url"] as? String) != nil
                                          && $0["ckBlocked"] as? Bool != true }   // never hot-swap to the device-limit clip
                guard var real = there.first else { continue }
                // anime: of the copies that are there now, the kind this profile watches
                var mode = request.anime
                if !list.contains(where: Anime.isNotice), Anime.isAnime(list) {
                    let want = session.animeWant(request.meta.id)
                    if let pick = Anime.pickRow(there, want: want) { real = pick }
                    mode = Anime.mode(list: list, row: real, want: want)
                }
                let swap = real, how = mode
                await MainActor.run {
                    if how != animeMode { animeBegin(how) }
                    hotSwap(swap)
                }
                return
            }
        }
    }

    func hotSwap(_ s: [String: Any]) {
        guard let us = s["url"] as? String, let url = URL(string: us) else { return }
        swapped = s
        placeholder = false
        placeholderStat?.cancel(); placeholderStat = nil; phStat = ""; phPct = -1; phReady = false
        firstFrame = false
        // the real episode starts FROM THE BEGINNING — the placeholder loop's clock was
        // leaking in as the start position (remux fallback reopened at posMs = however long
        // they sat on the getting-ready screen)
        posMs = 0; lastTickPos = 0; remuxBaseMs = 0; remuxed = false
        openResumeMs = 0; pendingSeekMs = -1
        startStamped = false; firstReported = false
        let w = PlayerWindows(stream: s)
        if w.hasWindows { windows.adopt(w) }
        subTracks = rankSubtitles(s["subtitles"] as? [[String: Any]] ?? [])
        flashLabel(ph4kFail ? Self.uhdFailText : "Here we go — starting from the beginning")
        ph4kFail = false
        nativeFailed = false; cutReopens = 0
        if url.path.lowercased().hasSuffix(".mkv") || (nativeAllowed && Self.nonAVContainer(url)) {
            // known-bad container: straight to where it can play at 0 (same shortcut the open
            // uses) instead of letting AVPlayer fail and reopen at a stale clock
            openBest(fromMs: 0)
        } else {
            if nativeOn { nativeStandDown() }
            ensureAVTicker()
            let item = AVPlayerItem(url: API.withDevice(url))
            player.replaceCurrentItem(with: item)
            observeItem(item)
            player.play()
        }
        Task {
            await probeMedia()
            if subIndex < 0, !subTracks.isEmpty, subsWanted { pickSub(defaultSubIndex()) }
        }
    }

    // MARK: notice clips (ck-toomany / ck-notreleased / ck-unaired / ck-nostream)

    /// Duration tripwire, run by the tick the moment the loaded item's duration is known.
    func noticeCheck(_ d: Int) {
        // the WAITING clip's signature durations (server contract: those files MUST stay
        // 29-31s or 295-305s — Android detects them the same way): full placeholder mode NOW
        // (banner + stream-list poll + plays-from-0 hot-swap) instead of waiting for
        // onEnded's fallback to catch the first loop
        if (29_000...31_000).contains(d) || (295_000...305_000).contains(d) {
            // …unless it is a PLAN clip of the same length (the 5-minute "subscription ended" one sat on
            // "Getting this ready" for good): where the address really leads says which, before the length does
            guard !clipAsking else { return }
            clipAsking = true
            let id = request.id
            Task { @MainActor in
                let chain = await API.redirectChain(playURL)
                clipAsking = false
                guard !stopped, request.id == id, !placeholder, !notice else { return }
                if let chain, let card = PlanKind.clip(chain) {
                    notice = true; noticeConfirmed = true
                    subCues = []; currentCue = ""; showNextUp = false; controlsVisible = true
                    if !vodKicked { planNote = card }
                    startNoticePoll()
                    return
                }
                placeholder = true
                startPlaceholderPoll()
                startPlaceholderStat()
            }
            return
        }
        guard (3_000...90_000).contains(d) else { return }
        // live-style: no scrubber/Ends, no seeks, no progress, loop on end — the clip IS the
        // message, so no banner either
        notice = true
        subCues = []; currentCue = ""   // episode-timed cues must not draw over the clip
        showNextUp = false
        controlsVisible = true
        startNoticePoll()
    }

    /// Every ~20s (first check fast) walk the ORIGINAL stream url's redirect chain by hand —
    /// HEAD hops with redirects stopped, never a second playback (API.redirectChain). Chain
    /// still lands on a notice file → keep looping the clip. Chain comes back clean AFTER a
    /// confirmed notice → the same url now 302s to the real episode, swap it in. Clean on the
    /// FIRST look = the tripwire caught a real short video (shorts, minisodes) → restore the
    /// normal UI untouched and stand down for the rest of this sit-down.
    func startNoticePoll() {
        noticePoll?.cancel()
        noticePoll = Task {
            var first = true
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(first ? 2 : 20))
                first = false
                guard !Task.isCancelled, notice else { return }
                // probe WITH the device id — blocked-or-clear is a per-device answer;
                // nil = network blip → inconclusive, keep the gates up and retry
                guard let chain = await API.redirectChain(playURL) else { continue }
                let blocked = chain.contains { hop in
                    let h = hop.lowercased()
                    return Self.noticeMarks.contains { h.contains($0) }
                }
                if blocked {
                    let card = PlanKind.clip(chain)
                    await MainActor.run { noticeConfirmed = true; if let card, !vodKicked, planNote != card { planNote = card } }
                    continue
                }
                await MainActor.run {
                    if noticeConfirmed { noticeSwap() }
                    else { notice = false; noticeCleared = true; scheduleHide() }
                }
                return
            }
        }
    }

    /// The chain cleared — the same url serves the EPISODE now. Fresh AVPlayerItem (the old
    /// one cached the clip redirect) at the position the open INTENDED — the clip's loop
    /// clock is discarded wholesale, parity with hotSwap's hard reset (the Oct 5
    /// placeholder-clock-as-resume bug class).
    func noticeSwap() {
        noticePoll?.cancel(); noticePoll = nil
        notice = false; noticeConfirmed = false
        planNote = nil      // the episode never starts under the "Too many devices" card
        firstFrame = false
        // the same 15 s bar the open and the Resume label use: trivial resumes restart from the top
        let target = openResumeMs > 15_000 ? openResumeMs : 0
        posMs = target; lastTickPos = target; sessionStartMs = target
        remuxed = false; remuxBaseMs = 0; durMs = 0; probedDurMs = 0
        startStamped = false; firstReported = false; lastBeatPos = -1
        flashLabel(target > 0 ? "Here we go — picking up where you left off" : "Here we go!")
        if request.url.path.lowercased().hasSuffix(".mkv") || (nativeAllowed && Self.nonAVContainer(request.url)) || nativeOn {
            openBest(fromMs: target)   // known-bad container: straight to where it plays, like the open
        } else {
            ensureAVTicker()
            pendingSeekMs = target > 0 ? target : -1   // the tick applies it the moment the item is ready
            let item = AVPlayerItem(url: playURL)
            player.replaceCurrentItem(with: item)
            observeItem(item)
            player.play()
        }
        // episode-timed extras back on: re-download the cue list we wiped + probe the real file
        if subIndex >= 0, subIndex < subTracks.count { pickSub(subIndex) }
        Task { await probeMedia() }
    }

    // MARK: next episode

    /// The episode after this one from the REAL list — crosses seasons (Android nextEpisode()).
    func computeNextEpisode() -> Episode? {
        guard let s = request.season, let e = request.episode else { return nil }
        let list = allEpisodes.filter { $0.season > 0 }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        if let i = list.firstIndex(where: { $0.season == s && $0.episode == e }), i + 1 < list.count {
            let n = list[i + 1]
            return n.unaired ? nil : n
        }
        if list.isEmpty {   // no list handed over: same-season e+1 (legacy behavior)
            var o: [String: Any] = ["id": "\(request.meta.id):\(s):\(e + 1)", "season": s, "episode": e + 1]
            o["name"] = "Episode \(e + 1)"
            return Episode(o)
        }
        return nil
    }

    func resolveStream(_ ep: Episode) async -> PlayRequest? {
        guard let base = session.addonBase() else { return nil }
        let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let r = try? await API.json("/stream/series/\(ep.id).json?u=\(u)", base: base),
              let all = r["streams"] as? [[String: Any]] else { return nil }
        // the plan ended, every device is in use, this device was signed out: said, not a silent close
        let block = PlanKind.of(r)
        nextBlock = block
        if block != nil { return nil }
        guard let first = all.first(where: { $0["ckBlocked"] as? Bool != true }) else { return nil }
        // anime: the copy of the kind this profile watches (ready copies first). Never among the server's
        // notices — with one of those in the list it is the first row, as before.
        var st = first
        var mode: String? = nil
        if !all.contains(where: Anime.isNotice), Anime.isAnime(all) {
            let want = session.animeWant(request.meta.id)
            if let pick = Anime.pickRow(all, want: want) { st = pick; mode = Anime.mode(list: all, row: pick, want: want) }
        }
        guard let us = st["url"] as? String, let url = URL(string: us) else { return nil }
        var req = PlayRequest(url: url, meta: request.meta, season: ep.season, episode: ep.episode)
        req.anime = mode
        req.episodes = allEpisodes
        req.streamWindows = PlayerWindows(stream: st)
        req.subtitles = st["subtitles"] as? [[String: Any]] ?? []
        req.quality = PlayButtons.quality(of: st)
        return req
    }

    /// Prefetch 5 min before the end (Android prefetchNext) so the advance is instant.
    func prefetchNext(_ ep: Episode) async {
        guard nextReq == nil else { return }
        nextReq = await resolveStream(ep)
    }

    /// The Next button and the Next-up card.
    func playNextByHand(_ ep: Episode) {
        epTouched = true; showNextUp = false
        finishEpisode(byHand: true)
        Task { await playEpisode(ep, idle: 0) }
    }
    func playEpisode(_ ep: Episode, idle: Int) async {
        var req = (nextReq?.episode == ep.episode && nextReq?.season == ep.season) ? nextReq : nil
        if req == nil { req = await resolveStream(ep) }
        guard var r = req else {
            if let why = nextBlock { nextBlock = nil; engPause(); planNote = why } else { close() }
            return
        }
        r.idleEps = idle
        await reloadInPlace(r)
    }

    /// Swap the loaded episode without opening a new player screen (Android = same activity,
    /// new media). Tears the current session down, resets per-episode state, reopens.
    /// sameTitle = another copy of the SAME film / episode taking over (a dead copy): the sitting carries on.
    func reloadInPlace(_ r: PlayRequest, sameTitle: Bool = false) async {
        cutReopens = 0; lastCutMs = -1; goodTicks = 0; pausedAt = nil
        if !sameTitle {
            epOpenedAt = Date(); handAudio = nil
            // save where we were leaving before we drop the old item — never a message clip's clock
            if !isLive && !placeholder && !notice && !finishedHandled && durMs > 0 {
                savePos(posMs, durMs, push: true)
            }
        }
        // the copy before this one is gone: nothing of it is left to count or to play
        swapped = nil
        placeholderPoll?.cancel(); placeholderPoll = nil
        placeholderStat?.cancel(); placeholderStat = nil; phStat = ""; phPct = -1; phReady = false
        liveRetries = 0; liveTried = []; liveFailAt = nil; stallSecs = 0; clipAsking = false
        deadErrs = 0; deadKey = ""; lastSameRetry = nil; netRetried = false; netWaits = 0; retriedKey = ""
        errorRetried = false; resumedAt = nil
        shuttleTimer?.invalidate(); shuttleTimer = nil; shuttleLevel = 0
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let t = timeObserver { player.removeTimeObserver(t); timeObserver = nil }
        player.pause(); player.replaceCurrentItem(with: nil)
        nativeStandDown(); nativeFailed = false   // the engine stays warm for the next episode
        audioGroup = nil; audioOpts = []; audioNames = []
        // reset per-episode state
        reqOverride = r
        firstFrame = false; failed = false; remuxed = false; remuxBaseMs = 0; pendingSeeks = 0
        heldFrame = nil; holdOut = nil
        posMs = 0; durMs = 0; probedDurMs = 0; pendingSeekMs = -1
        subCues = []; subsDone = false; currentCue = ""; subTracks = []; subIndex = -1; caps.reset(); subByHand = false
        nextEp = nil; nextReq = nil; showNextUp = false; nextUpDismissed = false
        noticePoll?.cancel(); noticePoll = nil
        notice = false; noticeConfirmed = false; noticeCleared = false
        introHandled = false; recapHandled = false; acDismissed = false
        finishedHandled = false; startStamped = false; controlsVisible = true
        windows = PlayerWindows()
        await start()
    }

    /// Did the picture stop short of the real end? Minutes left = yes. 20 seconds to 3 minutes left = yes the
    /// first time; stopping at that same spot again means the file really is that short.
    func brokeOff(_ pos: Int, _ dur: Int) -> Bool {
        let left = dur - pos
        if left > 180_000 { return true }
        return left > 20_000 && cutReopens < 2 && (lastCutMs < 0 || pos > lastCutMs + 3000)
    }

    func onEnded() {
        if placeholder { seek(ms: 0); engPlay(); return }   // loop the clip until the real file lands
        // notice clip: loop live-style — NEVER finish/mark-watched/advance off a message video
        if notice {
            if let n = native { n.seek(ms: 0); n.play() } else { player.seek(to: .zero); player.play() }
            return
        }
        // SIGNATURE-DURATION FALLBACK (AJ Oct 16): the waiting clips are exactly ~30s/~300s —
        // if detection missed, ending one must loop + enter placeholder mode, never "finish"
        if (29_000...31_000).contains(durMs) || (295_000...305_000).contains(durMs), !isLive, !request.offline {
            seek(ms: 0); engPlay()
            placeholder = true
            startPlaceholderPoll()
            startPlaceholderStat()   // Dec 23: this path showed no %/speed
            return
        }
        // CUT STREAM ≠ END OF EPISODE (AJ Dec 26 "Are you still watching" out of nowhere): when
        // the source drops mid-file the remux playlist simply ends, and that used to count as
        // the episode finishing → marked watched → auto-advance → an "untouched" episode toward
        // the still-watching prompt. Ending more than 3 minutes short of the true length (and
        // not past the credits mark) is a broken stream: pick the same episode back up where it
        // stopped; after two tries show the normal error instead of skipping ahead.
        if remuxed, !isLive, !request.offline, probedDurMs > 0 {
            let pos = max(remuxBaseMs + Self.safeMs(player.currentTime().seconds), posMs)
            let pastCredits = windows.creditsAt > 0 && pos >= windows.creditsAt
            if !pastCredits, brokeOff(pos, probedDurMs) {
                posMs = pos
                if copyDied() { return }
                if cutReopens < 2 { cutReopens += 1; goodTicks = 0; lastCutMs = pos; playRemux(fromMs: pos) }
                else if !failover() { failed = true }
                return
            }
        }
        // Same rule for the native engine: the file's real length is known from its header, so
        // stopping minutes short of it is a dropped connection (or a cut-off download), not
        // the end. Reopen the original at that spot; after two tries hand it to the remux
        // (a download just shows the error — there is no server offline).
        if let n = native, !isLive {
            let d = n.snapshot().durMs
            let pos = max(n.snapshot().posMs, posMs)
            let pastCredits = windows.creditsAt > 0 && pos >= windows.creditsAt
            if d > 0, !pastCredits, brokeOff(pos, d) {
                posMs = pos
                if copyDied() { return }
                if cutReopens < 2 { cutReopens += 1; goodTicks = 0; lastCutMs = pos; openNative(fromMs: pos) }
                else { nativeDidFail("stream ended early") }
                return
            }
        }
        finishEpisode()
        // Listening with the phone locked / the app left (native engine): don't roll into the
        // next episode unseen — leave Next-Up waiting for the return, same as the pop-out.
        if nativeOn, nativeEngine?.inBackground == true, nextEp != nil {
            showNextUp = true; controlsVisible = true
            return
        }
        // Popped out: the next episode opens as a new player screen, which can't re-enter PiP
        // from the background — so close the pop-out and leave Next-Up waiting for the return.
        if pip.active {
            pip.stop()
            if nextEp != nil { showNextUp = true; controlsVisible = true }
            return
        }
        guard !isLive, session.pref("autoplayNext", true), request.season != nil,
              let ep = nextEp else { close(); return }
        // N consecutive fully-input-less auto-advances → ask before rolling the next
        // …and only an episode that really ran in this sitting (10+ minutes on screen) counts;
        // a short hop to the end neither adds to nor clears the tally
        let ranHere = Date().timeIntervalSince(epOpenedAt) >= 600
        let idle = epTouched ? 0 : request.idleEps + (ranHere ? 1 : 0)
        let askAfter: Int = min(10, max(0, session.pref("stillEps", 3)))   // the profile's own setting, 0 = never ask
        if askAfter > 0, idle >= askAfter {
            showNextUp = false
            showStillWatching = true
            Task {   // no answer in 5 minutes = stop playback and exit
                try? await Task.sleep(for: .seconds(300))
                if showStillWatching { close() }
            }
        } else {
            Task { await playEpisode(ep, idle: idle) }
        }
    }

    func stop() {
        stopped = true
        secTimer?.invalidate(); secTimer = nil
        Platform.keepAwake(false)
        Platform.lockLandscape(false)
        let ns = native?.snapshot()
        let pos = ns != nil ? ((ns?.loaded ?? false) ? max(ns?.posMs ?? 0, posMs) : posMs)
                            : max(remuxBaseMs + Self.safeMs(player.currentTime().seconds), posMs)
        posMs = pos
        if let ns { if ns.durMs > 0 { durMs = ns.durMs } }
        else if remuxed { if probedDurMs > 0 { durMs = probedDurMs } }
        else if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { durMs = Int(d * 1000) }
        if !isLive && !placeholder && !notice && !finishedHandled {
            if qualifiesWatched {
                finishEpisode()
            } else if pos > 5000 {
                savePos(pos, durMs, push: true)
                // one tiny POST per sit-down (Android: exit / episode switch / finish)
                session.reportProgress(id: request.meta.id, season: request.season,
                                       episode: request.episode, pos: pos, dur: durMs, stop: true)
            }
        }
        // OFFLINE items honor the Downloads tab's "Auto-delete watched" toggle — finish
        // something and its download cleans itself up (Android watchedOffline parity)
        #if os(iOS) || os(macOS)
        if request.offline, finishedHandled { Downloads.shared.watchedOffline(itemId: posKey()) }
        #endif
        // free this device's streaming slot the INSTANT the player closes (Live TV
        // close-free parity) — the stop-tagged report above has its own guards, this never
        // ran for an offline play (no slot was ever taken)
        if !isLive && !request.offline { Task { await session.beat(stop: true) } }
        stopLiveScore()
        pip.stop()
        hideTask?.cancel(); hideTask = nil
        shuttleTimer?.invalidate(); shuttleTimer = nil; shuttleLevel = 0
        placeholderPoll?.cancel(); placeholderPoll = nil
        placeholderStat?.cancel(); placeholderStat = nil
        noticePoll?.cancel(); noticePoll = nil
        subxTask?.cancel(); subxTask = nil
        if let t = timeObserver { player.removeTimeObserver(t) }
        timeObserver = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        nativeTeardown()
        session.homeStale += 1   // Home re-pulls + repaints the Continue row on return
    }
}

// MARK: - pieces

struct SkipPill: View {
    let text: String
    var focus: FocusState<PlayerView.PFocus?>.Binding? = nil
    let action: () -> Void
    init(text: String, focus: FocusState<PlayerView.PFocus?>.Binding? = nil, action: @escaping () -> Void) {
        self.text = text; self.focus = focus; self.action = action
    }
    var body: some View {
        if let focus { pill.focused(focus, equals: .skip) } else { pill }
    }
    private var pill: some View {
        Button(action: action) {
            Text(text).font(.subheadline.bold())
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.white.opacity(0.92), in: Capsule())
                .foregroundStyle(.black)
        }
    }
}

/// Seek-step control (Android seekStepSec applied to the seek controls): ⟲10 / ⟳10.
struct SeekButton: View {
    let icon: String, label: String, action: () -> Void
    var onHold: (() -> Void)? = nil   // HOLD = enter the Netflix scan (AJ Oct 11)
    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: icon).font(.system(size: 32, weight: .medium))
                Text(label).font(.system(size: 10, weight: .bold)).offset(y: 1)
            }
            .frame(width: 52, height: 52)
            .contentShape(Rectangle())
            .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
            .foregroundStyle(.white)
        }
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in onHold?() })
    }
}


/// Subtitle side panel (Android showSubtitleSidePanel): stays open with LIVE apply — track
/// list (Off first), size incl. Tiny, background, outline, position.
struct SubtitleLookSheet: View {
    var body: some View {
        NavigationStack {
            Form {
                Section("Look") {
                    PrefPicker(label: "Size", key: "subScale", def: 1.0,
                               options: [(0.6, "Tiny"), (0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Huge"), (2.0, "Giant")])
                    PrefToggle(label: "Background", key: "subBg", def: false)
                    PrefToggle(label: "Outline", key: "subOutline", def: true)
                    PrefPicker(label: "Position", key: "subPos", def: 0,
                               options: [(0, "Normal"), (1, "Raised"), (2, "High")])
                }
            }
            .navigationTitle("Subtitle style").ckInlineTitle()
        }
    }
}

struct SubtitlePanel: View {
    @EnvironmentObject var session: Session
    let tracks: [[String: Any]]
    @Binding var index: Int
    let onPick: (Int) -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section("Track") {
                    Button { onPick(-1) } label: {
                        HStack { Text("Off"); Spacer(); if index < 0 { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } }
                    }
                    ForEach(tracks.indices, id: \.self) { i in
                        Button { onPick(i) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(tracks[i]["lang"] as? String ?? "Track \(i + 1)")
                                    if let n = tracks[i]["name"] as? String ?? tracks[i]["id"] as? String {
                                        Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if index == i { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
                Section("Look") {
                    PrefPicker(label: "Size", key: "subScale", def: 1.0,
                               options: [(0.6, "Tiny"), (0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Huge"), (2.0, "Giant")])
                    PrefToggle(label: "Background", key: "subBg", def: false)
                    PrefToggle(label: "Outline", key: "subOutline", def: true)
                    PrefPicker(label: "Position", key: "subPos", def: 0,
                               options: [(0, "Normal"), (1, "Raised"), (2, "High")])
                    SubtitlePreview()
                }
            }
            .navigationTitle("Subtitles")
            .ckInlineTitle()
        }
    }
}

/// In-player episode panel (Android toggleEpisodePanel): season tabs + episode strip, the
/// current episode highlighted and scrolled into view.
struct EpisodePanel: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var panelDismiss
    let meta: Meta
    let episodes: [Episode]
    let currentId: String
    var inPlayer = false
    var onClose: () -> Void = {}
    let onPick: (Episode) -> Void
    @State private var season = 0
    private var seasons: [Int] { Array(Set(episodes.map(\.season))).filter { $0 > 0 }.sorted() }
    /// Resume fraction from the synced positions map ("pos|dur|ts"), as the title page does.
    private func panelProgress(_ id: String) -> Double {
        guard let s = (session.pstate()["positions"] as? [String: Any])?[id] as? String else { return 0 }
        let p = s.split(separator: "|")
        guard p.count >= 2, let pos = Double(p[0]), let dur = Double(p[1]), dur > 0 else { return 0 }
        return min(1, pos / dur)
    }
    var body: some View {
        if inPlayer {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(meta.name).font(.subheadline.bold()).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").foregroundStyle(.white).frame(width: 44, height: 32) }
                }
                .padding(.leading, Platform.gutter).padding(.trailing, 8)
                rows
            }
            .padding(.top, 8)
            .onAppear { season = episodes.first { $0.id == currentId }?.season ?? seasons.first ?? 0 }
        } else { sheet }
    }
    private var sheet: some View {
        NavigationStack {
            rows
            .padding(.top, 10)
            .background(Theme.bg)
            .navigationTitle(meta.name)
            .ckInlineTitle()
            #if os(macOS)
            // a Mac sheet has no swipe-down: Close (and Esc) dismisses it
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { panelDismiss() } }
            }
            #endif
            .onAppear {
                season = episodes.first { $0.id == currentId }?.season ?? seasons.first ?? 0
            }
        }
    }
    @ViewBuilder private var rows: some View {
            VStack(alignment: .leading, spacing: 10) {
                ScrollViewReader { row in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(seasons, id: \.self) { s in
                                Button("Season \(s)") { season = s }
                                    .buttonStyle(.bordered).tint(s == season ? Theme.accent : .gray)
                                    .id(s)
                            }
                        }.padding(.horizontal, Platform.gutter)
                    }
                    .onAppear { row.scrollTo(season, anchor: .center) }
                    .onChange(of: season) { s in row.scrollTo(s, anchor: .center) }
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(episodes.filter { $0.season == season }.sorted { $0.episode < $1.episode }) { ep in
                                Button { onPick(ep) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        AsyncImage(url: URL(string: ep.thumb ?? "")) { img in
                                            img.resizable().aspectRatio(contentMode: .fill)
                                        } placeholder: { Theme.card }
                                        .frame(width: 150, height: 84)
                                        .blur(radius: (!session.isWatched(ep.id) && session.pref("blurUnwatched", false)) ? 8 : 0)
                                        .clipped()
                                        // same marks as the title page's episode list: full bar
                                        // + ✓ when watched, a part bar when started
                                        .overlay(alignment: .bottomLeading) {
                                            let w = session.isWatched(ep.id), pr = panelProgress(ep.id)
                                            if w || pr > 0.01 {
                                                ZStack(alignment: .leading) {
                                                    Rectangle().fill(.black.opacity(0.5)).frame(width: 150, height: 3)
                                                    Rectangle().fill(Theme.accent).frame(width: 150 * (w ? 1 : pr), height: 3)
                                                }
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .topTrailing) {
                                            if session.isWatched(ep.id) {
                                                CKWatchedEye()
                                                    .padding(5)
                                            }
                                        }
                                        .overlay(alignment: .topLeading) {
                                            if ep.id == currentId {
                                                Text("▶ Playing").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(Theme.accent, in: Capsule()).padding(5)
                                            }
                                        }
                                        .overlay(RoundedRectangle(cornerRadius: 8)
                                            .stroke(Theme.accent, lineWidth: ep.id == currentId ? 2 : 0))
                                        Text("S\(ep.season) E\(ep.episode) • \(ep.name)").font(.caption).lineLimit(1)
                                            .frame(width: 150, alignment: .leading)
                                            .foregroundStyle(ep.id == currentId ? Theme.accent : .primary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(ep.id)
                            }
                        }.padding(.horizontal, Platform.gutter)
                    }
                    .onAppear { proxy.scrollTo(currentId, anchor: .center) }
                    // the season is known a moment after the row is drawn
                    .onChange(of: season) { _ in DispatchQueue.main.async { proxy.scrollTo(currentId, anchor: .center) } }
                }
                Spacer(minLength: 0)
            }
    }
}

// Native AirPlay route button — casts the actual video to an Apple TV / AirPlay device (reliable,
// unlike the web transcode). Also lists other output routes. Apple TV itself is the AirPlay
// receiver, so tvOS shows nothing here.
#if os(iOS)
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = true
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
#elseif os(macOS)
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        return v
    }
    func updateNSView(_ v: AVRoutePickerView, context: Context) {}
}
#else
struct AirPlayButton: View { var body: some View { EmptyView() } }
#endif

// Minimal SRT/VTT cue parser — covers the addon's ranked subtitle files.
struct SubCue {
    let from: Int, to: Int, text: String
    static func parse(_ raw: String) -> [SubCue] {
        var cues: [SubCue] = []
        let blocks = raw.replacingOccurrences(of: "\r", with: "")
            .components(separatedBy: "\n\n")
        for b in blocks {
            let lines = b.split(separator: "\n").map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2,
                  let f = ms(parts[0]), let t = ms(parts[1]) else { continue }
            let text = lines.dropFirst(ti + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if !text.isEmpty { cues.append(SubCue(from: f, to: t, text: text)) }
        }
        return cues
    }
    private static func ms(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .components(separatedBy: " ").first ?? ""
        let p = t.components(separatedBy: ":")
        guard p.count >= 2 else { return nil }
        let sec = Double(p.last ?? "0") ?? 0
        let min = Int(p[p.count - 2]) ?? 0
        let hr = p.count > 2 ? (Int(p[p.count - 3]) ?? 0) : 0
        return hr * 3_600_000 + min * 60_000 + Int(sec * 1000)
    }
}
