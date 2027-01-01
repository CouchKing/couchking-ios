import SwiftUI

// Live TV (IOS_CONTRACTS §2e / Android buildLiveTv + liveRenderGuide), top → bottom:
// title + region chip · live-games banner (3-min self-refresh) · search (350ms) · category chips
// (Guide / ★ Favorites / sections / Local / 24/7 / All Channels) · body — the guide grid with
// day tabs, the ↻ recent strip, ★ favorites first then SECTION headers, a shared timeline at
// 4px/min with the current programme highlighted and a red now-line; long-press = ★ toggle.
// Staleness: pages older than 60s rebuild on foreground; the guide rebuilds on return from a tune.
struct LiveTVView: View {
    @EnvironmentObject var session: Session
    @Environment(\.scenePhase) private var scenePhase
    @State var region = ""   // USA. The country menu is gone; a country picked back then is forgotten below
    @State var chip = LiveTVView.startChip
    @State var day = 0
    @State var guide = LiveGuide()
    @State var sports: [LiveSport] = []
    @State var catalog: [Meta] = []            // Local / 24/7 / All Channels / search
    @State var q = ""
    @State var searchTask: Task<Void, Never>?
    @State var locked = false
    @State var loading = true
    @State var builtAt = 0
    @State var now = LiveTV.nowMs()
    @State var favDirty = false
    @State var favPlan: PlanKind?              // a star was asked for on a plan without Live TV: its card
    @State var tune: Meta?
    @State var upSport = "All"   // the sport pill picked on the Upcoming schedule
    @State var gamesTask: Task<Void, Never>?
    @State var creator: CreatorLive?
    /// 🔔 ids this profile has a reminder on — one shared set, so a bell set in the guide shows
    /// on the game cards too (and the other way round).
    @ObservedObject var remStore = LiveReminderStore.shared
    var reminders: Set<String> { remStore.ids }
    @State var finals: [LiveGame] = []         // today's finished games (On Now ▸ Final scores today)
    @State var showMultiview = false           // ⊞ up-to-4-channels grid (iPhone + Apple TV)
    @State var extras: [LiveChannel] = []      // Local + 24/7 line-ups for the guide (iPhone / iPad, USA)
    @State var searchOpen = false              // Jump To ▸ 🔎 Search opens the search field

    /// Live TV always opens on the Guide — iPhone, iPad, Apple TV and Mac (AJ Dec 26, Android parity).
    static var startChip: String { "Guide" }
    /// The sports master switch (Settings ▸ Live TV & Sports, synced pref `guideSports`, default
    /// on). Off = no live games, no upcoming games, no sports sections or tabs anywhere.
    var sportsOn: Bool { session.pref("guideSports", true) }
    static let sportsSections: Set<String> = ["Sports", "NFL", "NBA", "NHL", "MLB", "WNBA"]
    /// The guide as this profile should see it: sports channels drop out when sports are off.
    var shownGuide: LiveGuide {
        if sportsOn { return guide }
        var g = guide
        g.channels = g.channels.filter { !LiveTVView.sportsSections.contains($0.section) }
        return g
    }

    var searching: Bool { !q.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Just On Now · Guide on every platform (AJ Dec 26 "why all the tabs and not the new
    /// guide"). Every section — Upcoming, the sports, Favorites, Local, 24/7 — lives inside the
    /// guide and its Jump To list, same as the TV app.
    var chips: [String] { ["On Now", "Guide"] }
    var catalogChip: Bool { ["Local", "24/7", "All Channels"].contains(chip) }
    /// Country dropdown: the full list the server sends in guide.json (France, Germany, India,
    /// Australia, …), falling back to the baked USA/UK/Canada only until the guide loads.
    var regionOptions: [LiveRegion] {
        guide.regions.isEmpty ? LiveTV.regions : guide.regions
    }

    #if os(tvOS)
    @Namespace var liveNS
    // Apple TV page (TV/LiveTV+TV.swift): where the remote is, and the drawn guide's bridge
    @FocusState var tvFocus: TVLiveFocus?
    @State var tvGridLock = false              // the remote is inside the drawn guide
    @State var tvHeaders: [String] = []        // the guide's sections, for Jump To
    @State var tvProxy = GuideCanvasProxy()
    @State var tvSearchOn = false              // Jump To ▸ 🔎 Search
    #elseif os(macOS)
    @FocusState var deskSearchFocus: Bool      // Jump To ▸ 🔎 Search puts the caret in the search box
    #endif

    var body: some View {
        platformPage
            .ckFullScreenCover(item: $tune, onDismiss: { Task { await afterTune() } }) { c in LiveTuneView(channel: c) }
            .planCover($favPlan)
            .task(id: "\(session.catalogs.count)|\(session.currentProfile)") { await build(force: false) }
            .onChange(of: scenePhase) { ph in
                // rebuild any Live TV page older than 60s on foreground resume
                if ph == .active, LiveTV.nowMs() - builtAt > 60_000 { Task { await build(force: false) } }
            }
            // a channel was starred on another device: same guide, new favorites
            .onChange(of: session.liveFavsMoved) { _ in
                Task { if case .ok(let g) = await LiveTV.guide(session, region: region, force: true) { guide = g } }
            }
            .onChange(of: q) { v in
                searchTask?.cancel()
                if v.trimmingCharacters(in: .whitespaces).isEmpty { catalog = []; return }
                searchTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    await runSearch()
                }
            }
            .onAppear { UserDefaults.standard.removeObject(forKey: "liveRegion"); startGamesLoop() }
            .onDisappear { gamesTask?.cancel(); gamesTask = nil }
    }

    /// Apple TV = the Firestick page (TV/LiveTV+TV.swift), Mac = the desktop page
    /// (Mac/LiveTV+Desk.swift), iPhone = the phone page below.
    @ViewBuilder var platformPage: some View {
        #if os(tvOS)
        tvPage
        #elseif os(macOS)
        deskPage
        #else
        phonePage
        #endif
    }

    #if os(iOS)
    /// The Guide is the whole page: no search results, no plan card in the way.
    private var guideFills: Bool { !locked && !searching && chip == "Guide" && ckUseGuideV3 }

    var phonePage: some View {
        NavigationStack {
            GeometryReader { geo in
                Group {
                    if guideFills { guidePage(geo.size) } else { scrollPage(geo.size) }
                }
                .environment(\.ckGuideWidth, geo.size.width)
                .environment(\.ckGuideHeight, geo.size.height)   // guide v3 canvas viewport
            }
            .ignoresSafeArea(.keyboard, edges: guideFills ? .bottom : [])   // the keyboard covers the guide, it doesn't squeeze it (search results still move up)
            .background(Theme.bg)
            .navigationTitle("")   // no "Live TV" headline and no country menu (AJ Dec 29): the search box leads the page
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $q, isPresented: $searchOpen, placement: .navigationBarDrawer(displayMode: .always), prompt: "Channels & shows airing soon")
            .onSubmit(of: .search) { searchTask?.cancel(); Task { await runSearch() } }
            .fullScreenCover(isPresented: $showMultiview) { MultiviewView() }
        }
    }

    /// THE GUIDE PAGE DOES NOT SCROLL (Dec 31, AJ "cramped down and scrolling is odd"; Android pins the page and
    /// sizes the guide to what is left of the screen). It used to sit inside the page's own up-and-down scroller
    /// at a guessed height: the page moved under the finger as well as the guide, and with the recent strip
    /// showing the last rows hung off the bottom. Now the buttons stay put and the guide gets every point below them.
    private func guidePage(_ size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // a phone on its side has no room for the banner
            if let c = creator, size.height >= 420 { CreatorBanner(info: c) }   // 🔴 only when AJ is live
            chipsRow
            if guide.channels.isEmpty && loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GuideV3Panel(guide: shownGuide, day: $day, now: now,
                             onTune: { tuneChannel($0) },
                             onFav: { toggleFav($0) },
                             full: true, extras: region.isEmpty ? extras : [], fill: true)
            }
        }
        .padding(.top, 8)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private func scrollPage(_ size: CGSize) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                    if locked {
                        lockedPanel
                    } else {
                        if !searching, let c = creator { CreatorBanner(info: c) }   // 🔴 only when AJ is live
                        // LIVE NOW strips hidden on the Guide view (Android/web parity, Nov 14):
                        // the v3 canvas carries its own 🔴 per-sport live sections, so the strips
                        // stacked above it were the same games twice (AJ Nov 15 "wtf").
                        // top banner suppressed on Guide (canvas has its own red sections) AND on
                        // the dedicated 📅 Upcoming tab (it would double the upcoming strip).
                        if !searching && !(chip == "Guide" && ckUseGuideV3) && chip != "📅 Upcoming" && chip != "On Now" { gamesBanner }
                        if !searching { chipsRow }
                        if searching { searchResults }
                        else if chip == "On Now" { onNowPanel }
                        else if chip == "Guide" {
                            // the drawn guide has its own page (guidePage); this is the old grid, kept
                            // for the day ckUseGuideV3 is switched off
                            GuideGrid(guide: shownGuide, day: $day, now: now,
                                      onTune: { tuneChannel($0) },
                                      onFav: { toggleFav($0) })
                        }
                        else if chip == "★ Favorites" { channelList(guide.favChannels, empty: "Long-press a channel to add it here.") }
                        else if chip == "📅 Upcoming" { upcomingPanel }
                        else if catalogChip { catalogList }
                        else { channelList(sortedSection(guide.channels.filter { $0.section == chip }), empty: "Nothing in this section right now.") }
                        if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 30) }
                    }
                }
                .padding(.vertical, 8)
                .frame(width: size.width, alignment: .leading)
            }
    }
    #endif

    /// Region-aware games (web/Firestick keep()): Fútbol rides with the UK view; USA / UK / CA
    /// each see the games on their own channels — live strips and upcoming both.
    var regionSports: [LiveSport] {
        guard sportsOn else { return [] }   // sports switched off in Settings = no games anywhere
        let want = region.isEmpty ? "US" : region
        return sports.compactMap { sp in
            let keep: (LiveGame) -> Bool = { g in sp.sport == "Fútbol" ? want == "UK" : g.rg == want }
            let l = sp.live.filter(keep), so = sp.soon.filter(keep)
            return l.isEmpty && so.isEmpty ? nil : LiveSport(sport: sp.sport, emoji: sp.emoji, live: l, soon: so)
        }
    }

    // MARK: pieces

    var lockedPanel: some View {
        PlanCardView(kind: session.isExpired ? .over : .live)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity).padding(.top, 60)
    }

    /// 📅 Upcoming tab (AJ Dec 8 "do iphone as all"): every sport's live + upcoming games,
    /// grouped by sport, newest-first — the dedicated chip, web/Android parity. Live games lead
    /// their sport's strip, then the next games.
    @ViewBuilder var upcomingPanel: some View {
        #if os(iOS)
        if Platform.isPhone { upcomingSchedule } else { upcomingStrips }
        #else
        upcomingStrips
        #endif
    }

    #if os(iOS)
    /// UPCOMING = A SCHEDULE on iPhone / iPad (AJ Dec 30 "upcoming on mobile and web is bad"; the web page's twin):
    /// one list in time order under Today / Tomorrow / the day. Each game is a full row: start time on this
    /// device's clock, both teams by full name with logos, the channel (tap it to watch now), a bell. Tap the
    /// row = remind me / cancel. Sport pills on top.
    @ViewBuilder var upcomingSchedule: some View {
        let all = regionSports.flatMap { sp in sp.soon.map { EmojiGame(emoji: sp.emoji, game: $0) } }.sorted { $0.game.s < $1.game.s }
        let names = regionSports.filter { !$0.soon.isEmpty }.map(\.sport)
        let pick = names.contains(upSport) ? upSport : "All"
        let list = all.filter { pick == "All" || $0.game.sport == pick }
        if all.isEmpty {
            if !loading { Text("No upcoming games right now.").foregroundStyle(.secondary).padding(24) }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(["All"] + names, id: \.self) { n in
                        Button { upSport = n } label: {
                            Text(n).font(.subheadline.bold()).padding(.horizontal, 14).padding(.vertical, 7)
                                .background(n == pick ? Theme.accent : Theme.panel, in: Capsule()).foregroundStyle(.white)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, Platform.gutter)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, eg in
                    let day = LiveTVView.upDay(eg.game.s)
                    if i == 0 || LiveTVView.upDay(list[i - 1].game.s) != day {
                        Text(day).font(.headline).padding(.top, i == 0 ? 4 : 12)
                    }
                    upcomingRow(eg)
                }
            }.padding(.horizontal, Platform.gutter)
        }
    }
    static func upDay(_ ms: Int) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000), cal = Calendar.current
        if d < Date() || cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "EEEE, MMM d"
        return f.string(from: d)
    }
    static func upFmt(_ pattern: String, _ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = pattern
        return f.string(from: d)
    }
    func upcomingRow(_ eg: EmojiGame) -> some View {
        let g = eg.game
        let on = reminders.contains(LiveTV.gameRemID(g))
        let d = Date(timeIntervalSince1970: Double(g.s) / 1000)
        let mins = Int((d.timeIntervalSinceNow / 60).rounded(.up))
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(LiveTVView.upFmt("h:mm", d)).font(.headline)
                Text(LiveTVView.upFmt("a", d)).font(.caption2).foregroundStyle(.secondary)
                if mins >= 1 && mins <= 60 { Text("in \(mins) min").font(.caption2).foregroundStyle(Theme.gold) }
            }.frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                if g.teams.count == 2 {
                    ForEach(0..<2, id: \.self) { i in
                        HStack(spacing: 8) {
                            AsyncImage(url: URL(string: g.teams[i].logo)) { img in
                                img.resizable().aspectRatio(contentMode: .fit)
                            } placeholder: { Color.clear }
                            .frame(width: 22, height: 22)
                            Text(g.teams[i].full).font(.subheadline).lineLimit(2)
                        }
                    }
                } else { Text(g.t).font(.subheadline).lineLimit(2) }
                Text("\(eg.emoji) \(g.sport)").font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Button { tune = g.meta } label: {
                    Text(g.ch).font(.caption.bold()).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Theme.panel, in: Capsule()).foregroundStyle(.white)
                }.buttonStyle(.plain).frame(maxWidth: 130, alignment: .trailing)
                .accessibilityLabel("Watch \(g.ch) now")
                if g.feeds.count > 1 { Text("+\(g.feeds.count - 1) more").font(.caption2).foregroundStyle(.secondary) }
            }
            Image(systemName: on ? "bell.fill" : "bell").foregroundStyle(on ? Theme.gold : Color.secondary).frame(width: 30)
                .accessibilityLabel(on ? "Reminder on" : "Remind me")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { toggleReminder(g) }
    }
    #endif

    @ViewBuilder var upcomingStrips: some View {
        let sports = regionSports.filter { !$0.live.isEmpty || !$0.soon.isEmpty }
        if sports.isEmpty && !loading {
            Text("No live or upcoming games right now.").foregroundStyle(.secondary).padding(24)
        }
        ForEach(sports) { sp in
            let games = sp.live + sp.soon.sorted { $0.s < $1.s }
            gameStrip(title: "\(sp.emoji) \(sp.sport)", games: Array(games.prefix(40)), live: !sp.live.isEmpty)
        }
    }

    /// Per-sport red "LIVE NOW" strips + one "📅 Upcoming games" strip (games.json).
    @ViewBuilder var gamesBanner: some View {
        // REGION-FILTERED (the raw list leaked Fútbol/Europe into the US view AND its flood
        // pushed real US games past the cap — AJ "upcoming games have europe games… we are
        // missing games"). regionSports = the same keep() rule web/Firestick apply.
        let live = regionSports.filter { !$0.live.isEmpty }
        let soon = regionSports.flatMap(\.soon).sorted { $0.s < $1.s }
        if !live.isEmpty || !soon.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(live) { sp in
                    gameStrip(title: "LIVE NOW · \(sp.emoji) \(sp.sport)", games: sp.live, live: true)
                }
                if !soon.isEmpty { gameStrip(title: "📅 Upcoming games", games: Array(soon.prefix(40)), live: false) }
            }
        }
    }

    func gameStrip(title: String, games: [LiveGame], live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.bold())
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(live ? Color.red : Theme.panel, in: Capsule())
                .foregroundStyle(.white)
                .padding(.horizontal, Platform.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Platform.isTV ? 40 : 8) {
                    ForEach(games) { g in
                        let hasRem = !live && reminders.contains(LiveTV.gameRemID(g))
                        Button { tune = g.meta } label: {
                            HStack(spacing: 8) {
                                AsyncImage(url: URL(string: g.logo)) { img in
                                    img.resizable().aspectRatio(contentMode: .fit)
                                } placeholder: { Image(systemName: "sportscourt").foregroundStyle(.secondary) }
                                .frame(width: 36, height: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((hasRem ? "🔔 " : "") + (live && !g.score.isEmpty ? g.score : g.t)).font(.caption.bold()).lineLimit(1)
                                    // WHEN leads and is bright — long channel names were eating
                                    // the kickoff time ("can't see when they're playing")
                                    if live {
                                        Text((g.score.isEmpty || g.clock.isEmpty ? "" : g.clock + " · ") + g.ch).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    } else {
                                        HStack(spacing: 4) {
                                            Text(g.when).font(.caption2.bold()).foregroundStyle(Theme.gold)
                                            Text("· " + g.ch).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .padding(8).frame(width: 210, alignment: .leading)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(live ? Color.red.opacity(0.7) : (hasRem ? Theme.gold.opacity(0.8) : .clear), lineWidth: 1))
                        }
                        .ckTile()
                        // UPCOMING games get a reminder toggle on long-press (Android parity):
                        // the server pushes ~10 min before kickoff to every device on this profile.
                        .ckGameReminderMenu(show: !live, on: hasRem) { toggleReminder(g) }
                        .ckGameFeedsMenu(live ? g : nil) { tune = $0 }
                    }
                }
                .padding(.horizontal, Platform.gutter)
                .padding(.vertical, Platform.isTV ? 36 : 0)   // room for the focus lift
            }
            .ckFocusSection()
        }
    }

    #if os(iOS)
    /// iPhone / iPad: two big buttons, nothing else (TV top row parity).
    var chipsRow: some View {
        HStack(spacing: 10) {
            ForEach(chips, id: \.self) { c in
                Button { setChip(c) } label: {
                    Text(c).font(.subheadline.bold())
                        .frame(maxWidth: 220).padding(.vertical, 10)
                        .background(chip == c ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(chip == c ? .white : .primary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Platform.gutter)
    }
    #else
    var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.self) { c in
                    Button(c) { setChip(c) }
                        .font(.caption).padding(.horizontal, 12).padding(.vertical, 7)
                        .background(chip == c ? Theme.accent : Theme.card, in: Capsule())
                        .foregroundStyle(chip == c ? .white : .primary)
                }
            }
            .padding(.horizontal, Platform.gutter)
            .padding(.vertical, Platform.isTV ? 36 : 0)   // room for the focus lift
        }
        .ckFocusSection()
    }
    #endif

    /// Sports-family ordering (AJ Dec 8 "whats live now at the top… mainstream stuff first" —
    /// web/Android parity): in Sports and the league sections, a channel with a game ON RIGHT
    /// NOW floats up, then the big national networks, then the rest by name. Other sections keep
    /// their natural order.
    func sortedSection(_ list: [LiveChannel]) -> [LiveChannel] {
        guard ["Sports", "NFL", "NBA", "MLB", "NHL", "WNBA"].contains(chip) else { return list }
        let mainRx = try? NSRegularExpression(pattern: "\\b(espn\\d?|fox ?sports ?\\d?|fs\\d|nbc ?sports?|cbs ?sports?|abc|tnt|tbs|nfl network|nba tv|mlb network|nhl network|btn|sec network|acc ?network|golf channel)\\b", options: .caseInsensitive)
        let teamRx = try? NSRegularExpression(pattern: "^(NFL|NBA|MLB|NHL|WNBA):", options: .caseInsensitive)
        func hit(_ rx: NSRegularExpression?, _ s: String) -> Bool {
            guard let rx = rx else { return false }
            return rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        // Dec 25 (AJ "what's live now should go to the top… both sides… the big networks"):
        // "live" comes from the server's lv flag — the old title guess ("vs", "@") also matched
        // every "Next: A @ B" row, so nothing really floated. A league chip also pulls in other
        // channels carrying that league's live game (ESPN during an NBA game); Sports pulls in
        // every live game. Both team feeds sit together, then the networks, then the rest in
        // the server's order (soonest game first). Same rule as Android TV + web.
        let pulled = guide.channels.filter {
            $0.lv && $0.section != chip && $0.section != "Recently Watched" && (chip == "Sports" || $0.lg == chip)
        }
        var seen = Set<String>()
        var all: [LiveChannel] = []
        for c in pulled + list where seen.insert(c.id).inserted { all.append(c) }
        var idx: [String: Int] = [:]
        for (i, c) in all.enumerated() { idx[c.id] = i }
        func gk(_ c: LiveChannel) -> String {
            let t = c.now(now)?.t ?? ""
            return String(t.drop(while: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }))
        }
        var gOrder: [String] = []
        for c in all where c.lv { let k = gk(c); if !gOrder.contains(k) { gOrder.append(k) } }
        let liveL = all.filter { $0.lv }.sorted { a, b in
            let ga = gOrder.firstIndex(of: gk(a)) ?? 0, gb = gOrder.firstIndex(of: gk(b)) ?? 0
            if ga != gb { return ga < gb }
            let ta = hit(teamRx, a.name) ? 0 : 1, tb = hit(teamRx, b.name) ? 0 : 1
            if ta != tb { return ta < tb }
            return (idx[a.id] ?? 0) < (idx[b.id] ?? 0)
        }
        var rest = all.filter { !$0.lv }
        if chip == "Sports" {
            rest.sort { a, b in
                let ma = hit(mainRx, a.name) ? 0 : 1, mb = hit(mainRx, b.name) ? 0 : 1
                if ma != mb { return ma < mb }
                return (idx[a.id] ?? 0) < (idx[b.id] ?? 0)
            }
        }
        return liveL + rest
    }

    @ViewBuilder func channelList(_ list: [LiveChannel], empty: String) -> some View {
        if list.isEmpty && !loading {
            Text(empty).foregroundStyle(.secondary).padding(24)
        }
        ForEach(list) { ch in
            ChannelRow(name: ch.name, logo: ch.logo, now: ch.now(now)?.t ?? "",
                       next: ch.next(now).map { "Next: \($0.t) · \(LiveTV.clock($0.s))" } ?? "",
                       fav: guide.favs.contains(ch.id))
                .liveTap({ tuneChannel(ch) }, fav: { toggleFav(ch) }, isFav: guide.favs.contains(ch.id))
                .padding(.horizontal, Platform.gutter)
        }
    }

    @ViewBuilder var catalogList: some View {
        if catalog.isEmpty && !loading {
            Text("Nothing here right now.").foregroundStyle(.secondary).padding(24)
        }
        ForEach(catalog) { m in
            ChannelRow(name: m.name, logo: m.poster ?? m.logo ?? "", now: m.description ?? "", next: "",
                       fav: guide.favs.contains(m.id.replacingOccurrences(of: "cklive:", with: "")))
                .liveTap({ tune = m },
                         fav: { toggleFavId(m.id.replacingOccurrences(of: "cklive:", with: ""), channel: nil) },
                         isFav: guide.favs.contains(m.id.replacingOccurrences(of: "cklive:", with: "")))
                .padding(.horizontal, Platform.gutter)
        }
    }

    @ViewBuilder var searchResults: some View {
        if catalog.isEmpty && !loading {
            Text("No channels or shows match.").foregroundStyle(.secondary).padding(24)
        }
        ForEach(catalog) { m in
            ChannelRow(name: m.name, logo: m.poster ?? m.logo ?? "", now: m.description ?? "", next: "", fav: false)
                .liveTap({ tune = m })
                .padding(.horizontal, Platform.gutter)
        }
    }

    // MARK: actions

    func setChip(_ c: String) {
        chip = c
        UserDefaults.standard.set(c, forKey: "liveChip")
        if catalogChip { Task { await loadCatalog() } }
    }

    func tuneChannel(_ ch: LiveChannel) { tune = ch.meta(now) }

    func toggleFav(_ ch: LiveChannel) { toggleFavId(ch.id, channel: ch) }

    /// Long-press ★ toggle: patch locally so the star shows instantly, then POST the desired state.
    /// favGate = the Android 1.2s per-channel debounce (fav POSTs fired in identical pairs,
    /// sometimes add-then-remove, silently un-starring — GuideCanvas.favToggle, Nov 14).
    /// NO FAVORITES WITHOUT LIVE TV (AJ Dec 31): while the guide is look-only the star stays as it
    /// is and the plan card comes up, the same one a channel gets. The server is asked once more
    /// first, so someone who has just added Live TV gets their star.
    /// A star the server did not save (refused, or no answer) is put back.
    /// Returns whether the star changed right now.
    @discardableResult
    func toggleFavId(_ id: String, channel: LiveChannel?) -> Bool {
        guard LiveTV.favGate(id) else { return false }
        if LiveTV.lookOnly(session) {
            Task {
                if let k = await LiveTV.noPlay(session) { favPlan = k } else { setFavId(id, channel: channel) }
            }
            return false
        }
        setFavId(id, channel: channel)
        return true
    }
    private func setFavId(_ id: String, channel: LiveChannel?) {
        let on = !guide.favs.contains(id)
        let ch = channel ?? (guide.channels + guide.favChannels).first { $0.id == id }
        let put: (Bool) -> Void = { on in
            guide.favs.removeAll { $0 == id }
            guide.favChannels.removeAll { $0.id == id }
            if on { guide.favs.append(id); if let ch { guide.favChannels.append(ch) } }
            LiveTV.patchFav(profile: LiveTV.profile(session), region: region, id: id, on: on, channel: ch)
        }
        put(on)
        favDirty = true
        Task {
            if await LiveTV.setFav(session, id: id, on: on) { return }
            if guide.favs.contains(id) == on { put(!on) }   // not saved, and not changed again since
        }
    }

    /// Build the page (Android liveRenderGuide): guide + games, stamped for the 60s staleness rule.
    func build(force: Bool) async {
        creator = await session.creatorLive()   // 🔴 fresh each open; nil when AJ is offline
        guard session.catalogs.contains(where: { $0.isLive }) else { loading = false; return }
        loading = true
        now = LiveTV.nowMs()
        switch await LiveTV.guide(session, region: region, force: force) {
        // device clock for `now` — it's what the user compares the red line against (the
        // server `at` stamp went stale between refreshes and read as "the red bar is behind")
        case .ok(let g): guide = g; locked = false
        case .locked: locked = true
        case .failed: break
        }
        if !locked && guide.channels.isEmpty {
            // no guide but a catalog: the catalog's single cklive:upgrade meta = locked plan
            let list = await LiveTV.catalog(session)
            if list.count == 1 && list[0].id == "cklive:upgrade" { locked = true }
        }
        sports = await LiveTV.games(session)
        finals = await LiveTV.finals(session)
        await remStore.load(session)   // 🔔 which upcoming games / programmes already have one
        if catalogChip { await loadCatalog() }
        builtAt = LiveTV.nowMs()
        loading = false
        // Local + 24/7 join the guide AFTER it has painted (big list, parsed off the main thread)
        if !locked && region.isEmpty { extras = await LiveTV.guideX(session) }
    }

    /// Long-press an upcoming game → set/cancel its reminder. Optimistic: flip the 🔔 instantly,
    /// POST the desired state, roll back if the server rejects (matches Android's toggle + flash).
    func toggleReminder(_ g: LiveGame) {
        Task {
            _ = await remStore.toggle(session, id: LiveTV.gameRemID(g), title: g.t, startMs: g.s, kind: "game", ch: g.ch)
        }
    }

    /// Back from the player: freeze-and-rebuild the guide centered on NOW; refetch favs +
    /// recent when the in-player ★ / channel-hop set the dirty flag.
    func afterTune() async {
        now = LiveTV.nowMs()
        let force = favDirty
        favDirty = false
        await build(force: force)
    }

    func loadCatalog() async {
        loading = true
        catalog = await LiveTV.catalog(session, genre: chip == "All Channels" ? "" : chip)
        loading = false
    }

    func runSearch() async {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        let r = await LiveTV.catalog(session, search: query)
        if q.trimmingCharacters(in: .whitespaces) == query { catalog = r }   // ignore stale response
    }

    /// The games banner self-refreshes every 3 minutes (never served stale) — every minute while
    /// On Now is showing, and every 30 seconds while any game is live, so scores, the clock and
    /// the down & distance keep up. The clock — red now-line, LIVE highlights — ticks with it so
    /// the guide tracks real time while you sit on it instead of freezing at open.
    func startGamesLoop() {
        gamesTask?.cancel()
        gamesTask = Task {
            var sinceGames = 0, sinceSlow = 0   // seconds
            while !Task.isCancelled {
                let step = sports.contains(where: { !$0.live.isEmpty }) ? 30 : 60
                try? await Task.sleep(for: .seconds(step))
                guard !Task.isCancelled else { return }
                now = LiveTV.nowMs()
                sinceGames += step; sinceSlow += step
                let onNow = chip == "On Now"
                if step == 30 || onNow || sinceGames >= 180 {
                    sinceGames = 0
                    sports = await LiveTV.games(session)
                    finals = await LiveTV.finals(session)
                }
                // the slower things: AJ's stream popping in / dropping off, and the 🔔 set
                if sinceSlow >= (onNow ? 60 : 180) {
                    sinceSlow = 0
                    if onNow { creator = await session.creatorLive() }
                    await remStore.load(session)
                }
            }
        }
    }
}

extension View {
    /// Long-press reminder toggle for an UPCOMING game tile (no-op for a live game). Uses the
    /// system contextMenu so it coexists with the horizontal scroll — a plain long-press gesture
    /// would steal the pan (same reason channel ★ uses a context menu, not onLongPressGesture).
    @ViewBuilder func ckGameReminderMenu(show: Bool, on: Bool, _ toggle: @escaping () -> Void) -> some View {
        if show {
            self.ckMenu {
                Button(on ? "Cancel reminder" : "Remind me ~10 min before",
                       systemImage: on ? "bell.slash" : "bell") { toggle() }
            }
        } else { self }
    }

    /// Hold / right-click a game that other channels carry too (home, away, backups): the list
    /// of them, each one tunes (Android showGameFeedPicker). A game on one channel gets no menu.
    @ViewBuilder func ckGameFeedsMenu(_ g: LiveGame?, tune: @escaping (Meta) -> Void) -> some View {
        if let g, g.feeds.count > 1 {
            self.ckMenu {
                Text(g.alsoOnTitle)
                ForEach(g.feeds) { f in Button(f.text) { tune(g.meta(f)) } }
            }
        } else { self }
    }
}

/// Channel row (Android liveRow): logo, name, ★, LIVE badge, now-playing + next line.
struct ChannelRow: View {
    let name: String, logo: String, now: String, next: String, fav: Bool
    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: logo)) { img in
                img.resizable().aspectRatio(contentMode: .fit)
            } placeholder: { Image(systemName: "tv").foregroundStyle(.secondary) }
            .frame(width: 64, height: 40)
            .padding(6)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if fav { Text("★").font(.caption).foregroundStyle(.yellow) }
                    Text(name).font(.subheadline.bold()).lineLimit(1)
                    Text("LIVE").font(.system(size: 9, weight: .heavy))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.red, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                }
                if !now.isEmpty { Text(now).font(.caption).lineLimit(1) }
                if !next.isEmpty { Text(next).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Image(systemName: "play.fill").foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

// MARK: - guide grid

/// The guide grid (Android liveRenderGuide): day tabs, ↻ recent strip, ★ favorites first then
/// SECTION headers, a fixed channel column + a shared horizontal timeline (4px/min) with the
/// current programme highlighted and a 2px red now-line. Rows are lazy; the timeline pans with
/// one shared offset so every row and the pinned tick header stay aligned.
/// The Live page's exact viewport width — the guide sizes its timeline off this so the
/// channel column can never be pushed off-screen by the (72h-wide) virtual timeline.
private struct CKGuideWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 393 }
extension EnvironmentValues {
    var ckGuideWidth: CGFloat {
        get { self[CKGuideWidthKey.self] }
        set { self[CKGuideWidthKey.self] = newValue }
    }
}

struct GuideGrid: View {
    let guide: LiveGuide
    @Binding var day: Int
    let now: Int
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel) -> Void
    @State private var scrollX: CGFloat = 0
    @State private var dragStart: CGFloat? = nil
    @Environment(\.ckGuideWidth) private var pageW
    /// The visible timeline strip: page − gutter − channel column. EVERY row and the tick
    /// header clip to exactly this, so the 17,000pt virtual timeline can't shove the
    /// channel column off-screen (AJ: "can't see the channels on the left").
    private var timelineW: CGFloat { max(120, pageW - Platform.gutter - Self.colW) }

    // 10-foot TV needs bigger blocks; the desktop sits in between (Firestick / Electron guide).
    static let pxPerMin: CGFloat = Platform.isTV ? 10 : (Platform.isMac ? 6 : 4)
    static let colW: CGFloat = Platform.isTV ? 200 : (Platform.isMac ? 140 : 96)
    static let rowH: CGFloat = Platform.isTV ? 90 : (Platform.isMac ? 60 : 56)
    /// Apple TV timeline width (1920pt screen − safe-area gutters − channel column). Blocks are
    /// laid out inside this fixed width so focus frames stay exact.
    static let tvTimelineW: CGFloat = 1920 - 2 * 60 - 200

    private var dayStart: Int { LiveTV.dayStart(day, now: now) }
    private var windowMs: Int { (day == 0 ? 72 : 24) * 3_600_000 }
    private var windowW: CGFloat { CGFloat(windowMs / 60_000) * Self.pxPerMin }

    enum Line: Identifiable {
        case header(String), channel(LiveChannel)
        var id: String {
            switch self { case .header(let t): return "h:" + t; case .channel(let c): return "c:" + c.id }
        }
    }
    private var lines: [Line] {
        var out: [Line] = []
        let favs = Set(guide.favs)
        // favorited channels OUTSIDE the default lineup (locals, UK/CA — kept off the grid by
        // design): the server ships them WHOLE in favChannels exactly for this — merge them
        // into the list BEFORE splitting fav/rest, or a starred local saved fine but never
        // showed in ★ FAVORITES (Android Nov 14 merge).
        var all = guide.channels
        var seen = Set(all.map(\.id))
        for fc in guide.favChannels where favs.contains(fc.id) && !seen.contains(fc.id) {
            all.append(fc); seen.insert(fc.id)
        }
        let favList = all.filter { favs.contains($0.id) }
        if !favList.isEmpty { out.append(.header("★ FAVORITES")); out += favList.map { .channel($0) } }
        var bySection: [String: [LiveChannel]] = [:]
        var order: [String] = []
        for c in all where !favs.contains(c.id) {
            if bySection[c.section] == nil { order.append(c.section) }
            bySection[c.section, default: []].append(c)
        }
        for s in order {
            if !s.isEmpty { out.append(.header(s.uppercased())) }
            out += (bySection[s] ?? []).map { .channel($0) }
        }
        return out
    }
    private var recent: [LiveChannel] {
        guide.recent.compactMap { id in (guide.channels + guide.favChannels).first { $0.id == id } }
    }

    var body: some View {
        // day tabs (session-only, always opens on Today)
        HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { d in
                Button(LiveTV.dayLabel(d, now: now)) { day = d; scrollX = 0 }
                    .font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(day == d ? Theme.panel : .clear, in: Capsule())
                    .overlay(Capsule().stroke(day == d ? Theme.accent : Theme.card, lineWidth: 1))
                    .foregroundStyle(.primary)
            }
            #if os(macOS)
            Spacer()
            Button { shift(-1) } label: { Label("Earlier", systemImage: "chevron.left") }
            Button { shift(1) } label: { Label("Later", systemImage: "chevron.right") }
            #endif
        }
        .padding(.horizontal, Platform.gutter)
        if !recent.isEmpty && day == 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("↻ Continue watching").font(.caption.bold()).padding(.horizontal, Platform.gutter)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: Platform.isTV ? 40 : 8) {
                        ForEach(recent) { ch in
                            Button { onTune(ch) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ch.name).font(.caption.bold()).lineLimit(1)
                                    Text(ch.now(now)?.t ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(8).frame(width: 150, alignment: .leading)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .ckTile()
                        }
                    }
                    .padding(.horizontal, Platform.gutter)
                    .padding(.vertical, Platform.isTV ? 36 : 0)   // room for the focus lift
                }
                .ckFocusSection()
            }
        }
        if guide.channels.isEmpty {
            Text("No guide right now — pull to refresh.").foregroundStyle(.secondary).padding(24)
        }
        Section(header: tickHeader.background(Theme.bg)) {
            LazyVStack(spacing: 2) {
                ForEach(lines) { line in
                    switch line {
                    case .header(let t):
                        Text(t).font(.caption.bold()).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Platform.gutter).padding(.top, 8)
                    case .channel(let ch):
                        GuideRow(channel: ch, dayStart: dayStart, windowW: windowW, now: now, scrollX: scrollX,
                                 isFav: guide.favs.contains(ch.id),
                                 onTune: { onTune(ch) }, onFav: { onFav(ch) },
                                 onFocusX: { x in scrollX = min(max(0, x - 120), max(0, windowW - timelineW)) },
                                 timelineW: timelineW)
                    }
                }
            }
        }
        #if !os(tvOS)
        // horizontal pan of the shared timeline; vertical drags still scroll the page
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { g in
                    if dragStart == nil {
                        guard abs(g.translation.width) > abs(g.translation.height) else { return }
                        dragStart = scrollX
                    }
                    guard let d = dragStart else { return }
                    scrollX = min(max(0, d - g.translation.width), max(0, windowW - timelineW))
                }
                .onEnded { g in
                    // fling: glide to where the gesture was headed (bare drags felt janky)
                    guard let d = dragStart else { return }
                    let target = min(max(0, d - g.predictedEndTranslation.width), max(0, windowW - timelineW))
                    dragStart = nil
                    withAnimation(.easeOut(duration: 0.5)) { scrollX = target }
                }
        )
        #endif
    }

    /// Mac: step the shared timeline by an hour (the desktop guide's ◀ ▶).
    private func shift(_ hours: CGFloat) {
        scrollX = min(max(0, scrollX + hours * 60 * Self.pxPerMin), max(0, windowW - 260))
    }

    /// Pinned header: date + scroll-synced half-hour ticks + the now-line.
    private var tickHeader: some View {
        HStack(spacing: 0) {
            Text(LiveTV.day(dayStart, "EEE MMM d")).font(.caption2.bold())
                // inset INSIDE colW — padding after .frame widened this cell to colW+14,
                // shifting every tick 14pt right of the rows' blocks/now-line (AJ: "channels
                // start and end slightly before the time, red bar looks behind")
                .padding(.leading, 14).frame(width: Self.colW, height: 26, alignment: .leading)
            ZStack(alignment: .topLeading) {
                // only the ticks inside the visible strip — offscreen ones aren't laid out
                ForEach(0..<(windowMs / 1_800_000), id: \.self) { i in
                    let x = CGFloat(i * 30) * Self.pxPerMin - scrollX
                    if x > -80 && x < timelineW {
                        // desktop's .epg-tick: a boundary line AT the slot time, label just
                        // right of it — without the line the label text was the only cue
                        // and the whole grid read as shifted
                        Rectangle().fill(Theme.card).frame(width: 1, height: 10)
                            .offset(x: x, y: 14)
                        Text(LiveTV.clock(dayStart + i * 1_800_000)).font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .offset(x: x + 3)
                    }
                }
                // (no red now-tick up here — it read as a glitch on the date row (AJ);
                // the rows below still carry the now-line)
            }
            .frame(width: timelineW, height: 26, alignment: .leading).clipped()
        }
        .padding(.leading, Platform.gutter)
        .background(Theme.bg)
    }
}

/// One guide row: fixed channel cell + that channel's programme blocks on the shared timeline.
struct GuideRow: View {
    let channel: LiveChannel
    let dayStart: Int
    let windowW: CGFloat
    let now: Int
    let scrollX: CGFloat
    var isFav = false
    let onTune: () -> Void
    let onFav: () -> Void
    var onFocusX: ((CGFloat) -> Void)? = nil
    var timelineW: CGFloat = 300

    private var dayEnd: Int { dayStart + Int(windowW / GuideGrid.pxPerMin) * 60_000 }
    private var progs: [LiveProg] { channel.progs.filter { $0.e > dayStart && $0.s < dayEnd } }
    // fractional minutes — Int division truncated up to 59s (~4px) off every edge
    private func x(_ ms: Int) -> CGFloat { CGFloat(ms - dayStart) / 60_000 * GuideGrid.pxPerMin }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                AsyncImage(url: URL(string: channel.logo)) { img in
                    img.resizable().aspectRatio(contentMode: .fit)
                } placeholder: { Image(systemName: "tv").foregroundStyle(.secondary) }
                .frame(width: GuideGrid.colW * 0.58, height: GuideGrid.rowH * 0.5)
                Text(channel.name).font(.system(size: Platform.isTV ? 16 : 10, weight: .medium))
                    .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                    .padding(.horizontal, 2)
            }
            .frame(width: GuideGrid.colW, height: GuideGrid.rowH)
            .background(Theme.panel)
            .contentShape(Rectangle())
            .liveTap(onTune, fav: onFav, isFav: isFav)
            timeline
        }
        .padding(.leading, Platform.gutter)
    }

    #if os(tvOS)
    /// Apple TV: every visible programme is a focusable block laid out (not offset) inside a
    /// fixed-width timeline; focusing one scrolls the shared timeline to it (Firestick guide).
    private var timeline: some View {
        let right = scrollX + GuideGrid.tvTimelineW
        return ZStack(alignment: .leading) {
            ForEach(progs.filter { x($0.e) > scrollX && x($0.s) < right }, id: \.self) { p in
                let vx0 = max(x(p.s), scrollX)
                let vx1 = min(x(p.e), right)
                GuideBlock(prog: p, live: p.s <= now && now < p.e, width: max(8, vx1 - vx0 - 4),
                           onTune: onTune,
                           onFocus: { onFocusX?(x(p.s)) })
                    .padding(.leading, vx0 - scrollX)
            }
            if now >= dayStart && now < dayEnd, x(now) >= scrollX, x(now) < right {
                Rectangle().fill(.red).frame(width: 3, height: GuideGrid.rowH)
                    .padding(.leading, x(now) - scrollX)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: GuideGrid.tvTimelineW, height: GuideGrid.rowH, alignment: .leading)
        .clipped()
    }
    #else
    private var timeline: some View {
        // Only the blocks that INTERSECT the visible strip are laid out (72h × every channel
        // of offscreen Texts was the scroll jank), each clamped to the strip and clipped —
        // an over-wide block can never push the row past the screen.
        let right = scrollX + timelineW
        return ZStack(alignment: .leading) {
            // blocks keep their FULL width and just slide — clamping them to the visible
            // strip made every title reflow as the box resized while panning (AJ:
            // "disorienting, the words moving to fit"). Offscreen blocks still skipped.
            // blocks materialize a FULL SCREEN before the edge — popping in exactly at
            // the boundary read as fade-in/out while panning (AJ)
            ForEach(progs.filter { x($0.e) > scrollX - timelineW && x($0.s) < right + timelineW }, id: \.self) { p in
                // ANDROID RULE (AJ): a programme that began before the window start gets its
                // box SHORTENED to the window start — the title is always on-screen for
                // what's playing now. dayStart is fixed, so nothing reflows while panning.
                let x0 = max(0, x(p.s))
                let live = p.s <= now && now < p.e
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.t).font(.system(size: 11, weight: .medium)).lineLimit(2)
                    Text(LiveTV.clock(p.s)).font(.system(size: 9)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .frame(width: max(8, x(p.e) - x0 - 2), height: GuideGrid.rowH - 6, alignment: .leading)
                .background(live ? Theme.accent.opacity(0.55) : Theme.card,
                            in: RoundedRectangle(cornerRadius: 6))
                .clipped()
                .offset(x: x0 - scrollX)
                .liveTap(onTune)   // ★ is on the channel cell only: a hold on a programme is never a favorite
            }
            if now >= dayStart && now < dayEnd {
                let nx = x(now) - scrollX
                if nx >= 0 && nx < timelineW {
                    Rectangle().fill(.red).frame(width: 2, height: GuideGrid.rowH)
                        .offset(x: nx)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: timelineW, height: GuideGrid.rowH, alignment: .leading).clipped()
    }
    #endif
}

#if os(tvOS)
/// A focusable guide programme: highlighted while live, lifts on focus, reports focus so the
/// shared timeline follows the remote. No ★ here: favorites are set on the channel cell.
struct GuideBlock: View {
    let prog: LiveProg
    let live: Bool
    let width: CGFloat
    let onTune: () -> Void
    let onFocus: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: onTune) {
            VStack(alignment: .leading, spacing: 2) {
                Text(prog.t).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                Text(LiveTV.clock(prog.s) + " – " + LiveTV.clock(prog.e))
                    .font(.system(size: 15)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: GuideGrid.rowH - 8, alignment: .leading)
            .background(focused ? Theme.accent : (live ? Theme.accent.opacity(0.45) : Theme.card),
                        in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onChange(of: focused) { f in if f { onFocus() } }
    }
}
#endif

/// Places each child at its `LaneX` offset (negative = partly off the left edge) inside a
/// fixed-size lane — layout-based, so Apple TV focus frames match what is drawn.
struct LaneX: LayoutValueKey { static let defaultValue: CGFloat = 0 }
struct LaneLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews {
            v.place(at: CGPoint(x: bounds.minX + v[LaneX.self], y: bounds.minY), proposal: .unspecified)
        }
    }
}

extension View {
    /// iPhone: tap = tune, long-press = ★ toggle (Android). Apple TV / Mac: a focusable, clickable
    /// button; ★ lives in the context menu (remote long-press on select / right-click).
    @ViewBuilder func liveTap(_ tune: @escaping () -> Void, fav: (() -> Void)? = nil, isFav: Bool = false) -> some View {
        #if os(iOS)
        // NEVER .onLongPressGesture here: it claims the touch and kills the ScrollView's
        // vertical pan over every guide block (AJ: "can't scroll up and down, only from the
        // top"). A simultaneous long press coexists with scrolling — a real scroll cancels it.
        if let fav {
            self.onTapGesture(perform: tune)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in fav() })
        }
        else { self.onTapGesture(perform: tune) }
        #else
        Button(action: tune) { self }
            .buttonStyle(.plain)
            .ckMenu {
                if let fav {
                    Button(isFav ? "Remove from Favorites" : "Add to Favorites",
                           systemImage: isFav ? "star.slash" : "star") { fav() }
                }
            }
        #endif
    }
}
