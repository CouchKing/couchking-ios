#if os(macOS)
import SwiftUI
import AppKit

// Live TV on the Mac (iPhone / Android TV parity, Dec 26): "Live TV" + two buttons — On Now ·
// Guide — the search box and the region menu; the page always opens on the Guide.
// • Guide = the drawn guide ("guide v3", TV/GuideCanvas+TV.swift — the same canvas iPhone, iPad
//   and Apple TV use) with the Jump To list down its left side (🔎 Search first, then every
//   section in grid order: Favorites, live games, Upcoming … Local and 24/7 last). Wheel /
//   trackpad pans it both ways, the row under the pointer fills the detail card, click = watch,
//   right-click = ★ favorite, arrow keys walk it after a click.
// • On Now = AJ's stream when he is live, live game cards (logos, scores, clock, LIVE / HALFTIME
//   / BREAK), Coming up, today's finals, favorite and recent channels, then "<Section> on now" —
//   the iPhone page itself (Views/LiveOnNow.swift).
// One Sports switch (Settings ▸ Live TV & Sports) hides every sports row and section.
extension LiveTVView {
    var deskPage: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) {
                deskHead
                if locked {
                    deskLocked(height: geo.size.height)
                } else if searching {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if catalog.isEmpty { DeskLive.loadingText(loading ? "Loading…" : "No channels or shows match.") }
                            ForEach(catalog) { m in metaRow(m) }
                        }
                        .padding(.horizontal, Platform.gutter).padding(.bottom, Desk.pageBottom)
                    }
                } else if chip == "On Now" {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let c = creator {   // 🔴 first, only while AJ is live
                                CreatorBanner(info: c).frame(maxWidth: 720).padding(.horizontal, Platform.gutter - 2)
                            }
                            onNowPanel
                            if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 24) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, Desk.pageBottom)
                    }
                    .buttonStyle(.plain)
                } else {
                    deskGuide(height: geo.size.height)
                }
            }
            .padding(.top, Desk.pageTop)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Desk.bg)
    }

    // MARK: head — title · On Now · Guide · search · region

    private var deskHead: some View {
        HStack(spacing: 8) {
            Text("Live TV").font(.system(size: 24, weight: .bold)).foregroundStyle(Desk.fg)
                .padding(.trailing, 10)
            if !locked {
                ForEach(chips, id: \.self) { c in
                    let on = chip == c && !searching
                    Button { q = ""; setChip(c) } label: {
                        Text(c).font(.system(size: 14.4, weight: .semibold)).foregroundStyle(on ? .white : DeskLive.chipFg)
                            .padding(.horizontal, 22).padding(.vertical, 8)
                            .background(on ? Desk.accent : Desk.card2, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Desk.accent : DeskLive.border, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Desk.muted)
                    TextField("Channels & shows", text: $q)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14)).foregroundStyle(.white)
                        .focused($deskSearchFocus)
                        .onSubmit { searchTask?.cancel(); Task { await runSearch() } }
                }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(width: 240)
                    .background(Desk.hex(0x1C1C22), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(deskSearchFocus ? Desk.accent : Desk.hex(0x3A3A44), lineWidth: 1))
                Menu {
                    ForEach(regionOptions) { r in
                        Button(r.code == region ? "✓ " + r.chip : r.chip) { setRegion(r.code) }
                    }
                } label: {
                    Text(regionOptions.first { $0.code == region }?.chip ?? "🌎 USA")
                        .font(.system(size: 14.4)).foregroundStyle(DeskLive.selectFg)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 11.2).padding(.vertical, 7.2)
                .background(Desk.card2, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeskLive.border, lineWidth: 1))
                .help("Region")
            }
        }
        .padding(.horizontal, Platform.gutter)
        .padding(.top, 8).padding(.bottom, 14)
    }

    private func deskLocked(height: CGFloat) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 48)).foregroundStyle(Desk.muted)
            Text("CouchKing Live TV — Locked").font(.system(size: 26, weight: .heavy)).foregroundStyle(Desk.fg)
            Text("Live TV isn't part of your plan. Contact support to unlock it.")
                .font(.system(size: 15)).foregroundStyle(Desk.hex(0x9A9AA4))
                .multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: height * 0.6)
    }

    // MARK: Guide — the shared panel (day tabs, recent strip, Jump To list, drawn guide)

    @ViewBuilder private func deskGuide(height: CGFloat) -> some View {
        if guide.channels.isEmpty {
            DeskLive.loadingText(loading ? "Loading the guide…" : "No guide right now.")
        } else {
            // the drawn guide fills what is left of the window under the head, the day tabs and
            // (today only) the recent strip — the panel takes its canvas height from this value
            let recent = day == 0 && guide.recent.contains { id in
                guide.channels.contains { $0.id == id } || guide.favChannels.contains { $0.id == id }
            }
            let free = height - Desk.pageTop - 62 - 44 - (recent ? 70 : 0) - 14
            GuideV3Panel(guide: shownGuide, day: $day, now: now,
                         onTune: { tuneChannel($0) },
                         onFav: { toggleFav($0) },
                         full: true, extras: region.isEmpty ? extras : [],
                         onSearch: { deskSearchFocus = true })
                .environment(\.ckGuideHeight, free + 230)
                .buttonStyle(.plain)
        }
    }

    private func metaRow(_ m: Meta) -> some View {
        let id = m.id.replacingOccurrences(of: "cklive:", with: "")
        let line = (m.description ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return DeskLiveRow(name: m.name, logo: m.poster ?? m.logo ?? "", nowT: line, nowS: 0, nowE: 0, next: "",
                           at: now, fav: guide.favs.contains(id),
                           onFav: { toggleFavId(id, channel: nil) }, onPlay: { tune = m })
    }
}

enum DeskLive {
    static let regions: [(String, String)] = [("", "🇺🇸 USA"), ("UK", "🇬🇧 UK"), ("CA", "🇨🇦 Canada")]
    static let border = Desk.hex(0x3A3560)
    static let selectFg = Desk.hex(0xE8E4F8)
    static let chipFg = Desk.hex(0xCFC9EA)
    static let dim = Desk.hex(0x9B93C0)
    static let red = Desk.hex(0xE94B6A)
    static let favOn = Desk.hex(0xF5C542)
    static let favOff = Desk.hex(0x4A4470)
    static let epgBg = Desk.hex(0x14102A), epgBorder = Desk.hex(0x2C2749), epgLine = Desk.hex(0x221D3E)
    static let epgHead = Desk.hex(0x171232), secBg = Desk.hex(0x1B1636), secFg = Desk.hex(0xA08EF0)
    static let block = Desk.hex(0x241F3D), blockBorder = Desk.hex(0x322C55), blockOn = Desk.hex(0x33285F)

    /// `.lv-loading`: muted, centered, 2rem padding.
    static func loadingText(_ t: String) -> some View {
        Text(t).font(.system(size: 14)).foregroundStyle(dim)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 32)
    }
}

/// `.lv-chip` — #241f3d pill, #cfc9ea text, 1px #3a3560 border; `.on` = accent.
struct DeskLiveChip: View {
    let text: String
    var on = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 13.6)).foregroundStyle(on ? .white : DeskLive.chipFg)
                .padding(.horizontal, 14.4).padding(.vertical, 5.6)
                .background(on ? Desk.accent : Desk.card2, in: Capsule())
                .overlay(Capsule().stroke(on ? Desk.accent : DeskLive.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// `.lvg-chrow` — logo + name (200) | now title, red progress bar, times | "Next: …" (220) | ☆ ▶.
struct DeskLiveRow: View {
    let name: String, logo: String, nowT: String, nowS: Int, nowE: Int, next: String
    let at: Int
    let fav: Bool
    let onFav: () -> Void
    let onPlay: () -> Void
    @State private var starred: Bool?

    var body: some View {
        let on = starred ?? fav
        let pct = nowE > nowS ? min(1, max(0, Double(at - nowS) / Double(nowE - nowS))) : 0
        return Hovering { hover in
            HStack(spacing: 14.4) {
                HStack(spacing: 9.6) {
                    AsyncImage(url: URL(string: logo)) { img in img.resizable().aspectRatio(contentMode: .fit) }
                        placeholder: { Color.clear }
                        .frame(width: 44, height: 34)
                    Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                .frame(width: 200, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    if nowT.isEmpty {
                        Text("Live programming").font(.system(size: 13.8)).foregroundStyle(DeskLive.dim)
                    } else {
                        Text(nowT).font(.system(size: 13.8)).foregroundStyle(.white).lineLimit(1)
                        if nowE > nowS {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3).fill(Desk.hex(0x2B2547))
                                    RoundedRectangle(cornerRadius: 3).fill(Desk.hex(0xE63946))
                                        .frame(width: g.size.width * pct)
                                        .opacity(nowE - nowS >= 4 * 3_600_000 ? 0.3 : 1)   // marathon 24/7 blocks dim
                                }
                            }
                            .frame(height: 4).padding(.top, 4.8).padding(.bottom, 3.2)
                            Text("\(LiveTV.clock(nowS)) – \(LiveTV.clock(nowE))")
                                .font(.system(size: 11.2)).foregroundStyle(DeskLive.dim)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(next).font(.system(size: 12.2)).foregroundStyle(DeskLive.dim).lineLimit(1)
                    .frame(width: 220, alignment: .leading)
                HStack(spacing: 6) {
                    Button { starred = !on; onFav() } label: {
                        Text(on ? "★" : "☆").foregroundStyle(on ? DeskLive.favOn : .white)
                            .frame(width: 34, height: 34).background(Desk.accent, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    Button(action: onPlay) {
                        Text("▶").foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(Desk.accent, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12.8).padding(.vertical, 8.8)
            .background(Desk.hex(0x17132A), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(hover ? Desk.accent : Color.white.opacity(0.05), lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture(perform: onPlay)
            .padding(.bottom, 7.2)
        }
    }
}
#endif
