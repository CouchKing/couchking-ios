import SwiftUI
import AVKit

// PlayerView ↔ the native engine (Core/NativeEngine.swift).
//
// The rule: anything that used to be handed to the server remux (/webhls) because AVPlayer
// can't open it — MKV above all — is opened by the native engine on its ORIGINAL url
// instead. MP4 / HLS that AVPlayer handles stay on AVPlayer, and so does Live TV, always.
// If the engine fails to open a title, the same title falls back to the remux once, so
// nobody ends up worse off than before. `nativePlayer` (per-profile pref, default on) turns
// the whole thing off without a new build.
extension NativeEngine {
    /// The smoke test plays its sample like a download: no account, no server lanes.
    static func selfTestRequest(_ url: URL) -> PlayRequest {
        var r = PlayRequest(url: url, meta: Meta(id: "selftest", type: "movie", name: "Self test", poster: nil),
                            season: nil, episode: nil)
        r.offline = true
        return r
    }
}

extension PlayerView {
    /// The engine, but only while it is the one playing.
    var native: NativeEngine? { nativeOn ? nativeEngine : nil }

    /// May this title use the native engine at all?
    var nativeAllowed: Bool {
        NativeEngine.available && !isLive && !nativeFailed && !NativeEngine.tripped
            && session.pref("nativePlayer", true)
    }

    /// Containers AVPlayer can't open — known from the name alone, no need to wait for it to fail.
    static func nonAVContainer(_ url: URL) -> Bool {
        ["mkv", "webm", "avi", "wmv", "flv", "m2ts", "mts", "mpg", "mpeg", "ogm", "divx", "vob"]
            .contains(url.pathExtension.lowercased())
    }

    // ---- one transport for both engines ----

    var engPaused: Bool {
        if let n = native { return n.snapshot().paused }
        return player.timeControlStatus == .paused
    }
    /// Really moving right now (the old `player.rate > 0`).
    var engRunning: Bool {
        if let n = native { let s = n.snapshot(); return s.started && !s.paused && !s.buffering && !s.eof }
        return player.rate > 0
    }
    /// Wants to play but is waiting on data.
    var engWaiting: Bool {
        if let n = native { let s = n.snapshot(); return s.loaded && !s.paused && s.buffering }
        return player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }
    func engPlay() { if let n = native { n.play() } else { player.play() } }
    func engPause() { if let n = native { n.pause() } else { player.pause() } }

    // ---- open / fall back ----

    /// The one door every "AVPlayer can't play this" path goes through: the native engine
    /// when it is allowed, the server remux otherwise.
    func openBest(fromMs: Int) {
        if nativeAllowed { openNative(fromMs: fromMs) } else { playRemux(fromMs: fromMs) }
    }

    func openNative(fromMs: Int) {
        // AVPlayer steps aside completely
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let t = timeObserver { player.removeTimeObserver(t); timeObserver = nil }
        player.pause(); player.replaceCurrentItem(with: nil)
        pip.stop()
        holdOut = nil; heldFrame = nil; lastPixelBuffer = nil
        remuxed = false; remuxBaseMs = 0; pendingSeeks = 0; pendingSeekMs = -1
        seeking = false; bufferTicks = 0

        let e = nativeEngine ?? NativeEngine()
        guard e.ready else {
            // the engine could not even start on this device → the old path, for good
            nativeFailed = true
            e.shutdown()
            nativeEngine = nil; nativeOn = false
            playRemux(fromMs: fromMs)
            return
        }
        nativeEngine = e
        nativeOn = true
        nativeWaitTicks = 0; pausedAt = nil
        nativeAudio = []
        posMs = fromMs; lastTickPos = fromMs
        if firstFrame { seeking = true }   // reopening mid-play: spinner until the picture is back
        e.backgroundAudio = Platform.isPhone && session.pref("nativeBgAudio", true)
        if Platform.isMac { e.setVolume(volume) }
        nativeNowPlayingStart()
        e.setRate(rate)
        e.setScale(scaleMode)
        e.applySubStyle(scale: session.pref("subScale", 1.0), background: session.pref("subBg", false),
                        outline: session.pref("subOutline", true), position: session.pref("subPos", 0),
                        raise: nativeCueLift.raise, maxScale: nativeCueLift.maxScale)
        e.setSubDelay(ms: subOffsetMs)
        e.open(url: playURL, startMs: fromMs, audioLang: audioLangWanted,
               headers: request.offline ? [:] : ["X-CK-Device": API.deviceId, "X-CK-Model": API.deviceModel])
        nativeTimer?.invalidate()
        nativeTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in nativeTick() }
        }
    }

    /// The lock-screen / Control Center card for what the engine is playing, and its buttons
    /// (play, pause, skip by the profile's seek step, drag the bar) — they drive the same
    /// transport the on-screen controls do.
    func nativeNowPlayingStart() {
        var sub = ""
        if let s = request.season, let e = request.episode { sub = "S\(s) E\(e)" }
        nowPlaying.onPlay = { if engPaused { togglePlay() } }
        nowPlaying.onPause = { if !engPaused { togglePlay() } }
        nowPlaying.onToggle = { togglePlay() }
        nowPlaying.onSkip = { dir in remoteSeek(dir) }
        nowPlaying.onSeek = { ms in
            guard nativeOn, !placeholder, !notice else { return }
            epTouched = true
            seek(ms: ms, rough: true)
        }
        nowPlaying.start(title: request.meta.name, subtitle: sub, artwork: request.meta.poster,
                         skipSecs: session.pref("seekStep", 10))
    }

    /// Four times a second while the engine plays: failures, tracks, look, then the same
    /// `tick` AVPlayer's time observer drives (skip pills, cues, beats, next-up).
    func nativeTick() {
        guard let n = native else { return }
        noteTick()
        capsTick(n)
        if failingOver || netWaiting { return }   // another copy (or the connection) is on its way
        if let why = n.takeError() {
            if copyDied() { return }
            // it was playing fine: the connection broke, not the file. Same spot, same engine, twice; then the server's way
            if firstFrame, cutReopens < 2, !request.offline, !placeholder, !notice {
                cutReopens += 1; goodTicks = 0
                openNative(fromMs: posMs)
            } else { nativeDidFail(why) }
            return
        }
        let s = n.snapshot()
        if !s.loaded {
            // never opened in 40s (mpv's own network timeout is 30s) → treat as a failed open
            nativeWaitTicks += 1
            if nativeWaitTicks >= 160 { nativeWaitTicks = 0; if !copyDied() { nativeDidFail("open timed out") } }
            selfTestReport("opening")
            return
        }
        nativeWaitTicks = 0
        if n.takeTracksChanged() { adoptNativeTracks(n) }
        n.setScale(scaleMode)
        n.setSubDelay(ms: subOffsetMs)
        n.applySubStyle(scale: session.pref("subScale", 1.0), background: session.pref("subBg", false),
                        outline: session.pref("subOutline", true), position: session.pref("subPos", 0),
                        raise: nativeCueLift.raise, maxScale: nativeCueLift.maxScale)
        tick(s.posMs)
        nowPlaying.update(posMs: s.posMs, durMs: s.durMs, playing: s.started && !s.paused && !s.eof, rate: rate)
        selfTestReport("playing")
        if n.takeEnded() { onEnded() }
    }

    /// The engine gave up on this title: hand the same spot to the server remux (the old
    /// path) — or, for a download, show the normal error card (there is no server offline).
    func nativeDidFail(_ why: String) {
        nativeFailed = true
        let at = max(posMs, 0)
        nowPlaying.stop()
        nativeTimer?.invalidate(); nativeTimer = nil
        nativeEngine?.shutdown()
        nativeEngine = nil; nativeOn = false
        nativeAudio = []
        // in-file subtitle tracks belonged to the engine — drop them (the probe below brings
        // the server-read ones back)
        let wasNative = subIndex >= 0 && subIndex < subTracks.count && subTracks[subIndex]["nsid"] != nil
        let keepUrl = (subIndex >= 0 && subIndex < subTracks.count) ? subTracks[subIndex]["url"] as? String : nil
        subTracks.removeAll { $0["nsid"] != nil }
        if wasNative { subIndex = -1 }
        else if let keepUrl { subIndex = subTracks.firstIndex { $0["url"] as? String == keepUrl } ?? -1 }
        guard !request.offline else { failed = true; selfTestReport("failed: " + why); return }
        selfTestReport("failed: " + why)
        firstFrame = false
        playRemux(fromMs: at)
        Task {
            await probeMedia()
            if subIndex < 0, !subTracks.isEmpty, subsWanted { pickSub(defaultSubIndex()) }
        }
    }

    /// Stop the engine's current file (episode change / fallback) but keep it warm.
    func nativeStandDown() {
        nowPlaying.stop()
        nativeTimer?.invalidate(); nativeTimer = nil
        if nativeOn { nativeEngine?.stopFile() }
        nativeOn = false
        nativeAudio = []
    }

    /// Player closing: the engine goes away entirely.
    func nativeTeardown() {
        nowPlaying.stop()
        nowPlaying.onPlay = nil; nowPlaying.onPause = nil; nowPlaying.onToggle = nil
        nowPlaying.onSkip = nil; nowPlaying.onSeek = nil
        nativeTimer?.invalidate(); nativeTimer = nil
        nativeEngine?.shutdown()
        nativeEngine = nil
        nativeOn = false
    }

    // ---- tracks ----

    /// The file's own audio tracks feed the Audio menu; its subtitle tracks join the ranked
    /// subtitle list next to the downloaded / OpenSubtitles ones.
    func adoptNativeTracks(_ n: NativeEngine) {
        let all = n.tracks()
        nativeAudio = all.filter { $0.kind == "audio" }
        // (subtitles it turns ON are picked below, once the file's own subtitle tracks are in the list)
        animeTracksKnown(all.filter { $0.kind == "audio" }.map { Lang.canon($0.lang) }, pickNow: false)
        let embedded: [[String: Any]] = all.filter { $0.kind == "sub" }.map { t in
            let rawLang = t.lang.lowercased()
            // an untagged in-file track is the release's own English subs (same call the
            // server probe makes)
            // ...and so is one with no language tag whose title only says what kind it is ("SDH", "Full", "CC"):
            // it used to count as an unknown language, so it sat at the bottom of the menu and never came on
            // by itself (AJ Jan 2, Buffy on the Mac: "the embedded wasn't on and it wasn't first").
            let kindOnly = t.title.range(of: #"^\s*(english|eng|en|sdh|cc|full|hi|forced|subtitles?|subs?|for the hearing impaired|hearing impaired|[\s\-_()\[\]/,.&])*\s*$"#,
                                         options: [.regularExpression, .caseInsensitive]) != nil
            let untagged = (rawLang.isEmpty || rawLang == "und") && (t.title.isEmpty || kindOnly)
            let lang = untagged ? "eng" : (rawLang.isEmpty ? "und" : rawLang)
            var name = "Embedded · " + (untagged ? (t.title.isEmpty ? "English (in-video)" : "English (in-video) " + t.title)
                                        : (t.title.isEmpty ? (TrackNames.language(lang).isEmpty ? "Unknown language" : TrackNames.language(lang)) : t.title))
            if t.forced, !name.lowercased().contains("forced") { name += " (forced)" }
            if t.hearing, !name.lowercased().contains("sdh") { name += " (SDH)" }
            return ["lang": lang, "name": name, "nsid": t.id]
        }
        // keep whatever is selected selected across the re-rank
        let cur: [String: Any]? = (subIndex >= 0 && subIndex < subTracks.count) ? subTracks[subIndex] : nil
        let others = subTracks.filter { $0["nsid"] == nil && $0["embedded"] == nil }
        subTracks = Array(rankSubtitles(others + embedded).prefix(16))
        if let cur {
            if let sid = cur["nsid"] as? Int {
                subIndex = subTracks.firstIndex { $0["nsid"] as? Int == sid } ?? -1
            } else if let u = cur["url"] as? String {
                subIndex = subTracks.firstIndex { $0["url"] as? String == u } ?? -1
            } else { subIndex = -1 }
            if subIndex < 0 { subCues = []; currentCue = ""; n.selectSub(nil) }
        }
        // nothing picked yet and subtitles are wanted → the best track becomes the default
        if subIndex < 0, !subTracks.isEmpty, !placeholder, !notice,
           subsWanted { pickSub(defaultSubIndex()) }
        else {
            upgradeSubToRemembered()
            // A downloaded file came on by itself before the file's own tracks were read: the file's own English
            // track is cut for this exact copy, so it takes over (Android and the web always did this). Never after
            // a pick made by hand, and never when this show's own track is known to be all capitals.
            if !subByHand, subsWanted, !placeholder, !notice, capsRememberedIndex == nil,
               subIndex >= 0, subIndex < subTracks.count, subTracks[subIndex]["nsid"] == nil,
               Self.subTrackLang(subTracks[subIndex]) == "en",
               let i = subTracks.firstIndex(where: { t in
                   let n = (t["name"] as? String ?? "").lowercased()
                   return t["nsid"] != nil && Self.subTrackLang(t) == "en" && !n.contains("forced")
                       && !n.contains("sign") && !n.contains("song") && !TrackNames.isCommentary(t) }) {
                pickSub(i)
            }
        }
    }

    var nativeAudioNames: [String] { TrackNames.distinct(nativeAudio.map(\.audioLabel)) }

    var nativeAudioSelected: Int { nativeAudio.first(where: { $0.selected })?.id ?? -1 }

    func pickNativeAudio(_ t: NativeTrack) {
        // watching a series: this show now opens in this audio language (selfTest has no show)
        if let k = showKey, !Lang.canon(t.lang).isEmpty { session.setShowAV(k, audio: Lang.canon(t.lang)) }
        native?.selectAudio(t.id)
        animeAudioPicked(Lang.canon(t.lang))
        flashLabel("Audio: \(t.audioLabel)")
    }

    // ---- CI smoke test ----

    /// With CK_NATIVE_SELFTEST set (simulator, CI only) the player writes what it sees to
    /// Documents/native-selftest.json so the build can prove a file really opened and moved.
    func selfTestReport(_ state: String) {
        guard NativeEngine.selfTestURL != nil else { return }
        selfTestTicks += 1
        // exercise the controls once it is really playing: a second audio track, an in-file
        // subtitle track, then a jump forward — the report shows whether each one took
        if state == "playing", firstFrame, selfTestStep == 0, posMs > 6000 {
            selfTestStep = 1
            if nativeAudio.count > 1 { pickNativeAudio(nativeAudio[1]) }
            if let i = subTracks.firstIndex(where: { $0["nsid"] != nil }) { pickSub(i) }
            seek(ms: 30_000)
            selfTestAt = Date()
        }
        // how long each kind of skip takes to show a picture again: +10 (exact), then a drag (nearest)
        if state == "playing", selfTestStep >= 1, selfTestStep < 4, let at = selfTestAt {
            let s = native?.snapshot() ?? NativeSnapshot()
            if !s.buffering, Date().timeIntervalSince(at) > 0.2 {
                selfTestSkips.append(Int(Date().timeIntervalSince(at) * 1000)); selfTestAt = nil
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    selfTestStep += 1
                    guard selfTestStep < 4 else { return }
                    selfTestAt = Date()
                    if selfTestStep == 2 { remoteSeek(1) } else { seek(ms: 34_000, rough: true) }
                }
            }
        }
        guard selfTestTicks % 4 == 0 || state.hasPrefix("failed") else { return }
        let s = native?.snapshot() ?? NativeSnapshot()
        let o: [String: Any] = [
            "state": state, "native": nativeOn, "remuxed": remuxed, "failed": failed,
            "firstFrame": firstFrame, "posMs": posMs, "durMs": s.durMs, "loaded": s.loaded,
            "started": s.started, "paused": s.paused, "buffering": s.buffering,
            "audio": nativeAudio.map { $0.audioLabel },
            "subs": subTracks.map { ($0["name"] as? String) ?? ($0["lang"] as? String) ?? "?" },
            "subIndex": subIndex, "stats": native?.statsLine() ?? "",
            "step": selfTestStep, "audioSelected": nativeAudioSelected, "seeking": seeking,
            "cutReopens": cutReopens, "playing": playing, "skipMs": selfTestSkips,
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: o),
              let dir = ProcessInfo.processInfo.environment["CK_NATIVE_REPORT"].map({ URL(fileURLWithPath: $0) })
                ?? FileManager.default.urls(for: Platform.isTV ? .cachesDirectory : .documentDirectory, in: .userDomainMask).first else { return }
        try? d.write(to: dir.appendingPathComponent("native-selftest.json"))
    }
}
