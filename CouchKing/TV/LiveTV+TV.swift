#if os(tvOS)
import SwiftUI

// Live TV on Apple TV (Android TV parity, Dec 26): one top row — "On Now · Guide" — and nothing
// else; the page always opens on the Guide.
// • Guide = the drawn guide ("guide v3", TV/GuideCanvas+TV.swift — the same canvas iPhone, iPad
//   and Mac use) with a Jump To list down its left side (🔎 Search first, then every section in
//   grid order: Favorites, live games, Upcoming … Local and 24/7 last). The remote drives the
//   canvas cursor directly; pushing past the top edge returns to the top row, pushing left from
//   the channel column returns to the Jump To list, MENU steps out to the top row.
// • On Now = AJ's stream when he is live, live game cards (logos, scores, clock, LIVE / HALFTIME
//   / BREAK), Coming up, today's finals, favorite and recent channels, then "<Section> on now".
// One Sports switch (Settings ▸ Live TV & Sports) hides every sports row and section.
// No reminders on Apple TV: a hold on any guide row is the ★ favorite toggle.

/// Where the remote is on the Live TV page.
enum TVLiveFocus: Hashable { case tab(String), grid, jump(String), search }

/// While the remote is inside the drawn guide the rail must not take focus (a left press walks
/// the programmes instead). The Live page raises this; the shell reads it.
final class TVFocusLock: ObservableObject {
    static let shared = TVFocusLock()
    @Published var rail = false
}

extension LiveTVView {
    var tvPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if locked {
                tvLocked
            } else {
                tvTopRow
                if tvSearchOn { tvSearchPage }
                else if chip == "On Now" { tvOnNow }
                else { tvGuide }
            }
        }
        .padding(.leading, TV.dp(64 + 12)).padding(.trailing, TV.dp(12))
        .padding(.top, TV.dp(22)).padding(.bottom, TV.dp(8))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TV.bg.ignoresSafeArea())
        .ignoresSafeArea()
        .focusScope(liveNS)
        .onChange(of: tvFocus) { f in
            let inGrid = f == .grid
            if tvGridLock != inGrid { tvGridLock = inGrid }
            if TVFocusLock.shared.rail != inGrid { TVFocusLock.shared.rail = inGrid }
        }
        .onDisappear { TVFocusLock.shared.rail = false }
    }

    private var tvLocked: some View {
        VStack(spacing: 0) {
            Text("🔒").font(.system(size: TV.sp(48)))
            Text("CouchKing Live TV — Locked").font(.system(size: TV.sp(22), weight: .bold)).foregroundStyle(.white)
                .padding(.top, TV.dp(14)).padding(.bottom, TV.dp(8))
            Text("Live TV isn't part of your plan.\nContact support to unlock it.")
                .font(.system(size: TV.sp(14))).foregroundStyle(TV.dim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 1080 - TV.dp(80))
    }

    // MARK: top row — "Live TV" · On Now · Guide · (day) · region

    private var tvTopRow: some View {
        HStack(spacing: TV.dp(8)) {
            Text("Live TV").font(.system(size: TV.sp(22), weight: .bold)).foregroundStyle(.white)
                .padding(.trailing, TV.dp(10))
            ForEach(chips, id: \.self) { c in
                let on = c == chip && !tvSearchOn
                Button { tvSearchOn = false; q = ""; setChip(c) } label: {
                    Text(c).font(.system(size: TV.sp(14), weight: .semibold)).foregroundStyle(on ? .white : TV.dim)
                        .padding(.horizontal, TV.dp(20)).padding(.vertical, TV.dp(8))
                        .background(on ? TV.accent : TV.card2, in: RoundedRectangle(cornerRadius: TV.dp(12)))
                }
                .buttonStyle(TVRingButton(radius: TV.dp(12)))
                .focused($tvFocus, equals: .tab(c))
                .prefersDefaultFocus(c == "Guide", in: liveNS)   // open with the cursor on GUIDE
            }
            Spacer()
            if chip == "Guide" && !tvSearchOn {
                Menu {
                    ForEach(0..<4, id: \.self) { d in
                        Button((d == day ? "✓ " : "   ") + tvDayLabel(d)) { day = d }
                    }
                } label: { tvPill(tvDayLabel(day) + " ▾") }
                .buttonStyle(TVRingButton(radius: TV.dp(18)))
            }
            Menu {
                ForEach(regionOptions) { r in
                    Button((r.code == region ? "✓ " : "   ") + r.chip) { setRegion(r.code) }
                }
            } label: { tvPill((regionOptions.first { $0.code == region }?.chip ?? "🌎 USA") + " ▾") }
            .buttonStyle(TVRingButton(radius: TV.dp(18)))
        }
        .padding(.vertical, TV.dp(6)).padding(.horizontal, TV.dp(4))
        .disabled(tvGridLock)
        .focusSection()
    }

    private func tvPill(_ t: String) -> some View {
        Text(t).font(.system(size: TV.sp(12.5))).foregroundStyle(.white)
            .padding(.horizontal, TV.dp(12)).padding(.vertical, TV.dp(6))
            .background(TV.card2, in: RoundedRectangle(cornerRadius: TV.dp(18)))
    }
    private func tvDayLabel(_ d: Int) -> String {
        d < 2 ? LiveTV.dayLabel(d, now: now) : LiveTV.day(now + d * 86_400_000, "EEEE")
    }

    // MARK: Guide — Jump To list + the drawn guide

    @ViewBuilder private var tvGuide: some View {
        if guide.channels.isEmpty {
            TVLive.dimText(loading ? "Loading the guide…" : "No guide right now.")
            Spacer(minLength: 0)
        } else {
            HStack(alignment: .top, spacing: TV.dp(8)) {
                tvJump
                tvGrid
            }
            .padding(.top, TV.dp(4))
        }
    }

    private var tvDayStart: Int { LiveTV.dayStart(day, now: now) }

    /// The drawn guide. It is ONE focus stop: while the remote is here the arrows move the
    /// canvas cursor (Android sendKey pattern, same as the in-player guide), and everything
    /// else on the page — and the rail — stands down so focus cannot wander off mid-row.
    private var tvGrid: some View {
        VStack(alignment: .leading, spacing: TV.dp(3)) {
            GuideCanvasView(guide: shownGuide, dayStart: tvDayStart,
                            winEnd: tvDayStart + (day == 0 ? 72 : 24) * 3_600_000, now: now,
                            proxy: tvProxy,
                            onTune: { tuneChannel($0) },
                            // an Upcoming row stands in for a channel: never ★ it
                            onFav: { ch in if ch.real.isEmpty { toggleFav(ch) } },
                            full: true, extras: region.isEmpty ? extras : [],
                            onHeaders: { tvHeaders = $0 })
            Text(tvFocus == .grid ? "←→↑↓ move · OK watch · hold OK or ⏯ = ★ favorite · MENU for the top row"
                                  : "Press → to browse the guide")
                .font(.system(size: TV.sp(10.5))).foregroundStyle(TV.dim.opacity(0.8))
                .padding(.leading, TV.dp(2))
        }
        .overlay(RoundedRectangle(cornerRadius: TV.dp(8))
            .stroke(Color.white.opacity(tvFocus == .grid ? 0.35 : 0), lineWidth: TV.dp(1))
            .padding(-TV.dp(3)))
        .focusable()
        .focused($tvFocus, equals: .grid)
        .onMoveCommand { dir in
            guard let v = tvProxy.view else { return }
            switch dir {
            case .up: if v.cursorAtTop { tvLeaveGrid(.tab("Guide")) } else { v.dpadVertical(-1) }
            case .down: v.dpadVertical(1)
            case .left: if v.cursorInChannelColumn { tvLeaveGrid(.jump("search")) } else { v.dpadLeft() }
            case .right: v.dpadRight()
            default: break
            }
        }
        .onTapGesture { tvProxy.view?.dpadSelect() }                               // OK = watch
        .onLongPressGesture(minimumDuration: 0.5) { tvProxy.view?.dpadFav() }      // hold OK = ★
        .onPlayPauseCommand { tvProxy.view?.dpadFav() }
        .onExitCommand { tvLeaveGrid(.tab("Guide")) }                              // MENU = step out
    }

    /// Hand the remote back to the buttons around the grid: they wake up first, then take focus.
    private func tvLeaveGrid(_ to: TVLiveFocus) {
        tvGridLock = false
        TVFocusLock.shared.rail = false
        DispatchQueue.main.async { tvFocus = to }
    }

    /// Jump To (Android TV / iPad layout): 🔎 Search first, then every section in grid order.
    /// Picking a section moves the grid there and puts the remote in it.
    private var tvJump: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TV.dp(2)) {
                Text("JUMP TO").font(.system(size: TV.sp(10), weight: .semibold)).foregroundStyle(TV.dim)
                    .padding(.horizontal, TV.dp(10)).padding(.vertical, TV.dp(4))
                tvJumpRow("🔎 Search", id: "search", red: false) { tvOpenSearch() }
                ForEach(tvHeaders, id: \.self) { h in
                    tvJumpRow(h.hasPrefix("★ ") ? String(h.dropFirst(2)) : h, id: h, red: h.hasPrefix("🔴")) {
                        tvProxy.view?.jump(toHeader: h)
                        tvFocus = .grid
                    }
                }
            }
            .padding(.vertical, TV.dp(4)).padding(.horizontal, TV.dp(3))
        }
        .frame(width: TV.dp(132))
        .disabled(tvGridLock)
        .focusSection()
    }

    private func tvJumpRow(_ t: String, id: String, red: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: TV.sp(12.5))).lineLimit(1)
                .foregroundStyle(red ? TVLive.red : Color.white.opacity(0.88))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, TV.dp(10)).padding(.vertical, TV.dp(6))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(10)))
        .focused($tvFocus, equals: .jump(id))
    }

    // MARK: search (Jump To ▸ 🔎 Search)

    private func tvOpenSearch() {
        tvSearchOn = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { tvFocus = .search }
    }

    private var tvSearchPage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                TextField("🔎 Channels & shows", text: $q)
                    .font(.system(size: TV.sp(13)))
                    .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(7))
                    .background(TVLive.searchBg, in: RoundedRectangle(cornerRadius: TV.dp(18)))
                    .focused($tvFocus, equals: .search)
                    .padding(.top, TV.dp(6)).padding(.bottom, TV.dp(10))
                if !searching { TVLive.dimText("Type a channel, or a show that is on soon.") }
                else if catalog.isEmpty { TVLive.dimText(loading ? "Loading…" : "No channels or shows match.") }
                ForEach(catalog) { m in tvMetaRow(m) }
            }
            .padding(.horizontal, TV.dp(4)).padding(.bottom, TV.dp(30))
        }
        .onExitCommand {   // MENU = back to the guide
            tvSearchOn = false; q = ""
            DispatchQueue.main.async { tvFocus = .tab("Guide") }
        }
    }

    private func tvMetaRow(_ m: Meta) -> some View {
        let id = m.id.replacingOccurrences(of: "cklive:", with: "")
        let line = (m.description ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return TVLiveRow(name: m.name, logo: m.poster ?? m.logo ?? "", nowT: line, nowS: 0, nowE: 0, next: "", at: now,
                         fav: guide.favs.contains(id), onFav: { toggleFavId(id, channel: nil) }, onTune: { tune = m })
    }

    // MARK: On Now

    private var tvOnNow: some View {
        let live = regionSports.flatMap(\.live)
        let soon = Array(regionSports.flatMap(\.soon)
            .filter { $0.s > now && $0.s - now < 12 * 3_600_000 }
            .sorted { $0.s < $1.s }.prefix(12))
        let showFinals = sportsOn && region.isEmpty && !finals.isEmpty && session.pref("liveScores", true)
        let favs = onNowFavs
        let recent = onNowRecent
        let rows = onNowRows
        let empty = creator == nil && live.isEmpty && soon.isEmpty && favs.isEmpty && recent.isEmpty && rows.isEmpty
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let c = creator { tvCreator(c) }   // 🔴 first, only while AJ is live
                if !live.isEmpty {
                    tvStripTitle("Live games")
                    TVStrip { ForEach(live) { g in tvGame(g, live: true) { tune = g.meta } } }
                }
                if !soon.isEmpty {
                    tvStripTitle("Coming up")
                    TVStrip { ForEach(soon) { g in tvGame(g, live: false) { tune = g.meta } } }
                }
                if showFinals {
                    tvStripTitle("Final scores today")
                    TVStrip { ForEach(finals) { g in tvGame(g, live: true) {} } }   // over: nothing to tune
                }
                if !favs.isEmpty { tvChannels("★ Your favorite channels", favs) }
                if !recent.isEmpty { tvChannels("Recently watched", recent) }
                ForEach(rows) { row in tvChannels(row.title + " on now", row.channels) }
                if empty && !loading {
                    TVLive.dimText("Nothing to show right now — open the Guide for every channel.")
                }
                if loading && empty { TVLive.dimText("Loading…") }
            }
            .padding(.bottom, TV.dp(30))
        }
        .padding(.top, TV.dp(4))
    }

    private func tvStripTitle(_ t: String) -> some View {
        Text(t).font(.system(size: TV.sp(15), weight: .bold)).foregroundStyle(.white)
            .padding(.top, TV.dp(10)).padding(.bottom, TV.dp(2)).padding(.leading, TV.dp(4))
    }

    /// The iPhone scoreboard card at 10-foot size (drawn once, shown at twice the size).
    private func tvGame(_ g: LiveGame, live: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CKScaled(k: 2) { OnNowGameCard(game: g, live: live, reminder: false, now: now) }
        }
        .buttonStyle(TVRingButton(radius: TV.dp(14)))
    }

    private func tvChannels(_ title: String, _ list: [LiveChannel]) -> some View {
        Group {
            tvStripTitle(title)
            TVStrip {
                ForEach(list) { ch in
                    let fav = guide.favs.contains(ch.id)
                    Button { tuneChannel(ch) } label: {
                        CKScaled(k: 2) { OnNowChannelCard(channel: ch, now: now, fav: fav) }
                    }
                    .buttonStyle(TVRingButton(radius: TV.dp(14)))
                    .contextMenu { Button(fav ? "Remove from favorites" : "★ Add to favorites") { toggleFav(ch) } }
                }
            }
        }
    }

    /// AJ's stream, first on On Now while he is live. Apple TV has no web view to play the
    /// Twitch page in, so this card says where to watch.
    private func tvCreator(_ info: CreatorLive) -> some View {
        HStack(spacing: TV.dp(12)) {
            AsyncImage(url: URL(string: info.thumb)) { img in img.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { TV.rgb(0x290F30) }
                .frame(width: TV.dp(150), height: TV.dp(84)).clipped()
                .clipShape(RoundedRectangle(cornerRadius: TV.dp(8)))
            VStack(alignment: .leading, spacing: TV.dp(3)) {
                HStack(spacing: TV.dp(6)) {
                    Text("🔴 LIVE").font(.system(size: TV.sp(10.5), weight: .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, TV.dp(7)).padding(.vertical, TV.dp(2))
                        .background(TVLive.red, in: RoundedRectangle(cornerRadius: TV.dp(5)))
                    Text("\(info.name) · on \(info.platform)").font(.system(size: TV.sp(12), weight: .bold))
                        .foregroundStyle(TV.rgb(0xC9A6FF))
                    if info.viewers > 0 {
                        Text("· \(info.viewers) watching").font(.system(size: TV.sp(11))).foregroundStyle(TV.dim)
                    }
                }
                Text(info.title.isEmpty ? "Live now" : info.title).font(.system(size: TV.sp(15), weight: .bold))
                    .foregroundStyle(.white).lineLimit(1)
                Text("Watch in the CouchKing app on your phone or computer" + (info.channel.isEmpty ? "" : ", or at twitch.tv/\(info.channel)"))
                    .font(.system(size: TV.sp(11.5))).foregroundStyle(TV.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(TV.dp(10))
        .background(TV.rgb(0x17121F), in: RoundedRectangle(cornerRadius: TV.dp(14)))
        .overlay(RoundedRectangle(cornerRadius: TV.dp(14)).stroke(TV.accent.opacity(0.5), lineWidth: TV.dp(1)))
        .padding(.horizontal, TV.dp(4)).padding(.top, TV.dp(6))
    }
}

enum TVLive {
    static let regions: [(String, String, String)] = [("", "🇺🇸 USA", "USA"), ("UK", "🇬🇧 UK", "UK"), ("CA", "🇨🇦 Canada", "Canada")]
    static let red = TV.rgb(0xE64545)
    static let searchBg = TV.rgb(0x1C1832)
    static let cell = TV.rgb(0x16132A)
    static let secBg = TV.rgb(0x1B1636), secFg = TV.rgb(0xA08EF0)
    static let blockOn = TV.rgb(0x33285F)
    static let blockTime = TV.rgb(0x9A8FE8)
    static let nowLine = TV.rgb(0xE94B6A)
    static let tabOn = TV.rgb(0x3A3450)

    static func dimText(_ t: String) -> some View {
        Text(t).font(.system(size: TV.sp(13))).foregroundStyle(TV.dim).padding(.vertical, TV.dp(10))
    }
}

/// Every interactive strip is its own horizontal scroller + focus section (the d-pad walks
/// between strips).
struct TVStrip<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: TV.dp(8)) { content }
                .padding(.vertical, TV.dp(4)).padding(.horizontal, TV.dp(4))
        }
        .focusSection()
    }
}

/// liveRow: #1C1832 r12 — 56×38dp logo · gold ★ + name 13.5sp · now 11.5sp · 3dp red progress ·
/// "Next: …" 10.5sp (max 150dp). Select tunes; long-press = ★.
struct TVLiveRow: View {
    let name: String, logo: String, nowT: String, nowS: Int, nowE: Int, next: String
    let at: Int
    let fav: Bool
    let onFav: () -> Void
    let onTune: () -> Void
    var body: some View {
        let pct = nowE > nowS ? min(1, max(0, Double(at - nowS) / Double(nowE - nowS))) : 0
        return Button(action: onTune) {
            HStack(spacing: 0) {
                AsyncImage(url: URL(string: logo)) { img in img.resizable().aspectRatio(contentMode: .fit) }
                    placeholder: { Color.clear }
                    .frame(width: TV.dp(56), height: TV.dp(38)).padding(.trailing, TV.dp(10))
                VStack(alignment: .leading, spacing: 0) {
                    TVLive.starred(name, fav).font(.system(size: TV.sp(13.5))).foregroundStyle(.white).lineLimit(1)
                    if !nowT.isEmpty {
                        Text(nowT).font(.system(size: TV.sp(11.5))).foregroundStyle(TV.dim).lineLimit(1)
                        if nowE > nowS {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(TV.rgb(0x2A2542))
                                    Rectangle().fill(TV.rgb(0xE63946)).frame(width: g.size.width * pct)
                                }
                            }
                            .frame(height: TV.dp(3)).padding(.top, TV.dp(4)).padding(.trailing, TV.dp(20))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !next.isEmpty {
                    Text(next).font(.system(size: TV.sp(10.5))).foregroundStyle(TV.dim).lineLimit(2)
                        .frame(maxWidth: TV.dp(150), alignment: .leading)
                }
            }
            .padding(.horizontal, TV.dp(10)).padding(.vertical, TV.dp(8))
            .background(TVLive.searchBg, in: RoundedRectangle(cornerRadius: TV.dp(12)))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(12)))
        .contextMenu {
            Button(fav ? "Remove from favorites" : "★ Add to favorites") { onFav() }
        }
        .padding(.bottom, TV.dp(6))
    }
}

extension TVLive {
    /// "★ Name" with a gold star when favorited.
    static func starred(_ name: String, _ on: Bool) -> Text {
        on ? Text("★ ").foregroundColor(TV.favGold) + Text(name) : Text(name)
    }
}
#endif
