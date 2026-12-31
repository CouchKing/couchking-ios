import Foundation

// Continue Watching ordering + "+N new episodes" (Android newEpisodeCount / cwOrder /
// dismissNewEpsBadge):
//  - a show floats to the FRONT of CW at the air time of its newest unwatched episode
//    (cwOrder = max(last watch stamp, that air time)), badge "+N"
//  - opening the show dismisses the NUMBER only (newEpsSeen[id] = latest aired key; highest
//    wins across devices in the union merge) — the position boost STAYS until the episodes
//    are actually WATCHED (Android 2.0.251 "peek != reorder": dismissing used to zero the
//    boost too, so the show sank from mid-row to the back the moment you looked at it).
//  - the boost is persisted per title (Android 2.0.256 epboost) so a rebuilt row sorts
//    FINAL on first paint, before the async episode-list pass has run.
struct NewEpsInfo {
    var count = 0          // unwatched aired episodes after the last watched one
    var latestAir = 0      // epoch ms of the newest of those (drives CW ordering)
    var latestKey = 0      // season*10000+episode of the newest AIRED episode — the
                           // dismissal unit every other client uses
}

@MainActor
private enum BoostCache {
    static var now: (key: String, map: [String: Int])?
    static var eyesFor = "", eyesAt = Date.distantPast
}

@MainActor
final class MetaCache {
    static let shared = MetaCache()
    private var videos: [String: [[String: Any]]] = [:]
    private var inflight: Set<String> = []
    private var at: [String: Date] = [:]

    /// Episode list for a series (cached for the app's life; the 60s pull re-derives CW
    /// against it, the Details page refreshes it).
    func videos(for meta: Meta, session: Session) async -> [[String: Any]] {
        // six hours, not the app's whole life: a Mac left open for days never learned of newly listed episodes (Dec 29)
        let had = videos[meta.id]
        if let had, let t = at[meta.id], Date().timeIntervalSince(t) < 6 * 3600 { return had }
        if inflight.contains(meta.id) { return had ?? [] }
        inflight.insert(meta.id)
        let m = await Catalog.fullMeta(session: session, type: meta.type, id: meta.id)
        inflight.remove(meta.id)
        let v = m["videos"] as? [[String: Any]] ?? had ?? []
        videos[meta.id] = v; at[meta.id] = Date()
        return v
    }
    func put(_ id: String, videos v: [[String: Any]]) { videos[id] = v; at[id] = Date() }
    func cached(_ id: String) -> [[String: Any]]? { videos[id] }

    // A title's whole page (description, cast, episodes) as it was last opened in this run of the app:
    // opening it again draws at once from this, and the fresh copy replaces it when it lands. 40 at most.
    private var pages: [String: [String: Any]] = [:]
    private var pageOrder: [String] = []
    func page(_ id: String) -> [String: Any]? { pages[id] }
    func putPage(_ id: String, _ m: [String: Any]) {
        guard !m.isEmpty else { return }
        if pages[id] == nil { pageOrder.append(id) }
        pages[id] = m
        while pageOrder.count > 40 { pages[pageOrder.removeFirst()] = nil }
    }
}

extension Session {
    /// "2024-05-01", "2024-05-01T00:00:00Z" and "…00.000Z" read digit by digit. Building a date formatter
    /// per episode cost a long show thousands of them on every sync, on the main thread (Dec 28, the
    /// iPad / Mac lag and iPhone freezes). Any other shape → nil, and the formatters below decide.
    nonisolated private static func quickMs(_ s: String) -> Int? {
        let b = Array(s.utf8)
        func num(_ i: Int, _ n: Int) -> Int? {
            guard i + n <= b.count else { return nil }
            var v = 0
            for k in i..<(i + n) {
                guard b[k] >= 48, b[k] <= 57 else { return nil }
                v = v * 10 + Int(b[k] - 48)
            }
            return v
        }
        guard b.count >= 10, b[4] == 45, b[7] == 45,
              let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
              y >= 1900, (1...12).contains(mo), (1...28).contains(d) || ((29...31).contains(d) && mo != 2) else { return nil }
        // days since 1970 (civil calendar, March-based year)
        let yy = mo <= 2 ? y - 1 : y
        let era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        let base = days * 86_400_000
        if b.count == 10 { return base }
        guard b.count >= 20, b[10] == 84, b[13] == 58, b[16] == 58,
              let h = num(11, 2), let mi = num(14, 2), let se = num(17, 2), h < 24, mi < 60, se < 60 else { return nil }
        var i = 19, ms = 0
        if b[i] == 46 {
            guard let f = num(20, 3), b.count == 24 else { return nil }
            ms = f; i = 23
        }
        guard i == b.count - 1, b[i] == 90 else { return nil }
        return base + ((h * 60 + mi) * 60 + se) * 1000 + ms
    }

    /// Parse "released" ISO stamps the addon/Cinemeta send ("2024-05-01T00:00:00.000Z").
    nonisolated static func airMs(_ s: String?) -> Int {
        guard let s, s.utf8.count >= 10 else { return 0 }
        if s.hasPrefix("2099") { return 0 }   // the lists' stand-in for "no date yet"
        if let v = quickMs(s) { return v }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return Int(d.timeIntervalSince1970 * 1000) }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return Int(d.timeIntervalSince1970 * 1000) }
        let g = DateFormatter(); g.dateFormat = "yyyy-MM-dd"; g.timeZone = TimeZone(identifier: "UTC")
        if let d = g.date(from: String(s.prefix(10))) { return Int(d.timeIntervalSince1970 * 1000) }
        return 0
    }

    /// (season, episode) of the furthest episode this person has watched or resumed.
    func lastEpisode(of id: String) -> (Int, Int) {
        let ps = pstate()
        var best = (0, 0)
        func consider(_ key: String) {
            let p = key.split(separator: ":")
            guard p.count >= 3, p[0] == Substring(id) || key.hasPrefix(id + ":"),
                  let s = Int(p[p.count - 2]), let e = Int(p[p.count - 1]) else { return }
            if s > best.0 || (s == best.0 && e > best.1) { best = (s, e) }
        }
        for k in ps["watchedIds"] as? [String] ?? [] where k.hasPrefix(id + ":") { consider(k) }
        if let last = (ps["cwlast"] as? [String: Any])?[id] as? String { consider(last) }
        return best
    }

    /// Count unwatched, already-aired episodes after the last watched one.
    func newEpisodes(for meta: Meta, videos: [[String: Any]]) -> NewEpsInfo {
        guard meta.type == "series", !videos.isEmpty else { return NewEpsInfo() }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let watched = watchedSet()
        // aired episodes only, in order — the whole count is derived against these
        let aired = videos.compactMap { Episode($0) }
            .filter { $0.season > 0 && { let a = $0.airMs; return a > 0 && a <= now }($0) }
            .sorted { $0.season != $1.season ? $0.season < $1.season : $0.episode < $1.episode }
        guard !aired.isEmpty else { return NewEpsInfo() }
        let (ls, le) = lastEpisode(of: meta.id)

        // NEVER-WATCHED library show (Android: "even if I haven't watched them") — badge the
        // episodes that aired AFTER the show was added. No add-stamp → the whole back
        // catalogue is not "new", so no badge. Capped at 9, exactly like Android/web/desktop.
        if ls == 0 {
            let stamps = pstate()["addedTs"] as? [String: Any]
            var addedAt = StateMerge.stamp(stamps?["wl:" + meta.id])
            if addedAt == 0 { addedAt = StateMerge.stamp(stamps?[meta.id]) }
            addedAt = max(addedAt, StateMerge.stamp(stamps?["wt:" + meta.id]))   // or since the show was marked watched
            // saved before dates were kept: what aired in the last two weeks is what's new
            if addedAt == 0 { addedAt = now - 14 * 86_400_000 }
            let fresh = aired.filter { $0.airMs > addedAt && !watched.contains($0.id) }
            var info = NewEpsInfo()
            info.count = min(9, fresh.count)
            info.latestAir = fresh.map { $0.airMs }.max() ?? 0
            info.latestKey = aired.map { $0.season * 10000 + $0.episode }.max() ?? 0
            return info
        }

        // BINGEING OLD SEASONS: don't flash the whole "+9" backlog — but a genuinely-new drop
        // (aired in the last ~2 weeks) SHOULD still pop a +1 and move the show to front even
        // many seasons behind (AJ Oct 23, Grey's at S12 while S23 airs). Far behind = count
        // only recently-aired fresh eps; caught-up = unchanged.
        let maxSeason = aired.map { $0.season }.max() ?? 0
        let freshAll = aired.filter {
            ($0.season > ls || ($0.season == ls && $0.episode > le)) && !watched.contains($0.id)
        }
        let recentCut = Int(Date().timeIntervalSince1970 * 1000) - 14 * 86_400_000
        let fresh = ls < maxSeason - 1
            ? freshAll.filter { $0.airMs > recentCut }
            : freshAll
        var info = NewEpsInfo()
        info.count = min(9, fresh.count)
        info.latestAir = fresh.map { $0.airMs }.max() ?? 0
        info.latestKey = aired.map { $0.season * 10000 + $0.episode }.max() ?? 0
        return info
    }

    /// The badge shows until the person opens the show (or another device did).
    /// UNIT FIX (AJ Sep 30, Speed Buggy "+9 on a 1970s show"): Android/web/desktop store
    /// newEpsSeen as season*10000+episode — iOS wrote epoch MILLISECONDS and compared
    /// epoch > key, so a dismissal made on any other device NEVER hid the badge here.
    func newEpsBadgeVisible(_ id: String, _ info: NewEpsInfo) -> Bool {
        guard info.count > 0 else { return false }
        let seen = StateMerge.stamp((pstate()["newEpsSeen"] as? [String: Any])?[id])
        return info.latestKey > seen
    }

    /// The "+N" numbers for the library's shows (every Apple screen shares this): opened since = no number,
    /// like Continue Watching, Android and the web.
    func libraryNewEps(_ metas: [Meta]) async -> [String: NewEpsInfo] {
        var out: [String: NewEpsInfo] = [:]
        for m in metas where m.type == "series" {
            let vids = await MetaCache.shared.videos(for: m, session: self)
            guard !vids.isEmpty else { continue }
            let info = newEpisodes(for: m, videos: vids)
            setEpBoost(m.id, info.latestAir)
            if newEpsBadgeVisible(m.id, info) { out[m.id] = info }
        }
        return out
    }
    /// "Hide watched titles": a watched show with a new episode out isn't finished.
    func hiddenAsWatched(_ m: Meta) -> Bool {
        eyeOn(m.id)
    }

    /// They went back to something already marked watched (mark = the mark's id: the episode, or its show): the
    /// show's pointer or its saved spot moved after the mark, and it isn't at the end again. Same rule on Android
    /// and web (Dec 29, "what if it's marked watched and I'm watching it again").
    func replaying(_ id: String, key: String, mark: String) -> Bool {
        let ps = pstate()
        let marked = StateMerge.stamp((ps["addedTs"] as? [String: Any])?["wt:" + mark])
        guard marked > 0 else { return false }
        let raw = (ps["positions"] as? [String: Any])?[key] as? String
        if let p = raw?.split(separator: "|"), p.count >= 2, let at = Double(p[0]), let dur = Double(p[1]),
           dur > 0, at / dur >= 0.8 { return false }
        let pointer = key == id ? 0 : StateMerge.stamp((ps["cwlastts"] as? [String: Any])?[id])
        return max(StateMerge.posStamp(raw), pointer) > marked + 60_000
    }

    /// The episode Continue Watching plays (Android resumeFromCw): the one they're on; the next one out when that
    /// one is finished; nil = caught up, nothing new yet → the show's own page.
    func resumeEpisode(_ item: CWItem) async -> Episode? {
        let list = await MetaCache.shared.videos(for: item.meta, session: self).compactMap { Episode($0) }
            .filter { $0.season > 0 }
            .sorted { $0.season != $1.season ? $0.season < $1.season : $0.episode < $1.episode }
        let p = item.resumeKey.split(separator: ":")
        guard p.count >= 3, let s = Int(p[p.count - 2]), let e = Int(p[p.count - 1]) else { return nil }
        guard let i = list.firstIndex(where: { $0.season == s && $0.episode == e }) else {
            // no episode list came back: play the one they were on
            return list.isEmpty ? Episode(["id": item.resumeKey, "season": s, "episode": e]) : nil
        }
        return goOn(item.meta.id, list, i)
    }
    private func goOn(_ id: String, _ list: [Episode], _ i: Int) -> Episode? {
        let ep = list[i]
        if ep.unaired { return nil }
        if !isWatched(ep.id) || replaying(id, key: ep.id, mark: ep.id) { return ep }
        let after = list[(i + 1)...]
        if after.contains(where: { isWatched($0.id) }) { return ep }   // they went back to this one
        return after.first { !$0.unaired }
    }

    /// HAS THIS PROFILE STARTED THE SHOW (AJ Dec 31: a show he never watched opened on the episode his
    /// partner was on)? Profiles carry "last episode" pointers left over from an old mix-up between
    /// profiles, so a pointer by itself means nothing: the show has to be in this profile's Continue
    /// Watching, or have an episode this profile marked watched. Otherwise it is a new show — its page
    /// opens at the top, on the first season.
    func startedShow(_ id: String, _ eps: [Episode]) -> Bool {
        let ps = pstate()
        if (ps["continue"] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == id }) { return true }
        let seen = watchedSet()
        return eps.contains { seen.contains($0.id) }
    }

    /// Where a show's page opens: the episode they're on, or the next one out when that one is finished. Nothing new =
    /// the last one they were on. No pointer (seen elsewhere, cleared) = after the last one with a mark. nil = not started.
    func currentEpisode(_ id: String, _ eps: [Episode]) -> Episode? {
        let list = eps.filter { $0.season > 0 }
            .sorted { $0.season != $1.season ? $0.season < $1.season : $0.episode < $1.episode }
        // a pointer alone is not proof (see startedShow): without it, only their own marks count
        let key = startedShow(id, eps) ? ((pstate()["cwlast"] as? [String: Any])?[id] as? String) ?? "" : ""
        let p = key.split(separator: ":")
        if p.count >= 3, let s = Int(p[p.count - 2]), let e = Int(p[p.count - 1]),
           let i = list.firstIndex(where: { $0.season == s && $0.episode == e }) { return goOn(id, list, i) ?? list[i] }
        guard let i = list.lastIndex(where: { isWatched($0.id) }) else { return nil }
        return list[(i + 1)...].first { !$0.unaired } ?? list[i]
    }
    /// What ▶ on a show's page starts, nil when they're all caught up.
    func playEpisode(_ id: String, _ eps: [Episode]) -> Episode? {
        guard let ep = currentEpisode(id, eps) else {
            return eps.filter { $0.season > 0 && $0.airMs > 0 && !$0.unaired }
                .min { $0.season != $1.season ? $0.season < $1.season : $0.episode < $1.episode }
        }
        return ep.unaired || (isWatched(ep.id) && !replaying(id, key: ep.id, mark: ep.id)) ? nil : ep
    }
    /// The saved spot the player opens at, in ms; 0 = it starts at the beginning. ONE rule for the player and for
    /// every Play / Resume label: any spot kept on this device counts, a watched mark or not, unless it was left in
    /// its last few minutes (92% on) — that is finished, and starts over.
    func savedSpot(_ key: String) -> Int {
        let kept = ((pstate()["positions"] as? [String: Any])?[key] as? String ?? "")
            .split(separator: "|").map { Int($0) ?? 0 }
        let done = kept.count > 1 && kept[1] > 0 && kept[0] * 100 >= kept[1] * 92
        return done ? 0 : kept.first ?? 0
    }
    /// Where ▶ Resume goes on from, in ms; 0 = plain Play. It is the player's own spot (savedSpot), so the label
    /// always says what the player will do; the first 15 seconds are not worth a Resume button.
    func resumeAt(_ key: String) -> Int {
        let at = savedSpot(key)
        return at > 15_000 ? at : 0
    }

    func dismissNewEpsBadge(_ id: String, latestKey: Int) {
        guard latestKey > 0 else { return }
        var ps = pstate()
        var seen = ps["newEpsSeen"] as? [String: Any] ?? [:]
        if StateMerge.stamp(seen[id]) >= latestKey { return }
        seen[id] = latestKey
        ps["newEpsSeen"] = seen
        setPstate(ps)
    }

    // Per-title new-episode ORDER boost (air time of the newest unwatched drop), persisted
    // like Android's Store.epBoost — so CW sorts the same at cold build and after the async
    // recompute (the row must never visibly re-sort after first paint).
    private var epBoostKey: String { "epboost." + currentProfile }
    func epBoosts() -> [String: Int] {
        if let c = BoostCache.now, c.key == epBoostKey { return c.map }   // every poster asks
        let m = (UserDefaults.standard.dictionary(forKey: epBoostKey) as? [String: Int]) ?? [:]
        BoostCache.now = (epBoostKey, m)
        return m
    }

    /// Does this title WEAR the eye? A watched show with an episode that came out after it was marked takes it off
    /// until they're caught up again (AJ Dec 29). Only the picture changes: the mark itself is kept. Same rule on
    /// Android and web.
    func eyeOn(_ id: String) -> Bool {
        guard isWatched(id) else { return false }
        guard let air = epBoosts()[id], air > 0 else { return true }
        let at = StateMerge.stamp((pstate()["addedTs"] as? [String: Any])?["wt:" + id])
        return at == 0 || air <= at
    }

    /// Watched shows outside Continue Watching: did anything come out since? Their eye follows. One request for all.
    func refreshEyes() async {
        let who = currentProfile
        if BoostCache.eyesFor == who, Date().timeIntervalSince(BoostCache.eyesAt) < 1800 { return }
        BoostCache.eyesFor = who; BoostCache.eyesAt = Date()
        let skip = Set((pstate()["continue"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        var shows: [Meta] = []
        for m in (pstate()["watchedTitles"] as? [[String: Any]] ?? []).compactMap({ Meta($0, type: "movie") })
            where m.type == "series" && m.id.hasPrefix("tt") && !skip.contains(m.id) && shows.count < 80 { shows.append(m) }
        guard !shows.isEmpty,
              let r = try? await API.json("/ckmeta/batch?ids=" + shows.map(\.id).joined(separator: ","), base: "https://couchking.app"),
              let eps = r["eps"] as? [String: Any] else { return }
        for m in shows {
            guard who == currentProfile else { return }
            guard var vids = eps[m.id] as? [[String: Any]], !vids.isEmpty else { continue }
            // the streaming-day shift only matters around an air date
            let now = Int(Date().timeIntervalSince1970 * 1000)
            if vids.contains(where: { abs(Session.airMs($0["released"] as? String) - now) < 10 * 86_400_000 }) {
                vids = await Catalog.airShift(["videos": vids], type: "series", id: m.id)["videos"] as? [[String: Any]] ?? vids
            }
            setEpBoost(m.id, newEpisodes(for: m, videos: vids).latestAir)
            await Task.yield()
        }
    }
    func setEpBoost(_ id: String, _ v: Int) {
        var m = epBoosts()
        if (v > 0 ? m[id] == v : m[id] == nil) { return }   // no-op writes skipped
        let was = eyeOn(id)
        if v > 0 { m[id] = v } else { m.removeValue(forKey: id) }
        UserDefaults.standard.set(m, forKey: epBoostKey)
        BoostCache.now = (epBoostKey, m)
        if eyeOn(id) != was { objectWillChange.send() }   // its posters follow
    }

    // The "+N" itself, kept between starts as [count, newest aired episode]; opening the show on any device
    // (newEpsSeen reaches that episode) makes the saved one worthless. Same rule on Android and web.
    private var epCountKey: String { "epcount." + currentProfile }
    private func savedNewEps(_ id: String) -> Int {
        guard let v = (UserDefaults.standard.dictionary(forKey: epCountKey) as? [String: [Int]])?[id], v.count == 2,
              v[1] > StateMerge.stamp((pstate()["newEpsSeen"] as? [String: Any])?[id]) else { return 0 }
        return v[0]
    }
    private func saveNewEps(_ id: String, _ info: NewEpsInfo) {
        var m = (UserDefaults.standard.dictionary(forKey: epCountKey) as? [String: [Int]]) ?? [:]
        let want: [Int]? = info.count > 0 ? [info.count, info.latestKey] : nil
        if m[id] == want { return }
        m[id] = want
        UserDefaults.standard.set(m, forKey: epCountKey)
    }

    /// The CW row in its FINAL order, synchronously (Android 2.0.256 first-paint fix): the
    /// persisted boosts answer before any episode list has loaded. The async pass below only
    /// adds the +N badges (and any boost the persisted map missed).
    func continueWatchingSeeded() -> [CWItem] {
        var items = continueWatching()
        let boosts = epBoosts()
        for i in items.indices where items[i].meta.type == "series" {
            let id = items[i].meta.id
            items[i].order = max(items[i].order, boosts[id] ?? 0)
            items[i].newEps = savedNewEps(id)   // last count, there from the first moment (AJ Dec 29: "+9 comes a second or two later")
        }
        return shown(items).sorted { $0.order > $1.order }
    }

    /// What Continue Watching SHOWS (Android Store.continueShown): a show with every aired episode watched has
    /// nothing to continue, so it steps aside (still in the list, the library and the eye) and is back in front,
    /// +1, the day a new episode airs, or as soon as they start it over.
    private func shown(_ items: [CWItem]) -> [CWItem] {
        let boosts = epBoosts(), stamps = pstate()["addedTs"] as? [String: Any]
        return items.filter { it in
            let kept = StateMerge.stamp(stamps?["kp:" + it.id])
            if kept > 0 && kept >= StateMerge.stamp(stamps?["wt:" + it.id]) { return true }
            return it.meta.type != "series" || !isWatched(it.id) || StateMerge.stamp(stamps?["wt:" + it.id]) == 0
                || (boosts[it.id] ?? 0) > 0 || replaying(it.id, key: it.resumeKey, mark: it.id)
        }
    }

    /// The CW row fully ordered (Android cwOrder): newest activity first, a show with a fresh
    /// unwatched episode floats to where that episode's air time lands it — WHETHER OR NOT
    /// the +N badge was dismissed (the boost only decays once the episodes are watched:
    /// latestAir derives from unwatched eps, so watching them zeroes it naturally).
    func continueWatchingOrdered() async -> [CWItem] {
        var items = continueWatching()
        let boosts = epBoosts()
        for i in items.indices where items[i].meta.type == "series" {
            let id = items[i].meta.id
            let vids = await MetaCache.shared.videos(for: items[i].meta, session: self)
            // in-flight / failed fetch → the persisted boost holds the order steady
            guard !vids.isEmpty else {
                items[i].order = max(items[i].order, boosts[id] ?? 0)
                items[i].newEps = savedNewEps(id)
                continue
            }
            let info = newEpisodes(for: items[i].meta, videos: vids)
            items[i].latestAir = info.latestAir
            items[i].latestKey = info.latestKey
            items[i].order = max(items[i].order, info.latestAir)
            if newEpsBadgeVisible(id, info) { items[i].newEps = info.count }
            saveNewEps(id, info)
            setEpBoost(id, info.latestAir)
        }
        return shown(items).sorted { $0.order > $1.order }
    }
}
