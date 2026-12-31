import Foundation
import Combine

// Live TV data layer (IOS_CONTRACTS.md §2): guide.json / fav / games.json on the user's own
// addon authority. All times are epoch ms, displayed in America/New_York like every client.
struct LiveProg: Hashable {
    let s: Int, e: Int, t: String
    /// Two team logos for an Upcoming game's lead-in block (drawn before each team's name); empty otherwise.
    var lg: [String] = []
    init?(_ o: [String: Any]) {
        let s = StateMerge.stamp(o["s"]), e = StateMerge.stamp(o["e"])
        guard e > 0 else { return nil }
        self.s = s; self.e = e; t = o["t"] as? String ?? ""
    }
    init(s: Int, e: Int, t: String, lg: [String] = []) { self.s = s; self.e = e; self.t = t; self.lg = lg }
}

struct LiveChannel: Identifiable, Hashable {
    let id: String, name: String, logo: String, genre: String, section: String
    let progs: [LiveProg]
    /// Server flags (Dec 25): `lv` = a game is on this channel right now; `lg` = its league
    /// ("NBA", "NFL", … or "" when unknown). Drives the live-first order in the sports chips.
    let lv: Bool, lg: String
    /// A guide-only row that stands in for another channel (an Upcoming game row): `real` is the
    /// channel it tunes to. Empty on every ordinary channel.
    var real = ""
    /// Synthetic row (Upcoming games, Local / 24-7 extras) — built in code, not from guide.json.
    init(id: String, name: String, logo: String, section: String, progs: [LiveProg], real: String = "") {
        self.id = id; self.name = name; self.logo = logo; genre = section; self.section = section
        self.progs = progs; lv = false; lg = ""; self.real = real
    }
    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String, !id.isEmpty else { return nil }
        lv = (o["lv"] as? Int ?? 0) == 1
        lg = o["lg"] as? String ?? ""
        self.id = id
        name = o["name"] as? String ?? id
        logo = o["logo"] as? String ?? ""
        genre = o["genre"] as? String ?? ""
        section = o["section"] as? String ?? ""
        progs = (o["progs"] as? [[String: Any]] ?? []).compactMap { LiveProg($0) }
    }
    /// Now/next are derived client-side: now = s <= at < e, next = first s > at.
    func now(_ at: Int) -> LiveProg? { progs.first { $0.s <= at && at < $0.e } }
    func next(_ at: Int) -> LiveProg? { progs.first { $0.s > at } }
    /// The play id (`cklive:` + channel id) as a Meta for the tune screen / stream sheet.
    func meta(_ at: Int) -> Meta {
        let pid = real.isEmpty ? id : real
        var m = Meta(id: pid.hasPrefix("cklive:") ? pid : "cklive:" + pid, type: "tv", name: name, poster: logo.isEmpty ? nil : logo)
        m.logo = logo.isEmpty ? nil : logo
        m.description = now(at)?.t
        return m
    }
    static func == (a: LiveChannel, b: LiveChannel) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// A selectable Live TV region/country from the guide payload (code + label + flag emoji).
/// The server returns USA first, then every provider country with ≥5 live channels, so the
/// list grows as feeds come and go — the dropdown must be built from this, not hardcoded.
struct LiveRegion: Identifiable, Hashable {
    let code: String, label: String, flag: String
    var id: String { code }
    var chip: String { (flag.isEmpty ? "🌎" : flag) + " " + label }
    init(code: String, label: String, flag: String) { self.code = code; self.label = label; self.flag = flag }
    init?(_ o: [String: Any]) {
        guard let label = o["label"] as? String, !label.isEmpty else { return nil }
        code = o["code"] as? String ?? ""
        self.label = label
        flag = o["flag"] as? String ?? ""
    }
}

struct LiveGuide {
    var at = 0, devices = 0
    var favs: [String] = []
    var favChannels: [LiveChannel] = []
    var recent: [String] = []
    var channels: [LiveChannel] = []
    var regions: [LiveRegion] = []
    /// Section chips in a mainstream-first order (AJ Dec 8 "NFL NBA separate sections,
    /// organized, mainstream stuff first" — web/Android parity): Sports leads, then each
    /// league, then the entertainment line-up, then anything unlisted in natural order. Chip
    /// order only — the guide GRID keeps its own order (games stay at the bottom of the grid).
    static let secPriority = ["Sports", "NFL", "NBA", "MLB", "NHL", "WNBA", "Movies",
        "Entertainment", "News", "Kids", "Documentary", "Lifestyle", "Music", "Faith",
        "Weather", "Shopping", "General"]
    var sections: [String] {
        var out: [String] = []
        for c in channels where !c.section.isEmpty && !out.contains(c.section) { out.append(c.section) }
        let natural = out
        return out.sorted { a, b in
            let ia = LiveGuide.secPriority.firstIndex(of: a) ?? 999
            let ib = LiveGuide.secPriority.firstIndex(of: b) ?? 999
            if ia != ib { return ia < ib }
            return (natural.firstIndex(of: a) ?? 0) < (natural.firstIndex(of: b) ?? 0)
        }
    }
    init() {}
    init(_ o: [String: Any]) {
        at = StateMerge.stamp(o["at"]); devices = StateMerge.stamp(o["devices"])
        favs = o["favs"] as? [String] ?? []
        favChannels = (o["favChannels"] as? [[String: Any]] ?? []).compactMap { LiveChannel($0) }
        recent = o["recent"] as? [String] ?? []
        channels = (o["channels"] as? [[String: Any]] ?? []).compactMap { LiveChannel($0) }
        regions = (o["regions"] as? [[String: Any]] ?? []).compactMap(LiveRegion.init)
    }
}

/// One side of a game (games.json `tm`): `a` = short code ("BOS"), `n` = team name, `sc` = score
/// ("" before the start).
struct LiveTeam: Hashable {
    let a: String, n: String, sc: String
    var logo: String = ""
    /// Timeouts left (football, 0–3); -1 when the server didn't send any.
    var to: Int = -1
    /// The team's full name ("Green Bay Packers"), "" when the server didn't send one.
    var f: String = ""
    /// Full name, else the short name, else the abbreviation.
    var full: String { !f.isEmpty ? f : !n.isEmpty ? n : a }
    /// A small copy of the team logo (ESPN's resizer for their own art), nil when there is none.
    var logoURL: URL? {
        guard !logo.isEmpty else { return nil }
        if let r = logo.range(of: "a.espncdn.com/i/") {
            return URL(string: "https://a.espncdn.com/combiner/i?img=/i/" + logo[r.upperBound...] + "&w=96&h=96")
        }
        return URL(string: logo)
    }
}

/// One of the channels carrying a game (games.json `feeds`): the network, each team's own
/// broadcast, a backup. `label` is what the list shows ("Home · …"), `name` the channel's name.
struct LiveFeed: Identifiable, Hashable {
    let chid: String, name: String, label: String
    var id: String { chid }
    var text: String { label.isEmpty ? (name.isEmpty ? chid : name) : label }
}

struct LiveGame: Identifiable, Hashable {
    /// Both sides (empty when the server couldn't tell who's playing) and the raw status line
    /// ("7:17 - 2nd", "Halftime", "Final") — the On Now cards draw from these.
    let teams: [LiveTeam], st: String
    let t: String, ch: String, chid: String, logo: String, s: Int, e: Int, when: String, rg: String
    /// Live score ("MIA 30 – BOS 44") and clock ("2nd 7:17") while a game is in progress; both
    /// empty before tip-off or when the server has no score (Android gameScore/gameClock parity).
    let score: String, clock: String
    /// Live extras (Dec 26): `sit` = down & distance / outs, `pos` = code of the team with the
    /// ball, `rz` = inside the red zone. `fin` = one of today's finished games (games.json
    /// `finals`, no channel). `sport` is stamped by the list that owns the game.
    var sit: String, pos: String, rz: Bool
    let fin: Bool
    var sport = ""
    /// Every channel carrying this game (empty or one = nothing else to pick).
    let feeds: [LiveFeed]
    var id: String { fin ? "fin|" + t + "|" + String(s) : chid + "|" + String(s) }
    init?(_ o: [String: Any]) {
        let done = (o["fin"] as? Bool) ?? ((o["fin"] as? Int ?? 0) == 1)
        guard let chid = (o["chid"] as? String) ?? (done ? "" : nil) else { return nil }
        self.chid = chid
        fin = done
        var fseen = Set<String>()
        feeds = (o["feeds"] as? [[String: Any]] ?? []).compactMap { f -> LiveFeed? in
            guard let c = f["chid"] as? String, !c.isEmpty, fseen.insert(c).inserted else { return nil }
            return LiveFeed(chid: c, name: f["name"] as? String ?? "", label: f["label"] as? String ?? "")
        }
        sit = (o["sit"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        pos = o["pos"] as? String ?? ""
        rz = (o["rz"] as? Bool) ?? ((o["rz"] as? Int ?? 0) == 1)
        sport = o["sp"] as? String ?? ""
        t = o["t"] as? String ?? ""; ch = o["ch"] as? String ?? ""
        logo = o["logo"] as? String ?? ""
        s = StateMerge.stamp(o["s"]); e = StateMerge.stamp(o["e"])
        when = o["when"] as? String ?? ""; rg = o["rg"] as? String ?? "US"
        let tm = o["tm"] as? [[String: Any]] ?? []
        teams = tm.map { LiveTeam(a: $0["a"] as? String ?? "", n: $0["n"] as? String ?? "", sc: LiveGame.text($0["sc"]),
                                     logo: $0["logo"] as? String ?? "",
                                     to: LiveGame.count($0["to"]), f: $0["f"] as? String ?? "") }
        st = (o["st"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let sc = tm.map { ($0["a"] as? String ?? "", LiveGame.text($0["sc"])) }
        if sc.count == 2, !sc[0].1.isEmpty, !sc[1].1.isEmpty {
            score = "\(sc[0].0) \(sc[0].1) – \(sc[1].0) \(sc[1].1)"
            let st = (o["st"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if let r = st.range(of: " - ") {   // ESPN "7:17 - 2nd" → "2nd 7:17"
                clock = String(st[r.upperBound...]) + " " + String(st[..<r.lowerBound])
            } else { clock = st }
        } else { score = ""; clock = "" }
    }
    /// A score may arrive as a string ("21") or a bare number.
    static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? Int { return String(n) }
        return ""
    }
    /// A small count that may be missing (-1), a number or a numeric string.
    static func count(_ v: Any?) -> Int {
        if let n = v as? Int { return n }
        if let s = v as? String, let n = Int(s) { return n }
        return -1
    }
    /// The status line period-first: ESPN "7:17 - 2nd" → "2nd 7:17"; anything else as sent.
    var periodClock: String {
        guard let r = st.range(of: " - ") else { return st }
        return String(st[r.upperBound...]) + " " + String(st[..<r.lowerBound])
    }
    var meta: Meta {
        var m = Meta(id: chid, type: "tv", name: t.isEmpty ? ch : t, poster: logo.isEmpty ? nil : logo)
        m.description = ch
        return m
    }
    /// The same game on another of its channels.
    func meta(_ f: LiveFeed) -> Meta {
        var m = Meta(id: f.chid.hasPrefix("cklive:") ? f.chid : "cklive:" + f.chid, type: "tv",
                     name: t.isEmpty ? f.text : t, poster: logo.isEmpty ? nil : logo)
        m.description = f.name.isEmpty ? f.label : f.name
        return m
    }
    /// The heading over the list of its channels.
    var alsoOnTitle: String { t.isEmpty ? "Also on" : t + " is also on" }
}

/// An upcoming game with its sport's emoji (the merged "📅 Upcoming games" strip).
struct EmojiGame: Identifiable {
    let emoji: String, game: LiveGame
    var id: String { game.id }
}

struct LiveSport: Identifiable {
    let sport: String, emoji: String
    let live: [LiveGame], soon: [LiveGame]
    var id: String { sport }
    init(sport: String, emoji: String, live: [LiveGame], soon: [LiveGame]) {
        self.sport = sport; self.emoji = emoji; self.live = live; self.soon = soon
    }
    init?(_ o: [String: Any], now: Int) {
        guard let s = o["sport"] as? String else { return nil }
        sport = s; emoji = o["emoji"] as? String ?? ""
        let stamp: (LiveGame) -> LiveGame = { g in var g = g; g.sport = s; return g }
        live = (o["live"] as? [[String: Any]] ?? []).compactMap(LiveGame.init).filter { $0.e > now }.map(stamp).map(LiveTV.holdSit)
        soon = (o["soon"] as? [[String: Any]] ?? []).compactMap(LiveGame.init).filter { $0.e > now }.map(stamp)
    }
}

enum LiveTV {
    static let et = TimeZone(identifier: "America/New_York") ?? .current
    /// Baked fallback only — the real list comes from guide.json `regions` (LiveGuide.regions).
    static let regions: [LiveRegion] = [LiveRegion(code: "", label: "USA", flag: "🌎"),
                                        LiveRegion(code: "UK", label: "UK", flag: "🇬🇧"),
                                        LiveRegion(code: "CA", label: "Canada", flag: "🇨🇦")]
    static let sportsOrder = ["Football", "Baseball", "Basketball", "Hockey", "Fights", "Fútbol", "Tennis", "Golf", "More Sports"]

    static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// "8:30 PM" in ET.
    static func clock(_ ms: Int) -> String {
        clockF.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
    private static let clockF: DateFormatter = {
        let f = DateFormatter(); f.timeZone = et; f.dateFormat = "h:mm a"; return f
    }()
    /// When a game starts, in the viewer's own time zone: "Today 7:00 PM" / "Tomorrow 12:00 PM" / "Sat 1:00 PM".
    static func whenTag(_ ms: Int, now: Int) -> String {
        let cal = Calendar.current
        let d = Date(timeIntervalSince1970: Double(ms) / 1000), n = Date(timeIntervalSince1970: Double(now) / 1000)
        let dd = cal.dateComponents([.day], from: cal.startOfDay(for: n), to: cal.startOfDay(for: d)).day ?? 0
        let day = dd <= 0 ? "Today" : dd == 1 ? "Tomorrow" : ownDayF.string(from: d)
        return day + " " + ownClockF.string(from: d)
    }
    private static let ownClockF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm a"; return f
    }()
    private static let ownDayF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE"; return f
    }()
    /// "Wed" / "Sep 30" in ET.
    static func day(_ ms: Int, _ fmt: String = "EEE") -> String {
        let f = DateFormatter(); f.timeZone = et; f.dateFormat = fmt
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// Host = the addon authority; key = subKey UPPERCASED; profile = the per-profile id (≤24).
    @MainActor
    static func host(_ session: Session) -> String? {
        guard let a = session.addons.first, let u = URL(string: a.url), let h = u.host else { return nil }
        var s = (u.scheme ?? "https") + "://" + h
        if let p = u.port { s += ":\(p)" }
        return s
    }
    @MainActor
    static func key(_ session: Session) -> String { session.subKey.uppercased() }
    @MainActor
    static func profile(_ session: Session) -> String { String(session.currentProfile.prefix(24)) }

    // LOOK, DON'T PLAY (AJ Dec 30, same as the website): a plan without Live TV sees the whole
    // guide; anything that would play a channel puts the plan card up instead. The server
    // refuses those streams whatever the app does.
    /// The account key that may only look ("" = nobody). Kept per key, so signing into another
    /// account never inherits it.
    private static var lookKey = ""
    private static var lookAt = 0
    @MainActor
    static func lookOnly(_ session: Session) -> Bool { !lookKey.isEmpty && lookKey == key(session) }
    /// What every guide address needs on its end while only looking. Never added when Live TV
    /// is in the plan.
    @MainActor
    static func lookQ(_ session: Session, _ sep: String) -> String { lookOnly(session) ? sep + "browse=1" : "" }
    /// The one gate in front of every live channel: the plan card to show instead of playing,
    /// or nil to go ahead. Someone who has just added Live TV must not be told no, so while
    /// only looking it asks the server again first (two small requests).
    @MainActor
    static func noPlay(_ session: Session) async -> PlanKind? {
        if lookOnly(session) { await checkLook(session) }
        return lookOnly(session) ? (session.isExpired ? .over : .live) : nil
    }
    /// Ask the server what this plan may do: the plain catalog answers with the single
    /// cklive:upgrade meta when Live TV is not in the plan, and the browse=1 catalog answers with
    /// real channels when the plan is active and may look around. An ended plan stays locked.
    @MainActor @discardableResult
    static func checkLook(_ session: Session) async -> Bool {
        lookAt = nowMs()
        let k = key(session)
        guard !k.isEmpty, !session.isExpired, let base = session.addonBase(),
              let cat = session.catalogs.first(where: { $0.isLive }) else { lookKey = ""; return false }
        let upgrade: ([Meta]) -> Bool = { $0.count == 1 && $0[0].id == "cklive:upgrade" }
        // fresh: a copy kept on disk would go on saying "no Live TV" after the plan gained it.
        // No answer = leave it as it was.
        guard let plain = try? await API.jsonStatus("/catalog/tv/\(cat.cid).json", base: base, fresh: true),
              plain.1 == 200 else { return lookOnly(session) }
        if !upgrade(Catalog.metas(plain.0, type: "tv")) { lookKey = ""; return false }
        guard let br = try? await API.jsonStatus("/catalog/tv/\(cat.cid)/browse=1.json", base: base, fresh: true),
              br.1 == 200 else { return lookOnly(session) }
        let list = Catalog.metas(br.0, type: "tv")
        lookKey = !list.isEmpty && !upgrade(list) ? k : ""
        return !lookKey.isEmpty
    }

    // Keyed "profile|region" — favs/recent are PER PROFILE: a region-only key served the
    // previous profile's favorites for up to 55s after a profile switch (Android liveGuideProf
    // fix, Nov 14).
    private static var guideCache: [String: (Int, LiveGuide)] = [:]   // "profile|region" → (fetched ms, guide)
    private static var gamesCache: (Int, [LiveSport])? = nil
    private static var finalsCache: [LiveGame] = []

    /// GET /live/{KEY}/guide.json?p=&r= — cached ~55s per profile+region; `force` bypasses
    /// (fav/recent dirty). Returns nil on network failure, `.locked` when the key is
    /// invalid/expired (403).
    enum GuideResult { case ok(LiveGuide), locked, failed }
    @MainActor
    static func guide(_ session: Session, region: String, force: Bool = false) async -> GuideResult {
        guard let h = host(session) else { return .failed }
        let k = key(session)
        guard !k.isEmpty else { return .failed }
        // only looking: every 5 minutes ask whether the plan has Live TV now
        if lookOnly(session), nowMs() - lookAt > 300_000 { await checkLook(session) }
        let ck = profile(session) + "|" + region
        if !force, let c = guideCache[ck], nowMs() - c.0 < 55_000 { return .ok(c.1) }
        let p = profile(session).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        // fresh: NEVER let URLCache serve a disk copy of guide.json — a persisted copy
        // outlives an app kill, so a fav toggle "disappeared" on cold reopen (Android
        // Http.bust fix, Nov 14). The 55s memory cache above is the only guide cache.
        let path = "/live/\(k)/guide.json?p=\(p)&r=\(region)"
        guard var r = try? await API.jsonStatus(path + lookQ(session, "&"), base: h, fresh: true) else { return .failed }
        if r.1 == 403 {
            // refused: ask what the plan allows, and when that answer is new, ask again its way
            let was = lookOnly(session)
            if await checkLook(session) != was,
               let again = try? await API.jsonStatus(path + lookQ(session, "&"), base: h, fresh: true) { r = again }
        }
        if r.1 == 403 { return .locked }
        guard r.1 == 200 else { return .failed }
        let raw = r.0
        let g = await Task.detached(priority: .userInitiated) { LiveGuide(raw) }.value   // ~1,500 channels: not on the main thread
        guideCache[ck] = (nowMs(), g)
        return .ok(g)
    }

    /// Patch the cached guide so a ★ shows instantly without a refetch (per profile+region).
    static func patchFav(profile: String, region: String, id: String, on: Bool, channel: LiveChannel?) {
        guard var c = guideCache[profile + "|" + region] else { return }
        var g = c.1
        g.favs.removeAll { $0 == id }
        g.favChannels.removeAll { $0.id == id }
        if on {
            g.favs.append(id)
            if let ch = channel { g.favChannels.append(ch) }
        }
        c.1 = g
        guideCache[profile + "|" + region] = c
    }

    // ★ double-fire guard (Android GuideCanvas.favToggle, Nov 14): fav POSTs landed in
    // identical pairs ~1s apart (sometimes add-then-remove, silently un-starring) — one
    // toggle per channel per 1.2s. Call ONCE at every toggle INITIATOR (the tap/long-press
    // handler), never both a view and the handler it calls, or the second gate eats the first.
    private static var favGateId = ""
    private static var favGateAt = 0
    static func favGate(_ id: String) -> Bool {
        let now = nowMs()
        if id == favGateId && now - favGateAt < 1200 { return false }
        favGateId = id; favGateAt = now
        return true
    }

    /// POST /live/{KEY}/fav?id=&on=&p= — params in the query string, client sends desired state.
    @MainActor
    static func setFav(_ session: Session, id: String, on: Bool) async -> Bool {
        guard let h = host(session), !key(session).isEmpty else { return false }
        let p = profile(session).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let cid = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        guard let url = URL(string: "\(h)/live/\(key(session))/fav?id=\(cid)&on=\(on ? 1 : 0)&p=\(p)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 15
        guard let res = try? await URLSession.shared.data(for: req),
              let j = (try? JSONSerialization.jsonObject(with: res.0)) as? [String: Any] else { return false }
        return j["ok"] as? Bool ?? false
    }

    // HOLD BETWEEN PLAYS (Dec 26, Android sitHold): the scoreboard blanks the ball marker and the
    // down & distance for a few seconds after most plays. Keep the last known ones for up to
    // 150s — but not through halftime, the end of a quarter, a delay or the final whistle.
    private static var sitHold: [String: (sit: String, pos: String, rz: Bool, at: Int)] = [:]
    static func holdSit(_ g0: LiveGame) -> LiveGame {
        var g = g0
        let key = g.t, st = g.st.lowercased(), at = nowMs()
        if st.contains("half") || st.contains("end") || st.contains("delay") || st.contains("final") {
            sitHold[key] = nil
        } else if !g.sit.isEmpty || !g.pos.isEmpty {
            let h = sitHold[key]
            if g.sit.isEmpty, let h, !h.sit.isEmpty { g.sit = h.sit; g.rz = h.rz }
            if g.pos.isEmpty, let h { g.pos = h.pos }
            if sitHold.count > 200 { sitHold.removeAll() }
            sitHold[key] = (g.sit, g.pos, g.rz, at)
        } else if let h = sitHold[key], at - h.at < 150_000 {
            g.sit = h.sit; g.pos = h.pos; g.rz = h.rz
        }
        return g
    }

    /// The game on this channel right now (or about to start) that other channels carry too —
    /// what a hold on the channel's programme lists. `cid` is the channel id without "cklive:".
    static func alsoOn(_ sports: [LiveSport], channel cid: String) -> LiveGame? {
        for sp in sports {
            for g in sp.live + sp.soon where g.feeds.count > 1
                && g.feeds.contains(where: { $0.chid.replacingOccurrences(of: "cklive:", with: "") == cid }) {
                return g
            }
        }
        return nil
    }

    /// GET /live/{KEY}/games.json — cached 60s (25s while any game is live, so the 30-second
    /// score refresh really fetches) but NEVER served stale (a stale banner paints yesterday's
    /// LIVE games): past the window it refetches, and a failure yields nothing.
    @MainActor
    static func games(_ session: Session) async -> [LiveSport] {
        if let c = gamesCache, nowMs() - c.0 < (c.1.contains { !$0.live.isEmpty } ? 25_000 : 60_000) { return c.1 }
        gamesCache = nil
        finalsCache = []
        guard let h = host(session), !key(session).isEmpty,
              let r = try? await API.json("/live/\(key(session))/games.json" + lookQ(session, "?"), base: h) else { return [] }
        let at = StateMerge.stamp(r["at"])
        let now = at > 0 ? at : nowMs()
        var sports = (r["sports"] as? [[String: Any]] ?? []).compactMap { LiveSport($0, now: now) }
        sports.sort { (sportsOrder.firstIndex(of: $0.sport) ?? 99) < (sportsOrder.firstIndex(of: $1.sport) ?? 99) }
        gamesCache = (nowMs(), sports)
        finalsCache = (r["finals"] as? [[String: Any]] ?? []).compactMap { o -> LiveGame? in
            var o = o; o["fin"] = true
            return LiveGame(o)
        }
        return sports
    }

    /// Today's finished games (games.json `finals`) — rides the same 60s fetch as `games`.
    @MainActor
    static func finals(_ session: Session) async -> [LiveGame] {
        _ = await games(session)
        return finalsCache
    }

    /// GUIDE SECTIONS (Dec 26, Android 2.0.388 parity): the Local and 24/7 line-ups as guide rows
    /// — GET /live/{KEY}/guidex.json. ~5,900 channels, so it is fetched after the guide paints,
    /// parsed off the main thread and kept 10 minutes. USA only (the caller checks the region).
    /// 24/7 rows carry no schedule: the "24/7 " prefix is dropped and one all-day block stands in.
    private static var guideXCache: (Int, [LiveChannel])? = nil
    @MainActor
    static func guideX(_ session: Session) async -> [LiveChannel] {
        if let c = guideXCache, nowMs() - c.0 < 600_000 { return c.1 }
        guard let h = host(session), !key(session).isEmpty,
              let d = try? await API.get("/live/\(key(session))/guidex.json" + lookQ(session, "?"), base: h) else { return [] }
        let at = nowMs()
        let list: [LiveChannel] = await Task.detached(priority: .utility) {
            guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [] }
            var out: [LiveChannel] = []
            for c in o["channels"] as? [[String: Any]] ?? [] {
                guard let id = c["id"] as? String, !id.isEmpty else { continue }
                let sec = c["section"] as? String ?? "Local"
                var name = c["name"] as? String ?? id
                var progs = (c["progs"] as? [[String: Any]] ?? []).compactMap { LiveProg($0) }
                if sec == "24/7" {
                    if name.hasPrefix("24/7") { name = String(name.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: " :-|")) }
                    if progs.isEmpty { progs = [LiveProg(s: at - 12 * 3_600_000, e: at + 96 * 3_600_000, t: "On all day")] }
                }
                out.append(LiveChannel(id: id, name: name.isEmpty ? id : name, logo: c["logo"] as? String ?? "", section: sec, progs: progs))
            }
            return out
        }.value
        if !list.isEmpty { guideXCache = (at, list) }
        return list
    }

    /// GUIDE V3 (Nov 7): per-channel programme descriptions for the detail card, fetched
    /// lazily so guide.json stays lean (Android dcDescCache + /live/<KEY>/epgdesc.json?ch=).
    /// Cached ~5 min per channel; each entry is {s, t, d} keyed back to a prog by its start.
    private static var descCache: [String: (Int, [[String: Any]])] = [:]
    @MainActor
    static func epgDesc(_ session: Session, ch: String) async -> [[String: Any]] {
        if let c = descCache[ch], nowMs() - c.0 < 300_000 { return c.1 }
        guard let h = host(session), !key(session).isEmpty else { return [] }
        let q = ch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ch
        guard let r = try? await API.json("/live/\(key(session))/epgdesc.json?ch=\(q)" + lookQ(session, "&"), base: h) else { return [] }
        let progs = r["progs"] as? [[String: Any]] ?? []
        if descCache.count > 300 { descCache.removeAll() }   // cheap bound, same spirit as Android's logo cap
        descCache[ch] = (nowMs(), progs)
        return progs
    }

    // MARK: game reminders (Android parity — press-and-hold an upcoming game)
    // Stored per PROFILE on the server (notif:games:<email>:<pid>); the reminder id matches
    // Android EXACTLY — "<chid>:<startMs>" — so a reminder set on the phone and one set on the
    // TV are the same record. The server fires an APNs/FCM push ~10 min before kickoff.

    /// The reminder id for a game — must equal Android's `chid + ":" + startMs`.
    static func gameRemID(_ g: LiveGame) -> String { g.chid + ":" + String(g.s) }

    /// GET /tvapp/notif-feed — the set of game ids this profile currently has a reminder on.
    @MainActor
    /// nil = the request failed (keep whatever is showing).
    static func reminders(_ session: Session) async -> Set<String>? {
        let e = session.email, t = session.token
        guard !e.isEmpty, !t.isEmpty else { return nil }
        let pid = profile(session).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let ee = e.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? e
        guard let r = try? await API.json("/tvapp/notif-feed?e=\(ee)&t=\(t)&pid=\(pid)"),
              let games = r["games"] as? [[String: Any]] else { return nil }
        return Set(games.compactMap { $0["id"] as? String })
    }

    /// POST /tvapp/notif-game — set (`on`) or cancel a reminder for a game on THIS profile.
    @MainActor
    static func setReminder(_ session: Session, game: LiveGame, on: Bool) async -> Bool {
        await setReminder(session, id: gameRemID(game), title: game.t, startMs: game.s, kind: "game", ch: game.ch, on: on)
    }

    /// The reminder id for a guide programme — "cklive:<channel id>:<startMs>", the same id on
    /// every platform. An Upcoming game row stands in for a real channel (`real`), so its id
    /// equals the game's own (`gameRemID`).
    static func progRemID(_ c: LiveChannel, _ p: LiveProg) -> String {
        let cid = c.real.isEmpty ? c.id : c.real
        return (cid.hasPrefix("cklive:") ? cid : "cklive:" + cid) + ":" + String(p.s)
    }

    /// POST /tvapp/notif-game for any guide programme (Dec 26): `kind` ("game" | "show") and `ch`
    /// only shape the wording of the notification. The server wants the start in SECONDS.
    @MainActor
    static func setReminder(_ session: Session, id: String, title: String, startMs: Int,
                            kind: String, ch: String, on: Bool) async -> Bool {
        let e = session.email, t = session.token
        guard !e.isEmpty, !t.isEmpty else { return false }
        let r = try? await API.postJSON("/tvapp/notif-game", body: [
            "e": e, "t": t, "pid": profile(session),
            "id": id, "title": title, "start": startMs / 1000,
            "kind": kind, "ch": ch, "on": on])
        return (r?["ok"] as? Bool) ?? false
    }

    /// Category / search channels from the addon's tv catalog. "24/7" goes over as `24-7`.
    @MainActor
    static func catalog(_ session: Session, genre: String = "", search: String = "") async -> [Meta] {
        guard let base = session.addonBase(), let cat = session.catalogs.first(where: { $0.isLive }) else { return [] }
        var path = "/catalog/tv/\(cat.cid)"
        if !search.isEmpty {
            path += "/search=" + (search.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? search)
        } else if !genre.isEmpty {
            let g = genre == "24/7" ? "24-7" : genre
            path += "/genre=" + (g.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? g)
        }
        // only looking: browse=1 rides in the same path piece as genre / search
        if lookOnly(session) { path += (search.isEmpty && genre.isEmpty ? "/" : "&") + "browse=1" }
        let r = Catalog.metas(try? await API.json(path + ".json", base: base), type: "tv")
        return search.isEmpty ? r : usaFirst(r, search) { ($0.name, $0.description ?? "") }
    }

    // Search and the Multiview picker show USA channels (AJ Dec 28), except when another
    // country's channel has a really big event on. Same lists as the website and Android.
    private static let abroadRx = try? NSRegularExpression(pattern: #"^(FR|IN|ES|MX|IT|NL|DE|GR|PL|PT|RO|AU|BR|PH|PK|HU|BU|CZ|CHL|PER|TR|RUS|VN|ALB|AR|CAR|ZA|BIH|UK|CA|NZ|SE|DK|NO|FI)\s*[:(|]|\b(latin america|latam|brasil|m[eé]xico|colombia|argentina)\b|\((romania|india|italy|bolivia|czech republic|sweden|germany|hungary|bulgaria|luxembourg|dominican republic|chile|syria|slovakia|honduras|spain|france|mexico|canada|australia|uk|united kingdom|brazil|poland|portugal|greece|turkey|russia|netherlands|denmark|norway|finland|argentina|colombia|peru|philippines|pakistan)\)"#, options: .caseInsensitive)
    private static let bigRx = try? NSRegularExpression(pattern: #"\b(world cup|olympics?|olympic games|copa am[eé]rica|uefa euro|euro 20\d\d|champions league|world baseball classic|gold cup|super bowl|wimbledon|world series)\b"#, options: .caseInsensitive)
    private static func hit(_ rx: NSRegularExpression?, _ s: String) -> Bool {
        rx?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    /// Best match first: exact name, starts with, contains, then what is on. Picking a region
    /// in Live TV turns the USA rule off.
    static func usaFirst<T>(_ list: [T], _ q: String, _ text: (T) -> (String, String)) -> [T] {
        let n = q.trimmingCharacters(in: .whitespaces).lowercased()
        let anyRegion = !(UserDefaults.standard.string(forKey: "liveRegion") ?? "").isEmpty
        func rank(_ t: T) -> Int {
            let (name, on) = text(t)
            let a = name.lowercased()
            if !anyRegion, hit(abroadRx, name), !a.contains("new mexico") { return hit(bigRx, name + " " + on) ? 5 : 9 }
            if n.isEmpty { return 0 }
            return a == n ? 0 : a.hasPrefix(n) ? 1 : a.contains(n) ? 2 : 3
        }
        return list.enumerated().map { (rank($0.element), $0.offset, $0.element) }
            .filter { $0.0 < 9 }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map { $0.2 }
    }

    /// Day tab start (ET): Today = the current half-hour; other days = 6:00 AM that day.
    static func dayStart(_ day: Int, now: Int) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = et
        let d = Date(timeIntervalSince1970: Double(now) / 1000)
        if day == 0 {
            // plain epoch floor to the half hour — date(bySetting: .second, value: 0) ROLLS
            // FORWARD to the next :00 (adds up to 59s, advancing the minute), which is why
            // every guide tick read 1:01 / 1:31 (AJ). Half-hour epoch boundaries are
            // timezone-safe for any zone on a :00/:30 offset.
            let secs = Int(d.timeIntervalSince1970)
            return (secs - secs % 1800) * 1000
        }
        let start = cal.startOfDay(for: cal.date(byAdding: .day, value: day, to: d) ?? d)
        let six = cal.date(byAdding: .hour, value: 6, to: start) ?? start
        return Int(six.timeIntervalSince1970) * 1000
    }
    static func dayLabel(_ day: Int, now: Int) -> String {
        switch day {
        case 0: return "Today"
        case 1: return "Tomorrow"
        default: return LiveTV.day(now + day * 86_400_000)
        }
    }
}

/// 🔔 Live TV reminders shared by every guide (the Live TV page, On Now and the guide inside the
/// player). Stored per PROFILE on the server, so a bell set on one device shows on the others and
/// the phone gets the notification ~10 min before. id = "cklive:<channel id>:<startMs>".
@MainActor
final class LiveReminderStore: ObservableObject {
    static let shared = LiveReminderStore()
    @Published var ids: Set<String> = []
    private var owner = ""          // which profile `ids` belongs to
    private var busy = Set<String>()

    /// Refresh the set from the server. A failed fetch keeps what is on screen.
    func load(_ session: Session) async {
        let who = session.email + "|" + LiveTV.profile(session)
        if who != owner { owner = who; ids = [] }
        guard !session.email.isEmpty, !session.token.isEmpty else { return }
        guard let fresh = await LiveTV.reminders(session), who == owner else { return }
        // never overwrite a bell that is mid-toggle
        if busy.isEmpty && fresh != ids { ids = fresh }
    }

    /// Flip a reminder: the bell changes at once, the server is told, and it flips back if the
    /// server says no. Returns the line to show (nil = nothing to say: a repeat press while the
    /// first is still on its way).
    func toggle(_ session: Session, id: String, title: String, startMs: Int, kind: String, ch: String) async -> String? {
        guard !session.email.isEmpty, !session.token.isEmpty else { return "Sign in first" }
        guard !busy.contains(id) else { return nil }
        let on = !ids.contains(id)
        busy.insert(id)
        if on { ids.insert(id) } else { ids.remove(id) }
        #if os(iOS)
        if on { Push.register() }   // make sure a push token exists so the reminder can land
        #endif
        let ok = await LiveTV.setReminder(session, id: id, title: title, startMs: startMs, kind: kind, ch: ch, on: on)
        busy.remove(id)
        if !ok {
            if on { ids.remove(id) } else { ids.insert(id) }
            return "Couldn't update that — try again"
        }
        return on ? "🔔 Reminder set — your phone gets a heads-up ~10 min before \(title)"
                  : "🔕 Reminder canceled — \(title)"
    }
}

/// The Multiview screens that were up when one of them went full screen: the player's Multiview button
/// brings the same ones back (Android `kept`, 3 hours).
@MainActor
enum MVKeep {
    private static var list: [(id: String, name: String, logo: String)] = []
    private static var at = 0
    static func save(_ l: [(id: String, name: String, logo: String)]) { list = l; at = LiveTV.nowMs() }
    static func take(with seed: String) -> [(id: String, name: String, logo: String)] {
        defer { list = [] }
        return LiveTV.nowMs() - at < 3 * 3_600_000 && list.contains(where: { $0.id == seed }) ? list : []
    }
}
