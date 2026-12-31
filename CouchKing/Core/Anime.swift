import Foundation
import Network

// ANIME: English dub or Japanese with English subtitles (Dec 31; the contract is the same one the
// Android app follows, 2.0.441 — Ck.kt "ANIME" block).
//
// There is no guess on the device: the server labels the stream rows of an anime ("CouchKing | 1080p | Dub"
// / "| Sub"). A list is anime when at least one playable row carries such a label; otherwise nothing here
// applies and Play uses the first row, as before.

enum Anime {
    /// What a row holds: "dub" = an English track is in the file (it may hold the Japanese one too),
    /// "sub" = Japanese audio only, "dual" = both for sure, "" = not labelled. A `ckFlavor` field wins.
    static func kind(_ s: [String: Any]) -> String {
        let f = (s["ckFlavor"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if f == "dub" || f == "sub" || f == "dual" { return f }
        let name = (s["name"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
        guard let bar = name.lastIndex(of: "|") else { return "" }
        let last = name[name.index(after: bar)...].trimmingCharacters(in: .whitespaces).lowercased()
        return last == "dub" || last == "sub" ? last : ""
    }

    /// A row that still has to be cached says so with an hourglass line (`ckReady` wins when sent).
    static func ready(_ s: [String: Any]) -> Bool {
        if let r = s["ckReady"] as? Bool { return r }
        if (s["title"] as? String ?? "").contains("\u{23F3}") { return false }
        return !PlayRequest.isPlaceholder(s)
    }

    /// The server's messages that sit in the list as rows.
    static func isNotice(_ s: [String: Any]) -> Bool {
        (s["ckNotice"] as? Bool ?? false) || (s["ckBlocked"] as? Bool ?? false) || (s["ckExpired"] as? Bool ?? false)
            || !((s["ckUpsell"] as? String ?? "").isEmpty) || (s["ckUpsell"] as? Bool ?? false)
    }

    /// Rows that can play: an address, and not a notice.
    static func playable(_ streams: [[String: Any]]) -> [[String: Any]] {
        streams.filter { !isNotice($0) && URL(string: $0["url"] as? String ?? "") != nil }
    }

    static func isAnime(_ streams: [[String: Any]]) -> Bool { playable(streams).contains { !kind($0).isEmpty } }

    /// Which kinds are listed (a dual-audio row counts as both).
    static func kinds(_ streams: [[String: Any]]) -> (dub: Bool, sub: Bool) {
        let k = playable(streams).map(kind)
        return (k.contains { $0 == "dub" || $0 == "dual" }, k.contains { $0 == "sub" || $0 == "dual" })
    }

    /// A cinema recording: the quality part of the name (after the first "|") says cam / ts / screener.
    private static func cam(_ s: [String: Any]) -> Bool {
        let name = s["name"] as? String ?? ""
        guard let bar = name.firstIndex(of: "|") else { return false }
        return name[name.index(after: bar)...].range(of: #"\b(hd)?(cam|ts|tc|telesync|telecine|screener|scr)\b"#,
                                                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Which row Play uses, among `rows` (playable rows in the server's order). With no labelled row it is
    /// the first, as ever. Otherwise, in this order:
    ///  1. a row that is READY beats one that is not, whatever its kind;
    ///  2. a cinema recording is never taken while another row is there;
    ///  3. the wanted kind (or a row known to hold both), then a row with no label, then the other kind;
    ///  4. the server's own order.
    static func pick(_ rows: [[String: Any]], want: String) -> Int {
        let kinds = rows.map(kind)
        guard kinds.contains(where: { !$0.isEmpty }) else { return 0 }
        var pool = rows.indices.filter { !cam(rows[$0]) }
        if pool.isEmpty { pool = Array(rows.indices) }
        func rank(_ k: String) -> Int { (k == want || k == "dual") ? 0 : (k.isEmpty ? 1 : 2) }
        func key(_ i: Int) -> (Int, Int, Int) { (ready(rows[i]) ? 0 : 1, rank(kinds[i]), i) }
        return pool.min { key($0) < key($1) } ?? 0
    }

    /// The row Play uses out of a whole stream list (notices skipped); nil = nothing playable.
    static func pickRow(_ streams: [[String: Any]], want: String) -> [String: Any]? {
        let rows = playable(streams)
        guard !rows.isEmpty else { return nil }
        return rows[min(max(pick(rows, want: want), 0), rows.count - 1)]
    }

    /// How the player opens a copy: "sub" = Japanese audio + English subtitles, "dub" = English audio. A copy
    /// that only holds Japanese is always "sub"; nil = the list isn't anime, nothing special.
    static func mode(list: [[String: Any]], row: [String: Any], want: String) -> String? {
        guard isAnime(list) else { return nil }
        return kind(row) == "sub" ? "sub" : want
    }

    /// What makes a stream address one particular copy: the hash in /tbplay/<key>/<hash>, else the address
    /// without its query.
    static func copyKey(_ url: String) -> String {
        if let r = url.range(of: #"/tbplay/[^/]+/([0-9a-fA-F]{32,40})"#, options: .regularExpression) {
            let hit = String(url[r])
            return String(hit[hit.index(after: hit.lastIndex(of: "/")!)...]).lowercased()
        }
        return String(url.prefix { $0 != "?" })
    }

    /// The title's imdb id out of "tt123:2:5" — the Dub | Sub choice is kept per title.
    static func show(_ id: String) -> String { id.hasPrefix("tt") ? String(id.prefix { $0 != ":" }) : id }
}

extension Session {
    private var prefsNow: [String: Any] { pstate()["prefs"] as? [String: Any] ?? [:] }

    /// Play buttons (per profile, synced). ON for every profile that has never made a choice: every build up
    /// to this one wrote an explicit `false` into the account for everyone, so a stored false says nothing.
    /// A CHOICE is the marker `playbtnsSet`, written only when the member flips the switch.
    var playButtonsOn: Bool {
        let p = prefsNow
        return (p["playbtnsSet"] as? Bool ?? false) ? (p["playButtons"] as? Bool ?? true) : true
    }

    /// Anime audio (per profile, synced): "dub" = English whenever a dub copy exists (the default), "sub" =
    /// Japanese with English subtitles. Counts only once the member has chosen it in Settings.
    var animeAudio: String {
        let p = prefsNow
        return (p["animeAudioSet"] as? Bool ?? false) && (p["animeAudio"] as? String) == "sub" ? "sub" : "dub"
    }
    func setAnimeAudio(_ v: String) {
        setPrefs(["animeAudio": v == "sub" ? "sub" : "dub", "animeAudioSet": true])
    }

    /// One title watched its own way (imdb id → "dub" | "sub"); nil = it follows the setting.
    func animeShow(_ id: String) -> String? {
        guard !id.isEmpty, let v = (prefsNow["animeAudioShow"] as? [String: Any])?[id] as? String,
              v == "dub" || v == "sub" else { return nil }
        return v
    }
    /// What this profile wants for a title: its own Dub | Sub choice, else the setting.
    func animeWant(_ id: String) -> String { animeShow(Anime.show(id)) ?? animeAudio }

    /// Set by the Dub | Sub switch beside Play, by picking a copy of the other kind in the stream list, or by
    /// changing the audio track in the player. The 200 most recent are kept (the order they were set in on
    /// this device is remembered beside the list — a dictionary has none of its own).
    func setAnimeShow(_ id: String, _ v: String) {
        let id = Anime.show(id)
        guard !id.isEmpty, v == "dub" || v == "sub" else { return }
        var all = prefsNow["animeAudioShow"] as? [String: Any] ?? [:]
        all[id] = v
        let orderKey = "animeShowOrder:" + currentProfile
        var order = (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).filter { $0 != id && all[$0] != nil }
        order.append(id)
        if all.count > 200 {
            // the ones this device never set go first (they came from the account, older), then its own oldest
            let mine = Set(order)
            var drop = all.count - 200
            for k in all.keys.sorted() where drop > 0 && !mine.contains(k) { all[k] = nil; drop -= 1 }
            while drop > 0, let k = order.first { all[k] = nil; order.removeFirst(); drop -= 1 }
        }
        UserDefaults.standard.set(order, forKey: orderKey)
        setPrefs(["animeAudioShow": all])
    }
}

extension StateMerge {
    /// Settings that carry a "the member chose this" marker: the account's copy is taken only when the marker
    /// is there. A copy without it (an older app, or nobody chose yet) never undoes a choice made here and
    /// never counts as one. The per-title list travels whole; a copy without it changes nothing.
    static func chosenKeep(_ prefs: [String: Any], mine: [String: Any]) -> [String: Any] {
        var p = prefs
        for (val, mark) in [("playButtons", "playbtnsSet"), ("animeAudio", "animeAudioSet")]
        where (mine[mark] as? Bool ?? false) && !(p[mark] as? Bool ?? false) {
            p[val] = mine[val]; p[mark] = true
        }
        if p["animeAudioShow"] == nil, let m = mine["animeAudioShow"] { p["animeAudioShow"] = m }
        return p
    }

    /// What goes to the account for a profile that has not chosen: the default, WITHOUT the marker.
    static func chosenOut(_ prefs: [String: Any]) -> [String: Any] {
        var p = prefs
        if !(p["playbtnsSet"] as? Bool ?? false) { p["playButtons"] = true; p["playbtnsSet"] = false }
        if !(p["animeAudioSet"] as? Bool ?? false) { p["animeAudio"] = "dub"; p["animeAudioSet"] = false }
        return p
    }
}

/// Is there a connection at all right now? Used only by the player's dead-copy rule: with the Wi-Fi still
/// waking up (a Mac or Apple TV back from sleep) every copy "fails", and none of them is dead.
final class NetPath {
    static let shared = NetPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var ok = true
    private var upSince = Date.distantPast
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = path.status == .satisfied
            self.lock.lock()
            if now && !self.ok { self.upSince = Date() }
            self.ok = now
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "ck.netpath", qos: .utility))
    }
    /// No connection.
    var down: Bool { lock.lock(); defer { lock.unlock() }; return !ok }
    /// It came back only seconds ago.
    var justBack: Bool { lock.lock(); defer { lock.unlock() }; return ok && Date().timeIntervalSince(upSince) < 15 }
}
