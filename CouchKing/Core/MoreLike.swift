import Foundation

// "More Like This" (Android TV 2.0.310 / web Dec 6 parity): server-built recommendations off
// the person's own watch history.
//   GET {service}/morelike/{KEY}/{imdbId}.json → {"items":[{id,type,name,poster,backdrop,year,why}]}
//   GET {service}/morelike/{KEY}/home.json     → {"strips":[{"title":"Because you watched X","items":[…]}]}
// Every failure path (no key, 404, offline, bad JSON, empty) returns [] and the UI simply never
// renders — no error states (a title with no graph yet legitimately answers 404/empty).
// Cached in memory PER PROFILE with Android's jsonCached TTLs (6h detail / 3h home); the p=
// param rides the URL too, so even a URLCache copy can never cross profiles (the Nov 14 rule:
// personalized payloads cached without the profile in the key served the previous profile's
// answer after a switch).
enum MoreLike {
    @MainActor private static var itemCache: [String: (Int, [Meta])] = [:]              // "profile|tt…"
    @MainActor private static var homeCache: [String: (Int, [(String, [Meta])])] = [:]  // profile

    private static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// (key, profile) the member-API way (LiveTV.key / the /dl gate): subKey parsed off the
    /// installed addon's config, the active profile id as the personalization param.
    /// nil = guest / signed-out / no addon — the feature simply doesn't exist for them.
    @MainActor private static func cred(_ session: Session) -> (String, String)? {
        let k = session.subKey
        guard !k.isEmpty else { return nil }
        let p = session.currentProfile.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return (k, p)
    }

    /// Items off the wire → Meta. The server says "backdrop" where Meta reads "background";
    /// carried over so the hero/detail header can use it. Blank names dropped (Android mltParse).
    private static func parse(_ raw: Any?) -> [Meta] {
        (raw as? [[String: Any]] ?? []).compactMap { o in
            guard var m = Meta(o, type: o["type"] as? String ?? "movie"), !m.name.isEmpty else { return nil }
            if m.background == nil, let b = o["backdrop"] as? String, !b.isEmpty { m.background = b }
            return m
        }
    }

    /// "More Like This" for one title's Details page. Episode ids ride tt…:s:e — the SHOW is
    /// the seed (Android moreLikeItems). Empty = hide the row entirely.
    @MainActor
    static func items(session: Session, titleId: String) async -> [Meta] {
        let id = String(titleId.split(separator: ":").first ?? "")
        guard id.hasPrefix("tt"), let (k, p) = cred(session) else { return [] }
        let ck = p + "|" + id
        if let c = itemCache[ck], nowMs() - c.0 < 6 * 3_600_000 { return c.1 }
        guard let (r, code) = try? await API.jsonStatus("/morelike/\(k)/\(id).json?p=\(p)"),
              code == 200 else { return [] }
        let out = parse(r["items"])
        itemCache[ck] = (nowMs(), out)
        return out
    }

    /// Home "Because you watched …" strips: (label, items), max 5 (Android 2.0.318 parity —
    /// HomeView decides how many to show from the shelf line-up), empty on any failure
    /// (Android moreLikeHome). An empty 200 answer IS cached — no re-hammering a member whose
    /// history has no graph yet; network misses are not.
    @MainActor
    static func homeStrips(session: Session) async -> [(String, [Meta])] {
        guard let (k, p) = cred(session) else { return [] }
        if let c = homeCache[p], nowMs() - c.0 < 3 * 3_600_000 { return liked(c.1, session) }
        guard let (r, code) = try? await API.jsonStatus("/morelike/\(k)/home.json?p=\(p)"),
              code == 200 else { return [] }
        var out: [(String, [Meta])] = []
        for s in r["strips"] as? [[String: Any]] ?? [] {
            guard out.count < 5, let title = s["title"] as? String, !title.isEmpty else { continue }
            if let seed = s["seed"] as? String, session.rating(seed) == -1 { continue }
            let items = parse(s["items"])
            if !items.isEmpty { out.append((title, items)) }
        }
        homeCache[p] = (nowMs(), out)
        return liked(out, session)
    }
    /// Thumbs down = out of these rows right away, even if it was watched. `forget` on a new thumb asks again.
    @MainActor
    private static func liked(_ rows: [(String, [Meta])], _ session: Session) -> [(String, [Meta])] {
        rows.compactMap { r in let l = r.1.filter { session.rating($0.id) != -1 }; return l.isEmpty ? nil : (r.0, l) }
    }
    @MainActor static func forget() { homeCache = [:] }
}
