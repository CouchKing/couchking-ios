import SwiftUI
import ImageIO

// Home (Android buildShelvesInto "Home"): hero carousel → Continue Watching (only when the
// account has an addon, i.e. something can PLAY) → Top 10 Today → For You — Movies / Shows →
// the person's shelf line-up in THEIR order (Settings → Shelves, synced by label), rows filling
// top-down one after another (2.0.82 loading style — no skeletons). Guests get the same stack.
struct HomeView: View {
    @EnvironmentObject var session: Session
    @State private var rows: [(String, [Meta])] = []
    @State private var forYou: [(String, [Meta])] = []
    @State private var because: [(String, [Meta])] = []   // "Because you watched …" (≤3, server-built)
    @State private var top10: [Meta] = []
    @State private var hero: [Meta] = []
    @State private var trendHero: [Meta] = []    // the banner when there is nothing to continue
    @State private var cw: [CWItem] = []
    @State private var loading = true
    @State private var loadGen = 0
    @State private var resume: CWItem?
    @State private var titlePage: CWItem?      // "Continue Watching opens: Episode list"
    @State private var creator: CreatorLive?
    // Re-poll creator-live every 30s so the banner pops in for someone already sitting on
    // Home when AJ goes live (and drops when he stops) — load() only ran once per appear.
    private let creatorTick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !hero.isEmpty { HeroPager(metas: hero) }
                    if let c = creator { CreatorBanner(info: c) }   // 🔴 only when AJ is live
                    if session.canStream && !cw.isEmpty {
                        ContinueRow(items: cw) { item in
                            session.dismissNewEpsBadge(item.meta.id, latestKey: item.latestKey)
                            // "Continue Watching opens" (this profile): Play resumes right away, Episode list opens the title's page
                            if session.pref("cwTitlePage", false) { titlePage = item } else { resume = item }
                        }
                    }
                    // per-profile row toggle (AJ Nov 15) — gate the PAINT too so OFF bites on
                    // every build path, not just the next load
                    if !top10.isEmpty && session.pref("top10Row", true) { Top10Row(metas: top10) }
                    ForEach(forYou, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                    // "Because you watched …" strip #1 (Android 2.0.318 placement: first strip
                    // above the shelves; the REST are spliced into `rows` after every 3rd
                    // shelf by load(), so strips spread out and never sit side by side)
                    ForEach(because, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                    ForEach(rows, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    if !loading && rows.isEmpty && forYou.isEmpty && hero.isEmpty {
                        Text("Nothing to show yet — pull to refresh.")
                            .font(.footnote).foregroundStyle(.secondary).padding(24)
                    }
                }
                .padding(.bottom, 28)
                .frame(width: geo.size.width, alignment: .leading)
            }
            }
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .principal) { BrandTitle() }
                if session.signedIn, !session.profiles.isEmpty {
                    ToolbarItem(placement: .ckTrailing) {
                        Button { session.switchProfile("") } label: {   // back to "Who's watching?"
                            FaceCircle(profile: session.profiles.first { $0.id == session.currentProfile }, size: 30)
                        }
                    }
                }
            }
            .ckInlineTitle()
            .navigationDestination(for: Meta.self) { DetailView(meta: $0) }
            // a profile switch, the player exiting or the shelf line-up changing → refill
            .task(id: "\(session.currentProfile)|\(session.homeStale)|\(session.addons.first?.url ?? "")|\(session.shelfLabels().joined(separator: ","))") {
                await load()
            }
            // the 60s pull / any state change repaints the Continue row IN PLACE (no page rebuild)
            .onReceive(session.settled) { _ in
                Task { await refreshCW() }
            }
            // 🔴 live re-poll: banner appears/disappears without needing a reload or pull-to-refresh
            .onReceive(creatorTick) { _ in
                Task { creator = await session.creatorLive() }
            }
            .refreshable { await load() }
            .navigationDestination(isPresented: Binding(get: { titlePage != nil }, set: { if !$0 { titlePage = nil } })) {
                if let item = titlePage { DetailView(meta: item.meta, land: true) }
            }
            .sheet(item: $resume) { item in
                ResumeSheet(item: item)
                    .ckDetents()
            }
        }
    }

    /// Fill top-down, sequentially, in lineup order (Android 2.0.82 loading style).
    private func load() async {
        CrashGuard.crumb("home-load")
        loadGen += 1
        let gen = loadGen
        loading = true
        // Oct 27 cold-start: the independent network phases now run CONCURRENTLY (was a serial
        // chain of awaits, nothing painted until each finished). creatorLive is nil 99% of the
        // time (only when AJ is live) so it's pulled off the critical path — fired here, applied
        // at the very end so it never gates hero/Top 10.
        async let creatorT = session.creatorLive()
        async let trendingT = Catalog.trending(session: session)
        async let forYouT = Catalog.forYouRows(session: session)
        // fired with the other phases (profile-keyed 3h memory cache inside — a revisit or
        // profile hop paints instantly instead of the strips flashing in late)
        async let becauseT = MoreLike.homeStrips(session: session)
        // FINAL order on the FIRST paint (Android 2.0.256 "goes back to old order and then
        // eventually moves"): the persisted-boost seed sorts the row synchronously; the async
        // pass only adds the +N badges (same order) and repaints on a REAL change.
        cw = session.canStream ? session.continueWatchingSeeded() : []
        Task { await refreshCW() }
        // hero + Top 10 = TODAY's trending movies + shows interleaved (independent of the shelves)
        let (tm, ts) = await trendingT
        guard gen == loadGen else { return }
        let mix = Catalog.interleave(tm, ts, count: 40)
        // Top 10 Today row is per-profile optional (AJ Nov 15) — Settings ▸ "Top 10 Today on Home"
        top10 = session.pref("top10Row", true) ? Array(mix.prefix(10)) : []
        // HOME hero source (AJ Nov 15): the person's own Continue Watching, newest first —
        // "no top 10 [banner] if there is a continue watching". Empty CW (new profile) falls
        // back to the trending mix exactly as before. Top 10 ROW is unaffected.
        trendHero = Array(mix.filter { $0.background != nil || $0.poster != nil }.prefix(7))
        paintHero()
        // For You — Movies then Shows, always on Home (addon algo → library rec graph → trending)
        let (fyM, fyS) = await forYouT
        guard gen == loadGen else { return }
        var fy: [(String, [Meta])] = []
        if !fyM.isEmpty { fy.append(("For You — Movies", fyM)) }
        if !fyS.isEmpty { fy.append(("For You — Shows", fyS)) }
        forYou = fy
        // "Because you watched …" — resolved long ago (fired concurrently); empty = no strips.
        // Count scales with the shelf line-up (Android 2.0.318: 1 + shelves/3, max 5); #1
        // paints above the shelves now, the rest get spliced into the shelf rows below.
        let bw = await becauseT
        guard gen == loadGen else { return }
        let maxStrips = max(1, min(5, 1 + session.enabledShelves().count / 3))
        let strips = Array(bw.prefix(maxStrips))
        because = strips.isEmpty ? [] : [strips[0]]
        // the shelf line-up — resolve ALL shelves CONCURRENTLY (was a ~17-deep serial await loop,
        // each shelf waiting on the one before). Collected by index so row order stays the lineup.
        CrashGuard.crumb("home-shelves")
        let cats = session.enabledShelves()
        let fresh = await withTaskGroup(of: (Int, [Meta]?).self) { g -> [(String, [Meta])] in
            for (i, cat) in cats.enumerated() {
                g.addTask { (i, await Catalog.shelf(session: session, cat)) }
            }
            var acc = [[Meta]?](repeating: nil, count: cats.count)
            for await (i, metas) in g { acc[i] = metas }
            var out: [(String, [Meta])] = []
            for (i, cat) in cats.enumerated() {
                if let m = acc[i], !m.isEmpty { out.append((cat.name, m)) }
            }
            return out
        }
        guard gen == loadGen else { return }
        creator = await creatorT   // resolved long ago (fired concurrently) — zero added wait
        // splice strips #2+ in after every 3rd shelf (Android 2.0.318 spread — AJ "not side
        // by side, every 3-5 rows"); strip labels are "Because you watched …" so they can
        // never collide with a shelf name in the ForEach ids.
        var merged: [(String, [Meta])] = []
        var si = 1
        for (i, row) in fresh.enumerated() {
            merged.append(row)
            if (i + 1) % 3 == 0 && si < strips.count { merged.append(strips[si]); si += 1 }
        }
        rows = merged
        loading = false
    }

    /// The banner follows Continue Watching: a title that left it (Clear Progress, finished) leaves the
    /// banner too, right away.
    private func paintHero() {
        let cwHero = cw.map(\.meta).filter { $0.background != nil || $0.poster != nil }
        let want = cwHero.isEmpty ? trendHero : Array(cwHero.prefix(7))
        if want.map(\.id) != hero.map(\.id) { hero = want }
    }

    /// Re-derive the Continue row (badges + air-time boosts) and repaint ONLY when something
    /// on screen actually changes (Android 2.0.256) — identical lists don't churn the row.
    private func refreshCW() async {
        guard session.canStream else { if !cw.isEmpty { cw = []; paintHero() }; return }
        let fresh = await session.continueWatchingOrdered()
        let sig = { (l: [CWItem]) in l.map { "\($0.id)|\($0.newEps)|\($0.progress)|\($0.resumeKey)" } }
        if sig(fresh) != sig(cw) { cw = fresh }
        if !hero.isEmpty || !trendHero.isEmpty { paintHero() }
        Task { try? await Task.sleep(for: .seconds(6)); await session.refreshEyes() }
    }
}

// Rotating trending carousel (Android buildHeroPager): 7 items, swipe, auto-advance ~9s.
struct HeroPager: View {
    let metas: [Meta]
    @State private var page = 0
    @State private var paused = false
    #if os(tvOS)
    @FocusState private var focused: Bool
    #endif
    var body: some View {
        #if os(iOS)
        phonePager
        #else
        bigPager
        #endif
    }

    /// Apple TV / Mac: one big card. Auto-advances every 9s; pauses while focused (TV) or
    /// hovered (Mac); ← → page it (remote edge / arrow buttons).
    private var bigPager: some View {
        let m = metas[min(page, max(0, metas.count - 1))]
        return ZStack {
            NavigationLink(value: m) { HeroCard(meta: m) }
                .ckTile()
                .id(m.id)
                .transition(.opacity)
                #if os(tvOS)
                .focused($focused)
                .onMoveCommand { dir in
                    if dir == .left { step(-1) } else if dir == .right { step(1) }
                }
                #endif
            #if os(macOS)
            HStack {
                arrow("chevron.left") { step(-1) }
                Spacer()
                arrow("chevron.right") { step(1) }
            }
            .padding(.horizontal, 12)
            #endif
        }
        .frame(height: Platform.heroHeight)
        .padding(.horizontal, Platform.gutter)
        #if os(macOS)
        .onHover { paused = $0 }
        #endif
        #if os(tvOS)
        .onChange(of: focused) { f in paused = f }
        #endif
        .task { await rotate() }
    }

    private func step(_ d: Int) {
        guard !metas.isEmpty else { return }
        withAnimation { page = (page + d + metas.count) % metas.count }
    }

    #if os(macOS)
    private func arrow(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title2.bold()).padding(12)
                .background(.black.opacity(0.5), in: Circle()).foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }
    #endif

    private func rotate() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(9))
            if !paused, metas.count > 1 { step(1) }
        }
    }

    #if os(iOS)
    @State private var scrolled: String?
    private var phonePager: some View {
        // NATIVE paging scroller (iOS17): each card is exactly the container width, the
        // horizontal scroll is isolated from the page (can't widen or re-center anything),
        // and swiping is the system gesture — no custom drag to fight the vertical scroll.
        // BOXED banner (AJ: "make it shorter and put a box around it"): each page is the
        // container width with the art inset in a rounded card — nothing can look
        // off-center because the card's frame IS the page.
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(metas, id: \.id) { m in
                    NavigationLink(value: m) {
                        HeroCard(meta: m)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .padding(.horizontal, 12)
                    }
                    .buttonStyle(.plain)
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolled)
        .frame(height: Platform.heroHeight)
        .clipped()
        // the native-pager rewrite dropped the ~9s auto-advance on iPhone (rotate() only ran
        // on bigPager) — advance relative to wherever the user swiped to
        .task { await rotatePhone() }
    }

    private func rotatePhone() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(9))
            guard metas.count > 1 else { continue }
            let cur = metas.firstIndex { $0.id == scrolled } ?? 0
            withAnimation { scrolled = metas[(cur + 1) % metas.count].id }
        }
    }
    #endif
}

/// One hero slide (Android buildHero): full-bleed art, bottom scrim, logo or name, facts.
struct HeroCard: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    @State private var eps: [Episode] = []
    /// "Continue Watching • S3 E12 • Helpless": which one it goes on with (AJ Dec 29)
    private var cwLine: String? {
        guard session.canStream, (session.pstate()["continue"] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == meta.id }) else { return nil }
        guard meta.type == "series", let e = session.currentEpisode(meta.id, eps) else { return "Continue Watching" }
        return "Continue Watching • S\(e.season) E\(e.episode)" + (e.name.isEmpty ? "" : " • " + e.name)
    }
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // the wide picture; without one the whole poster, never a zoomed-in piece of it
            AsyncImage(url: URL(string: SmallArt.wide(meta) ?? "")) { phase in
                if case .success(let img) = phase { img.resizable().aspectRatio(contentMode: .fill) }
                else if case .empty = phase, SmallArt.wide(meta) != nil { Theme.card }
                else {
                    AsyncImage(url: URL(string: meta.poster ?? "")) { img in
                        img.resizable().aspectRatio(contentMode: .fit)
                    } placeholder: { Color.clear }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, Platform.isPad ? 40 : 14)
                    .background(Theme.card)
                }
            }
            .frame(maxWidth: .infinity).frame(height: Platform.heroHeight).clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.35), location: 0.55),
                                   .init(color: .black.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                if let logo = meta.logo, let u = URL(string: logo) {
                    AsyncImage(url: u) { img in
                        img.resizable().aspectRatio(contentMode: .fit).frame(maxHeight: Platform.isPad ? 96 : 60)
                    } placeholder: { Text(meta.name).font(Platform.isPad ? Font.title.bold() : Font.title3.bold()) }
                    .frame(maxWidth: Platform.isPad ? 380 : 230, alignment: .leading)
                } else {
                    Text(meta.name).font(Platform.isPad ? Font.title.bold() : Font.title3.bold()).lineLimit(1)
                }
                if let cwLine {
                    Text(cwLine).font(.system(size: Platform.isPad ? 17 : 14, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        .shadow(color: .black.opacity(0.7), radius: 3)
                }
                HStack(spacing: 6) {
                    Text(meta.type == "movie" ? "Movie" : "Show")
                    if let y = meta.releaseInfo { Text("· \(y)") }
                    if let r = meta.imdbRating { Text("· ★ \(r)") }
                }
                .font(Platform.isPad ? Font.subheadline : Font.caption).foregroundStyle(.white.opacity(0.9))
                .shadow(color: .black.opacity(0.7), radius: 3)
            }
            .padding(Platform.isPad ? 22 : 14)
        }
        .frame(height: Platform.heroHeight)
        .clipped()
        .task(id: meta.id) {
            guard meta.type == "series", cwLine != nil else { return }
            eps = await MetaCache.shared.videos(for: meta, session: session).compactMap(Episode.init)
        }
        .titleMenu(meta)
    }
}

/// Android addRow: 17sp bold label, one horizontal strip of posters (up to 60), long-press menu.
struct PosterRow: View {
    let title: String
    let metas: [Meta]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                Text(title).font(.system(size: 17, weight: .bold))
                    .padding(.leading, Platform.gutter + 8).padding(.top, 14).padding(.bottom, 6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Platform.isTV ? 40 : 16) {
                    ForEach(metas.prefix(60)) { m in
                        NavigationLink(value: m) { PosterCard(meta: m) }.ckTile()
                    }
                }
                .padding(.horizontal, Platform.gutter + 6)
                .padding(.top, 8).padding(.bottom, Platform.isTV ? 36 : 12)
            }
            .ckFocusSection()
        }
    }
}

/// Poster tile — the EXACT Android `poster()` tile (126×189dp on the phone, r10):
/// • purple ✓ 22dp circle top-RIGHT = in My List
/// • "+N" accent pill top-LEFT = new episodes
/// • yellow-ringed ✓ top-LEFT = watched — dropped BELOW the "+N" pill when both are on
/// • watch bar: dark track + white fill, 4dp, inset 9dp, only for 2–97 %
/// • 12sp medium single-line title under the art (Settings → Titles under posters)
/// AsyncImage that RETRIES: a failed fetch re-attempts (up to 3×, backoff) instead of
/// sitting on the placeholder forever.
/// The picture is decoded once, at tile size, away from the main thread, and kept: scrolling back to a
/// tile shows it at once instead of decoding it again mid-scroll (Dec 28, iPad / Mac scrolling).
struct RetryingImage: View {
    let url: String
    var name = ""          // shown on the card when there is no picture
    @State private var got: (url: String, img: CGImage)?
    @State private var failed = false
    private var blank: some View {
        LinearGradient(colors: [Theme.card, Theme.panel], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var body: some View {
        Group {
            if let img = (got?.url == url ? got?.img : nil) ?? PosterArt.kept(url) {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            } else if failed || url.isEmpty { missing } else { blank }
        }
        .task(id: url) {
            failed = false
            guard !url.isEmpty else { return }
            if let k = PosterArt.kept(url) { got = (url, k); return }
            for n in 0..<4 {
                if n > 0 { try? await Task.sleep(for: .seconds(Double(n) * 1.5)) }
                if Task.isCancelled { return }
                if let img = await PosterArt.load(url) {
                    if Task.isCancelled { return }
                    withAnimation(.easeOut(duration: 0.22)) { got = (url, img) }
                    return
                }
                if Task.isCancelled { return }
                failed = true
            }
        }
    }
    private var missing: some View {
        blank.overlay {
            Text(name).font(.system(size: Platform.isTV ? 24 : 13, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.7).padding(8)
        }
    }
}

enum PosterArt {
    private final class Box { let img: CGImage; init(_ i: CGImage) { img = i } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 120 * 1024 * 1024     // about 150 posters; the system trims it when memory is short
        return c
    }()
    static func kept(_ url: String) -> CGImage? { cache.object(forKey: url as NSString)?.img }
    static func load(_ url: String) async -> CGImage? {
        guard let u = URL(string: url), let r = try? await URLSession.shared.data(from: u),
              ((r.1 as? HTTPURLResponse)?.statusCode ?? 200) == 200,
              let img = decode(r.0, max: Platform.isTV ? 900 : 640) else { return nil }
        cache.setObject(Box(img), forKey: url as NSString, cost: img.bytesPerRow * img.height)
        return img
    }
    /// Decoded now (not at first draw), never bigger than `max` on its long side.
    static func decode(_ d: Data, max px: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                  kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceShouldCacheImmediately: true,
                                  kCGImageSourceThumbnailMaxPixelSize: px]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
    }
}

struct PosterCard: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    var progress: Double = 0
    var newEps: Int = 0
    var width: CGFloat = Platform.posterWidth
    var menu = true          // false inside a tile that brings its own hold menu (Top 10)
    private var height: CGFloat { width * 1.5 }
    var body: some View {
        if menu { card.titleMenu(meta) } else { card }
    }
    @ViewBuilder private var card: some View {
        let inLib = session.inLibrary(meta.id)
        let done = session.eyeOn(meta.id)
        let pct = Int((progress * 100).rounded())
        VStack(spacing: 2) {
            ZStack(alignment: .bottomLeading) {
                // phase-based with a retry: AsyncImage never re-attempts a failed load, so a
                // blip while the player held the network left WHOLE ROWS blank until app
                // restart (AJ: "came back from live tv and all my CW posters are blank")
                RetryingImage(url: meta.poster ?? "", name: meta.name)
                .frame(width: width, height: height)
                .clipped()
                if (2...97).contains(pct) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(.black.opacity(0.35)).frame(width: width - 18, height: 4)
                        RoundedRectangle(cornerRadius: 2).fill(.white)
                            .frame(width: max(6, (width - 18) * CGFloat(pct) / 100), height: 4)
                    }
                    .padding(.leading, 9).padding(.bottom, 9)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if inLib {
                    Text("✓").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(Theme.accent, in: Circle())
                        .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    if newEps > 0 {
                        Text("+\(newEps)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                    }
                    if done {
                        CKWatchedEye()
                    }
                }
                .padding(6)
            }
            if session.pref("showTitles", true) {
                Text(meta.shownName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .frame(width: width + 8)
                    .foregroundStyle(.primary)
                    .padding(.top, 2)
            }
        }
    }
}

// Long-press title menu (Android titleMenu): Details · Add/Remove Library · Mark watched/unwatched ·
// Clear progress — all mutate the synced state in place (tiles repaint, no page rebuild).
// A tile itself carries only the gesture (or right-click menu). The dialogs, alerts and the page it can
// push are created the first time THIS tile is held: with them on every poster, scrolling a row on an
// iPad or Mac built hundreds of dialogs nobody opened (Dec 28).
struct TitleContextMenu: ViewModifier {
    let meta: Meta
    #if os(iOS)
    @State private var holds = 0
    func body(content: Content) -> some View {
        content
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in holds += 1 })
            .background { if holds > 0 { TitleMenuHost(meta: meta, holds: holds) } }
    }
    #elseif os(macOS)
    @EnvironmentObject var session: Session
    @State private var asks = 0
    private var canDownload: Bool {
        meta.type == "movie" && session.canStream && Downloads.ENABLED && Downloads.shared.allowed
    }
    func body(content: Content) -> some View {
        content.ckMenu {   // no "Details": a plain click opens the page
            Button(session.inLibrary(meta.id) ? "Remove from Library" : "Add to Library",
                   systemImage: session.inLibrary(meta.id) ? "minus.circle" : "plus.circle") {
                session.toggleLibrary(meta)
            }
            Button(session.eyeOn(meta.id) ? "Mark unwatched" : "Mark watched",
                   systemImage: session.eyeOn(meta.id) ? "eye.slash" : "eye") {
                session.toggleWatched(meta)
            }
            if canDownload {
                Button(Downloads.shared.state(meta.id, session: session) == "done" ? "Saved ✓" : "Download",
                       systemImage: "arrow.down.circle") { asks += 1 }
            }
            Button("Clear progress", systemImage: "arrow.counterclockwise", role: .destructive) {
                session.clearProgress(meta)
            }
        }
        .background { if asks > 0 { TitleDownloadHost(meta: meta, asks: asks) } }
    }
    #else
    @EnvironmentObject var session: Session
    func body(content: Content) -> some View {
        content.ckMenu {
            NavigationLink(value: meta) { Label("Details", systemImage: "info.circle") }
            Button(session.inLibrary(meta.id) ? "Remove from Library" : "Add to Library",
                   systemImage: session.inLibrary(meta.id) ? "minus.circle" : "plus.circle") {
                session.toggleLibrary(meta)
            }
            Button(session.eyeOn(meta.id) ? "Mark unwatched" : "Mark watched",
                   systemImage: session.eyeOn(meta.id) ? "eye.slash" : "eye") {
                session.toggleWatched(meta)
            }
            Button("Clear progress", systemImage: "arrow.counterclockwise", role: .destructive) {
                session.clearProgress(meta)
            }
        }
    }
    #endif
}

#if os(iOS)
/// action SHEET, not contextMenu: the zoomed-tile context menu highlighted the whole card and the rows
/// read badly (AJ: "you can't really tell you're clicking the individual item").
private struct TitleMenuHost: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let holds: Int               // goes up per hold; `shown` keeps a scrolled-back tile from reopening
    @State private var shown = 0
    @State private var open = false
    @State private var detailMeta: Meta?
    @State private var asks = 0
    private var canDownload: Bool {
        meta.type == "movie" && session.canStream && Downloads.ENABLED && Downloads.shared.allowed
    }
    var body: some View {
        Color.clear
            .confirmationDialog(meta.name, isPresented: $open, titleVisibility: .visible) {
                Button("Details") { detailMeta = meta }
                Button(session.inLibrary(meta.id) ? "Remove from Library" : "Add to Library") {
                    session.toggleLibrary(meta)
                }
                Button(session.eyeOn(meta.id) ? "Mark unwatched" : "Mark watched") {
                    session.toggleWatched(meta)
                }
                if canDownload {
                    Button(Downloads.shared.state(meta.id, session: session) == "done" ? "Saved ✓" : "Download") { asks += 1 }
                }
                Button("Clear progress", role: .destructive) { session.clearProgress(meta) }
                Button("Cancel", role: .cancel) {}
            }
            .navigationDestination(item: $detailMeta) { DetailView(meta: $0) }
            .background { if asks > 0 { TitleDownloadHost(meta: meta, asks: asks) } }
            .task(id: holds) {
                guard shown != holds else { return }
                shown = holds; open = true
            }
    }
}
#endif

#if os(iOS) || os(macOS)
/// ⬇ DOWNLOAD from a long-press / right-click (AJ Dec 8): movies only (series download per episode),
/// entitlement-gated, iPhone + Mac. The offer → confirm → enqueue flow mirrors DownloadButton.
private struct TitleDownloadHost: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let asks: Int
    @State private var handled = 0
    @State private var busy = false
    @State private var offer: Downloads.Offer?
    @State private var confirm = false
    @State private var note = ""
    var body: some View {
        Color.clear
            .alert(Text("Download \(meta.name)?"), isPresented: $confirm, presenting: offer) { o in
                Button("Download") {
                    Downloads.shared.enqueue(o, session: session)
                    Task { try? await Task.sleep(for: .milliseconds(450)); note = "Downloading — see the Downloads tab." }
                }
                Button("Cancel", role: .cancel) {}
            } message: { o in Text(o.line) }
            .background {
                Color.clear.alert("CouchKing", isPresented: Binding(get: { !note.isEmpty }, set: { if !$0 { note = "" } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(note) }
            }
            .onAppear { start() }
            .onChange(of: asks) { _ in start() }
    }
    private func start() {
        guard handled != asks else { return }
        handled = asks
        guard !busy else { return }
        let st = Downloads.shared.state(meta.id, session: session)
        if st == "done" { note = "Already saved — see the Downloads tab."; return }
        if st == "queued" || st == "downloading" { note = "Already downloading — see the Downloads tab."; return }
        busy = true
        Task {
            let o = await Downloads.shared.resolveOffer(session: session, meta: meta, season: nil, episode: nil, epName: nil)
            busy = false
            if let o { offer = o; confirm = true }
            else { note = "No stream to download yet — try again shortly." }
        }
    }
}
#endif
extension View { func titleMenu(_ meta: Meta) -> some View { modifier(TitleContextMenu(meta: meta)) } }

// Continue Watching — Android Home CW row: cwOrder-sorted tiles with a resume progress bar and
// the "+N new episodes" badge; TAP RESUMES the right episode directly (resumeFromCw).
struct ContinueRow: View {
    let items: [CWItem]
    let onResume: (CWItem) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Continue Watching").font(.system(size: 17, weight: .bold))
                .padding(.leading, Platform.gutter + 8).padding(.top, 14).padding(.bottom, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Platform.isTV ? 40 : 16) {
                    ForEach(items) { item in
                        Button { onResume(item) } label: {
                            PosterCard(meta: item.meta, progress: item.progress, newEps: item.newEps)
                        }
                        .ckTile()
                    }
                }
                .padding(.horizontal, Platform.gutter + 6)
                .padding(.top, 8).padding(.bottom, Platform.isTV ? 36 : 12)
            }
            .ckFocusSection()
        }
    }
}

// Top 10 Today (Android addTop10Row): a 168dp cell (232dp for #10) with the giant filled ghost
// numeral (118sp, 15 % white with a soft glow) at the bottom-left and the FULL poster at the
// bottom-right — nothing clipped, the poster sits on top of the numeral.
struct Top10Row: View {
    let metas: [Meta]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Top 10 Today").font(.system(size: 17, weight: .bold))
                .padding(.leading, Platform.gutter + 6).padding(.top, 14).padding(.bottom, 8)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: Platform.isTV ? 40 : 4) {
                    ForEach(Array(metas.prefix(10).enumerated()), id: \.element.id) { idx, m in
                        NavigationLink(value: m) { RankedCard(rank: idx + 1, meta: m) }.ckTile()
                    }
                }
                .padding(.horizontal, Platform.gutter + 6)
                .padding(.top, 8).padding(.bottom, Platform.isTV ? 36 : 8)
            }
            .ckFocusSection()
        }
    }
}

struct RankedCard: View {
    @EnvironmentObject var session: Session
    let rank: Int
    let meta: Meta
    private var k: CGFloat { Platform.posterWidth / 126 }   // the phone design, scaled for TV / Mac
    var body: some View {
        let cellW = (rank >= 10 ? 232 : 168) * k
        let pw = 126 * k, ph = 189 * k
        let titleH: CGFloat = session.pref("showTitles", true) ? 22 : 0
        ZStack(alignment: .bottomTrailing) {
            // numeral: bottom-START of the cell, drawn first so the poster rides above it
            HStack {
                Text("\(rank)")
                    .font(.system(size: 118 * k, weight: .black))
                    .kerning(-9 * k)
                    .foregroundStyle(.white.opacity(0.15))
                    .shadow(color: .white.opacity(0.7), radius: 1.5)
                    .fixedSize()
                    .padding(.bottom, titleH - 14 * k)
                Spacer(minLength: 0)
            }
            PosterCard(meta: meta, width: pw, menu: false)
        }
        .frame(width: cellW, height: ph + titleH + 4, alignment: .bottomTrailing)
        .clipped()
        .titleMenu(meta)
    }
}

/// Firestick avatarView / desktop paintAvatar: a circle in the profile hue with the emoji (or
/// the name's initial). Used by the picker, Settings rows and the Home toolbar.
struct FaceCircle: View {
    let profile: Profile?
    var size: CGFloat = 84
    var glyph: String? = nil      // override while editing (the form's live preview)
    var tint: String? = nil
    var pic: String? = nil        // override while editing; otherwise the profile's own picture
    var body: some View {
        let g = glyph ?? profile?.glyph ?? "G"
        let p = pic ?? profile?.pic ?? ""
        ZStack {
            Text(g.isEmpty ? "?" : g).font(.system(size: size * 0.42)).foregroundStyle(.white)
                .frame(width: size, height: size)
                .background((tint.flatMap { $0.isEmpty ? nil : Profile.tint($0) }) ?? Profile.hue(profile), in: Circle())
            // the picture covers the letter; a picture that fails to load leaves the letter showing
            if !p.isEmpty {
                ProfilePic(src: p).frame(width: size, height: size).clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
    }
}

/// Kept for the phone screens that still pass a square avatar tile.
struct ProfileAvatar: View {
    let profile: Profile?
    var size: CGFloat = 84
    var body: some View { FaceCircle(profile: profile, size: size) }
}

/// A held / right-clicked item's menu. The Mac gets our own look instead of the system's grey one (AJ Dec 29).
extension View {
    @ViewBuilder func ckMenu<M: View>(@ViewBuilder _ items: @escaping () -> M) -> some View {
        #if os(macOS)
        modifier(DeskMenu(items: items))
        #else
        contextMenu(menuItems: items)
        #endif
    }
}
#if os(macOS)
struct DeskMenu<M: View>: ViewModifier {
    let items: () -> M
    @State private var open = false
    func body(content: Content) -> some View {
        content
            .overlay(RightClick { open = true })
            .popover(isPresented: $open, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 2) { items() }
                    .buttonStyle(DeskMenuRow(close: { open = false }))
                    .padding(8).frame(minWidth: 220, alignment: .leading)
                    .background(Desk.card)
                    .preferredColorScheme(.dark)
            }
    }
}
struct DeskMenuRow: ButtonStyle {
    let close: () -> Void
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, close: close) }
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let close: () -> Void
        @State private var over = false
        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(configuration.role == .destructive ? Color.red : Color.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(over ? Desk.menuHover : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .onChange(of: configuration.isPressed) { down in if !down { DispatchQueue.main.async(execute: close) } }
        }
    }
}
/// Sees right-clicks (and control-clicks) only; every other click goes to what's underneath.
struct RightClick: NSViewRepresentable {
    let action: () -> Void
    final class V: NSView {
        var action: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent else { return nil }
            let right = e.type == .rightMouseDown || e.type == .rightMouseUp || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
            return right ? super.hitTest(point) : nil
        }
        override func rightMouseDown(with event: NSEvent) { action() }
        override func mouseDown(with event: NSEvent) { action() }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.action = action; return v }
    func updateNSView(_ v: V, context: Context) { v.action = action }
}
#endif
