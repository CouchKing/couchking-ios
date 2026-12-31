#if os(macOS)
import SwiftUI

// Desktop Home (app.js home() ~1010): static hero, then — in pre-placed slots so async fills
// keep this order — Continue Watching · Top 10 Today · For You — Movies · For You — Series ·
// the person's shelves in their synced order. Empty rows are dropped. Every 60s the hero,
// Continue row and badges repaint in place.
struct MacHome: View {
    @EnvironmentObject var session: Session
    @State private var hero: HeroItem?
    @State private var cw: [CWItem] = []
    @State private var top10: [Meta] = []
    @State private var rows: [(String, [Meta])] = []
    @State private var loadGen = 0
    @State private var resume: CWItem?
    @State private var resuming = false
    @State private var asPage = false      // "Continue Watching opens: Episode list"
    @State private var creator: CreatorLive?
    // same as iPhone: the live banner comes and goes while Home is open
    private let creatorTick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    struct HeroItem { let meta: Meta; let background: String; let sub: String; let cw: CWItem? }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let hero { heroView(hero).padding(.bottom, 9.6) }
                if let c = creator { CreatorBanner(info: c).frame(maxWidth: 720, alignment: .leading) }   // only while AJ is live
                if session.canStream && !cw.isEmpty {
                    DeskRowLabel(text: "Continue Watching")
                    DeskStrip {
                        ForEach(cw) { item in
                            Button {
                                session.dismissNewEpsBadge(item.meta.id, latestKey: item.latestKey)
                                resume = item; asPage = session.pref("cwTitlePage", false); resuming = true
                            } label: {
                                DeskPoster(meta: item.meta, progress: item.progress, newEps: item.newEps,
                                           episodeChip: chip(item.resumeKey), continueTile: true,
                                           onRemove: { session.clearProgress(item.meta) })
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                // per-profile row toggle (AJ Nov 15) — gate the PAINT too so OFF bites on
                // every build path, not just the next load
                if !top10.isEmpty && session.pref("top10Row", true) {
                    DeskRowLabel(text: "Top 10 Today")
                    DeskStrip {
                        ForEach(Array(top10.enumerated()), id: \.element.id) { i, m in
                            NavigationLink(value: m) { DeskTop10Tile(rank: i + 1, meta: m) }.buttonStyle(.plain)
                        }
                    }
                }
                ForEach(rows, id: \.0) { row in
                    DeskRowLabel(text: row.0)
                    DeskStrip {
                        ForEach(row.1) { m in
                            NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
        }
        .background(Desk.bg)
        .task(id: "\(session.currentProfile)|\(session.homeStale)|\(session.addons.first?.url ?? "")|\(session.shelfLabels().joined(separator: ","))") { await load() }
        .onReceive(creatorTick) { _ in Task { creator = await session.creatorLive() } }
        // quiet 60s sync: repaint only the hero + Continue row + badges
        .onReceive(session.settled) { _ in
            Task { await refreshCW(); await paintHero() }
        }
        // hero Resume (resumeTitle): series → the current episode's page, auto-playing the top
        // stream; movies → details, auto-playing the top stream
        .navigationDestination(isPresented: $resuming) {
            if let item = resume { if asPage { MacDetail(meta: item.meta, land: true) } else { MacResume(item: item) } }
        }
    }

    /// "S2 · E4" from a cwlast key "tt…:2:4".
    private func chip(_ key: String) -> String? {
        let p = key.split(separator: ":")
        guard p.count >= 3 else { return nil }
        return "S\(p[p.count - 2]) E\(p[p.count - 1])"
    }

    /// `#hero`: min-height 290, r16, backdrop at center 20%, bottom + left dark fades, text
    /// bottom-left (h2 2rem/900 with shadow, sub #d8d5ea/700), ▶ Resume|Watch + More info.
    private func heroView(_ h: HeroItem) -> some View {
        NavigationLink(value: h.meta) {
            ZStack(alignment: .bottomLeading) {
                Desk.card
                AsyncImage(url: URL(string: SmallArt.bg(h.background) ?? "")) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: { Desk.card }
                .frame(maxWidth: .infinity, minHeight: 290, maxHeight: 290, alignment: .init(horizontal: .center, vertical: .top))
                .clipped()
                LinearGradient(stops: [.init(color: Desk.bg.opacity(0), location: 0.2),
                                       .init(color: Desk.bg.opacity(0xEE / 255.0), location: 0.92)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(stops: [.init(color: Desk.bg.opacity(0xCC / 255.0), location: 0),
                                       .init(color: Desk.bg.opacity(0), location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 0) {
                    Text(h.meta.name).font(.system(size: 32, weight: .black)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.67), radius: 6, y: 2)
                    Text(h.sub).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.text2)
                        .padding(.top, 5.6).padding(.bottom, 12.8)
                    HStack(spacing: 9.6) {
                        if session.canStream {
                            Button(h.cw != nil ? "▶ Resume" : "▶ Watch") {
                                resume = h.cw ?? CWItem(meta: h.meta, progress: 0, resumeKey: h.meta.id)
                                asPage = false; resuming = true
                            }
                            .buttonStyle(DeskButton(kind: .primary))
                        }
                        NavigationLink(value: h.meta) { Text("More info") }
                            .buttonStyle(DeskButton(kind: .ghost))
                    }
                }
                .padding(.horizontal, 25.6).padding(.vertical, 22.4)
                .frame(maxWidth: 560, alignment: .leading)
            }
            .frame(minHeight: 290)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The hero is ONE static item: Continue Watching #1 (its Cinemeta backdrop), else TMDB
    /// trending TV this week #1. No rotation.
    private func paintHero() async {
        if let first = cw.first {
            if hero?.meta.id == first.meta.id, hero?.cw?.resumeKey == first.resumeKey { return }
            let full = await Catalog.fullMeta(session: session, type: first.meta.type, id: first.meta.id)
            guard cw.first?.id == first.id else { return }    // the row moved on while this was loading
            // no picture of its own: the one kept under its id. It used to give up here and leave the old
            // title in the banner after Clear Progress
            let own = full["background"] as? String ?? ""
            let bg = own.isEmpty ? (SmallArt.wide(first.meta) ?? "") : own
            // "Continue Watching • S3 E12 • Helpless": which one it goes on with (AJ Dec 29)
            var sub = "Continue Watching"
            if first.meta.type == "series", let e = session.currentEpisode(first.meta.id, (full["videos"] as? [[String: Any]] ?? []).compactMap(Episode.init)) {
                sub += " • S\(e.season) E\(e.episode)" + (e.name.isEmpty ? "" : " • " + e.name)
            } else if let c = chip(first.resumeKey) { sub += " • " + c }
            hero = HeroItem(meta: first.meta, background: bg, sub: sub, cw: first)
        } else if hero == nil || hero?.cw != nil {
            if let t = await TMDB.trending(kind: "tv").first(where: { $0.background != nil }) {
                hero = HeroItem(meta: t, background: t.background ?? "", sub: "Trending this week", cw: nil)
            }
        }
    }

    private func load() async {
        loadGen += 1
        let gen = loadGen
        // FINAL order on the FIRST paint (Android 2.0.256): the persisted-boost seed sorts
        // synchronously; the async pass only adds badges and repaints on a REAL change.
        cw = session.canStream ? session.continueWatchingSeeded() : []
        Task { await refreshCW(); await paintHero() }
        Task { creator = await session.creatorLive() }
        async let becauseT = MoreLike.homeStrips(session: session)
        await paintHero()
        // Top 10 Today: TMDB trending movie + tv of the DAY, interleaved, never shuffled
        async let tm = TMDB.trendingDay(kind: "movie")
        async let tt = TMDB.trendingDay(kind: "tv")
        let t10 = Catalog.interleave(await tm, await tt)
        guard gen == loadGen else { return }
        // Top 10 Today row is per-profile optional (AJ Nov 15) — Settings ▸ "Top 10 Today on Home"
        top10 = session.pref("top10Row", true) ? t10 : []
        var fresh: [(String, [Meta])] = []
        rows = []
        // Android buildShelvesInto: For You — Movies / Shows always on Home (addon algo →
        // library rec graph → trending), then the person's shelf line-up in THEIR order —
        // the same shared catalog for guests and service accounts alike.
        let (fyM, fyS) = await Catalog.forYouRows(session: session)
        guard gen == loadGen else { return }
        if !fyM.isEmpty { fresh.append(("For You — Movies", fyM)); rows = fresh }
        if !fyS.isEmpty { fresh.append(("For You — Series", fyS)); rows = fresh }
        // "Because you watched …" like the other apps: the first one above the shelves, the rest after every third
        let shelves = session.enabledShelves()
        let strips = Array((await becauseT).prefix(max(1, min(5, 1 + shelves.count / 3))))
        guard gen == loadGen else { return }
        if let s = strips.first { fresh.append(s); rows = fresh }
        var si = 1, shown = 0
        for cat in shelves {
            let metas = await Catalog.shelf(session: session, cat)
            guard gen == loadGen else { return }
            if metas.isEmpty { continue }
            fresh.append((cat.name, Array(metas.prefix(60))))
            shown += 1
            if shown % 3 == 0 && si < strips.count { fresh.append(strips[si]); si += 1 }
            rows = fresh
        }
    }

    /// Re-derive the Continue row (badges + air-time boosts) and repaint ONLY when something
    /// on screen actually changes (Android 2.0.256) — identical lists don't churn the row.
    private func refreshCW() async {
        guard session.canStream else { if !cw.isEmpty { cw = [] }; return }
        let fresh = await session.continueWatchingOrdered()
        let sig = { (l: [CWItem]) in l.map { "\($0.id)|\($0.newEps)|\($0.progress)|\($0.resumeKey)" } }
        if sig(fresh) != sig(cw) { cw = fresh }
        Task { try? await Task.sleep(for: .seconds(6)); await session.refreshEyes() }
    }
}
/// app.js resumeTitle(): resolves the resume pointer, then lands on the episode page (series)
/// or the details page (movies) with the top stream auto-playing.
struct MacResume: View {
    @EnvironmentObject var session: Session
    let item: CWItem
    @State private var episodes: [Episode]?
    @State private var target: Episode?   // the one they are on, or the next one out
    @State private var watched = false   // the player closed: the show's page at the episode they're on (AJ Dec 29)
    @State private var shown: Meta?      // the title with its wide picture and logo, for the episode's page

    var body: some View {
        Group {
            if item.meta.type == "series" {
                if let episodes {
                    if let ep = target, !watched {
                        MacEpisodePage(meta: shown ?? item.meta, ep: ep, episodes: episodes, autoplay: true, onClosed: { watched = true })
                    } else {
                        MacDetail(meta: item.meta)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Desk.bg)
                }
            } else {
                MacDetail(meta: item.meta, autoplay: true)
            }
        }
        .task {
            guard item.meta.type == "series", episodes == nil else { return }
            let full = await Catalog.fullMeta(session: session, type: "series", id: item.meta.id)
            if let v = full["videos"] as? [[String: Any]], !v.isEmpty {
                MetaCache.shared.put(item.meta.id, videos: v)
                MetaCache.shared.putPage(item.meta.id, full)     // its page, should they go there next, opens at once
            }
            // Continue Watching keeps only a title's name and poster: the episode's page wants the rest
            if let r = Meta(full, type: "series") {
                var m = item.meta
                m.background = r.background; m.logo = r.logo; m.releaseInfo = r.releaseInfo
                shown = m
            }
            target = await session.resumeEpisode(item)
            episodes = (full["videos"] as? [[String: Any]] ?? []).compactMap(Episode.init)
        }
    }
}
#endif
