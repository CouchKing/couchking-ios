import SwiftUI

// Series episodes — Android parity: season picker, episode rows with thumbnails
// (blurred when unwatched + pref on), unaired 📅 badge, per-episode progress bars,
// current-episode highlight, per-episode watched eyes, tap thumb = stream sheet,
// tap title = episode detail page.
struct Episode: Identifiable, Hashable {
    let id: String        // "tt123:1:2"
    let season: Int, episode: Int
    let name: String, thumb: String?, released: String?, overview: String?
    let airMs: Int
    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String else { return nil }
        self.id = id
        season = o["season"] as? Int ?? Int(o["season"] as? String ?? "") ?? 0
        episode = o["episode"] as? Int ?? o["number"] as? Int ?? Int(o["episode"] as? String ?? "") ?? 0
        name = o["name"] as? String ?? o["title"] as? String ?? "Episode"
        thumb = o["thumbnail"] as? String
        released = o["released"] as? String
        overview = o["overview"] as? String ?? o["description"] as? String
        airMs = Session.airMs(o["released"] as? String)
    }
    /// A 2099 release date is the lists' stand-in for "no date yet": not aired, never shown.
    var noDate: Bool { released?.hasPrefix("2099") ?? false }
    /// "2024-05-01", "No date yet", or nil when the list has no date at all.
    var dayText: String? { noDate ? "No date yet" : released.map { String($0.prefix(10)) } }
    var unaired: Bool { noDate || airMs > Int(Date().timeIntervalSince1970 * 1000) }
    var airDate: String {
        guard airMs > 0 else { return dayText ?? "" }
        return Self.dayF.string(from: Date(timeIntervalSince1970: Double(airMs) / 1000))
    }
    private static let dayF: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; return f }()
    func hash(into h: inout Hasher) { h.combine(id) }
    static func == (a: Episode, b: Episode) -> Bool { a.id == b.id }
}

/// Where a page's content is inside its scroll view (its top edge), to tell when someone has scrolled.
struct CKScrollY: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct EpisodesView: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let land: Bool                   // opened from Continue Watching ("Title page"): scroll to their episode
    let scrollTo: (String) -> Void
    let steer: () -> Bool            // false = they have scrolled the page themselves: leave it alone
    let onPlaced: () -> Void         // the list is where it opens (or there is nowhere to put it): the page may be shown
    private let all: [Episode]       // parsed once per list, not on every use
    @State private var season = 1
    @State private var pick: Episode?       // "Start from beginning" in an episode's hold menu: plays from 0:00
    @State private var detail: Episode?
    @State private var listFor: Episode?    // "Stream list": the episode's page with every stream
    @State private var landed = false
    @State private var landedFor = ""   // coming back to this page runs the task again: same list, same episode = leave it where it was
    init(meta: Meta, videos: [[String: Any]], land: Bool = false, scrollTo: @escaping (String) -> Void = { _ in },
         steer: @escaping () -> Bool = { true }, onPlaced: @escaping () -> Void = {}) {
        self.meta = meta; self.land = land; self.scrollTo = scrollTo; self.steer = steer; self.onPlaced = onPlaced
        all = videos.compactMap(Episode.init)
    }

    /// Select the season of the episode the user is on (cwlast), else the first — once, as soon
    /// as episodes exist. Manual season taps set `landed` so this never yanks them back.
    private func landOnCurrentSeason() {
        guard !landed, !all.isEmpty else { return }
        if let ep = session.currentEpisode(meta.id, all), seasons.contains(ep.season) {
            season = ep.season; landed = true
            if land { place(ep.id) } else { onPlaced() }
            return
        }
        defer { onPlaced() }   // nowhere to scroll to: the page is shown as it is
        // parse the season straight out of the cwlast pointer ("tt…:S:E") — id-string
        // equality broke whenever the pointer and the episode list disagreed on the id
        // prefix, which is why Details kept opening on Season 1 (AJ ×3)
        let p = currentId.split(separator: ":")
        if p.count >= 3, let cs = Int(p[p.count - 2]), seasons.contains(cs) {
            season = cs; landed = true; return
        }
        if let c = all.first(where: { $0.id == currentId }) { season = c.season; landed = true; return }
        if let f = seasons.first { season = f; landed = true }
        // phone home WHY it missed (once) — /tvapp/diag lands in Telegram with the raw ids
        if !currentId.isEmpty {
            let text = "landS1 meta=\(meta.id) cwlast=\(currentId) firstEp=\(all.first?.id ?? "-")"
            Task { _ = try? await API.postJSON("/tvapp/diag",
                body: ["email": session.email, "token": session.token, "text": text]) }
        }
    }

    /// The first landing (AJ Dec 31): the page is still unseen, so the list is put at their episode and
    /// only then shown — no top-then-jump. Twice: the page is still laying itself out the first time.
    /// Shown already (it took too long): moved once, unless they have scrolled.
    private func place(_ id: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            if steer() { scrollTo(id) }
            try? await Task.sleep(for: .milliseconds(130))
            if steer() { scrollTo(id) }
            onPlaced()
        }
    }
    /// Twice: the page is still laying itself out the first time.
    private func reveal(_ id: String) {
        Task { @MainActor in
            for ms in [80, 450] { try? await Task.sleep(for: .milliseconds(ms)); scrollTo(id) }
        }
    }
    private var target: Episode? { session.currentEpisode(meta.id, all) }

    private var episodes: [Episode] {
        all.filter { $0.season == season }.sorted { $0.episode < $1.episode }
    }
    private var seasons: [Int] {
        Array(Set(all.map(\.season))).filter { $0 > 0 }.sorted()
    }
    /// The episode the show resumes at (cwlast) — highlighted as "current".
    private var currentId: String {
        // only for a show this profile has started: a left-over pointer is not theirs
        guard session.startedShow(meta.id, all) else { return "" }
        return ((session.pstate()["cwlast"] as? [String: Any])?[meta.id] as? String) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if seasons.count > 1 {
                // the row opens ON the chosen season, not parked at Season 1 (AJ Dec 28)
                ScrollViewReader { row in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(seasons, id: \.self) { s in
                                Button("Season \(s)") { season = s }
                                    .buttonStyle(.bordered)
                                    .tint(s == season ? Theme.accent : .gray)
                                    .ckMenu { SeasonMarkButton(ids: Session.airedIds(all, season: s)) }
                                    .id(s)
                            }
                        }
                    }
                    .onAppear { row.scrollTo(season, anchor: .center) }
                    .onChange(of: season) { s in row.scrollTo(s, anchor: .center) }
                }
            }
            let now = target?.id
            ForEach(episodes) { ep in
                EpisodeRow(meta: meta, ep: ep, current: ep.id == now,
                           onDetail: { detail = ep }, onList: { listFor = ep }, onRestart: { pick = ep })
            }
            if episodes.isEmpty { Text("No episodes listed yet.").font(.footnote).foregroundStyle(.secondary) }
        }
        // land on the current episode's season the moment episodes are available — onAppear
        // alone fired before the async list loaded, so it always fell back to Season 1 (AJ:
        // "details brings me to season 1, not the episode I'm on"). Re-run when the list fills.
        .task(id: "\(all.count)|\(currentId)") {
            let now = "\(all.count)|\(currentId)"
            if !currentId.isEmpty, landedFor != now { landed = false }
            landedFor = now
            landOnCurrentSeason()
        }
        // finished it, or went on to the next ones, while its page was open: closing that lands on the episode
        // they're on now. Marks made by hand in the list never move it.
        .onChange(of: target?.id) { id in
            guard let id, detail != nil || pick != nil || listFor != nil, let ep = all.first(where: { $0.id == id }) else { return }
            season = ep.season; reveal(id)
        }
        .sheet(item: $pick) { ep in
            // played straight from the list: closing the player is back on the list
            StreamSheet(meta: meta, season: ep.season, episode: ep.episode, episodes: all, autoplay: true,
                        fromZero: true, onClosed: { pick = nil })
                .ckDetents()
        }
        .sheet(item: $detail) { ep in
            EpisodeDetailView(meta: meta, ep: ep, episodes: all)
                .ckLargeSheet()
        }
        .sheet(item: $listFor) { ep in
            EpisodeDetailView(meta: meta, ep: ep, episodes: all, forceList: true)
                .ckLargeSheet()
        }
    }
}

/// "Mark season Watched / Unwatched": the hold menu of a season (every platform).
struct SeasonMarkButton: View {
    @EnvironmentObject var session: Session
    let ids: [String]
    var body: some View {
        let on = session.seasonWatched(ids)
        Button(on ? "Mark season Unwatched" : "Mark season Watched", systemImage: on ? "eye.slash" : "eye") {
            session.setWatchedMany(ids, !on)
        }
        .disabled(ids.isEmpty)
    }
}

/// Episode row (Android epCard, mobile): the WHOLE card is the tap target — thumb, title and
/// description together. With something to play it opens the episode page; in the tracker shell
/// a tap flips the episode's watched mark (Android: `if (canPlay) showEpisodeDetail else
/// toggleWatched`). Long-press = Mark watched/unwatched · Clear episode progress.
struct EpisodeRow: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let ep: Episode
    var current = false
    let onDetail: () -> Void
    var onList: () -> Void = {}       // hold → Stream list
    var onRestart: () -> Void = {}    // hold → Start from beginning

    /// "Play buttons" on (this profile): its page has Play / Resume, so the hold menu offers the streams
    /// and a start from 0:00. A tap opens the page either way (AJ Dec 30).
    private var plays: Bool { session.canStream && !ep.unaired && session.pref("playButtons", true) }
    private var watched: Bool { session.isWatched(ep.id) }
    /// Resume fraction from the synced positions map ("pos|dur|ts") — refreshed live by the pull.
    private var progress: Double {
        guard let s = (session.pstate()["positions"] as? [String: Any])?[ep.id] as? String else { return 0 }
        let p = s.split(separator: "|")
        guard p.count >= 2, let pos = Double(p[0]), let dur = Double(p[1]), dur > 0 else { return 0 }
        return min(1, pos / dur)
    }

    var body: some View {
        Button {
            if session.canStream { onDetail() } else { session.toggleEpisodeWatched(ep.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .bottom) {
                    AsyncImage(url: URL(string: ep.thumb ?? "")) { img in
                        img.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: { Theme.panel }
                    .frame(width: Platform.episodeThumbWidth, height: Platform.episodeThumbWidth * 9 / 16)
                    .blur(radius: (!watched && session.pref("blurUnwatched", false)) ? 8 : 0)
                    .clipped()
                    // AJ Sep 13: watched = FULL purple bar; any progress = percent bar
                    if watched || progress > 0.01 {
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3)).frame(width: Platform.episodeThumbWidth, height: 3)
                            Rectangle().fill(Theme.accent).frame(width: Platform.episodeThumbWidth * (watched ? 1 : progress), height: 3)
                        }
                    }
                    if ep.unaired {
                        Image(systemName: "hourglass").font(.system(size: 16)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(.black.opacity(0.7), in: Circle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: Platform.episodeThumbWidth, height: Platform.episodeThumbWidth * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.accent, lineWidth: current && Platform.isTV ? 2 : 0))
                .overlay(alignment: .topTrailing) {
                    if watched {
                        CKWatchedEye()
                            .padding(5)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("S\(ep.season) E\(ep.episode) • \(ep.name)").font(.subheadline.weight(.semibold)).lineLimit(2)
                        .foregroundStyle(current ? Theme.accent : .primary)
                    // blur-unwatched also holds back the write-up — it spoils as much as the still
                    if let o = ep.overview, !o.isEmpty, watched || !session.pref("blurUnwatched", false) {
                        Text(o).font(.caption).foregroundStyle(Theme.dim).lineLimit(2)
                    }
                    if !ep.airDate.isEmpty {
                        Text(ep.unaired && !ep.noDate ? "Airs \(ep.airDate)" : ep.airDate)
                            .font(.caption2).foregroundStyle(ep.unaired ? Theme.gold : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .ckMenu {
            if plays {
                Button("Stream list", systemImage: "list.bullet") { onList() }
                Button("Start from beginning", systemImage: "arrow.counterclockwise") { onRestart() }
            }
            Button(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "eye.slash" : "eye") {
                session.toggleEpisodeWatched(ep.id)
            }
            Button("Clear Episode Progress", systemImage: "arrow.uturn.backward") {
                session.clearEpisodeProgress(ep.id, title: meta.id)
            }
        }
    }
}

extension Session {
    /// Per-episode watched eye with the scoped `wt:` tombstone (Android epCard eye).
    /// Clear one episode's resume position (Android "Clear Episode Progress" + syncClear).
    func clearEpisodeProgress(_ epId: String, title: String) {
        var ps = pstate()
        var positions = ps["positions"] as? [String: Any] ?? [:]
        positions.removeValue(forKey: epId)
        ps["positions"] = positions
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        removed["pos:" + epId] = Int(Date().timeIntervalSince1970 * 1000)
        ps["removedTs"] = removed
        setPstate(ps)
        clearServerResume(id: title)
        // that was the last of it: the show leaves Continue Watching too (Android 2.0.414)
        if !positions.keys.contains(where: { $0.hasPrefix(title + ":") }),
           !watchedSet().contains(where: { $0.hasPrefix(title + ":") }) { clearProgress(id: title) }
    }

    /// The episodes of a season that are out (only those can be marked).
    static func airedIds(_ eps: [Episode], season: Int) -> [String] {
        eps.filter { $0.season == season && $0.airMs > 0 && !$0.unaired }.map(\.id)
    }
    func seasonWatched(_ ids: [String]) -> Bool { !ids.isEmpty && ids.allSatisfy { isWatched($0) } }
    /// Hold a season = the whole season watched or unwatched (Android setWatchedMany).
    func setWatchedMany(_ list: [String], _ on: Bool) {
        guard !list.isEmpty else { return }
        var ps = pstate()
        var ids = ps["watchedIds"] as? [String] ?? []
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let have = Set(ids), these = Set(list)
        if on {
            for id in list where !have.contains(id) { ids.append(id); added["wt:" + id] = now; removed["wt:" + id] = nil }
        } else {
            ids.removeAll { these.contains($0) }
            for id in list where have.contains(id) { removed["wt:" + id] = now }
            Self.showNotFinished(list[0], &ps, &ids, &added, &removed, now)
        }
        ps["watchedIds"] = ids; ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps)
        if on { Task { await finishedByMarks(list[0]) } }
    }

    func toggleEpisodeWatched(_ epId: String) {
        var ps = pstate()
        var ids = ps["watchedIds"] as? [String] ?? []
        let watched = ids.contains(epId)
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let now = Int(Date().timeIntervalSince1970 * 1000)
        if watched {
            ids.removeAll { $0 == epId }; removed["wt:" + epId] = now
            Self.showNotFinished(epId, &ps, &ids, &added, &removed, now)
        } else { ids.append(epId); added["wt:" + epId] = now }
        ps["watchedIds"] = ids; ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps)
        if !watched { Task { await finishedByMarks(epId) } }
    }

    /// An episode or a season was un-marked: the show isn't all watched any more, so its own mark
    /// comes off too (same as Android and web, Dec 29). Every other episode keeps its mark.
    private static func showNotFinished(_ epId: String, _ ps: inout [String: Any], _ ids: inout [String],
                                        _ added: inout [String: Any], _ removed: inout [String: Any], _ now: Int) {
        guard epId.hasPrefix("tt"), let show = epId.split(separator: ":").first.map(String.init),
              show != epId, ids.contains(show) else { return }
        ids.removeAll { $0 == show }
        var wt = ps["watchedTitles"] as? [[String: Any]] ?? []
        wt.removeAll { $0["id"] as? String == show }
        ps["watchedTitles"] = wt
        removed["wt:" + show] = now; added["wt:" + show] = nil
    }
}

// Episode detail page (Android showEpisodeDetail): overview, air date, mark-watched, streams.
struct EpisodeDetailView: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    let episodes: [Episode]
    let forceList: Bool                 // "Stream list" was picked: every stream, whatever the setting says
    @State private var ep: Episode      // follows the player: leaving it after Next lands on that episode
    init(meta: Meta, ep: Episode, episodes: [Episode] = [], forceList: Bool = false) {
        self.meta = meta; self.episodes = episodes; self.forceList = forceList
        _ep = State(initialValue: ep)
    }
    private var watched: Bool { session.isWatched(ep.id) }
    /// Settings → Play buttons (this profile): Play / Resume lead the buttons; otherwise the stream list follows them.
    /// "Stream list" picked there puts the list where the buttons were; nothing else on the page moves.
    /// ONE LAYOUT (AJ Dec 31): the setting off is the setting on with "Stream list" picked — Mark watched and
    /// ⬇, then the streams, in the same place.
    private var buttonsPage: Bool { session.canStream && !ep.unaired }
    /// iPad with the room: the picture beside the words, like the Mac. Settled once, when the page
    /// opens, so turning the iPad never rebuilds the page under a playing episode.
    @State private var wide: Bool?

    /// Logo (or the show's name), the episode's name, the facts, the description.
    private var headText: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let logo = meta.logo, let u = URL(string: logo) {
                AsyncImage(url: u) { img in img.resizable().aspectRatio(contentMode: .fit) }
                    placeholder: { Text(meta.name).font(.subheadline.bold()).foregroundStyle(.secondary) }
                    .frame(maxWidth: 200, maxHeight: 40, alignment: .leading)
            } else {
                Text(meta.name).font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            Text(ep.name).font(.title.bold()).fixedSize(horizontal: false, vertical: true)
            Text(([meta.releaseInfo.map { String($0.prefix(4)) }, "S\(ep.season) E\(ep.episode)"].compactMap { $0 }
                  + (ep.airDate.isEmpty ? [] : [(ep.noDate ? "" : ep.unaired ? "Airs " : "Aired ") + ep.airDate]))
                    .joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if let o = ep.overview, !o.isEmpty {
                Text(o).font(.body).foregroundStyle(.secondary).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(Platform.isPad ? 5 : nil)   // the buttons and streams have to be in sight on an iPad's pop-up
                    .padding(.top, 4)
            }
        }
    }
    /// Mark watched and ⬇ on one row (the stream list's page).
    private var actionRow: some View {
        HStack(spacing: 14) {
            Button { session.toggleEpisodeWatched(ep.id) } label: {
                Label(watched ? "Watched" : "Mark watched", systemImage: watched ? "eye.fill" : "eye")
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card, in: Capsule())
                    .foregroundStyle(watched ? Theme.accent : .primary)
            }
            download
        }
    }
    // ⬇ next to Mark watched (Android epCard ⬇, iPhone only): save this
    // episode onto the phone — plays with no internet from the Downloads tab
    @ViewBuilder private var download: some View {
        #if os(iOS)
        if session.canStream && !ep.unaired {
            DownloadButton(meta: meta, season: ep.season, episode: ep.episode, epName: ep.name)
        }
        #endif
    }
    /// The streams: Play / Resume full width with Start from beginning, Mark watched and ⬇ under it, or the list.
    private var streams: some View {
        StreamList(meta: meta, season: ep.season, episode: ep.episode, episodes: episodes, forceList: forceList,
                   onLeft: { s, e in
                       if let now = episodes.first(where: { $0.season == s && $0.episode == e }) { ep = now }
                   },
                   rowExtra: buttonsPage ? AnyView(HStack(spacing: 10) { WatchedPill(id: ep.id); download }) : nil,
                   heading: true)
            .id(ep.id)
    }
    /// Under the words: the buttons (Play buttons on) or Mark watched and ⬇ alone.
    @ViewBuilder private var underText: some View {
        if buttonsPage { streams.padding(.top, 6) } else { actionRow.padding(.top, 4) }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if wide == true {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 12) { headText; underText }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            EpisodeStillCard(ep: ep, width: min(420, (geo.size.width - 52) * 0.45),   // the same in both modes
                                             corner: 14, back: Theme.card)
                                .id(ep.id)
                        }
                        .padding(.top, 14)
                    } else {
                        EpisodeStill(url: ep.thumb ?? "", back: Theme.card).id(ep.id)
                        .frame(height: Platform.isTV ? 420 : (Platform.isPad ? 210 : 190)).frame(maxWidth: .infinity).clipped()
                        .blur(radius: (!watched && session.pref("blurUnwatched", false)) ? 10 : 0)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        headText
                        underText
                    }
                    // STREAMS RIGHT HERE (AJ: "when I click an episode it should pop up the
                    // streams and description on one page") — no extra Play step; they load
                    // as soon as the page opens, Stremio-style.
                    // (they are up with the words, under Mark watched, in either mode)
                    if ep.unaired {   // a real card, not just the small date line
                        VStack(alignment: .leading, spacing: 4) {
                            Text("This episode hasn't aired yet").font(.headline)
                            if !ep.airDate.isEmpty { Text(ep.noDate ? "There is no date yet." : "It airs \(ep.airDate).").font(.subheadline).foregroundStyle(Theme.gold) }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(16)
                .frame(width: geo.size.width, alignment: .leading)
            }
            // the show's picture behind the whole page, dimmed so the words stay readable
            .background {
                ZStack {
                    Theme.bg
                    // the SHOW's wide picture (its own, else the one kept under its id), never the episode's:
                    // that one is the card above
                    FadeArt(urls: FadeArt.show(meta))
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .opacity(0.3)
                    LinearGradient(colors: [Theme.bg.opacity(0.35), Theme.bg.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            .navigationTitle("Episode \(ep.episode)")
            .ckInlineTitle()
            .onAppear { if wide == nil { wide = Platform.isPad && geo.size.width >= 680 } }
            }
        }
    }
}

/// A title's wide picture behind a page. It fades in once it has loaded and, once up, is never swapped
/// for another: `urls` are tried in order, the next one only when the one before it does not load.
/// (A page used to start on the poster, then drop it for the real picture when that was known: a blink.)
struct FadeArt: View {
    let urls: [String]
    @State private var dead: Set<String> = []
    /// The show's own wide picture, else the one kept under its id, else its poster.
    static func show(_ m: Meta, also: String? = nil) -> [String] {
        var out: [String] = []
        for u in [SmallArt.wide(m), SmallArt.bg(also), m.poster] {
            if let u, !u.isEmpty, !out.contains(u) { out.append(u) }
        }
        return out
    }
    var body: some View {
        let url = urls.first { !dead.contains($0) } ?? ""
        AsyncImage(url: URL(string: url), transaction: Transaction(animation: .easeOut(duration: 0.3))) { phase in
            switch phase {
            case .success(let img): img.resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            case .failure: Color.clear.onAppear { if !url.isEmpty { dead.insert(url) } }
            default: Color.clear
            }
        }
    }
}

/// An episode's own picture, drawn large. The lists use TVMaze's 250-pixel-wide copy, which looks soft
/// at this size: the full-size one is asked for first, and the small one if that does not load.
/// It fills whatever frame it is given; the caller sizes, blurs and clips it.
struct EpisodeStill: View {
    let url: String
    var back: Color = .black
    var onGone: (() -> Void)? = nil      // neither copy loaded
    @State private var small = false     // the full-size one did not load

    /// The same picture at full size, where the address says which size it is.
    static func large(_ url: String) -> String {
        url.replacingOccurrences(of: "/medium_landscape/", with: "/original_untouched/")
    }

    var body: some View {
        let big = EpisodeStill.large(url)
        AsyncImage(url: URL(string: small ? url : big)) { phase in
            switch phase {
            case .success(let img): img.resizable().aspectRatio(contentMode: .fill)
            case .failure:
                back.onAppear { if !small && big != url { small = true } else { onGone?() } }
            default: back
            }
        }
    }
}

/// The episode's own picture as a card on its page: 16:9, rounded, a soft shadow. Blurred, inside the
/// card, while the episode is unwatched and "Blur unwatched episode images" is on. Never takes focus.
/// No picture (or none that loads) = nothing at all.
struct EpisodeStillCard: View {
    @EnvironmentObject var session: Session
    let ep: Episode
    let width: CGFloat
    var corner: CGFloat = 16
    var back: Color = .black
    @State private var gone = false

    var body: some View {
        if let t = ep.thumb, !t.isEmpty, !gone {
            let blur = !session.isWatched(ep.id) && session.pref("blurUnwatched", false)
            let h = (width * 9 / 16).rounded()
            EpisodeStill(url: t, back: back, onGone: { gone = true })
                .frame(width: width, height: h)
                .scaleEffect(blur ? 1.15 : 1)                       // no see-through rim where the blur thins out
                .blur(radius: blur ? width / 17 : 0).saturation(blur ? 0.85 : 1)
                .frame(width: width, height: h)
                .clipShape(RoundedRectangle(cornerRadius: corner))  // the blur stays inside the card
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(Color.white.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: width / 20, y: width / 36)
                .animation(.easeOut(duration: 0.25), value: blur)
                .allowsHitTesting(false)
        }
    }
}

/// Mark watched as a pill the height of the Play buttons, for the row they stand in.
struct WatchedPill: View {
    @EnvironmentObject var session: Session
    let id: String
    var body: some View {
        let seen = session.isWatched(id)
        Button { session.toggleEpisodeWatched(id) } label: {
            HStack(spacing: PlayPill.u(8)) {
                Image(systemName: seen ? "eye.fill" : "eye").font(.system(size: PlayPill.u(14), weight: .semibold))
                    .foregroundStyle(seen ? Theme.accent : .white)
                Text(seen ? "Watched" : "Mark watched").font(.system(size: PlayPill.u(15), weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, PlayPill.u(20))
        }
        .buttonStyle(PlayPill(primary: false))
    }
}

/// Settings → Play buttons (per profile, synced, off by default): ▶ Play / Resume and ↺ Start from
/// beginning stand where the stream list would be, and play the first stream. Holding either one
/// (right-click on a Mac, a long press on the Apple TV remote) offers the stream list.
struct PlayButtons: View {
    let at: Int                   // where Resume goes on from, in ms; 0 = Play
    var ep: Episode? = nil        // a show's page: the episode the button starts
    var pending: Bool? = nil      // pressed before the streams were in: false = Play / Resume, true = from the beginning
    let play: () -> Void
    let fromStart: () -> Void
    let list: () -> Void
    var extra: AnyView? = nil     // one more button on the same row (a Mac episode page's Mark watched)
    /// Nothing to play after all: the button stays where it was, grey, saying why ("Not out yet",
    /// "Getting this ready"). It does nothing, but the Apple TV remote can still rest on it.
    var off: String? = nil
    /// What Play will start, once the streams are in: "1080p", "4K", "CAM" — a small tag on the right of
    /// the button, red for a camera copy, so nobody presses Play expecting better (AJ Dec 31).
    var quality: String? = nil
    /// Anime: the Dub | Sub switch (or "Dub only" / "Subtitled only"). After the buttons in their row on Apple TV
    /// and Mac — one press right of them, never where the cursor starts; on a line of its own under them on
    /// iPhone / iPad.
    var after: AnyView? = nil
    /// The streams are on their way: keep the quality tag's room on Play / Resume before it is known.
    var reserveTag = false

    /// The tag for a stream: what follows "CouchKing |" in its name ("⚡ CouchKing | 1080p" → "1080p"),
    /// the parts joined by " · ". nil when the name says nothing of the kind.
    static func quality(of stream: [String: Any]?) -> String? {
        // a "getting ready" stand-in says a percent or "Queued" there, not a quality
        guard let stream, !PlayRequest.isPlaceholder(stream),
              let name = stream["name"] as? String, let r = name.range(of: "CouchKing") else { return nil }
        let parts = name[r.upperBound...].split(whereSeparator: { $0 == "|" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        let all = parts.joined(separator: " · ")
        return all.count <= 16 ? all : first     // a long one would crowd the button: its first part says it
    }
    /// A camera / telesync / screener copy.
    static func rough(_ quality: String) -> Bool {
        quality.range(of: #"\b(hd)?(cam|ts|tc)\b|telesync|telecine|screener|\b(dvd)?scr\b"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
    }

    private var restart: Bool { at > 0 && off == nil }   // there is a spot to resume from
    /// The small line under Play / Resume: "S5 E5 · from 15:04", "from 15:04", "S5 E5" or nothing.
    static func detail(at: Int, ep: Episode? = nil) -> String {
        let s = at / 1000
        let clock = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                              : String(format: "%d:%02d", s / 60, s % 60)
        return [ep.map { "S\($0.season) E\($0.episode)" }, at > 0 ? "from " + clock : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        #if os(iOS)
        if let after {
            VStack(alignment: .leading, spacing: 10) { phoneButtons; after }
        } else { phoneButtons }
        #elseif os(tvOS)
        HStack(spacing: TV.dp(12)) { primary(); second; if let extra { extra }; if let after { after } }
            .fixedSize()
            .focusSection()
        #else
        HStack(spacing: 10) { primary(); second; if let extra { extra }; if let after { after } }
        #endif
    }
    #if os(iOS)
    @ViewBuilder private var phoneButtons: some View {
        if let extra {
            // an episode page: Play / Resume the full width, the others sharing the row under it;
            // an iPad with the room has all of them on one row
            if Platform.isPad {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { primary(); second; extra }
                    stacked(extra)
                }
            } else { stacked(extra) }
        } else {
            // side by side where they fit, one under the other on a narrow phone
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { primary(); second }
                VStack(alignment: .leading, spacing: 10) { primary(); second }
            }
        }
    }
    private func stacked(_ extra: AnyView) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            primary(wide: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { second; extra }
                VStack(alignment: .leading, spacing: 10) { second; extra }
            }
        }
    }
    #endif

    private var listItem: some View {
        Button(action: list) { Label("Stream list", systemImage: "list.bullet") }
    }
    @ViewBuilder private func primary(wide: Bool = false) -> some View {
        if let off { offPill(off, wide: wide) } else { playPill(wide: wide) }
    }
    private func offPill(_ why: String, wide: Bool) -> some View {
        Button(action: {}) {
            HStack(spacing: PlayPill.u(10)) {
                Image(systemName: "hourglass").font(.system(size: PlayPill.u(14), weight: .semibold))
                Text(why).font(.system(size: PlayPill.u(16), weight: .semibold)).lineLimit(1)
            }
            .opacity(0.6)
            .padding(.horizontal, PlayPill.u(22))
            .frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(PlayPill(primary: false))
        .accessibilityHint("Nothing to play yet")
    }
    private func playPill(wide: Bool) -> some View {
        Button(action: play) {
            HStack(spacing: PlayPill.u(10)) {
                Image(systemName: "play.fill")
                    .font(.system(size: PlayPill.u(14), weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .offset(x: PlayPill.u(1))          // a triangle looks centred a touch right of centre
                    .frame(width: PlayPill.u(36), height: PlayPill.u(36))
                    .background(.white, in: Circle())
                VStack(alignment: .leading, spacing: PlayPill.u(1)) {
                    Text(restart ? "Resume" : "Play").font(.system(size: PlayPill.u(17), weight: .bold))
                    let sub = pending == false ? "Loading…" : PlayButtons.detail(at: at, ep: ep)
                    if !sub.isEmpty {
                        Text(sub).font(.system(size: PlayPill.u(12.5), weight: .medium)).opacity(0.85)
                    }
                }
                .lineLimit(1)
                .fixedSize()                 // "Resume" / "from 15:00" is never cut short for the tag
                .layoutPriority(1)
                // the tag's room is kept from the start, so nothing moves when the copy is known; it fades in
                let known = pending != false ? quality : nil
                if known != nil || reserveTag {
                    let q = known ?? "1080p"
                    Text(q).font(.system(size: PlayPill.u(11.5), weight: .heavy)).lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, PlayPill.u(8)).padding(.vertical, PlayPill.u(3))
                        .background(PlayButtons.rough(q) ? Color(red: 0.86, green: 0.15, blue: 0.2) : Color.black.opacity(0.28),
                                    in: Capsule())
                        .padding(.leading, PlayPill.u(4))
                        .opacity(known == nil ? 0 : 1)
                        .animation(.easeIn(duration: 0.2), value: known)
                }
            }
            .padding(.leading, PlayPill.u(8)).padding(.trailing, PlayPill.u(quality == nil && !reserveTag ? 24 : 14))
            .frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(PlayPill(primary: true))
        .opacity(pending == false ? 0.6 : 1)
        .ckMenu { listItem }
    }
    @ViewBuilder private var second: some View {
        if restart {
            Button(action: fromStart) {
                HStack(spacing: PlayPill.u(8)) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: PlayPill.u(14), weight: .semibold))
                    Text(pending == true ? "Loading…" : "Start from beginning").font(.system(size: PlayPill.u(15), weight: .semibold)).lineLimit(1)
                }
                .padding(.horizontal, PlayPill.u(20))
            }
            .buttonStyle(PlayPill(primary: false))
            .opacity(pending == true ? 0.6 : 1)
            .ckMenu { listItem }
        }
    }
}

/// Beside Play on an anime: a small "Dub | Sub" switch when this episode / film has copies of both kinds, or a
/// quiet "Dub only" / "Subtitled only" when it has one. ONE control: a press flips it. It sets THIS title's
/// choice (per profile, synced); Play repaints by itself, so its quality label is the copy that will play.
struct AnimeSwitch: View {
    @EnvironmentObject var session: Session
    let streams: [[String: Any]]
    let id: String
    @State private var said = ""

    var body: some View {
        let has = Anime.kinds(streams)
        if has.dub && has.sub {
            let now = session.animeWant(id)
            HStack(spacing: PlayPill.u(10)) {
                Button {
                    let to = now == "sub" ? "dub" : "sub"
                    session.setAnimeShow(id, to)
                    let words = to == "sub" ? "Japanese with subtitles" : "English dub"
                    withAnimation { said = words }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        if said == words { withAnimation { said = "" } }
                    }
                } label: {
                    HStack(spacing: 0) { part("Dub", on: now == "dub"); part("Sub", on: now == "sub") }
                        .padding(PlayPill.u(4))
                }
                .buttonStyle(AnimePill())
                .accessibilityLabel("Anime audio: " + (now == "sub" ? "Japanese with subtitles" : "English dub"))
                .accessibilityHint("Changes between the English dub and Japanese with subtitles")
                if !said.isEmpty {
                    Text(said).font(.system(size: PlayPill.u(13))).foregroundStyle(Theme.dim).lineLimit(1)
                        .transition(.opacity)
                }
            }
        } else if has.dub || has.sub {
            Text(has.dub ? "Dub only" : "Subtitled only")
                .font(.system(size: PlayPill.u(13))).foregroundStyle(Theme.dim).lineLimit(1)
                .padding(.horizontal, PlayPill.u(10)).padding(.vertical, PlayPill.u(6))
        }
    }
    private func part(_ word: String, on: Bool) -> some View {
        Text(word).font(.system(size: PlayPill.u(13.5), weight: on ? .bold : .regular))
            .foregroundStyle(on ? Color.white : Theme.dim)
            .padding(.horizontal, PlayPill.u(14)).padding(.vertical, PlayPill.u(7))
            .background(on ? Theme.accent : Color.clear, in: Capsule())
    }
}

/// The switch's outline: faint, white and thicker under the Apple TV cursor or the pointer.
struct AnimePill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed)
    }
    private struct Face<L: View>: View {
        let label: L
        let pressed: Bool
        #if os(tvOS)
        @Environment(\.isFocused) private var focused
        #else
        @State private var focused = false
        #endif
        var body: some View {
            label
                .background(Capsule().fill(.white.opacity(0.1)))
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 1 : 0.33), lineWidth: PlayPill.u(focused ? 2 : 1)))
                .contentShape(Capsule())
                .opacity(pressed ? 0.8 : 1)
                #if os(tvOS)
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
                #else
                .onHover { focused = $0 }
                #endif
        }
    }
}

/// The look of the two Play buttons, one for every platform: a pill in the profile's colour (lighter at
/// the top left) for Play / Resume, a faint white one with a thin outline for Start from beginning.
/// The Apple TV grows and brightens the one in focus; a Mac brightens the one under the pointer.
struct PlayPill: ButtonStyle {
    let primary: Bool
    /// One set of sizes for all three: points on iPhone / iPad / Mac, the Apple TV's larger canvas there.
    static func u(_ v: CGFloat) -> CGFloat {
        #if os(tvOS)
        return v * 1.7
        #else
        return v
        #endif
    }
    func makeBody(configuration: Configuration) -> some View {
        Pill(label: configuration.label, pressed: configuration.isPressed, primary: primary)
    }
    private struct Pill<L: View>: View {
        let label: L
        let pressed: Bool
        let primary: Bool
        #if os(tvOS)
        @Environment(\.isFocused) private var focused
        #else
        @State private var focused = false     // the pointer is over it (Mac, iPad with a trackpad)
        #endif
        var body: some View {
            label
                .foregroundStyle(.white)
                .frame(minHeight: PlayPill.u(52))
                .background {
                    if primary {
                        Capsule().fill(Theme.accent)
                        Capsule().fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else {
                        Capsule().fill(.white.opacity(focused ? 0.2 : 0.08))
                    }
                }
                .overlay(Capsule().strokeBorder(.white.opacity(strokeOpacity), lineWidth: strokeWidth))
                .contentShape(Capsule())
                .brightness(primary && focused ? 0.08 : 0)
                .opacity(pressed ? 0.8 : 1)
                #if os(tvOS)
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
                #else
                .onHover { focused = $0 }
                #endif
        }
        private var strokeOpacity: Double {
            #if os(tvOS)
            if focused { return 1 }
            #endif
            return primary ? 0 : 0.22
        }
        private var strokeWidth: CGFloat {
            #if os(tvOS)
            if focused { return TV.dp(2) }
            #endif
            return 1
        }
    }
}

/// Centered CouchKing gate modal (Android showTopBanner / gate card): the reason, one button.
struct GateModal: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image("Logo").resizable().scaledToFit().frame(height: 48)
            Text(text).font(.subheadline).multilineTextAlignment(.center)
            Button("OK", action: dismiss)
                .font(.headline).padding(.horizontal, 26).padding(.vertical, 10)
                .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
        }
        .padding(26)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
        .padding(30)
    }
}

// Shared stream list for movies + episodes + Live TV channels — CouchKing-styled rows.
// Android Addons.streams parity: ckExpired → expiry banner, ckNotice → notice line, ONE quiet
// 900ms retry so a dropped request never reads "no streams", auto-poll while the warm lands,
// stream gate 429/503/403 → centered modal with the reason (never a spinning player).
// Embeds INLINE on a movie's Details page (Stremio behavior) and in the episode sheet.
struct StreamList: View {
    @EnvironmentObject var session: Session
    let meta: Meta
    var season: Int? = nil
    var episode: Int? = nil
    var episodes: [Episode] = []     // the real episode list (season-crossing next-up)
    var autoplay = false             // Continue Watching resume: play the first stream on arrival
    var fromZero = false             // …and that start is from 0:00 (Start from beginning)
    var forceList = false            // "Stream list" was picked: the list, whatever the setting says
    var onLeft: ((Int, Int) -> Void)? = nil   // the player closed on ANOTHER episode (season, episode)
    var onClosed: (() -> Void)? = nil         // the player closed, whatever it was on
    var rowExtra: AnyView? = nil              // one more button beside Play (or above the list when there is no Play)
    var focusFirst = false                    // Apple TV: the cursor goes to the first stream when the list arrives
    var heading = false                       // an episode page: "Streams" stands over the list in either mode
    @State private var showList = false       // "Stream list" picked from a Play button's hold menu
    @State private var streams: [[String: Any]] = []
    @State private var loading = true
    @State private var warming = false
    @State private var expired = false
    @State private var notice = ""
    @State private var gate = ""
    @State private var gateTitle = "CouchKing"
    @State private var blocked = false        // too many devices: say that, not "no streams"
    @State private var plan: PlanKind?        // a plan message stands where the streams would be
    @State private var planOver: PlanKind?    // …or over the list (a live channel that would not open)
    @State private var play: PlayRequest?
    @State private var wantPlay = false       // Play tapped before the streams arrived
    @State private var wantZero = false       // …and it was Start from beginning
    #if os(tvOS)
    @Namespace private var streamNS
    @FocusState private var streamFocus: Int?
    #endif

    var body: some View {
        // the list exists only for service accounts (addon attached); the shell never sees it
        if session.canStream { list } else { EmptyView() }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            if buttonsPage { buttonsBody } else { listBody }
        }
        // native alert, NOT an .overlay — StreamList embeds INLINE on the Details page, so an
        // overlay is clipped to the (nearly empty) list frame and the modal rendered pinched
        // tiny (AJ Oct 16 iPhone). An alert is always centered mid-screen with an OK button.
        .alert(gateTitle, isPresented: Binding(get: { !gate.isEmpty }, set: { if !$0 { gate = "" } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(gate) }
        .task { await load() }
        .onDisappear { wantPlay = false }     // a press only counts while its page is still up
        .planCover($planOver)
        .ckFullScreenCover(item: $play) { req in PlayerView(request: req) }
        .onChange(of: play?.id) { open in
            guard open == nil else { return }
            if let onClosed {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))   // let the player finish closing first
                    if play == nil { onClosed() }
                }
                return
            }
            guard let onLeft, let last = PlayerView.lastEpisode, last.show == meta.id,
                  last.season != season || last.episode != episode else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))   // let the player finish closing first
                if play == nil { onLeft(last.season, last.episode) }
            }
        }
    }

    // MARK: the list (Play buttons off, or "Stream list" picked)
    @ViewBuilder private var listBody: some View {
        // expiry banner WHERE the streams would be (Android expiryBanner, driven by the
        // /tvapp/access expires/daysLeft) — browsing never blocks, play time says so
        if session.isExpired || expired {
            PlanCardView(kind: .over).frame(maxWidth: .infinity).padding(.vertical, 12)
        }
        else if let plan {   // every device in use, or not in the plan
            PlanCardView(kind: plan).frame(maxWidth: .infinity).padding(.vertical, 12)
            if plan == .many || plan == .device { Button("Try again") { Task { await load() } }.font(.footnote) }
        }
        else if loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20) }
        else { emptyNote }
        if !notice.isEmpty {
            Text(notice).font(.caption).foregroundStyle(.secondary)
        }
        if let rowExtra { rowExtra }
        if (buttonsOn || heading) && !streams.isEmpty { listHeader }
        streamRows
    }

    // MARK: Play buttons on (AJ Dec 31, the rules for Play against the banners)
    //  1. a date still to come: no Play — the "Not out yet" card at once, nothing waited for
    //  2. no date known: the spinner, then whatever the answer is
    //  3. known to be out: Play / Resume at once
    //  4. a plan that can't play it (ended, or no movies and shows): Play stays a plain Play and puts
    //     the plan card up when pressed — nothing appears by itself
    //  5. out, but nothing to play: Play stays live while copies are still looked for; when that
    //     stops it is the grey "Getting this ready", and "Not out yet" when the server says so
    //  6. every device in use: its card, as before
    @ViewBuilder private var buttonsBody: some View {
        if let when = comingText {
            VStack(alignment: .leading, spacing: PlayPill.u(4)) {
                Text("Not out yet").font(.system(size: PlayPill.u(17), weight: .bold)).foregroundStyle(.white)
                Text(when).font(.system(size: PlayPill.u(14.5))).foregroundStyle(Theme.gold)
            }
            .padding(PlayPill.u(16)).frame(maxWidth: PlayPill.u(460), alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: PlayPill.u(12)))
            if let rowExtra { rowExtra }
        } else if plan == .many || plan == .device {
            PlanCardView(kind: plan ?? .many).frame(maxWidth: .infinity).padding(.vertical, 12)
            Button("Try again") { Task { await load() } }.font(.footnote)
            if let rowExtra { rowExtra }
        } else if loading && !early {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
            if let rowExtra { rowExtra }
        } else {
            // one button through all of it, so it never moves and the Apple TV cursor stays on it
            PlayButtons(at: session.resumeAt(streamId), pending: wantPlay ? wantZero : nil,
                        play: { press(zero: false) }, fromStart: { press(zero: true) },
                        list: { wantPlay = false; showList = true; focusList() }, extra: rowExtra, off: offWhy,
                        quality: planBlock == nil ? PlayButtons.quality(of: playable) : nil,
                        after: isAnime && planBlock == nil && offWhy == nil
                            ? AnyView(AnimeSwitch(streams: streams, id: meta.id)) : nil,
                        reserveTag: planBlock == nil)
            if planBlock == nil && !loading {
                if offWhy != nil && streams.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("We're still finding a copy of this one, so there's nothing to play yet. Check back in a few minutes.")
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { Task { await load() } }.font(.footnote)
                    }
                } else { emptyNote }
            }
            if !notice.isEmpty {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            if offWhy != nil { streamRows }     // a notice row, if that is what came
        }
    }
    /// Play buttons stand here (the setting on, and the list not asked for).
    private var buttonsPage: Bool { buttonsOn && !forceList && !showList }
    /// The plan can't play this: the card Play puts up when pressed.
    private var planBlock: PlanKind? {
        if session.isExpired || expired || plan == .over { return .over }
        return plan == .stream ? .stream : nil
    }
    /// The grey button's words once there is nothing to play and nothing more is being looked for; nil = Play.
    /// Rows that only say something (no address) = the server says it is not out; no rows = no copy yet.
    private var offWhy: String? {
        guard !loading, !warming, playable == nil, planBlock == nil else { return nil }
        return streams.isEmpty ? "Not ready yet" : "Not out yet"
    }
    /// "It airs Friday, January 8, 2027." when the date is known and still to come; nil otherwise.
    private var comingText: String? {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        var ms = 0, show = false
        if let s = season, let e = episode {
            guard let ep = episodes.first(where: { $0.season == s && $0.episode == e }), !ep.noDate else { return nil }
            ms = ep.airMs; show = true
        } else if meta.type != "tv" {
            ms = Session.airMs(meta.released)
        }
        guard ms > now else { return nil }
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d, yyyy"
        return (show ? "It airs " : "It comes out ") + f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) + "."
    }
    /// "Getting this ready…" / "No streams right now." — what stands there when the list is empty.
    @ViewBuilder private var emptyNote: some View {
        if warming && streams.isEmpty {
            HStack { ProgressView(); Text("Getting this ready… streams appear automatically.") }
                .font(.caption).foregroundStyle(.secondary)
        } else if streams.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No streams right now.")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await load() } }.font(.footnote)
            }
        }
    }
    /// Settings → Play buttons (this profile). Never for Live TV channels.
    private var buttonsOn: Bool { meta.type != "tv" && session.pref("playButtons", true) }
    /// Play / Resume before the first answer: ONLY for something KNOWN to be out (AJ Dec 31: "I see the play
    /// button then the banner pops up"). (Arriving already playing — Continue Watching, an episode's menu —
    /// keeps its spinner.)
    private var early: Bool { loading && !autoplay && knownOut }
    /// Known to be out: a real date, and it has passed.
    private var knownOut: Bool {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        if let s = season, let e = episode {
            // an episode: it is in the list with a real air date, and that date has passed
            // (no date, or the lists' "2099" stand-in = not known)
            guard let ep = episodes.first(where: { $0.season == s && $0.episode == e }) else { return false }
            return ep.airMs > 0 && !ep.unaired
        }
        // a movie: a release date that has passed…
        let day = Session.airMs(meta.released)
        if day > 0 { return day <= now }
        if (meta.released ?? "").hasPrefix("2099") { return false }
        // …or no date at all and a year that is not still to come
        guard let year = Int((meta.releaseInfo ?? "").prefix(4)) else { return false }
        return year <= Calendar.current.component(.year, from: Date())
    }
    private func press(zero: Bool) {
        if let k = planBlock { planOver = k; return }     // the plan can't play it: its card, now that they asked
        if let first = playable { start(first, fromZero: zero) } else { wantPlay = true; wantZero = zero }
    }
    /// The first stream that can play (a notice row has no address).
    private var playable: [String: Any]? {
        // anime: the copy of the kind this profile watches, ready copies first (Anime.pick)
        if isAnime { return Anime.pickRow(streams, want: session.animeWant(meta.id)) }
        return streams.first { !(($0["ckNotice"] as? Bool) ?? false) && URL(string: $0["url"] as? String ?? "") != nil }
    }
    /// The server labelled these copies Dub / Sub: an anime (never a Live TV channel).
    private var isAnime: Bool { meta.type != "tv" && Anime.isAnime(streams) }
    /// The list as it is shown: for an anime the row Play would use stands first, every other row where the
    /// server put it. Other lists are untouched.
    private var ordered: [[String: Any]] {
        guard isAnime, let pu = playable?["url"] as? String,
              let at = streams.firstIndex(where: { !Anime.isNotice($0) && URL(string: $0["url"] as? String ?? "") != nil }),
              let from = streams.firstIndex(where: { $0["url"] as? String == pu }), from != at else { return streams }
        var out = streams
        let row = out.remove(at: from)
        out.insert(row, at: at)
        return out
    }
    /// Apple TV: the Play button just went and the strip stands in its place; the cursor goes to its first stream.
    private func focusList() {
        #if os(tvOS)
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(200)); streamFocus = 0 }
        #endif
    }
    /// "Streams" over the list when a Play button was traded for it (the pages leave theirs out then).
    @ViewBuilder private var listHeader: some View {
        #if os(macOS)
        DeskRowLabel(text: "Streams")
        #elseif os(iOS)
        Text("Streams").font(.headline)
        #else
        EmptyView()
        #endif
    }

    /// The first ten. The same copy sent twice (same file, same text) shows once; copies that
    /// only read alike are different files, so they all stay.
    private var shown: [[String: Any]] {
        var seen = Set<String>()
        return Array(ordered.filter { s in
            let h = streamHash(s), file = h.isEmpty ? (s["url"] as? String ?? "") : h
            guard !file.isEmpty else { return true }
            let text = ["name", "title", "description"].map { s[$0] as? String ?? "" }
            return seen.insert(([file] + text).joined(separator: "\n")).inserted
        }.prefix(10))
    }

    /// Stream rows per platform: iPhone cards · Apple TV horizontal card strip (Firestick
    /// buildTvStreamStrip: 320dp cards, first focused) · Mac desktop `.stream` rows.
    @ViewBuilder private var streamRows: some View {
        #if os(tvOS)
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 24) {
                ForEach(Array(shown.enumerated()), id: \.offset) { i, s in
                    Button { start(s, hand: true) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s["name"] as? String ?? "Stream").font(.system(size: 34, weight: .bold))
                                .foregroundStyle(.white).lineLimit(1)
                            Text(s["title"] as? String ?? s["description"] as? String ?? "")
                                .font(.system(size: 27)).foregroundStyle(TV.dim).lineLimit(2)
                        }
                        .frame(width: 640 - 68, alignment: .leading)
                        .padding(.horizontal, 34).padding(.vertical, 28)
                        .background(TV.card2, in: RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(TVRingButton(radius: 20))
                    .prefersDefaultFocus(i == 0, in: streamNS)
                    .focused($streamFocus, equals: i)
                    .ckMenu { reportMenu(s) }
                }
            }
            .padding(.vertical, 20).padding(.horizontal, 8)
        }
        .focusScope(streamNS)
        // the page has a button above the list that is there first: the cursor still starts on the first stream
        .onChange(of: shown.isEmpty) { none in
            guard focusFirst, !none else { return }
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(150)); streamFocus = 0 }
        }
        #elseif os(macOS)
        ForEach(Array(shown.enumerated()), id: \.offset) { _, s in
            DeskStreamRow(stream: s) { start(s, hand: true) }
                .ckMenu { reportMenu(s) }
        }
        #else
        ForEach(Array(shown.enumerated()), id: \.offset) { _, s in
            Button { start(s, hand: true) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s["name"] as? String ?? "Stream").font(.subheadline.bold())
                    Text(s["title"] as? String ?? s["description"] as? String ?? "")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            }
            .ckTile()
            .ckMenu { reportMenu(s) }
        }
        #endif
    }

    /// Stream → PlayRequest (windows riding on the stream object override /player/resume).
    /// infoHash from a resolved /tbplay/<key>/<hash> url ("" for local-cache copies with no hash).
    private func streamHash(_ s: [String: Any]) -> String {
        guard let u = s["url"] as? String, let r = u.range(of: "/tbplay/") else { return "" }
        let parts = u[r.upperBound...].split(separator: "/")
        guard parts.count >= 2 else { return "" }
        let h = String(parts[1].prefix { $0 != "?" && $0 != "&" })
        return ((h.count == 32 || h.count == 40) && h.allSatisfy { $0.isHexDigit }) ? h.lowercased() : ""
    }
    /// Long-press → "Report this stream": flags THIS copy so AJ gets a one-tap ban button (AJ Oct 27).
    private func reportStream(_ s: [String: Any]) {
        let h = streamHash(s); if h.isEmpty { return }
        let nm = String(((s["title"] as? String) ?? (s["name"] as? String) ?? "this stream").prefix(90))
        Task {
            let ok = await session.reportProblem(text: "Bad stream reported from the stream list.",
                ctx: "Stream — \(meta.name)", hash: h, stitle: nm)
            await MainActor.run { gateTitle = "CouchKing"
                gate = ok ? "Reported — thanks. This copy can be blocked now." : "Couldn't send the report — try again." }
        }
    }
    @ViewBuilder private func reportMenu(_ s: [String: Any]) -> some View {
        if !streamHash(s).isEmpty {
            Button(role: .destructive) { reportStream(s) } label: {
                Label("Report this stream", systemImage: "exclamationmark.bubble")
            }
        }
    }

    /// hand = the row was picked from the list (not Play / Resume / arriving already playing).
    private func start(_ s: [String: Any], fromZero: Bool = false, hand: Bool = false) {
        guard let u = s["url"] as? String, let url = URL(string: u) else { return }
        var req = PlayRequest(url: url, meta: meta, season: season, episode: episode)
        if isAnime {
            // a copy of the other kind picked by hand is this title's own choice from now on, exactly as if
            // the Dub | Sub switch had been flipped (its next episodes and its Play button follow it)
            let k = Anime.kind(s)
            if hand, k == "dub" || k == "sub", k != session.animeWant(meta.id), (playable?["url"] as? String) != u {
                session.setAnimeShow(meta.id, k)
            }
            req.anime = Anime.mode(list: streams, row: s, want: session.animeWant(meta.id))
        }
        req.episodes = episodes
        req.fromStart = fromZero
        req.streamWindows = PlayerWindows(stream: s)
        req.subtitles = s["subtitles"] as? [[String: Any]] ?? []
        req.placeholder = PlayRequest.isPlaceholder(s)
        req.quality = PlayButtons.quality(of: s)
        let sid = streamId
        req.streamPath = "/stream/\(season != nil && episode != nil ? "series" : (meta.type == "tv" ? "tv" : "movie"))/\(sid).json"
        if meta.type == "tv" {
            // Live TV: gate probe first (429/503/403 → reason modal, never a spinning player)
            Task {
                let code = await API.probe(url)
                if let k = PlanKind.gate(code, live: true, ended: session.isExpired) { planOver = k }
                else if let reason = API.gateReason(code) { gate = reason } else { play = req }
            }
        } else { play = req }
    }

    /// Live TV stream pick (Android liveTune): HLS first for everything; the hub `.ts` feed
    /// (`ckTs`) ONLY for the 24/7 loop channels.
    private func pickLive(_ list: [[String: Any]]) -> [[String: Any]] {
        let loop = meta.id.contains("24-7")
        let hls = list.filter { !(($0["ckTs"] as? Bool) ?? false) }
        let ts = list.filter { ($0["ckTs"] as? Bool) ?? false }
        return loop ? (ts + hls) : (hls + ts)
    }

    /// "tt…:S:E" for an episode, the id for a movie / channel (never force-unwrapped).
    private var streamId: String {
        if let s = season, let e = episode { return "\(meta.id):\(s):\(e)" }
        return meta.id
    }

    private func load() async {
        // arrived already playing on a plan that has ended: that was the press, so its card
        // "ended" may be old news (they renewed a minute ago): ask before saying so
        if session.canStream, session.isExpired { _ = await session.checkAccess() }
        if session.canStream, session.isExpired, buttonsPage, autoplay { planOver = .over }
        guard session.canStream, !session.isExpired, let base = session.addonBase() else { loading = false; return }
        loading = true; gate = ""; blocked = false; plan = nil
        let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let sid = streamId
        // Live TV channels come through as type "tv" with a cklive:<id> — /stream/tv/<id>.json
        let type = season != nil && episode != nil ? "series" : (meta.type == "tv" ? "tv" : "movie")
        // AUTO-POLL when nothing's cached yet (Android "press Play, then again shortly"): the
        // background warm/download lands within a minute — keep re-fetching so the list fills
        // itself instead of dead-ending. Live channels don't warm, so they poll only once.
        let tries = type == "tv" ? 1 : 8
        for attempt in 0..<tries {
            let path = "/stream/\(type)/\(sid).json?u=\(u)"
            var r = try? await API.jsonStatus(path, base: base)
            let empty = (r?.0["streams"] as? [[String: Any]] ?? []).isEmpty
            if r == nil || (r?.1 ?? 0) >= 500 || ((r?.1 ?? 0) == 200 && empty && attempt == 0) {
                // ONE quiet retry (900ms) so a dropped request never reads "no streams"
                try? await Task.sleep(for: .milliseconds(900))
                r = try? await API.jsonStatus(path, base: base)
            }
            if let r {
                let body = r.0, code = r.1
                // refused, or the list carries a plan message: its card stands where the streams would be
                if let k = PlanKind.why(body, PlanKind.gate(code, live: type == "tv", ended: session.isExpired)) ?? PlanKind.of(body)
                    ?? (type == "tv" ? PlanKind.liveNo(body, ended: session.isExpired) : nil) {
                    if k == .over { expired = true } else { plan = k; blocked = k == .many || k == .device }
                    // Play buttons: the card comes up only because Play was pressed (or they arrived playing)
                    if buttonsPage, k != .many, k != .device, wantPlay || autoplay { planOver = k }
                    loading = false; warming = false; wantPlay = false; return
                }
                if let reason = API.gateReason(code) {   // full right now (503)
                    gateTitle = "CouchKing"
                    gate = reason; loading = false; warming = false; wantPlay = false; return
                }
                if let n = body["ckNotice"] as? String { notice = n }
                else if let n = body["ckNotice"] as? Bool, n { notice = "Some streams may take a moment to appear." }
                if let s = body["streams"] as? [[String: Any]], !s.isEmpty {
                    streams = type == "tv" ? pickLive(s) : s
                    loading = false; warming = false
                    // a press made while this was loading plays the way it was pressed
                    let pressed = wantPlay, zero = pressed ? wantZero : fromZero
                    wantPlay = false
                    if autoplay || (pressed && !Task.isCancelled), let first = (buttonsOn || isAnime ? playable : nil) ?? streams.first {
                        start(first, fromZero: zero)
                    }
                    return
                }
            }
            loading = false
            // nothing to play yet: with Play buttons the press is kept while copies are still looked for
            if !buttonsPage || attempt >= tries - 1 { wantPlay = false }
            if attempt < tries - 1 { warming = true; try? await Task.sleep(for: .seconds(12)) }
        }
        warming = false; wantPlay = false
    }
}

/// The stream list as a sheet (episodes, Live TV channels, Continue Watching resume).
struct StreamSheet: View {
    let meta: Meta
    var season: Int? = nil
    var episode: Int? = nil
    var episodes: [Episode] = []
    var autoplay = false
    var fromZero = false
    var onClosed: (() -> Void)? = nil
    @State private var moved: [Int]? = nil      // [season, episode] the player was left on after Next
    private var nowSeason: Int? { moved?[0] ?? season }
    private var nowEpisode: Int? { moved?[1] ?? episode }
    var body: some View {
        NavigationStack {
            ScrollView {
                StreamList(meta: meta, season: nowSeason, episode: nowEpisode, episodes: episodes,
                           autoplay: autoplay && moved == nil, fromZero: fromZero,
                           onLeft: { s, e in moved = [s, e] }, onClosed: onClosed)
                    .id(moved)
                    .padding(14)
            }
            .background(Theme.bg)
            .navigationTitle({ if let s = nowSeason, let e = nowEpisode { return "S\(s) E\(e)" } else { return meta.name } }())
            .ckInlineTitle()
        }
    }
}

/// Continue Watching's tap: finds the right episode first (resumeEpisode), then the usual sheet. Caught up with
/// nothing new = the show's page, not the finished episode over again (Dec 29).
struct ResumeSheet: View {
    @EnvironmentObject var session: Session
    let item: CWItem
    @State private var ready = false
    @State private var ep: Episode?
    @State private var watched = false   // the player closed: the show's page at the episode they're on (AJ Dec 29)
    var body: some View {
        Group {
            if watched || session.pref("cwTitlePage", false) {   // "Continue Watching opens: Episode list" (this profile)
                NavigationStack {
                    #if os(tvOS)
                    TVDetail(meta: item.meta).navigationDestination(for: Meta.self) { TVDetail(meta: $0) }
                    #else
                    DetailView(meta: item.meta, land: true).navigationDestination(for: Meta.self) { DetailView(meta: $0) }
                    #endif
                }
            } else if item.meta.type != "series" {
                StreamSheet(meta: item.meta, autoplay: true, onClosed: { watched = true })
            } else if !ready {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
                    .task { ep = await session.resumeEpisode(item); ready = true }
            } else if let ep {
                StreamSheet(meta: item.meta, season: ep.season, episode: ep.episode, autoplay: true, onClosed: { watched = true })
            } else {
                NavigationStack {
                    #if os(tvOS)
                    TVDetail(meta: item.meta).navigationDestination(for: Meta.self) { TVDetail(meta: $0) }
                    #else
                    DetailView(meta: item.meta).navigationDestination(for: Meta.self) { DetailView(meta: $0) }
                    #endif
                }
            }
        }
    }
}

struct PlayRequest: Identifiable {
    let id = UUID()
    let url: URL
    let meta: Meta
    let season: Int?
    let episode: Int?
    // "Are you still watching?" chain: consecutive fully-input-less auto-advanced
    // episodes so far (rides along because each auto-advance is a fresh PlayerView)
    var idleEps: Int = 0
    var episodes: [Episode] = []             // real episode list → season-crossing next
    var streamWindows: PlayerWindows? = nil  // chapter windows riding on the stream object
    var subtitles: [[String: Any]] = []      // the addon's ranked subtitle files for this stream
    var placeholder = false                  // "not yet available" clip → loop + re-probe + hot-swap
    var streamPath = ""                      // "/stream/<type>/<sid>.json" to re-request the list
    var fromStart = false                    // Start from beginning: opens at 0:00, no saved or server spot
    var quality: String? = nil               // "1080p" / "4K" / "CAM" of the copy, for the loading screen; nil = not known
    var anime: String? = nil                 // anime: "dub" = English audio, "sub" = Japanese + English subtitles; nil = not anime
    var resumeAtMs: Int? = nil               // another copy of the SAME title taking over mid-play: open exactly here
    // OFFLINE PLAY (iPhone Downloads, Android offlinePlay parity): the url is a LOCAL file —
    // the player skips every server lane (slot beat, /player/resume, probe, remux, v3 subs);
    // intro/credits windows + downloaded .srt files ride in on the request, captured at
    // download time. Positions still land in pstate, so CW syncs out once back online.
    var offline = false

    /// IOS_CONTRACTS §5: a stream is still a placeholder when its url is the /unavailable clip
    /// (or _downloading.mp4), its name is the ⏳ progress label, or behaviorHints.notWebReady.
    static func isPlaceholder(_ s: [String: Any]) -> Bool {
        let url = (s["url"] as? String ?? "").lowercased()
        if url.contains("/unavailable") || url.contains("_downloading.mp4") { return true }
        if (s["name"] as? String ?? "").hasPrefix("⏳") { return true }
        return ((s["behaviorHints"] as? [String: Any])?["notWebReady"] as? Bool) ?? false
    }
}
