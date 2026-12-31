import SwiftUI
import AVKit

// PlayerView ↔ anime audio (Core/Anime.swift) and the dead-copy rule. Both follow the Android player
// (2.0.441: `animeBegin` / `animeTracks` / `failover`).

// MARK: - anime: how a copy is opened

extension PlayerView {
    /// The stream came with a mode: "sub" = Japanese audio with English subtitles, "dub" = English audio,
    /// nil = not anime. `keep` = another copy of the same title is taking over: subtitles chosen by hand stay.
    func animeBegin(_ mode: String?, keep: Bool = false) {
        let hand = keep && animeHand, subs = animeSubs
        animeMode = (!isLive && (mode == "dub" || mode == "sub")) ? mode : nil
        animeSubs = animeMode == "sub" ? "en" : nil
        animeHand = false
        if hand, animeMode != nil { animeSubs = subs; animeHand = true }
    }

    /// Subtitles chosen by hand for this show are left alone by every anime rule.
    private var animeSubsFree: Bool { !animeHand && showKey.flatMap({ session.showAV($0).sub }) == nil }

    /// The copy's real audio tracks are known (their languages as short codes): an English-only copy played
    /// for a "sub" member needs no subtitles forced on, and a Japanese-only copy played for a "dub" member
    /// gets English subtitles. Only acts when at least one track is tagged Japanese or English.
    func animeTracksKnown(_ langs: [String], pickNow: Bool = true) {
        guard let mode = animeMode, animeSubsFree, !placeholder, !notice else { return }
        let ja = langs.contains("ja"), en = langs.contains("en")
        guard ja || en else { return }
        animeSubsApply(mode == "sub" ? (ja ? "en" : nil) : (en ? nil : "en"), pickNow: pickNow)
    }

    /// The anime subtitle rule changed: subtitles come on or go back to the profile's usual, at once.
    func animeSubsApply(_ subs: String?, pickNow: Bool = true) {
        guard subs != animeSubs else { return }
        let was = subsWanted
        animeSubs = subs
        let now = subs.map { $0 != "off" } ?? (session.pref("subLang", "off") != "off")
        guard was != now else { return }
        if !now { if subIndex >= 0 { pickSub(-1) }; return }
        guard pickNow, subIndex < 0, !subTracks.isEmpty else { return }   // none here yet: they come on as they arrive
        subTracks = rankSubtitles(subTracks)
        pickSub(defaultSubIndex())
    }

    /// The audio track was changed by hand. Between English and Japanese on an anime that is this title's
    /// Dub | Sub choice from now on (its next episodes and its Play button follow it), and the subtitles
    /// follow the language being spoken unless they were chosen by hand.
    func animeAudioPicked(_ lang: String) {
        if !lang.isEmpty { handAudio = lang }
        guard let mode = animeMode else { return }
        let kind = lang == "ja" ? "sub" : (lang == "en" ? "dub" : "")
        guard !kind.isEmpty, kind != mode else { return }
        session.setAnimeShow(request.meta.id, kind)
        animeMode = kind
        if animeSubsFree { animeSubsApply(kind == "sub" ? "en" : nil) }
    }
}

// MARK: - a dead copy: move to another one
//
// Films and episodes only — never Live TV, a download, a waiting clip or a message clip. Only FATAL errors
// count: the engine reporting the file gone / unreadable, the stream ending minutes short of its length,
// the server's conversion failing. Buffering, pausing and a slow link never get here (a stall is reopened
// on the same copy by the code that always did that).
//
//  (a) this same copy was opened again by itself and fails again within 20 s, or
//  (b) four errors in a row with no 5 s of picture between them
//  → a fresh stream list, the copy Play would take minus every copy that failed or was tried in this
//  sitting, from 5 s before where it stopped. Two other copies at most, then the usual error screen.
//
// A connection error gets one more go at the SAME copy after 4 s first; with no connection at all nothing
// is dead — it waits for the connection and opens the same copy again. After a long pause (or the Mac /
// Apple TV sleeping) the first step is always the same copy from the saved spot.

extension PlayerView {
    /// The address of the copy on screen (the real file after a waiting clip was swapped out).
    var copyURL: String { (swapped?["url"] as? String) ?? request.url.absoluteString }

    var canFailover: Bool {
        !isLive && !request.offline && !placeholder && !notice && !stopped && !request.meta.id.isEmpty
    }

    /// Connection refused / lost / timed out, as AVPlayer reports it.
    static func connectionError(_ err: Error?) -> Bool {
        var e = err as NSError?
        var depth = 0
        while let cur = e, depth < 4 {
            if cur.domain == NSURLErrorDomain, [-1001, -1003, -1004, -1005, -1006, -1009, -1020].contains(cur.code) { return true }
            e = cur.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// A fatal error on the copy playing. true = dealt with here (another copy is on its way, or this one is
    /// being given one more go); false = the caller carries on exactly as it always did.
    func copyDied(net: Bool = false) -> Bool {
        guard canFailover else { return false }
        if failingOver || netWaiting { return true }
        let key = Anime.copyKey(copyURL), now = Date()
        // back from a long pause or sleep: whatever was counted before is forgotten, so the SAME copy from
        // where it stopped comes first
        if let r = resumedAt, now.timeIntervalSince(r) < 45 {
            resumedAt = nil
            deadErrs = 0; lastSameRetry = nil; netRetried = false; netWaits = 0
        }
        // no connection at all (Wi-Fi still waking up): nothing is dead. Wait for it, then the same copy.
        if NetPath.shared.down, netWaits < 3 { netWaits += 1; sameCopyAgain(after: 2); return true }
        if deadKey != key { deadErrs = 0; lastSameRetry = nil; netRetried = false; netWaits = 0 }
        else if posMs > deadPos + 5000 { deadErrs = 0; netRetried = false; netWaits = 0 }   // it played on since the last error
        deadKey = key
        deadPos = deadErrs == 0 ? posMs : max(posMs, deadPos)
        deadErrs += 1
        // four in a row without five seconds of picture between them, however far apart: it is not coming back
        if deadErrs >= 4, failover() { return true }
        if let last = lastSameRetry, now.timeIntervalSince(last) <= 20 {
            // the connection itself failing gets one more go at the SAME copy first
            if (net || NetPath.shared.justBack), deadErrs == 2, !netRetried {
                netRetried = true
                sameCopyAgain(after: 4)
                return true
            }
            if failover() { return true }
        }
        lastSameRetry = now   // the caller opens this same copy again
        return false
    }

    /// The same copy, from where it stopped, after a short wait (and not before there is a connection).
    func sameCopyAgain(after secs: Double) {
        netWaiting = true
        if firstFrame { seeking = true }
        let id = request.id, at = max(posMs, deadKey == Anime.copyKey(copyURL) ? deadPos : 0)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(secs))
            var waited = 0
            while NetPath.shared.down, waited < 30, !stopped {
                try? await Task.sleep(for: .seconds(1)); waited += 1
            }
            netWaiting = false
            guard !stopped, request.id == id, !failingOver else { return }
            lastSameRetry = Date()
            failed = false; remuxed = false; nativeFailed = false; cutReopens = 0; errorRetried = false
            openBest(fromMs: at)
        }
    }

    /// Retry on the error screen: this copy once more; the second press on the same dead copy moves on to
    /// another one.
    func retryPressed() {
        let key = Anime.copyKey(copyURL)
        if canFailover, retriedKey == key, failover() { return }
        retriedKey = key
        deadErrs = 0; lastSameRetry = nil; netRetried = false; netWaits = 0
        failed = false; remuxed = false; firstFrame = false; nativeFailed = false; cutReopens = 0
        openBest(fromMs: posMs)
    }

    /// true = another copy is being fetched and will start by itself (or the error screen says there is
    /// none); false = not a case for it (live, a download, a waiting or message clip, two others already
    /// tried): the caller shows what it always showed.
    func failover() -> Bool {
        guard canFailover, session.addonBase() != nil else { return false }
        if failingOver { return true }
        let badKey = Anime.copyKey(copyURL), epId = posKey()
        if deadFor != epId { deadFor = epId; deadCopies = []; failovers = 0 }
        deadCopies.insert(badKey)
        if failovers >= 2 { return false }
        failingOver = true
        let stoppedAt = max(posMs, deadKey == badKey ? deadPos : 0)
        let pos = max(0, stoppedAt - 5000)
        let id = request.id, tried = deadCopies
        // the dead copy lets go of the screen; the loading screen says what is happening
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let t = timeObserver { player.removeTimeObserver(t); timeObserver = nil }
        player.pause(); player.replaceCurrentItem(with: nil)
        nativeStandDown()
        failed = false; seeking = false; heldFrame = nil; firstFrame = false
        posMs = stoppedAt
        Task { @MainActor in
            let next = await otherCopy(tried: tried, at: pos)
            failingOver = false
            guard !stopped, request.id == id else { return }   // they went somewhere else meanwhile
            guard let next else {
                // nothing else to play, or the list couldn't be had at all: the usual words and buttons.
                // The next press tries this copy again; the one after looks for another once more.
                retriedKey = ""
                failed = true
                return
            }
            failovers += 1
            let newKey = Anime.copyKey(next.url.absoluteString)
            deadCopies.insert(newKey)
            // the server hears which copy died and where (the channel every player report already goes down)
            let trace = "[copy-failover] dead=\(badKey) to=\(newKey) n=\(failovers) pos=\(pos / 1000)s id=\(epId) title=\(request.meta.name)"
            Task {
                let model = API.deviceModel + " " + ProcessInfo.processInfo.operatingSystemVersionString
                _ = try? await API.postJSON("/tvapp/crash",
                                            body: ["v": Session.appVer + " " + CrashGuard.buildTag, "model": model, "trace": trace])
            }
            afterOpenFlash = "That copy stopped working — switched to another one"
            await reloadInPlace(next, sameTitle: true)
        }
        return true
    }

    /// ANOTHER copy of the film / episode playing, from a fresh list asked for the way the next episode is.
    /// The same choice as Play — the server's order, and for anime the wanted kind with ready copies first —
    /// minus every copy in `tried`. nil = nothing else to play, the list couldn't be had, or the answer holds
    /// a notice (plan over, too many devices): never switched into one of those, nor into a copy that still
    /// has to be fetched.
    func otherCopy(tried: Set<String>, at pos: Int) async -> PlayRequest? {
        guard let base = session.addonBase() else { return nil }
        let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let type = request.season != nil ? "series" : "movie"
        guard let r = try? await API.json("/stream/\(type)/\(posKey()).json?u=\(u)", base: base),
              let all = r["streams"] as? [[String: Any]], !all.contains(where: Anime.isNotice) else { return nil }
        let listed = all.filter { s in
            let us = s["url"] as? String ?? ""
            return !us.isEmpty && URL(string: us) != nil && !us.contains("/unavailable") && !us.contains("/configure")
                && !PlayRequest.isPlaceholder(s)
        }
        let rows = listed.filter { !tried.contains(Anime.copyKey($0["url"] as? String ?? "")) }
        guard !rows.isEmpty else { return nil }
        let want = session.animeWant(request.meta.id)
        let st = rows[min(max(Anime.pick(rows, want: want), 0), rows.count - 1)]
        guard let us = st["url"] as? String, let url = URL(string: us) else { return nil }
        var req = PlayRequest(url: url, meta: request.meta, season: request.season, episode: request.episode)
        req.episodes = allEpisodes
        req.idleEps = request.idleEps
        req.streamWindows = PlayerWindows(stream: st)
        let subs = st["subtitles"] as? [[String: Any]] ?? []
        req.subtitles = subs.isEmpty ? request.subtitles : subs
        req.streamPath = request.streamPath
        req.quality = PlayButtons.quality(of: st)
        // the list is anime if ANY listed row is labelled, tried ones included
        req.anime = Anime.mode(list: listed, row: st, want: want)
        req.resumeAtMs = pos
        return req
    }
}

// MARK: - the once-a-second clock
//
// AVPlayer's own ticker stands still while it is paused (and counts quarter seconds), so what has to happen
// by the clock happens here: holding this device's slot, noticing a pause nobody pressed, and a picture that
// has been waiting on data for too long.

extension PlayerView {
    func startClock() {
        secTimer?.invalidate()
        secTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in everySecond() }
        }
    }

    func everySecond() {
        guard !stopped else { return }
        secCount += 1
        let steady = firstFrame && !failed && !failingOver && !netWaiting && !placeholder && !notice
        // THE PAUSE AS IT REALLY IS: a call, headphones pulled, the system pausing — not only the button.
        // Coming back after a long one, the server's conversion is picked up fresh at this spot (it is let go
        // after a while), and whatever fails next tries the same copy first.
        if steady, shuttleLevel == 0 {
            if engPaused { if pausedAt == nil { pausedAt = Date() } }
            else if let since = pausedAt {
                let away = Date().timeIntervalSince(since)
                pausedAt = nil
                if away > 60 { resumedAt = Date() }
                if remuxed, !nativeOn, !isLive, !request.offline, away > 75 { playRemux(fromMs: posMs) }
            }
        }
        // STREAMING-SLOT BEAT: every 15 s while the player is open — PLAYING *or PAUSED* — so a paused stream
        // still counts toward the device limit (same as Android and the web). Paused over 30 minutes = walked
        // away: it stops holding (resuming reclaims). Live has its own slot system; leaving frees it at once.
        // 3 "no slot" answers (~45 s) mid-play = another device took over → the card.
        if secCount % 15 == 0, !isLive, !request.offline, !placeholder, !notice, durMs > 0, !finishedHandled, !failed {
            if engRunning { pauseStart = 0 }
            else if pauseStart == 0 { pauseStart = Date().timeIntervalSinceReferenceDate }
            let pausedTooLong = pauseStart != 0 && (Date().timeIntervalSinceReferenceDate - pauseStart) > 1800
            if !pausedTooLong {
                Task {
                    let ok = await session.beat()
                    await MainActor.run {
                        if ok { vodMiss = 0 }
                        else { vodMiss += 1; if vodMiss >= 3 { vodMiss = 0; vodKicked = true; engPause() } }
                    }
                }
            }
        }
        // STALL WATCHDOG (AVPlayer; the engine has its own): 20 s of waiting on data with nothing arriving =
        // that connection is gone. The same copy is opened again right here, twice at most; a channel is
        // retuned. Never while paused, scrubbing or scanning.
        if steady, !nativeOn, !request.offline, !scrubbing, shuttleLevel == 0,
           player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            stallSecs += 1
            if stallSecs >= 20 {
                stallSecs = 0
                if isLive { liveFailed() }
                else if cutReopens < 2 {
                    cutReopens += 1; goodTicks = 0
                    if remuxed { playRemux(fromMs: posMs) } else { reopenDirect(at: posMs) }
                }
            }
        } else { stallSecs = 0 }
    }

    /// The same address on a fresh connection, at this spot (0 for a channel).
    func reopenDirect(at ms: Int) {
        captureHold()
        seeking = true; pendingSeeks = 0
        ensureAVTicker()
        pendingSeekMs = (!isLive && ms > 0) ? ms : -1
        if !isLive { posMs = ms }
        let item = AVPlayerItem(url: playURL)
        player.replaceCurrentItem(with: item)
        observeItem(item)
        player.play()
    }

    /// Leaving the screen: the spot is kept now (the half-minute save may never come).
    func saveSpotNow(push: Bool = true) {
        guard !isLive, !placeholder, !notice, !finishedHandled, !failingOver, !stopped, firstFrame,
              durMs > 0, posMs > 5000 else { return }
        savePos(posMs, durMs, push: push)
        if push {
            session.reportProgress(id: request.meta.id, season: request.season, episode: request.episode,
                                   pos: posMs, dur: durMs)
        }
    }

    /// A channel failed (or sat waiting on data). Never the film conversion route: first is this device
    /// still let in (the plan ended, every device in use → the card), then the same feed again twice, then
    /// the channel's next feed, then the usual words.
    func liveFailed() {
        guard isLive, !liveFixing, !stopped else { return }
        liveFixing = true
        let id = request.id
        Task { @MainActor in
            defer { liveFixing = false }
            let code = await API.probe(request.url)
            guard !stopped, request.id == id else { return }
            if let k = PlanKind.gate(code, live: true, ended: session.isExpired) {
                player.pause()
                planNote = k
                return
            }
            if let last = liveFailAt, Date().timeIntervalSince(last) > 90 { liveRetries = 0 }
            liveFailAt = Date()
            var tried = liveTried
            tried.insert(request.url.absoluteString)
            liveTried = tried
            if liveRetries < 2 { liveRetries += 1; reopenDirect(at: 0); return }
            if let base = session.addonBase() {
                let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                let r = try? await API.json("/stream/tv/\(request.meta.id).json?u=\(u)", base: base)
                guard !stopped, request.id == id else { return }
                let feeds = (r?["streams"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
                if let next = feeds.first(where: { !$0.isEmpty && !tried.contains($0) }), let url = URL(string: next) {
                    tried.insert(next)
                    await reloadInPlace(PlayRequest(url: url, meta: request.meta, season: nil, episode: nil))
                    liveTried = tried
                    return
                }
            }
            failed = true
        }
    }
}
