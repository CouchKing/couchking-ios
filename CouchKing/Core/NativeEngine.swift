import Foundation
import AVFoundation
import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if canImport(Libmpv)
import Libmpv
#endif

// NATIVE PLAYER ENGINE (iPhone / iPad / Mac / Apple TV) — plays the ORIGINAL file the way the Android
// (ExoPlayer) and desktop (mpv) apps do: MKV / HEVC / AC3 / E-AC3 / DTS, every audio track,
// the file's own subtitle tracks. No server remux, so seeking is a plain range request and a
// dropped connection can pick back up.
//
// libmpv (MPVKit, LGPL build) rendering into a CAMetalLayer. PlayerView keeps every control,
// rule and beat it already has and simply drives this instead of AVPlayer when the source is
// one AVPlayer can't open. Live TV never comes here.
//
// What this engine cannot do: Picture-in-Picture and AirPlay video (both are AVPlayer
// features) — the player hides those two buttons while it is the one playing.

/// One audio or subtitle track inside the file.
struct NativeTrack: Identifiable, Equatable {
    let id: Int            // the engine's track id (what gets selected)
    let kind: String       // "audio" | "sub"
    let lang: String
    let title: String
    let codec: String
    let selected: Bool
    let forced: Bool
    let hearing: Bool      // for the deaf and hard of hearing (SDH)
    let described: Bool    // audio description
    let channels: Int

    /// "English · 5.1 · EAC3" style label for the audio menu.
    var audioLabel: String {
        var parts: [String] = []
        let l = TrackNames.language(lang)
        if !title.isEmpty { parts.append(title) } else if !l.isEmpty { parts.append(l) } else { parts.append("Track \(id)") }
        if !title.isEmpty, !l.isEmpty, !title.lowercased().contains(TrackNames.plain(l).lowercased()) { parts.insert(l, at: 0) }
        if described, !title.lowercased().contains("descri") { parts.append("Audio description") }
        if let c = TrackNames.channelText(channels), !title.contains(c) { parts.append(c) }
        if !codec.isEmpty { parts.append(codec.uppercased()) }
        return parts.joined(separator: " · ")
    }
}

/// What the player reads four times a second.
struct NativeSnapshot {
    var posMs = 0
    var durMs = 0
    var paused = false
    var buffering = false   // waiting on the network, or a seek still landing
    var loaded = false      // the file opened (tracks + duration known)
    var started = false     // the first picture after the open / a seek is on screen
    var eof = false
}

#if canImport(Libmpv)

/// MoltenVK workarounds carried over from the engine's own sample app.
final class CKMetalLayer: CAMetalLayer {
    // MoltenVK sets the drawable to 1x1 to force a present to finish — that flickers and
    // can leave the picture stuck at 1x1
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
    #if !os(tvOS)
    // the render thread flips this; the screen only honours it from the main thread
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
    #endif
}

#if os(macOS)
/// The picture: a plain view whose Metal layer the engine draws into.
final class NativeVideoView: NSView {
    let metalLayer = CKMetalLayer()
    /// The picture area changed size (iPad turned, Mac window resized).
    var resized: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        metalLayer.frame = bounds
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(metalLayer)
        fit()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    /// Clicks belong to the player's own controls.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); fit() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); fit() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); fit() }
    /// Dragged to a screen with a different sharpness.
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); fit() }
    private func fit() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let sc = window?.backingScaleFactor ?? metalLayer.contentsScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = sc
        metalLayer.frame = bounds
        let was = metalLayer.drawableSize
        metalLayer.drawableSize = CGSize(width: bounds.width * sc, height: bounds.height * sc)
        CATransaction.commit()
        if was != metalLayer.drawableSize { resized?() }
    }
}
#else
/// The picture: a plain view whose Metal layer the engine draws into.
final class NativeVideoView: UIView {
    let metalLayer = CKMetalLayer()
    /// The picture area changed size (iPad turned, Mac window resized).
    var resized: (() -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        metalLayer.frame = bounds
        metalLayer.contentsScale = UIScreen.main.nativeScale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(metalLayer)
        fit()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); fit() }
    private func fit() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        let sc = metalLayer.contentsScale
        // the engine sizes its picture from drawableSize — keep it in step with rotation
        let was = metalLayer.drawableSize
        metalLayer.drawableSize = CGSize(width: bounds.width * sc, height: bounds.height * sc)
        CATransaction.commit()
        if was != metalLayer.drawableSize { resized?() }
    }
}
#endif

/// The engine handle as the event queue sees it — read and cleared on that queue only, so
/// a late wake-up after shutdown finds nothing to talk to.
private final class NativeHandleBox {
    var h: OpaquePointer?
}

/// What the engine's wake-up callback points at. It outlives the handle, and only ever
/// queues work — it never touches the engine object directly.
private final class NativeWaker {
    let queue: DispatchQueue
    var drain: (() -> Void)?
    init(queue: DispatchQueue) { self.queue = queue }
    func wake() { queue.async { [weak self] in self?.drain?() } }
}

final class NativeEngine {
    static let available = true

    // ---- crash trip-wire -------------------------------------------------------------
    // Nothing here is run on a real phone before it ships, so the engine guards itself: a
    // flag goes up when a file starts opening and comes down when its first picture shows
    // (or the player closes / the open fails cleanly). An app that died in between finds
    // the flag still up on its next launch — twice in a row on the same build and this
    // device goes back to the old path on its own.
    private static let kOpening = "ckNativeOpening"
    private static let kCrashes = "ckNativeCrashes"
    private static let kBuild = "ckNativeBuild"
    static private(set) var tripped: Bool = {
        let d = UserDefaults.standard
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        if d.string(forKey: kBuild) != build {       // a new build starts with a clean slate
            d.set(build, forKey: kBuild); d.set(0, forKey: kCrashes); d.set(false, forKey: kOpening)
            return false
        }
        if d.bool(forKey: kOpening) {
            d.set(false, forKey: kOpening)
            d.set(d.integer(forKey: kCrashes) + 1, forKey: kCrashes)
        }
        return d.integer(forKey: kCrashes) >= 2
    }()
    /// Turning the Settings switch back on gives the engine another go on this device.
    static func resetTrip() { UserDefaults.standard.set(0, forKey: kCrashes); tripped = false }
    private static func markOpening(_ on: Bool) { UserDefaults.standard.set(on, forKey: kOpening) }
    private static func markGood() {
        UserDefaults.standard.set(false, forKey: kOpening)
        UserDefaults.standard.set(0, forKey: kCrashes)
    }

    /// CI smoke test: `CK_NATIVE_SELFTEST=<media url>` in the environment opens the player on
    /// that url at launch and writes what happened to Documents/native-selftest.json.
    static let selfTestURL: URL? = {
        guard let s = ProcessInfo.processInfo.environment["CK_NATIVE_SELFTEST"], !s.isEmpty else { return nil }
        return URL(string: s)
    }()

    // ---- state -----------------------------------------------------------------------
    let view: NativeVideoView
    private var mpv: OpaquePointer?            // main-thread handle; nil once shut down
    private let box = NativeHandleBox()        // the same handle, owned by `queue`
    private let queue: DispatchQueue
    private let waker: NativeWaker
    private let lock = NSLock()
    private var snap = NativeSnapshot()
    private var pendingSeekMs = -1             // a seek asked for before the file opened
    private var endedFlag = false
    private var holdMs = -1                    // a jump on its way: the old spot is not reported meanwhile
    private var holdRoom = 0
    private var holdAt = Date.distantPast
    private var errorText: String?
    private var tracksDirty = false
    private var tracksStore: [NativeTrack] = []
    private var notes: [NSObjectProtocol] = []
    private var wasPlayingInBackground = false
    private var interruptedWhilePlaying = false
    /// The app is off screen (locked / home / another app). No picture work is allowed there.
    private(set) var inBackground = false
    /// Keep the sound going with the phone locked or the app left (the picture is dropped
    /// and comes back on return). Off = the old behaviour: leaving pauses.
    var backgroundAudio = true
    private var lastScale = ""
    private var lastStyle = ""
    private var lastDelay = 0
    private(set) var ready = false

    init() {
        #if os(macOS)
        view = NativeVideoView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
        #else
        view = NativeVideoView(frame: UIScreen.main.bounds)
        #endif
        let q = DispatchQueue(label: "ck.native.engine", qos: .userInitiated)
        queue = q
        waker = NativeWaker(queue: q)
        guard let h = mpv_create() else { return }
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(view.metalLayer).toOpaque()))
        mpv_set_option(h, "wid", MPV_FORMAT_INT64, &wid)
        // how much of the file stays in memory on each side of the picture: a skip that lands inside it is
        // instant (Dec 29). A Mac has room to spare; phones and Apple TV less.
        #if os(macOS)
        let ahead = "400MiB", behind = "250MiB", secs = "90"
        #elseif os(tvOS)
        let ahead = "150MiB", behind = "100MiB", secs = "60"
        #else
        let ahead = "150MiB", behind = "75MiB", secs = "60"
        #endif
        let opts: [(String, String)] = [
            ("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"),
            ("hwdec", "videotoolbox"),            // hardware decode, software when it can't
            ("profile", "fast"),                  // phone-sized rendering: smooth 4K, kind to the battery
            ("keep-open", "yes"),                 // the end of the file is reported, not auto-closed
            ("idle", "yes"),
            ("cache", "yes"),
            ("demuxer-max-bytes", ahead), ("demuxer-max-back-bytes", behind),
            ("demuxer-readahead-secs", secs),
            ("network-timeout", "30"),
            // a dropped connection reconnects at the byte it stopped on
            ("stream-lavf-o", "reconnect=1,reconnect_on_network_error=1,reconnect_streamed=1,reconnect_delay_max=8"),
            ("sid", "no"), ("sub-auto", "no"), ("subs-fallback", "no"),   // the player picks subtitles itself
            ("osd-level", "0"), ("input-default-bindings", "no"), ("input-vo-keyboard", "no"),
            ("audio-channels", "stereo"),         // phone speakers / headphones: clean downmix of 5.1 / 7.1
            ("volume-max", "100"),
            ("config", "no"), ("osc", "no"), ("ytdl", "no"), ("load-scripts", "no"),
            ("input-media-keys", "no"),           // the player answers those itself
        ]
        for (k, v) in opts { mpv_set_option_string(h, k, v) }
        // subtitles inside the file: the same "Normal" as the player's own (of 720 lines)
        if Platform.isTV { mpv_set_option_string(h, "sub-font-size", "32") }
        else if !Platform.isPhone { mpv_set_option_string(h, "sub-font-size", "29") }
        if SubFont.ready { mpv_set_option_string(h, "sub-font", SubFont.fullName) }   // same font as the app's own subtitles
        mpv_request_log_messages(h, "no")
        guard mpv_initialize(h) >= 0 else { mpv_terminate_destroy(h); return }
        mpv = h
        box.h = h
        ready = true
        view.resized = { [weak self] in self?.pictureResized() }
        mpv_observe_property(h, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 0, "seeking", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 0, "track-list", MPV_FORMAT_NONE)
        waker.drain = { [weak self] in self?.drain() }   // set once, before any event can fire
        // the callback only ever touches the waker, which outlives the engine handle
        mpv_set_wakeup_callback(h, { ctx in
            guard let ctx else { return }
            Unmanaged<NativeWaker>.fromOpaque(ctx).takeUnretainedValue().wake()
        }, Unmanaged.passUnretained(waker).toOpaque())

        // No GPU work is allowed in the background: the picture is dropped on the way out
        // and brought back on the way in. The SOUND carries on (screen locked / app left),
        // like any music or podcast app — unless `backgroundAudio` is off, in which case
        // leaving pauses and coming back carries on, as it always did.
        #if !os(macOS)
        inBackground = UIApplication.shared.applicationState == .background
        let nc = NotificationCenter.default
        notes.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let h = self.mpv else { return }
            self.inBackground = true
            if self.backgroundAudio {
                self.wasPlayingInBackground = false
            } else {
                self.wasPlayingInBackground = !self.snapshot().paused && self.snapshot().loaded
                mpv_set_property_string(h, "pause", "yes")
            }
            mpv_set_property_string(h, "vid", "no")
        })
        notes.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let h = self.mpv else { return }
            self.inBackground = false
            mpv_set_property_string(h, "vid", "auto")
            if self.wasPlayingInBackground { mpv_set_property_string(h, "pause", "no") }
            else if self.snapshot().loaded, self.snapshot().paused {
                // away while paused: land on the exact spot again, so the picture and the subtitle line
                // on screen belong together
                self.seek(ms: self.snapshot().posMs)
            }
            self.wasPlayingInBackground = false
        })
        // A phone call / alarm / Siri takes the speaker: pause, and carry on afterwards when
        // the system says that is what the person expects.
        notes.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let h = self.mpv,
                  let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let kind = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if kind == .began {
                // "you were suspended a while ago" is not a real interruption — nothing to pause
                #if os(iOS)
                if n.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt == AVAudioSession.InterruptionReason.appWasSuspended.rawValue { return }
                #endif
                let s = self.snapshot()
                self.interruptedWhilePlaying = s.loaded && !s.paused
                mpv_set_property_string(h, "pause", "yes")
            } else {
                let opts = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if self.interruptedWhilePlaying, opts.contains(.shouldResume) {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    mpv_set_property_string(h, "pause", "no")
                }
                self.interruptedWhilePlaying = false
            }
        })
        // Headphones unplugged / Bluetooth gone: pause instead of blaring out of the speaker.
        notes.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let h = self.mpv,
                  let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            mpv_set_property_string(h, "pause", "yes")
        })
        #endif
    }

    deinit { shutdown() }

    // ---- transport -------------------------------------------------------------------

    /// Open a url (or a downloaded file) at a position. `audioLang` is the profile's audio
    /// language pref ("en", "any", …).
    func open(url: URL, startMs: Int, audioLang: String, headers: [String: String] = [:]) {
        guard let h = mpv else { return }
        lock.lock()
        snap = NativeSnapshot(); snap.posMs = max(0, startMs)
        pendingSeekMs = -1; endedFlag = false; errorText = nil; holdMs = -1
        tracksDirty = false; tracksStore = []
        lock.unlock()
        NativeEngine.markOpening(true)
        let target = url.isFileURL ? url.path : url.absoluteString
        mpv_set_property_string(h, "start", startMs > 1000 ? String(format: "%.3f", Double(startMs) / 1000) : "none")
        mpv_set_property_string(h, "alang", Lang.variants(audioLang))   // "en" → "en,eng"; "any" → none
        mpv_set_property_string(h, "aid", "auto")
        mpv_set_property_string(h, "sid", "no")
        // opened while off screen (a dropped stream picked back up with the phone locked):
        // sound only — the picture comes back with the app
        mpv_set_property_string(h, "vid", inBackground ? "no" : "auto")
        if !url.isFileURL {
            let hs = headers.map { "\($0.key): \($0.value)" }.joined(separator: ",")
            mpv_set_property_string(h, "http-header-fields", hs)
        }
        mpv_set_property_string(h, "pause", "no")
        command(["loadfile", target, "replace"])
    }

    func play() { if let h = mpv { mpv_set_property_string(h, "pause", "no") } }
    func pause() { if let h = mpv { mpv_set_property_string(h, "pause", "yes") } }

    /// rough = the nearest picture that can be shown at once (dragging the bar, big jumps); exact otherwise.
    func seek(ms: Int, rough: Bool = false) {
        let t = max(0, ms)
        lock.lock()
        let loaded = snap.loaded
        snap.posMs = t
        if loaded { snap.buffering = true; snap.eof = false; holdMs = t; holdRoom = rough ? 15_000 : 1500; holdAt = Date() }
        else { pendingSeekMs = t }
        lock.unlock()
        if loaded { command(["seek", String(format: "%.3f", Double(t) / 1000), rough ? "absolute+keyframes" : "absolute+exact"]) }
    }

    /// 0…1, the Mac's volume slider.
    func setVolume(_ v: Double) { if let h = mpv { mpv_set_property_string(h, "volume", String(format: "%.0f", min(1, max(0, v)) * 100)) } }
    /// How far past the current spot is already here (the Apple TV bar's lighter part).
    func bufferedMs() -> Int {
        guard let h = mpv else { return 0 }
        var d = 0.0
        guard mpv_get_property(h, "demuxer-cache-time", MPV_FORMAT_DOUBLE, &d) >= 0, d.isFinite else { return 0 }
        return Int(d * 1000)
    }
    func setRate(_ r: Float) { if let h = mpv { mpv_set_property_string(h, "speed", String(format: "%.2f", r)) } }

    /// Drop the current file but keep the engine warm for the next episode.
    func stopFile() {
        NativeEngine.markOpening(false)
        command(["stop"])
        lock.lock(); snap = NativeSnapshot(); endedFlag = false; errorText = nil; lock.unlock()
    }

    func snapshot() -> NativeSnapshot { lock.lock(); defer { lock.unlock() }; return snap }
    func takeEnded() -> Bool { lock.lock(); defer { lock.unlock() }; let v = endedFlag; endedFlag = false; return v }
    func takeError() -> String? { lock.lock(); defer { lock.unlock() }; let v = errorText; errorText = nil; return v }
    func takeTracksChanged() -> Bool { lock.lock(); defer { lock.unlock() }; let v = tracksDirty; tracksDirty = false; return v }
    func tracks() -> [NativeTrack] { lock.lock(); defer { lock.unlock() }; return tracksStore }

    // ---- tracks / look ---------------------------------------------------------------

    func selectAudio(_ id: Int) { if let h = mpv { mpv_set_property_string(h, "aid", String(id)) } }
    /// The words of the in-file subtitle on screen right now ("" when none).
    func subText() -> String {
        guard let h = mpv, let c = mpv_get_property_string(h, "sub-text") else { return "" }
        defer { mpv_free(c) }
        return String(cString: c)
    }
    /// nil = no in-file subtitle track shown.
    func selectSub(_ id: Int?) {
        guard let h = mpv else { return }
        mpv_set_property_string(h, "sid", id.map(String.init) ?? "no")
        if id != nil { mpv_set_property_string(h, "sub-visibility", "yes") }
    }
    /// Same sign as the player's own nudge: positive = subtitles later.
    func setSubDelay(ms: Int) {
        guard ms != lastDelay, let h = mpv else { return }
        lastDelay = ms
        mpv_set_property_string(h, "sub-delay", String(format: "%.3f", Double(ms) / 1000))
    }
    /// The profile's subtitle look applied to in-file text tracks.
    /// `raise` = how much of the screen's height the controls cover right now: the text sits above them.
    func applySubStyle(scale wanted: Double, background: Bool, outline: Bool, position: Int,
                       raise: Double = 0, maxScale: Double = 9) {
        let scale = min(wanted, max(0.4, maxScale))
        let rest: Double = position >= 2 ? 82 : (position == 1 ? 91 : 100)
        let pos = Int(max(30, min(rest, 100 - raise * 100)))
        let sig = "\(scale)|\(background)|\(outline)|\(pos)"
        guard sig != lastStyle, let h = mpv else { return }
        lastStyle = sig
        mpv_set_property_string(h, "sub-scale", String(format: "%.2f", scale * SubFont.sizeFactor))
        mpv_set_property_string(h, "sub-border-style", background ? "background-box" : "outline-and-shadow")
        mpv_set_property_string(h, "sub-back-color", background ? "#99000000" : "#00000000")
        mpv_set_property_string(h, "sub-outline-size", outline ? "3" : "0")
        mpv_set_property_string(h, "sub-border-size", outline ? "3" : "0")   // the same setting's older name
        mpv_set_property_string(h, "sub-shadow-offset", outline ? "1" : "0")
        mpv_set_property_string(h, "sub-pos", String(pos))
    }
    /// fit / fill (stretch) / zoom (crop) — the player's Screen button.
    /// The engine only re-measures the screen when the video's own shape changes, so turning an iPad
    /// left a portrait-sized picture in a corner (Dec 29). A change of shape far too small to see
    /// makes it look again; the next turn puts the real one back.
    private var nudged = false
    private var nudgeWork: DispatchWorkItem?
    private func pictureResized() {
        nudgeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let h = self.mpv, !self.inBackground else { return }
            if self.nudged { mpv_set_property_string(h, "video-aspect-override", "-1"); self.nudged = false; return }
            var a = 0.0
            guard mpv_get_property(h, "video-params/aspect", MPV_FORMAT_DOUBLE, &a) >= 0, a > 0.1 else { return }
            mpv_set_property_string(h, "video-aspect-override", String(format: "%.6f", a * 1.0004)); self.nudged = true
        }
        nudgeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    func setScale(_ mode: String) {
        guard mode != lastScale, let h = mpv else { return }
        lastScale = mode
        mpv_set_property_string(h, "keepaspect", mode == "fill" ? "no" : "yes")
        mpv_set_property_string(h, "panscan", mode == "zoom" ? "1.0" : "0.0")
    }

    /// One line for the stats overlay.
    func statsLine() -> String {
        guard let h = mpv else { return "" }
        func s(_ n: String) -> String {
            guard let c = mpv_get_property_string(h, n) else { return "" }
            defer { mpv_free(c) }
            return String(cString: c)
        }
        let fps = Double(s("container-fps")) ?? 0
        let kbps = (Double(s("video-bitrate")) ?? 0) / 1000
        let hw = s("hwdec-current")
        return "\(s("width"))×\(s("height"))  " + String(format: "%.1f fps  ", fps)
            + "dropped \(s("frame-drop-count"))  " + String(format: "%.0f kbps  ", kbps)
            + s("video-codec") + (hw.isEmpty || hw == "no" ? "  software" : "  hardware")
    }

    // ---- teardown --------------------------------------------------------------------

    /// Safe to call twice. The handle is destroyed off the main thread; the view (and its
    /// Metal layer) is held until the engine has let go of it.
    func shutdown() {
        guard let h = mpv else { return }
        mpv = nil
        ready = false
        NativeEngine.markOpening(false)
        for n in notes { NotificationCenter.default.removeObserver(n) }
        notes = []
        let keepView = view
        let keepWaker = waker
        let keepBox = box
        queue.async {
            keepBox.h = nil
            mpv_set_wakeup_callback(h, nil, nil)
            mpv_terminate_destroy(h)
            DispatchQueue.main.async { _ = keepView; _ = keepWaker }
        }
    }

    // ---- internals -------------------------------------------------------------------

    private func command(_ args: [String]) {
        guard let h = mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer<CChar>(strdup($0)) }
        cargs.append(nil)
        defer { for p in cargs { if let p { free(UnsafeMutablePointer(mutating: p)) } } }
        mpv_command_async(h, 0, &cargs)
    }

    /// Runs on `queue` only.
    private func drain() {
        while let h = box.h {
            guard let ev = mpv_wait_event(h, 0) else { break }
            let id = ev.pointee.event_id
            if id == MPV_EVENT_NONE { break }
            switch id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let raw = ev.pointee.data else { break }
                let p = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard let cname = p.name else { break }
                property(String(cString: cname), p, h)
            case MPV_EVENT_FILE_LOADED:
                lock.lock()
                snap.loaded = true
                let ps = pendingSeekMs; pendingSeekMs = -1
                lock.unlock()
                readTracks(h)
                if ps >= 0 {
                    DispatchQueue.main.async { [weak self] in self?.seek(ms: ps) }
                }
            case MPV_EVENT_PLAYBACK_RESTART:
                lock.lock(); let first = !snap.started; snap.started = true; snap.buffering = false; lock.unlock()
                if first { NativeEngine.markGood() }
            case MPV_EVENT_END_FILE:
                guard let raw = ev.pointee.data else { break }
                let e = raw.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if e.reason == MPV_END_FILE_REASON_ERROR {
                    let why = String(cString: mpv_error_string(e.error))
                    NativeEngine.markOpening(false)
                    lock.lock(); errorText = why.isEmpty ? "open failed" : why; lock.unlock()
                }
            case MPV_EVENT_SHUTDOWN:
                return
            default:
                break
            }
        }
    }

    private func property(_ name: String, _ p: mpv_event_property, _ h: OpaquePointer) {
        func dbl() -> Double? {
            guard p.format == MPV_FORMAT_DOUBLE, let d = p.data else { return nil }
            let v = d.assumingMemoryBound(to: Double.self).pointee
            return v.isFinite ? v : nil
        }
        func flag() -> Bool? {
            guard p.format == MPV_FORMAT_FLAG, let d = p.data else { return nil }
            return d.assumingMemoryBound(to: Int32.self).pointee != 0
        }
        switch name {
        case "time-pos":
            if let v = dbl(), v >= 0 {
                let ms = Int(v * 1000)
                lock.lock()
                if holdMs >= 0, abs(ms - holdMs) <= holdRoom || Date().timeIntervalSince(holdAt) > 6 { holdMs = -1 }
                if snap.loaded, holdMs < 0 { snap.posMs = ms }
                lock.unlock()
            }
        case "duration":
            if let v = dbl(), v > 0 { lock.lock(); snap.durMs = Int(v * 1000); lock.unlock() }
        case "pause":
            if let v = flag() { lock.lock(); snap.paused = v; lock.unlock() }
        case "paused-for-cache":
            if let v = flag() { lock.lock(); snap.buffering = v; lock.unlock() }
        case "seeking":
            if let v = flag() { lock.lock(); snap.buffering = v; lock.unlock() }
        case "eof-reached":
            if let v = flag() {
                lock.lock()
                let rising = v && !snap.eof
                snap.eof = v
                if rising && snap.loaded { endedFlag = true }
                lock.unlock()
            }
        case "track-list":
            readTracks(h)
        default:
            break
        }
    }

    /// Runs on `queue`: the file's audio + subtitle tracks.
    private func readTracks(_ h: OpaquePointer) {
        func s(_ n: String) -> String {
            guard let c = mpv_get_property_string(h, n) else { return "" }
            defer { mpv_free(c) }
            return String(cString: c)
        }
        let count = Int(s("track-list/count")) ?? 0
        var out: [NativeTrack] = []
        if count > 0 {
            for i in 0..<min(count, 64) {
                let base = "track-list/\(i)/"
                let type = s(base + "type")
                guard type == "audio" || type == "sub" else { continue }
                guard let id = Int(s(base + "id")) else { continue }
                out.append(NativeTrack(id: id, kind: type, lang: s(base + "lang"), title: s(base + "title"),
                                       codec: s(base + "codec"), selected: s(base + "selected") == "yes",
                                       forced: s(base + "forced") == "yes",
                                       hearing: s(base + "hearing-impaired") == "yes",
                                       described: s(base + "visual-impaired") == "yes",
                                       channels: Int(s(base + "demux-channel-count")) ?? 0))
            }
        }
        lock.lock()
        if out != tracksStore { tracksStore = out; tracksDirty = true }
        lock.unlock()
    }
}

#if os(macOS)
/// The engine's picture in SwiftUI. The view belongs to the engine, so it survives an
/// episode change untouched.
struct NativeSurface: NSViewRepresentable {
    let engine: NativeEngine
    final class Host: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    func makeNSView(context: Context) -> NSView {
        let host = Host()
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.black.cgColor
        attach(host)
        return host
    }
    func updateNSView(_ host: NSView, context: Context) { attach(host) }
    private func attach(_ host: NSView) {
        let v = engine.view
        if v.superview !== host {
            v.removeFromSuperview()
            v.frame = host.bounds
            v.autoresizingMask = [.width, .height]
            host.addSubview(v)
        }
    }
}
#else
/// The engine's picture in SwiftUI. The view belongs to the engine, so it survives an
/// episode change untouched.
struct NativeSurface: UIViewRepresentable {
    let engine: NativeEngine
    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        host.isUserInteractionEnabled = false
        attach(host)
        return host
    }
    func updateUIView(_ host: UIView, context: Context) { attach(host) }
    private func attach(_ host: UIView) {
        let v = engine.view
        if v.superview !== host {
            v.removeFromSuperview()
            v.frame = host.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(v)
        }
    }
}
#endif

#else

/// Never shown (no engine in this build) — keeps the player's layout code compiling.
struct NativeSurface: View {
    let engine: NativeEngine
    var body: some View { Color.clear }
}

/// A build without the engine: never available, so every call site falls
/// through to AVPlayer exactly as before.
final class NativeEngine {
    static let available = false
    static let tripped = false
    static let selfTestURL: URL? = nil
    static func resetTrip() {}
    let ready = false
    let inBackground = false
    var backgroundAudio = false
    func open(url: URL, startMs: Int, audioLang: String, headers: [String: String] = [:]) {}
    func play() {}
    func pause() {}
    func seek(ms: Int, rough: Bool = false) {}
    func setVolume(_ v: Double) {}
    func bufferedMs() -> Int { 0 }
    func setRate(_ r: Float) {}
    func stopFile() {}
    func snapshot() -> NativeSnapshot { NativeSnapshot() }
    func takeEnded() -> Bool { false }
    func takeError() -> String? { nil }
    func takeTracksChanged() -> Bool { false }
    func tracks() -> [NativeTrack] { [] }
    func selectAudio(_ id: Int) {}
    func selectSub(_ id: Int?) {}
    func subText() -> String { "" }
    func setSubDelay(ms: Int) {}
    func applySubStyle(scale: Double, background: Bool, outline: Bool, position: Int,
                       raise: Double = 0, maxScale: Double = 9) {}
    func setScale(_ mode: String) {}
    func statsLine() -> String { "" }
    func shutdown() {}
}

#endif
