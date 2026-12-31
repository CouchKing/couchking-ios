#if os(tvOS)
import SwiftUI

// Details page (showDetailTv ~5227 / tvPageShell ~5152): full-screen backdrop, left gradient
// #F70C0B14 → #D90C0B14 → #330C0B14 → clear, 260dp bottom scrim; a 480dp info column on top and a
// bottom block (stream strip for movies, the continuous episode strip for series). No on-screen
// back button — Menu walks back.
struct TVDetail: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    @State private var full: [String: Any] = [:]
    @State private var providers: TMDB.Providers?
    @State private var actionLabel = ""
    @State private var focusedEp: Episode?
    @State private var moreLike: [Meta] = []   // server-built "More Like This"; empty = no row
    @State private var playing: Episode?       // ▶ on a show's page: the episode it starts
    @State private var showPlaying = false
    @State private var playZero = false        // …from 0:00 (Start from beginning)
    @State private var playList = false        // …or its stream list (held the button)

    private var rich: Meta { Meta(full, type: meta.type) ?? meta }
    private var episodes: [Episode] {
        (full["videos"] as? [[String: Any]] ?? []).compactMap(Episode.init).filter { $0.season > 0 }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // the wide picture known from the title's id the moment the page opens; the poster stood in until the
            // details arrived and was then swapped out (a blink)
            TVPageShell(backdrop: SmallArt.wide(meta) ?? SmallArt.bg(rich.background) ?? meta.poster)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if meta.type == "series" { seriesHeader; playButton } else { movieHeader }
                        castStrip.padding(.top, TV.dp(10))
                        actions.padding(.top, TV.dp(12))
                        if !session.canStream { whereToWatch.padding(.top, TV.dp(12)) }
                    }
                    .frame(width: TV.dp(480), alignment: .leading)
                    if meta.type == "movie", session.canStream {
                        StreamList(meta: meta).padding(.top, TV.dp(16))
                    }
                    if meta.type == "series", !episodes.isEmpty {
                        TVEpisodeStrip(meta: meta, episodes: episodes, focused: $focusedEp)
                            .padding(.top, TV.dp(16))
                    }
                    moreLikeStrip
                }
                .padding(.leading, TV.dp(30)).padding(.top, TV.dp(18)).padding(.trailing, TV.dp(16)).padding(.bottom, TV.dp(12))
            }
        }
        .ignoresSafeArea()
        .task { await load() }
        .navigationDestination(isPresented: $showPlaying) {
            if let ep = playing {
                TVEpisodePage(meta: meta, ep: ep, episodes: episodes, autoplay: !playList, fromZero: playZero, forceList: playList)
            }
        }
    }

    /// Settings → Play buttons, a show: ▶ the episode it goes on with (a movie's buttons come with its streams).
    @ViewBuilder private var playButton: some View {
        if session.canStream, session.pref("playButtons", false),
           let ep = session.playEpisode(meta.id, episodes), ep.airMs > 0 {   // known to be out: a real air date
            let at = session.resumeAt(ep.id)
            PlayButtons(at: at, ep: ep,
                        play: { openEpisode(ep) }, fromStart: { openEpisode(ep, zero: true) },
                        list: { openEpisode(ep, list: true) })
                .padding(.top, TV.dp(10))
        }
    }
    private func openEpisode(_ ep: Episode, zero: Bool = false, list: Bool = false) {
        playing = ep; playZero = zero; playList = list; showPlaying = true
    }

    // MARK: headers
    @ViewBuilder private func logoOrName(height: CGFloat, top: CGFloat) -> some View {
        if let logo = rich.logo, let u = URL(string: logo) {
            AsyncImage(url: u) { img in img.resizable().aspectRatio(contentMode: .fit) }
                placeholder: { Text(meta.name).font(.system(size: TV.sp(30), weight: .bold)) }
                .frame(maxWidth: TV.dp(420), maxHeight: TV.dp(height), alignment: .leading)
                .padding(.top, TV.dp(top))
        } else {
            Text(meta.name).font(.system(size: TV.sp(30), weight: .bold)).foregroundStyle(.white)
                .lineLimit(2).padding(.top, TV.dp(top))
        }
    }

    /// Movie (tvInfoBlock ~5185): logo 70dp, facts "runtime   year   ★ rating" 13.5sp, first 4
    /// genre chips → Discover, description 13sp #DDDAEA max 11 lines.
    private var movieHeader: some View {
        VStack(alignment: .leading, spacing: TV.dp(6)) {
            logoOrName(height: 70, top: 16)
            Text([rich.runtime, rich.dateOrYear, rich.imdbRating.map { "★ " + $0 }].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: "   "))
                .font(.system(size: TV.sp(13.5))).foregroundStyle(.white)
            if !rich.genres.isEmpty && !session.kidMode {   // Kids: no doors out to un-rated titles
                HStack(spacing: TV.dp(8)) {
                    ForEach(rich.genres.prefix(4), id: \.self) { g in
                        NavigationLink { BrowseView(initialType: "movie", initialGenre: g) } label: {
                            TVPersonChip(text: g, size: 12)
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(16)))
                    }
                }
                .focusSection()
            }
            if let d = rich.description, !d.isEmpty {
                Text(d).font(.system(size: TV.sp(13))).foregroundStyle(TV.detailDesc)
                    .lineLimit(11).lineSpacing(TV.sp(13) * 0.2)
            }
        }
    }

    /// Series: logo 74dp, then "Name (year)   ★ rating" 13sp #A9A5C0 — no show description (the
    /// focused episode's text shows in the strip instead).
    private var seriesHeader: some View {
        VStack(alignment: .leading, spacing: TV.dp(6)) {
            logoOrName(height: 74, top: 14)
            Text(meta.name + (rich.releaseInfo.map { " (\($0))" } ?? "") + (rich.imdbRating.map { "   ★ " + $0 } ?? ""))
                .font(.system(size: TV.sp(13))).foregroundStyle(TV.dim)
        }
    }

    /// Cast: up to 8 person chips (13.5sp white, #2C2649 r16dp) → person page.
    @ViewBuilder private var castStrip: some View {
        let cast = Array((full["cast"] as? [String] ?? []).prefix(8))
        if !cast.isEmpty && !session.kidMode {   // Kids: a person page lists everything they were in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TV.dp(8)) {
                    ForEach(cast, id: \.self) { name in
                        TVCastChip(name: name)
                    }
                }
                .padding(.vertical, TV.dp(4))
            }
            .focusSection()
        }
    }

    /// Round 54dp icon actions (selBg #2C2649) with a live label beside them naming the focused one:
    /// [Trailer — hidden on Apple TV, no web player] · Library · Watched (movies) · 👍 · 👎.
    private var actions: some View {
        HStack(spacing: TV.dp(12)) {
            TVActionButton(icon: session.inLibrary(meta.id) ? "minus" : "plus",
                           label: session.inLibrary(meta.id) ? "Remove from Library" : "Add to Library",
                           current: $actionLabel) { session.toggleLibrary(meta) }
            if meta.type == "movie" {
                TVActionButton(icon: session.eyeOn(meta.id) ? "eye.slash" : "eye",
                               label: session.eyeOn(meta.id) ? "Mark as Unwatched" : "Mark as Watched",
                               current: $actionLabel) { session.toggleWatched(meta) }
            }
            TVActionButton(icon: session.rating(meta.id) == 1 ? "hand.thumbsup.fill" : "hand.thumbsup",
                           label: session.rating(meta.id) == 1 ? "Liked — For You shows more like this" : "Like",
                           current: $actionLabel) { session.setRating(meta.id, 1) }
            TVActionButton(icon: session.rating(meta.id) == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                           label: session.rating(meta.id) == -1 ? "Not for me — For You shows less like this" : "Not for me",
                           current: $actionLabel) { session.setRating(meta.id, -1) }
            Text(actionLabel).font(.system(size: TV.sp(12.5))).foregroundStyle(TV.dim)
                .padding(.leading, TV.dp(8)).lineLimit(1)
        }
        .focusSection()
    }

    /// Where to watch (no addon): informational chips only — Apple TV has no browser.
    @ViewBuilder private var whereToWatch: some View {
        if let p = providers, !p.isEmpty {
            VStack(alignment: .leading, spacing: TV.dp(8)) {
                Text("▶ Where to watch").font(.system(size: TV.sp(16), weight: .bold))
                let chips = providerChips(p)
                HStack(spacing: TV.dp(8)) {
                    ForEach(chips, id: \.0) { label, accent in
                        Text(label).font(.system(size: TV.sp(13.5), weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(9))
                            .background(accent ? TV.accent : TV.chip, in: RoundedRectangle(cornerRadius: TV.dp(18)))
                    }
                }
            }
        } else if providers != nil, meta.type == "movie",
                  (Int((rich.releaseInfo ?? "").prefix(4)) ?? 0) >= Calendar.current.component(.year, from: Date()) - 1 {
            Text("🎬 In theaters now — home release hasn't happened yet")
                .font(.system(size: TV.sp(13.5), weight: .bold)).foregroundStyle(TV.gold)
        }
    }

    private func providerChips(_ p: TMDB.Providers) -> [(String, Bool)] {
        let rent = Array(p.rent.prefix(4))
        var out: [(String, Bool)] = p.stream.prefix(4).map { ($0, true) }
        out += rent.map { ("Rent · " + $0, false) }
        out += p.buy.filter { !rent.contains($0) }.prefix(4).map { ("Buy · " + $0, false) }
        return out
    }

    /// "More Like This" below the episode strip / stream list (Android 2.0.310 detail row):
    /// the leanback poster strip, each tile pushing that title's own TVDetail through the
    /// stack's existing Meta destination. Hidden entirely until items land.
    @ViewBuilder private var moreLikeStrip: some View {
        if !moreLike.isEmpty && !session.kidMode {
            VStack(alignment: .leading, spacing: 0) {
                TVRowLabel(text: "More Like This")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 0) {
                        ForEach(moreLike) { m in
                            NavigationLink(value: m) { TVPoster(meta: m) }
                                .buttonStyle(TVScaleButton(scale: 1.08, duration: 0.12))
                                .padding(.horizontal, TV.dp(8)).padding(.vertical, TV.dp(6))
                                .contextMenu { TVTitleMenu(meta: m) }
                        }
                    }
                    .padding(.leading, TV.dp(6)).padding(.top, TV.dp(8))
                    .padding(.trailing, TV.dp(6)).padding(.bottom, TV.dp(12))
                }
                .focusSection()
            }
            .padding(.top, TV.dp(10))
        }
    }

    private func load() async {
        // More Like This rides alongside the meta fetch (6h profile-keyed cache inside;
        // every failure path = empty = no row)
        async let ml = MoreLike.items(session: session, titleId: meta.id)
        full = await Catalog.fullMeta(session: session, type: meta.type, id: meta.id)
        if meta.type == "series", let v = full["videos"] as? [[String: Any]] {
            MetaCache.shared.put(meta.id, videos: v)
            // opening the show clears its "+N" on every device (iPhone parity)
            let key = episodes.filter { $0.airMs > 0 && !$0.unaired }.map { $0.season * 10000 + $0.episode }.max() ?? 0
            session.dismissNewEpsBadge(meta.id, latestKey: key)
        }
        if !session.canStream {
            providers = await TMDB.providers(imdb: meta.id, kind: meta.type == "series" ? "tv" : "movie") ?? TMDB.Providers()
        }
        moreLike = await ml
    }
}

/// Backdrop + the detail scrims (shared by Details and the Episode page).
struct TVPageShell: View {
    let backdrop: String?
    var body: some View {
        ZStack {
            TV.bg
            AsyncImage(url: URL(string: backdrop ?? "")) { img in img.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { Color.clear }
                .frame(width: 1920, height: 1080).clipped()
            LinearGradient(colors: [TV.argb(0xF70C0B14), TV.argb(0xD90C0B14), TV.argb(0x330C0B14), .clear],
                           startPoint: .leading, endPoint: .trailing)
            VStack { Spacer()
                LinearGradient(colors: [TV.bg, TV.argb(0xCC0C0B14), .clear], startPoint: .bottom, endPoint: .top)
                    .frame(height: TV.dp(260))
            }
        }
        .ignoresSafeArea()
    }
}

struct TVPersonChip: View {
    let text: String
    var size: CGFloat = 13.5
    var body: some View {
        Text(text).font(.system(size: TV.sp(size))).foregroundStyle(.white)
            .padding(.horizontal, TV.dp(13)).padding(.vertical, TV.dp(8))
            .background(TV.chip, in: RoundedRectangle(cornerRadius: TV.dp(16)))
    }
}

struct TVCastChip: View {
    let name: String
    @State private var person: TMDB.Person?
    @State private var open = false
    var body: some View {
        Button { Task { if let p = await TMDB.people(name).first { person = p; open = true } } } label: {
            TVPersonChip(text: name)
        }
        .buttonStyle(TVRingButton(radius: TV.dp(16)))
        .navigationDestination(isPresented: $open) { if let p = person { TVPerson(person: p) } }
    }
}

/// 54dp circle icon button (selBg #2C2649, r26) that reports its label when focused.
struct TVActionButton: View {
    let icon: String
    let label: String
    @Binding var current: String
    let action: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: TV.dp(22), weight: .semibold)).foregroundStyle(.white)
                .frame(width: TV.dp(54), height: TV.dp(54))
                .background(TV.chip, in: Circle())
        }
        .buttonStyle(TVRingButton(radius: TV.dp(27)))
        .focused($focused)
        .onChange(of: focused) { f in if f { current = label } else if current == label { current = "" } }
        .onChange(of: label) { l in if focused { current = l } }
    }
}

// Episode strip (buildTvEpisodeStrip ~5367): ONE continuous strip across all seasons. Season chips
// (accent = current, follow focus) jump to a season's first card; hover text shows the focused
// episode "S1 E3 · Name" + 3-line description; 2×104dp #4A4470 dividers between seasons; cards
// 206dp with a 202×114dp thumb (E03 badge, gold watched eye, hourglass when unaired, accent bar),
// "N. Name" 13.5sp medium, date 10.5sp. Focus scale 1.06/110ms. Initial focus: the cwlast episode,
// else the first unwatched. Select → episode page.
struct TVEpisodeStrip: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let episodes: [Episode]
    @Binding var focused: Episode?
    @Namespace private var ns
    @State private var jump: String?
    @State private var leftAt: String?      // the episode they were on when an episode page covered this one
    @Environment(\.resetFocus) private var resetFocus
    @State private var opened: String?      // where the strip opened: marking a season must not move it
    /// THE CURSOR STARTS ON THEIR EPISODE (AJ Dec 31): which card has the remote. Set once when the page
    /// opens on a show they are part-way through, and once more a moment later if the header took it first.
    @FocusState private var epFocus: String?

    private var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }
    private var startId: String {
        if let opened { return opened }
        if let ep = session.currentEpisode(meta.id, episodes) { return ep.id }
        return episodes.first { !session.isWatched($0.id) && !$0.unaired }?.id ?? episodes.first?.id ?? ""
    }

    var body: some View {
        let cur = focused ?? episodes.first { $0.id == startId }
        VStack(alignment: .leading, spacing: TV.dp(8)) {
            if seasons.count > 1 {
                // a long show's seasons run past the edge: the row scrolls, and opens on the season you're on
                ScrollViewReader { row in
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TV.dp(7)) {
                    ForEach(seasons, id: \.self) { s in
                        Button { jump = episodes.first { $0.season == s }?.id } label: {
                            Text("Season \(s)").font(.system(size: TV.sp(13), weight: cur?.season == s ? .bold : .regular))
                                .foregroundStyle(cur?.season == s ? .white : TV.dim)
                                .padding(.horizontal, TV.dp(12)).padding(.vertical, TV.dp(6))
                                .background(cur?.season == s ? TV.accent : TV.chip, in: RoundedRectangle(cornerRadius: TV.dp(14)))
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(14)))
                        .contextMenu { SeasonMarkButton(ids: Session.airedIds(episodes, season: s)) }
                        .id(s)
                    }
                }
                .padding(.horizontal, TV.dp(6)).padding(.vertical, TV.dp(6))
                }
                .onAppear { if let s = cur?.season { row.scrollTo(s, anchor: .center) } }
                .onChange(of: cur?.season) { s in if let s { withAnimation { row.scrollTo(s, anchor: .center) } } }
                }
                .focusSection()
            }
            if let e = cur {
                Text("S\(e.season) E\(e.episode) • \(e.name)").font(.system(size: TV.sp(14.5), weight: .bold))
                    .foregroundStyle(.white).lineLimit(1)
                // blur-unwatched also holds the write-up back (iPhone parity): no spoilers in text either
                Text((!session.isWatched(e.id) && session.pref("blurUnwatched", false)) ? " " : (e.overview ?? " "))
                    .font(.system(size: TV.sp(13.5))).foregroundStyle(TV.epHoverDesc)
                    .lineLimit(3).frame(width: TV.dp(560), alignment: .leading)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(Array(episodes.enumerated()), id: \.element.id) { i, ep in
                            if i > 0 && episodes[i - 1].season != ep.season {
                                Rectangle().fill(TV.rgb(0x4A4470)).frame(width: TV.dp(2), height: TV.dp(104))
                                    .padding(.leading, TV.dp(10)).padding(.top, TV.dp(6)).padding(.trailing, TV.dp(12))
                            }
                            TVEpisodeCard(meta: meta, ep: ep, episodes: episodes, cursor: $epFocus) { focused = ep }
                                .prefersDefaultFocus(ep.id == startId, in: ns)
                                .id(ep.id)
                        }
                    }
                    .padding(.vertical, TV.dp(10)).padding(.horizontal, TV.dp(6))
                }
                .focusScope(ns)
                .onChange(of: jump) { id in if let id { withAnimation { proxy.scrollTo(id, anchor: .leading) }; jump = nil } }
                .onAppear {
                    let now = session.currentEpisode(meta.id, episodes)?.id
                    if opened == nil {
                        opened = startId; proxy.scrollTo(startId, anchor: .leading)
                        // a show they're on (in progress, or next up): the cursor goes to that card. Never
                        // watched = it stays where the page starts today (Play / the header).
                        if let on = session.currentEpisode(meta.id, episodes)?.id, on == startId { startCursor(on) }
                    }
                    else if let now, now != leftAt {   // watched on meanwhile: the cursor goes to the one they're on now
                        opened = now; focused = episodes.first { $0.id == now }
                        proxy.scrollTo(now, anchor: .leading)
                        Task { @MainActor in try? await Task.sleep(for: .milliseconds(120)); resetFocus(in: ns) }
                    }
                }
                .onDisappear { leftAt = session.currentEpisode(meta.id, episodes)?.id }
            }
            .focusSection()
        }
    }
}

extension TVEpisodeStrip {
    /// Twice at most: once the strip is laid out, and once more if the header had taken the cursor first.
    /// A cursor already on another episode is theirs and is left alone. If neither takes, the cursor is
    /// simply where it was — the page as it opened before.
    fileprivate func startCursor(_ id: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            epFocus = id
            try? await Task.sleep(for: .milliseconds(250))
            if epFocus == nil { epFocus = id }
        }
    }
}

struct TVEpisodeCard: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let ep: Episode
    let episodes: [Episode]
    let cursor: FocusState<String?>.Binding     // the strip's: lets it put the remote on this card
    let onFocus: () -> Void
    @FocusState private var isFocused: Bool
    @State private var open = false
    @State private var start = false     // play the first stream on arrival
    @State private var zero = false      // …from 0:00 (Start from beginning)
    @State private var listOnly = false  // "Stream list": every stream, whatever the setting says
    /// "Play buttons" on (this profile): its page has Play / Resume; the menu offers the streams and a start from 0:00.
    private var plays: Bool { session.canStream && !ep.unaired && session.pref("playButtons", false) }

    private var watched: Bool { session.isWatched(ep.id) }
    private var progress: Double {
        if watched { return 1 }
        guard let s = (session.pstate()["positions"] as? [String: Any])?[ep.id] as? String else { return 0 }
        let p = s.split(separator: "|")
        guard p.count >= 2, let pos = Double(p[0]), let dur = Double(p[1]), dur > 0, pos > 1000 else { return 0 }
        return min(1, pos / dur)
    }

    var body: some View {
        let blur = !watched && session.pref("blurUnwatched", false)
        Button { if !ep.unaired { start = false; zero = false; listOnly = false; open = true } } label: {
            VStack(alignment: .leading, spacing: TV.dp(3)) {
                ZStack {
                    AsyncImage(url: URL(string: ep.thumb ?? "")) { img in img.resizable().aspectRatio(contentMode: .fill) }
                        placeholder: { TV.card }
                        .frame(width: TV.dp(202), height: TV.dp(114))
                        .blur(radius: blur ? 16 : 0)
                        .clipped()
                    VStack {
                        HStack(alignment: .top) {
                            if watched {
                                Image(systemName: "eye.fill").font(.system(size: TV.dp(12))).foregroundStyle(TV.gold)
                                    .frame(width: TV.dp(26), height: TV.dp(26)).background(TV.argb(0x99000000), in: Circle())
                            }
                            Spacer()
                            Text(String(format: "E%02d", ep.episode)).font(.system(size: TV.sp(12), weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, TV.dp(6)).padding(.vertical, TV.dp(1))
                                .background(TV.argb(0x99000000), in: RoundedRectangle(cornerRadius: TV.dp(6)))
                        }
                        Spacer()
                    }
                    .padding(TV.dp(5))
                    if ep.unaired {
                        Image(systemName: "hourglass").font(.system(size: TV.dp(16))).foregroundStyle(.white)
                            .frame(width: TV.dp(38), height: TV.dp(38)).background(TV.argb(0xB3000000), in: Circle())
                    }
                    if progress > 0 {
                        VStack { Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(TV.argb(0x66000000))
                                Rectangle().fill(TV.accent).frame(width: TV.dp(202) * progress)
                            }
                            .frame(height: TV.dp(4))
                        }
                    }
                }
                .frame(width: TV.dp(202), height: TV.dp(114))
                .background(TV.card)
                .clipShape(RoundedRectangle(cornerRadius: TV.dp(7)))
                Text("\(ep.episode). \(ep.name)").font(.system(size: TV.sp(13.5), weight: .medium))
                    .foregroundStyle(watched ? TV.dim : .white).lineLimit(1)
                Text(ep.airDate).font(.system(size: TV.sp(10.5))).foregroundStyle(ep.unaired ? TV.gold : TV.dim)
            }
            .frame(width: TV.dp(206), alignment: .leading)
            .opacity(ep.unaired ? 0.55 : 1)
        }
        .buttonStyle(TVScaleButton(scale: 1.06, duration: 0.11))
        .padding(.horizontal, TV.dp(5)).padding(.vertical, TV.dp(2))
        .focused($isFocused)
        .focused(cursor, equals: ep.id)
        .onChange(of: isFocused) { f in if f { onFocus() } }
        .contextMenu {
            if plays {
                Button("Stream list") { start = false; zero = false; listOnly = true; open = true }
                Button("Start from beginning") { start = true; zero = true; listOnly = false; open = true }
            }
            Button(watched ? "Mark as Unwatched" : "Mark as Watched") { session.toggleEpisodeWatched(ep.id) }
            Button("Clear Episode Progress") { session.clearEpisodeProgress(ep.id, title: meta.id) }
        }
        .navigationDestination(isPresented: $open) {
            TVEpisodePage(meta: meta, ep: ep, episodes: episodes, autoplay: start, fromZero: zero, forceList: listOnly)
        }
    }
}

/// Episode page (showEpisodeDetailTv ~5613): same shell; facts "year  ·  S01E03  ·  released  ·
/// name", description, "Resume from N%" (>60s), then the stream strip.
struct TVEpisodePage: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let episodes: [Episode]
    let autoplay: Bool
    let fromZero: Bool                  // that start is from 0:00 (Start from beginning)
    let forceList: Bool                 // "Stream list" was picked: every stream, whatever the setting says
    @State private var ep: Episode      // follows the player: leaving it after Next lands on that episode
    @State private var moved = false    // …and doesn't start by itself then
    init(meta: Meta, ep: Episode, episodes: [Episode], autoplay: Bool = false, fromZero: Bool = false, forceList: Bool = false) {
        self.meta = meta; self.episodes = episodes; self.autoplay = autoplay
        self.fromZero = fromZero; self.forceList = forceList; _ep = State(initialValue: ep)
    }
    /// Settings → Play buttons (this profile): Play / Resume stand in the row of buttons — and when "Stream list"
    /// is picked the strip takes their place, nothing else on the page moving. With the setting off the header
    /// has Mark watched alone and the stream strip runs under it.
    private var buttonsPage: Bool { session.canStream && session.pref("playButtons", false) }

    // The website's episode page at TV size: the episode's picture on the right (never in focus), its
    // name large on the left, one row of buttons. The cursor starts on Play, or on the first stream.
    var body: some View {
        let buttons = buttonsPage
        ZStack(alignment: .topLeading) {
            // the SHOW's wide picture (its own, else the one kept under its id): the episode's own is the card
            TVPageShell(backdrop: SmallArt.wide(meta) ?? meta.poster)
            VStack(alignment: .leading, spacing: TV.dp(6)) {
                HStack(alignment: .top, spacing: TV.dp(30)) {
                    VStack(alignment: .leading, spacing: TV.dp(6)) {
                        if let logo = meta.logo, let u = URL(string: logo) {
                            AsyncImage(url: u) { img in img.resizable().aspectRatio(contentMode: .fit) }
                                placeholder: { Text(meta.name).font(.system(size: TV.sp(16), weight: .bold)).foregroundStyle(.white) }
                                .frame(maxWidth: TV.dp(220), maxHeight: TV.dp(44), alignment: .leading)
                        } else {
                            Text(meta.name).font(.system(size: TV.sp(16), weight: .bold)).foregroundStyle(TV.detailDesc).lineLimit(1)
                        }
                        Text(ep.name).font(.system(size: TV.sp(30), weight: .bold)).foregroundStyle(.white).lineLimit(2)
                        Text([meta.releaseInfo.map { String($0.prefix(4)) }, "S\(ep.season) E\(ep.episode)", ep.dayText]
                                .compactMap { $0 }.joined(separator: "  ·  "))
                            .font(.system(size: TV.sp(13.5))).foregroundStyle(.white)
                        if let d = ep.overview, !d.isEmpty {
                            Text(d).font(.system(size: TV.sp(15.5))).foregroundStyle(TV.detailDesc).lineSpacing(TV.dp(3))
                                .lineLimit(5)
                                .frame(width: TV.dp(520), alignment: .leading).padding(.top, TV.dp(4))
                        }
                        // ONE LAYOUT (AJ Dec 31): the setting off is the setting on with "Stream list"
                        // picked — Mark watched, then the streams, the same size in the same place
                        if session.canStream {
                            streams(extra: AnyView(WatchedPill(id: ep.id)), first: !buttons || forceList).padding(.top, TV.dp(14))
                        } else {
                            WatchedPill(id: ep.id).padding(.top, TV.dp(14)).focusSection()
                        }
                    }
                    Spacer(minLength: 0)
                    // the same size and place whichever way this profile plays (AJ Dec 31), sized so the
                    // stream strip fits under the header too
                    EpisodeStillCard(ep: ep, width: TV.dp(280), corner: TV.dp(12), back: TV.card)
                        .id(ep.id)
                }
            }
            .padding(.leading, TV.dp(30)).padding(.top, TV.dp(48)).padding(.trailing, TV.dp(40))
        }
        .ignoresSafeArea()
    }
    private func streams(extra: AnyView?, first: Bool) -> some View {
        StreamList(meta: meta, season: ep.season, episode: ep.episode, episodes: episodes, autoplay: autoplay && !moved,
                   fromZero: fromZero, forceList: forceList, onLeft: { s, e in
            if let now = episodes.first(where: { $0.season == s && $0.episode == e }) { moved = true; ep = now }
        }, rowExtra: extra, focusFirst: first)
            .id(ep.id)
    }
}
#endif
