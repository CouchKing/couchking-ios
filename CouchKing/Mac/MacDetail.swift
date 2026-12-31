#if os(macOS)
import SwiftUI

// Desktop details page (app.js detail() ~1122, style.css 101-150): a 380px backdrop at 35%
// opacity that fades out downward, "‹ Back", a 210×315 poster beside a 2rem title + meta line
// "year · runtime · ⭐ rating · genres", description, ALL-ghost buttons, cast chips, then
// streams inline immediately (movies) or the Episodes list (series → separate episode page).
struct MacDetail: View {
    @EnvironmentObject var session: Session
    @Environment(\.openURL) private var openURL
    let meta: Meta
    var land = true                 // every way in opens at the episode they're on (AJ Dec 29)
    @State private var landed = false   // once: coming back leaves the page where it was
    // OPENS ALREADY THERE (AJ Dec 31): a show's page stays unseen until its list is at the episode they're
    // on, so it never shows the top and then jumps. 0.9s at most; after that it is shown as it is, and a
    // list that arrives later moves it once, unless they have scrolled by then.
    @State private var placed = false
    @State private var landTo: String?
    @State private var userMoved = false
    @State private var y0: CGFloat?
    private var unseen: Bool { meta.type == "series" && land && !placed }
    @State private var leftAt: String?     // the episode they were on when an episode page covered this one
    @State private var away = false
    @State private var playing: Episode?       // ▶ on a show's page: the episode it starts
    @State private var showPlaying = false
    @State private var playZero = false        // …from 0:00 (Start from beginning)
    @State private var playList = false        // …or its stream list (right-clicked the button)
    var autoplay = false            // hero Resume on a movie: play the top stream on arrival
    @State private var full: [String: Any] = [:]
    @State private var providers: TMDB.Providers?
    @State private var trailer: TrailerId?
    @State private var person: TMDB.Person?
    @State private var showPerson = false
    @State private var season = 1
    @State private var moreLike: [Meta] = []
    @State private var showReport = false

    private var rich: Meta { Meta(full, type: meta.type) ?? meta }
    @State private var episodes: [Episode] = []     // parsed once in load(), not per row per repaint
    @State private var seasonSet = false            // the season is picked for them once; after that it is theirs
    /// What an episode's page is handed: this title with the wide picture and logo its full page knows.
    /// (It used to get the bare poster-row entry, which has neither: the episode's own picture then stood
    /// in as the page background, the same picture as the card on it. AJ Dec 31.)
    private var pageMeta: Meta {
        var m = meta
        if m.background == nil { m.background = rich.background }
        if m.logo == nil { m.logo = rich.logo }
        if m.releaseInfo == nil { m.releaseInfo = rich.releaseInfo }
        return m
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            ZStack(alignment: .top) {
                // ONE picture, faded in: the wide one this title has (known from its id the moment the page
                // opens). It used to open on the poster and swap to the wide picture when the page's details
                // arrived: up, gone, up again — the blink (AJ Dec 31).
                DeskBackdrop(urls: FadeArt.show(meta, also: rich.background).filter { $0 != meta.poster }, height: 380, opacity: 0.35)
                VStack(alignment: .leading, spacing: 0) {
                    DeskBack()
                    head.padding(.vertical, 16)
                    if meta.type == "movie" && session.canStream {
                        // Play buttons on: the list brings its own heading when it is asked for
                        if !session.pref("playButtons", false) { DeskRowLabel(text: "Streams") }
                        StreamList(meta: meta, autoplay: autoplay)
                    }
                    if meta.type == "series" { episodeList }
                    if !moreLike.isEmpty && !session.kidMode {   // Kids: no doors out to un-rated titles
                        DeskRowLabel(text: "More Like This")
                        DeskStrip { ForEach(moreLike) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) } }
                    }
                }
                .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
                .opacity(unseen ? 0 : 1)
                .animation(.easeOut(duration: 0.16), value: unseen)   // comes up in one soft step, already in place
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: CKScrollY.self, value: g.frame(in: .named("ckDetail")).minY)
            })
        }
        .coordinateSpace(name: "ckDetail")
        .onPreferenceChange(CKScrollY.self) { y in
            if y0 == nil { y0 = y }
            // on screen and not yet put anywhere: a move is theirs
            if placed, landTo == nil, let y0, abs(y - y0) > 24 { userMoved = true }
        }
        .onChange(of: landTo) { id in if let id { place(id, proxy) } }
        .task { try? await Task.sleep(for: .milliseconds(900)); placed = true }
        .background(Desk.bg)
        .navigationBarBackButtonHidden(true)
        .onDisappear { away = true; leftAt = session.currentEpisode(meta.id, episodes)?.id }
        .onAppear {
            guard away else { return }
            away = false
            // watched on meanwhile: the list opens at the episode they're on now
            if let ep = session.currentEpisode(meta.id, episodes), ep.id != leftAt { season = ep.season; reveal(ep.id, proxy) }
        }
        .task { await load() }
        }
        .navigationDestination(isPresented: $showPlaying) {
            if let ep = playing {
                MacEpisodePage(meta: pageMeta, ep: ep, episodes: episodes, autoplay: !playList, fromZero: playZero, forceList: playList)
            }
        }
        .sheet(item: $trailer) { t in TrailerView(ytId: t.id).frame(minWidth: 900, minHeight: 540) }
        .navigationDestination(isPresented: $showPerson) {
            if let p = person { MacPerson(person: p) }
        }
        .overlay {
            if showReport {
                ReportProblemCard(ctx: "Detail — \(meta.name)", dismiss: { showReport = false })
                    .environmentObject(session)
            }
        }
    }

    /// The first landing: put the list at their episode while the page is still unseen, then show it.
    private func place(_ id: String, _ proxy: ScrollViewProxy) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            if !userMoved { proxy.scrollTo(id, anchor: .center) }
            if !placed {   // still unseen: once more after the layout has settled, then show it
                try? await Task.sleep(for: .milliseconds(70))
                proxy.scrollTo(id, anchor: .center)
            }
            placed = true
        }
    }
    private func reveal(_ id: String, _ proxy: ScrollViewProxy) {
        Task { @MainActor in for ms in [80, 450] { try? await Task.sleep(for: .milliseconds(ms)); proxy.scrollTo(id, anchor: .center) } }
    }

    // MARK: head (.d-head)
    private var head: some View {
        HStack(alignment: .top, spacing: 24) {
            AsyncImage(url: URL(string: meta.poster ?? "")) { img in
                img.resizable().aspectRatio(contentMode: .fill)
            } placeholder: { Desk.card }
            .frame(width: 210, height: 315)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.67), radius: 15, y: 8)
            .overlay(alignment: .topLeading) { if session.eyeOn(meta.id) { CKWatchedEye(size: 30).padding(9) } }
            .overlay(alignment: .topTrailing) { if session.inLibrary(meta.id) { DeskListCheck().padding(9) } }
            VStack(alignment: .leading, spacing: 0) {
                Text(meta.name).font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.53), radius: 5, y: 2)
                    .padding(.bottom, 6.4)
                Text(metaLine).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.muted)
                    .padding(.bottom, 11.2)
                Text(rich.description ?? "").font(.system(size: 16)).foregroundStyle(Desk.text2)
                    .lineSpacing(8.8).fixedSize(horizontal: false, vertical: true)   // the whole text, not one line and "…"
                    .frame(maxWidth: 660, alignment: .leading)
                genreChips
                playButton
                buttons.padding(.top, 16)
                castRow.padding(.vertical, 8)
                if !session.canStream { whereToWatch }
            }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if let y = rich.dateOrYear { parts.append(y) }
        if let r = rich.runtime, !r.isEmpty { parts.append(r) }
        parts.append("★ " + (rich.imdbRating ?? "—"))
        return parts.joined(separator: " · ")
    }

    /// `.d-btns` — all ghost: Trailer · + My List · Mark watched · Download (movies) · Like · Not for me ·
    /// Report. They wrap onto a second line in a narrow window instead of being cut off.
    /// Settings → Play buttons, a show: ▶ the episode it goes on with (a movie's buttons come with its streams).
    @ViewBuilder private var playButton: some View {
        if meta.type == "series", session.canStream, session.pref("playButtons", false),
           let ep = session.playEpisode(meta.id, episodes), ep.airMs > 0 {   // known to be out: a real air date
            let at = session.resumeAt(ep.id)
            PlayButtons(at: at, ep: ep,
                        play: { openEpisode(ep) }, fromStart: { openEpisode(ep, zero: true) },
                        list: { openEpisode(ep, list: true) })
                .padding(.top, 16)
        }
    }
    private func openEpisode(_ ep: Episode, zero: Bool = false, list: Bool = false) {
        playing = ep; playZero = zero; playList = list; showPlaying = true
    }
    private var buttons: some View {
        FlowRow(spacing: 9.6) {
            if let yt = ytId, !session.kidMode { Button { trailer = TrailerId(id: yt) } label: { Label("Trailer", systemImage: "film") } }
            Button(session.inLibrary(meta.id) ? "✓ In My List" : "+ My List") { session.toggleLibrary(meta) }
            Button(session.eyeOn(meta.id) ? "Watched" : "Mark watched") { session.toggleWatched(meta) }
            // ⬇ Download (Dec 8, AJ "can we do mac too"): movies only — the same resolved stream the
            // play path would use, saved onto the Mac for offline play. Series download per episode.
            if meta.type == "movie" && session.canStream { DownloadButton(meta: meta) }
            Button { session.setRating(meta.id, 1) } label: {
                if session.rating(meta.id) == 1 { Label("Liked", systemImage: "hand.thumbsup.fill") }
                else { Image(systemName: "hand.thumbsup").accessibilityLabel("Like") }
            }
            .help("Like")
            Button { session.setRating(meta.id, -1) } label: {
                if session.rating(meta.id) == -1 { Label("Not for me", systemImage: "hand.thumbsdown.fill") }
                else { Image(systemName: "hand.thumbsdown").accessibilityLabel("Not for me") }
            }
            .help("Not for me")
            Button("Report") { showReport = true }
        }
        .buttonStyle(DeskButton(kind: .ghost))
    }

    /// Genres open Discover on that genre (iPhone, Android).
    @ViewBuilder private var genreChips: some View {
        let genres = Array(rich.genres.prefix(4))
        if !genres.isEmpty {
            FlowRow(spacing: 7.2) {
                ForEach(genres, id: \.self) { g in
                    let chip = Text(g).font(.system(size: 12.5, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 9.6).padding(.vertical, 3)
                        .background(Desk.accent.opacity(0.25), in: Capsule())
                        .overlay(Capsule().stroke(Desk.accent.opacity(0.6), lineWidth: 1))
                    if session.kidMode { chip } else {
                        NavigationLink {
                            MacDiscover(type: meta.type == "series" ? "series" : "movie", genre: g)
                        } label: { chip }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    /// `#d-cast` — up to 10 name chips (#2a2545, hover #3a3560) → person page.
    @ViewBuilder private var castRow: some View {
        let cast = Array((full["cast"] as? [String] ?? []).prefix(10))
        if !cast.isEmpty && !session.kidMode {   // Kids: a person page lists everything they were in
            FlowRow(spacing: 7.2) {
                ForEach(cast, id: \.self) { name in
                    Hovering { hover in
                        Button {
                            Task { if let p = await TMDB.people(name).first { person = p; showPerson = true } }
                        } label: {
                            Text(name).font(.system(size: 12.5, weight: .bold)).foregroundStyle(Desk.muted)
                                .padding(.horizontal, 9.6).padding(.vertical, 1.9)
                                .background(hover ? Desk.chipHover : Desk.chip, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// `#d-wtw` — accounts without a service: Stream / Rent / Buy provider chips "Name ↗".
    @ViewBuilder private var whereToWatch: some View {
        if let p = providers, !p.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                wtwKind("Where to watch")
                ForEach([("Stream", p.stream), ("Rent", p.rent), ("Buy", p.buy.filter { !p.rent.contains($0) })], id: \.0) { kind, names in
                    if !names.isEmpty {
                        wtwKind(kind)
                        FlowRow(spacing: 8) {
                            ForEach(names.prefix(6), id: \.self) { n in
                                Button { if let l = p.link, let u = URL(string: l) { openURL(u) } } label: {
                                    Text(n + " ↗").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                                        .padding(.horizontal, 12.8).padding(.vertical, 8)
                                        .background(Desk.card, in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }
    private func wtwKind(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 13.6, weight: .heavy)).tracking(0.7).foregroundStyle(Desk.muted)
    }

    // MARK: episodes (.season-row + .ep rows)
    @ViewBuilder private var episodeList: some View {
        let seasons = Array(Set(episodes.map(\.season))).filter { $0 > 0 }.sorted()
        HStack(spacing: 12.8) {
            Text("Episodes").font(.system(size: 17.6, weight: .heavy)).foregroundStyle(.white)
            if seasons.count > 1 {
                Picker("", selection: $season) {
                    ForEach(seasons, id: \.self) { Text("Season \($0)").tag($0) }
                }
                .labelsHidden().frame(width: 140)
            }
            if !episodes.isEmpty {
                SeasonMarkButton(ids: Session.airedIds(episodes, season: season))
                    .buttonStyle(DeskButton(kind: .ghost, small: true))
            }
        }
        .padding(.top, 19.2).padding(.bottom, 11.2)
        let now = session.currentEpisode(meta.id, episodes)?.id
        ForEach(episodes.filter { $0.season == season }.sorted { $0.episode < $1.episode }) { ep in
            MacEpisodeRow(meta: pageMeta, ep: ep, episodes: episodes)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Desk.accent, lineWidth: ep.id == now ? 2 : 0).padding(.bottom, 8))
        }
    }

    private var ytId: String? {
        if let t = (full["trailers"] as? [[String: Any]])?.first?["source"] as? String { return t }
        return (full["trailerStreams"] as? [[String: Any]])?.first?["ytId"] as? String
    }

    private func load() async {
        async let ml = MoreLike.items(session: session, titleId: meta.id)
        // a show they have never started has no episode to open at: nothing to wait for, the page is up at once
        if meta.type == "series", !placed {
            let ps = session.pstate(), mine = meta.id + ":"
            let started = (ps["cwlast"] as? [String: Any])?[meta.id] != nil
                || (ps["watchedIds"] as? [String] ?? []).contains { $0.hasPrefix(mine) }
            if !started { placed = true }
        }
        // opened before in this run of the app: the whole page at once from what was kept, and the fresh
        // copy takes its place when it lands (the list used to wait for the network every time)
        if full.isEmpty, let kept = MetaCache.shared.page(meta.id) { take(kept) }
        let fresh = await Catalog.fullMeta(session: session, type: meta.type, id: meta.id)
        if !fresh.isEmpty {
            MetaCache.shared.putPage(meta.id, fresh)
            take(fresh)
        } else if full.isEmpty { placed = true }      // nothing to wait for: the page as it is
        if !session.canStream {
            providers = await TMDB.providers(imdb: meta.id, kind: meta.type == "series" ? "tv" : "movie")
        }
        moreLike = await ml
    }

    /// Put a copy of the title's page on screen: the kept one first, then the fresh one over it.
    private func take(_ m: [String: Any]) {
        full = m
        episodes = (m["videos"] as? [[String: Any]] ?? []).compactMap(Episode.init)
        guard meta.type == "series", let v = m["videos"] as? [[String: Any]] else {
            if meta.type == "series" { placed = true }
            return
        }
        MetaCache.shared.put(meta.id, videos: v)
        // open on the season of the resume pointer (cwlast) — once: coming back from an episode, or the
        // fresh copy landing, leaves the season they picked alone
        if !seasonSet, !episodes.isEmpty {
            seasonSet = true
            if let ep = session.currentEpisode(meta.id, episodes) { season = ep.season }
            else if let f = episodes.map(\.season).filter({ $0 > 0 }).min() { season = f }
        }
        // …and at that episode, before the page is seen
        if land, !landed {
            landed = true
            if let ep = session.currentEpisode(meta.id, episodes) { landTo = ep.id } else { placed = true }
        }
        // opening the show clears its "+N" on every device (iPhone parity)
        let key = episodes.filter { $0.season > 0 && $0.airMs > 0 && !$0.unaired }
            .map { $0.season * 10000 + $0.episode }.max() ?? 0
        session.dismissNewEpsBadge(meta.id, latestKey: key)
    }
}

/// `.ep` — card row: 150×84 thumb (blur when unwatched + pref, green ✓ when seen, PURPLE progress),
/// "N. Name", date (· not aired), 2-line description, 👁/✓ toggle. Click → episode page.
struct MacEpisodeRow: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let ep: Episode
    let episodes: [Episode]
    @State private var open = false
    @State private var start = false     // play the first stream on arrival
    @State private var zero = false      // …from 0:00 (Start from beginning)
    @State private var listOnly = false  // "Stream list": every stream, whatever the setting says
    /// "Play buttons" on (this profile): its page has Play / Resume; the menu offers the streams and a start from 0:00.
    private var plays: Bool { session.canStream && !ep.unaired && session.pref("playButtons", false) }

    private var watched: Bool { session.isWatched(ep.id) }
    private var progress: Double {
        guard let s = (session.pstate()["positions"] as? [String: Any])?[ep.id] as? String else { return 0 }
        let p = s.split(separator: "|")
        guard p.count >= 2, let pos = Double(p[0]), let dur = Double(p[1]), dur > 0 else { return 0 }
        return min(1, pos / dur)
    }

    var body: some View {
        let blur = !watched && session.pref("blurUnwatched", false)
        Hovering { hover in
            HStack(spacing: 16) {
                ZStack {
                    AsyncImage(url: URL(string: ep.thumb ?? "")) { img in
                        img.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: { Color.black }
                    .frame(width: 150, height: 84)
                    .blur(radius: blur ? 13 : 0).saturation(blur ? 0.85 : 1)
                    .clipped()
                    if watched {
                        VStack { HStack { Spacer()
                            CKWatchedEye()
                        }; Spacer() }.padding(4.8)
                    }
                    if watched || progress > 0.01 {   // watched = the full bar (iPhone parity)
                        VStack { Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.6))
                                Rectangle().fill(Desk.accent).frame(width: 150 * (watched ? 1 : progress))
                            }.frame(height: 4)
                        }
                    }
                }
                .frame(width: 150, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(ep.episode). \(ep.name)").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .padding(.bottom, 2.4)
                    Text((ep.dayText ?? "") + (ep.unaired ? " · not aired" : ""))
                        .font(.system(size: 13.6)).foregroundStyle(Desk.muted)
                    if !blur, let d = ep.overview, !d.isEmpty {
                        Text(d).font(.system(size: 13.3)).foregroundStyle(Desk.epDesc).lineLimit(2).padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Hovering { eyeHover in
                    Button { session.toggleEpisodeWatched(ep.id) } label: {
                        Image(systemName: watched ? "eye.fill" : "eye").font(.system(size: 15)).foregroundStyle(watched ? Desk.gold : .white)
                            .padding(.horizontal, 11.2).padding(.vertical, 8)
                            .background(eyeHover ? Desk.accent : Desk.card2, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
                // ⬇ per-episode offline download (Dec 8 Mac parity) — only for aired episodes
                if session.canStream && !ep.unaired {
                    DownloadButton(meta: meta, season: ep.season, episode: ep.episode, epName: ep.name)
                }
            }
            .padding(.horizontal, 13.6).padding(.vertical, 10.4)
            .background(hover && !ep.unaired ? Desk.card2 : Desk.card, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { if !ep.unaired { start = false; zero = false; listOnly = false; open = true } }
            .ckMenu {
                if plays {
                    Button("Stream list") { start = false; zero = false; listOnly = true; open = true }
                    Button("Start from beginning") { start = true; zero = true; listOnly = false; open = true }
                }
                if !ep.unaired { Button(watched ? "Mark as Unwatched" : "Mark as Watched") { session.toggleEpisodeWatched(ep.id) } }
                Button("Clear Episode Progress") { session.clearEpisodeProgress(ep.id, title: meta.id) }
            }
        }
        .opacity(ep.unaired ? 0.45 : 1)
        .padding(.bottom, 8)
        .navigationDestination(isPresented: $open) {
            MacEpisodePage(meta: meta, ep: ep, episodes: episodes, autoplay: start, fromZero: zero, forceList: listOnly)
        }
    }
}

/// Episode page (app.js episodePage() ~1334): backdrop, ‹ Back, logo (or name), facts
/// "year  ·  S01E02  ·  date  ·  name", "Resume from N%", description, Mark watched, Streams.
struct MacEpisodePage: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let episodes: [Episode]
    let autoplay: Bool
    let fromZero: Bool                  // that start is from 0:00 (Start from beginning)
    let forceList: Bool                 // "Stream list" was picked: every stream, whatever the setting says
    let onClosed: (() -> Void)?
    @State private var ep: Episode      // follows the player: leaving it after Next lands on that episode
    @State private var moved = false    // …and doesn't start by itself then
    init(meta: Meta, ep: Episode, episodes: [Episode], autoplay: Bool = false, fromZero: Bool = false,
         forceList: Bool = false, onClosed: (() -> Void)? = nil) {
        self.meta = meta; self.episodes = episodes; self.autoplay = autoplay; self.fromZero = fromZero
        self.forceList = forceList; self.onClosed = onClosed; _ep = State(initialValue: ep)
    }

    /// Settings → Play buttons (this profile): Play / Resume stand in the row of buttons — and when "Stream list"
    /// is picked the list takes their place, nothing else on the page moving. With the setting off the same
    /// header has Mark watched alone and the list runs under it.
    private var buttonsPage: Bool { session.canStream && session.pref("playButtons", false) }

    // The website's episode page: the episode's picture on the right, its name large on the left,
    // one row of buttons; the stream list, when that is what this profile uses, under the whole header.
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                ZStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        DeskBack()
                        HStack(alignment: .top, spacing: 40) {
                            VStack(alignment: .leading, spacing: 0) {
                                headText
                                // ONE LAYOUT (AJ Dec 31): the setting off is the setting on with "Stream list"
                                // picked — Mark watched, then the streams, the same size in the same place
                                if session.canStream { streams(extra: AnyView(watchedPill)).padding(.top, 22) }
                                else { watchedPill.padding(.top, 22) }
                            }
                            .frame(maxWidth: 760, alignment: .leading)
                            Spacer(minLength: 0)
                            // the same size and place whichever way this profile plays (AJ Dec 31): only what
                            // is under the header differs
                            EpisodeStillCard(ep: ep, width: min(440, max(280, geo.size.width * 0.34)), back: Desk.card)
                                .id(ep.id)
                        }
                        .padding(.top, geo.size.height * 0.11)   // a little down from the top
                    }
                    .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
                }
            }
            // the show's picture behind the whole page (the TV apps' look), dimmed so the words stay readable:
            // darkest on the left where they are, and into the page colour at the bottom
            .background {
                ZStack {
                    Desk.bg
                    // the SHOW's wide picture (its own, else the one kept under its id), faded in. Never the
                    // episode's: that one is the card on the page
                    FadeArt(urls: FadeArt.show(meta))
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .opacity(0.5)
                    LinearGradient(colors: [Desk.bg.opacity(0.92), Desk.bg.opacity(0.72), Desk.bg.opacity(0.35)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [Desk.bg.opacity(0), Desk.bg.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
        .background(Desk.bg)
        .navigationBarBackButtonHidden(true)
    }

    private func streams(extra: AnyView?) -> some View {
        StreamList(meta: meta, season: ep.season, episode: ep.episode, episodes: episodes, autoplay: autoplay && !moved,
                   fromZero: fromZero, forceList: forceList,
                   onLeft: { s, e in
                       if let now = episodes.first(where: { $0.season == s && $0.episode == e }) { moved = true; ep = now }
                   }, onClosed: onClosed, rowExtra: extra, heading: true)
            .id(ep.id)
    }

    /// Logo (or the show's name), the episode's name, the facts, the description.
    private var headText: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let logo = meta.logo, let u = URL(string: logo) {
                AsyncImage(url: u) { img in img.resizable().aspectRatio(contentMode: .fit) }
                    placeholder: { Text(meta.name).font(.system(size: 32, weight: .bold)) }
                    .frame(maxWidth: 380, maxHeight: 72, alignment: .leading)
            } else {
                Text(meta.name).font(.system(size: 22, weight: .bold)).foregroundStyle(Desk.text2)
            }
            Text(ep.name).font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.53), radius: 5, y: 2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            Text(facts).font(.system(size: 14.7, weight: .bold)).foregroundStyle(Desk.muted)
                .padding(.top, 6)
            if let d = ep.overview, !d.isEmpty {
                Text(d).font(.system(size: 18.5)).foregroundStyle(Desk.text2).lineSpacing(9.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 700, alignment: .leading).padding(.top, 14)
            }
        }
    }

    /// Mark watched, the same height as the Play buttons beside it.
    private var watchedPill: some View {
        let seen = session.isWatched(ep.id)
        return Button { session.toggleEpisodeWatched(ep.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: seen ? "eye.fill" : "eye").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(seen ? Desk.gold : .white)
                Text(seen ? "Watched" : "Mark watched").font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 20)
        }
        .buttonStyle(PlayPill(primary: false))
    }

    private var facts: String {
        var parts: [String] = []
        if let y = meta.releaseInfo { parts.append(String(y.prefix(4))) }
        parts.append("S\(ep.season) E\(ep.episode)")
        if let d = ep.dayText { parts.append(d) }
        return parts.joined(separator: "  ·  ")
    }
}

/// Person page: ‹ Back, 88px circle photo + name + role, then Shows / Movies strips (14 each).
struct MacPerson: View {
    let person: TMDB.Person
    @State private var credits: [Meta] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DeskBack()
                HStack(spacing: 17.6) {
                    AsyncImage(url: URL(string: person.profile ?? "")) { img in
                        img.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: { Desk.card.overlay(Image(systemName: "person.fill").font(.system(size: 32)).foregroundStyle(Desk.muted)) }
                    .frame(width: 88, height: 88).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(person.name).font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
                        Text(person.known.isEmpty ? "Actor" : person.known).foregroundStyle(Desk.muted)
                    }
                }
                .padding(.vertical, 16)
                ForEach([("Shows", "series"), ("Movies", "movie")], id: \.0) { label, type in
                    let list = Array(credits.filter { $0.type == type }.prefix(14))
                    if !list.isEmpty {
                        DeskRowLabel(text: label)
                        DeskStrip { ForEach(list) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) } }
                    }
                }
            }
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
        }
        .background(Desk.bg)
        .navigationBarBackButtonHidden(true)
        .task { credits = await TMDB.filmography(person.id) }
    }
}

/// `#detail-backdrop`: absolute top band, cover at center 25%, faded opacity, masked to
/// transparent toward the bottom.
struct DeskBackdrop: View {
    let urls: [String]      // tried in order; the first that loads stays (FadeArt)
    let height: CGFloat
    let opacity: Double
    var body: some View {
        FadeArt(urls: urls)
        .frame(maxWidth: .infinity).frame(height: height).clipped()
        .opacity(opacity)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

/// Wrapping row (chip lists) — macOS 13 Layout.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x)
        }
        return CGSize(width: min(maxW, widest), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
#endif
