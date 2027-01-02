import SwiftUI
import AVKit

// PlayerView ↔ the per-show audio / subtitle memory (Core/ShowAV.swift).
extension PlayerView {
    /// The series this episode belongs to — nil for movies, Live TV and anything without an
    /// episode number (those follow the global default).
    var showKey: String? {
        guard !isLive, request.season != nil, request.episode != nil, !request.meta.id.isEmpty else { return nil }
        return request.meta.id
    }

    /// Audio language to open in: this show's remembered pick, else the Settings default.
    /// Anime: Japanese for "sub", English for "dub", picked out of a copy that holds both. The title's
    /// Dub | Sub choice IS its audio memory, so a remembered Japanese / English pick doesn't override it; any
    /// other remembered language still does.
    var audioLangWanted: String {
        if let h = handAudio, !h.isEmpty { return h }   // picked by hand a moment ago (another copy took over)
        let mine = showKey.flatMap { session.showAV($0).audio }
        if let m = animeMode {
            if let mine, mine != "ja", mine != "en" { return mine }
            return m == "sub" ? "ja" : "en"
        }
        return mine ?? session.pref("audioLang", "en")
    }

    /// "off", or the subtitle language to turn on: this show's remembered pick, else the
    /// Settings default.
    var subLangWanted: String {
        if let k = showKey, let s = session.showAV(k).sub { return s }
        if let a = animeSubs { return a }   // anime: on while Japanese is spoken (or as picked by hand in a film)
        return session.pref("subLang", "off")
    }
    var subsWanted: Bool { subLangWanted != "off" }

    /// A subtitle track's language as a short code ("" unknown).
    static func subTrackLang(_ t: [String: Any]) -> String {
        let l = Lang.canon(t["lang"] as? String ?? "")
        if !l.isEmpty { return l }
        return (t["name"] as? String ?? "").lowercased().contains("english") ? "en" : ""
    }

    /// The track that comes on by itself: the best one in the wanted language, else the top
    /// of the ranked list (what always came on before).
    func defaultSubIndex() -> Int {
        let want = Lang.canon(subLangWanted)
        if want.isEmpty || want == "en" || want == "eng", let i = capsRememberedIndex { caps.done = true; return i }
        if !want.isEmpty, want != "off", let i = subTracks.firstIndex(where: { Self.subTrackLang($0) == want }) { return i }
        return 0
    }

    /// A track in this show's remembered language turned up after another one was already
    /// switched on by default (the file's own tracks are read a moment after the downloaded
    /// ones) → move to it. Only ever acts on a show with a remembered language.
    func upgradeSubToRemembered() {
        guard let k = showKey, let s = session.showAV(k).sub, s != "off",
              subIndex >= 0, subIndex < subTracks.count, !placeholder, !notice else { return }
        let want = Lang.canon(s)
        guard !want.isEmpty, Self.subTrackLang(subTracks[subIndex]) != want,
              let i = subTracks.firstIndex(where: { Self.subTrackLang($0) == want }) else { return }
        pickSub(i)
    }

    /// The viewer chose a subtitle track (or Off). In a series the choice is remembered for
    /// that show; otherwise it becomes the global default where the platform always did that
    /// (`global`).
    func userPickSub(_ i: Int, global: Bool = true) {
        subByHand = true
        pickSub(i)
        if let k = showKey {
            var lang = "off"
            if i >= 0, i < subTracks.count {
                lang = Self.subTrackLang(subTracks[i])
                if lang.isEmpty { lang = "en" }   // an unlabelled track still means "subtitles on"
            }
            session.setShowAV(k, sub: lang)
        } else if animeMode != nil {
            // an anime film: on / off by hand lasts for this film, the everyday subtitle setting is left alone
            animeSubs = i < 0 ? "off" : "en"; animeHand = true
        } else if global {
            session.setPref("subLang", i < 0 ? "off" : "en")
        }
    }

    /// The audio menu's name for an option.
    func audioName(_ i: Int) -> String {
        i < audioNames.count ? audioNames[i] : (i < audioOpts.count ? audioOpts[i].displayName : "")
    }

    /// The viewer chose an audio track on the AVPlayer path. In a series the language is
    /// remembered for that show.
    func userPickAudio(_ i: Int, flash: Bool = true) {
        guard i >= 0, i < audioOpts.count else { return }
        let o = audioOpts[i]
        if let g = audioGroup { player.currentItem?.select(o, in: g) }
        if flash { flashLabel("Audio: \(audioName(i))") }
        if let k = showKey, !o.ckLang.isEmpty { session.setShowAV(k, audio: o.ckLang) }
        animeAudioPicked(o.ckLang)
    }
}

// PlayerView ↔ the lock-screen live score (Core/LiveScore.swift). Watching a live game on
// Live TV puts both teams, the score and the clock on the iPhone Lock Screen; it follows the
// games feed the app already refreshes and comes down when the channel is left or the game
// drops out of the live list. Playback itself is not touched.
extension PlayerView {
    /// Called on every open and every in-place channel change.
    func startLiveScore() {
        liveScoreTask?.cancel(); liveScoreTask = nil
        #if os(iOS)
        guard isLive else { Task { await LiveScore.end() }; return }
        let chid = Self.liveChannelId(request.meta.id)
        liveScoreTask = Task { @MainActor in
            while !Task.isCancelled {
                // "Live scores on games" off = no scores anywhere, the Lock Screen included
                var game: LiveGame? = nil
                if session.pref("liveScores", true) {
                    let sports = await LiveTV.games(session)
                    if Task.isCancelled { return }
                    game = sports.flatMap { $0.live }.first {
                        Self.liveChannelId($0.chid) == chid && $0.teams.count == 2
                            && !$0.teams[0].sc.isEmpty && !$0.teams[1].sc.isEmpty
                    }
                }
                await LiveScore.show(game)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        #endif
    }

    func stopLiveScore() {
        liveScoreTask?.cancel(); liveScoreTask = nil
        #if os(iOS)
        Task { await LiveScore.end() }
        #endif
    }

    static func liveChannelId(_ id: String) -> String {
        id.hasPrefix("cklive:") ? String(id.dropFirst(7)) : id
    }
}
