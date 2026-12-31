import SwiftUI

// "On Now" — the first Live TV button on iPhone (Android liveRenderOnNow parity, AJ Dec 26):
// what is on right now, at a glance. Top → bottom: AJ's Twitch stream when he's live (the banner
// above the buttons), Live games with both teams and the score, Coming up (next 12 hours),
// ★ favorite channels, Recently watched, then "<Section> on now" rows. Sports rows vanish when
// sports are switched off in Settings. Scores refresh every minute while this page is showing.
// The cards and the row lists are shared with Apple TV (TV/LiveTV+TV.swift) and Mac
// (Mac/LiveTV+Desk.swift), which lay the same rows out for the remote and the pointer.
extension LiveTVView {
    static let onNowSections = ["News", "Movies", "Entertainment", "Kids", "Documentary", "Lifestyle", "Music"]

    @ViewBuilder var onNowPanel: some View {
        let live = regionSports.flatMap(\.live)
        let soon = regionSports.flatMap(\.soon)
            .filter { $0.s > now && $0.s - now < 12 * 3_600_000 }
            .sorted { $0.s < $1.s }
        let favs = onNowFavs
        let recent = onNowRecent
        let rows = onNowRows
        if !live.isEmpty {
            onNowStrip("Live games") {
                ForEach(live) { g in
                    Button { tune = g.meta } label: { OnNowGameCard(game: g, live: true, reminder: false, now: now) }
                        .buttonStyle(.plain)
                        .ckGameFeedsMenu(g) { tune = $0 }   // hold / right-click: the other channels it is on
                }
            }
        }
        if !soon.isEmpty {
            onNowStrip("Coming up") {
                ForEach(Array(soon.prefix(12))) { g in
                    let hasRem = reminders.contains(LiveTV.gameRemID(g))
                    Button { tune = g.meta } label: { OnNowGameCard(game: g, live: false, reminder: hasRem, now: now) }
                        .buttonStyle(.plain)
                        .ckGameReminderMenu(show: Platform.isPhone, on: hasRem) { toggleReminder(g) }   // reminders: iPhone / iPad only
                        .ckGameFeedsMenu(Platform.isPhone ? nil : g) { tune = $0 }
                }
            }
        }
        // today's finished games, each marked FINAL — only with sports on, and only when scores
        // are allowed to show (a final without its score says nothing). Not tappable: it's over.
        if sportsOn && region.isEmpty && !finals.isEmpty && session.pref("liveScores", true) {
            onNowStrip("Final scores today") {
                ForEach(finals) { g in OnNowGameCard(game: g, live: true, reminder: false, now: now) }
            }
        }
        if !favs.isEmpty { onNowChannels("★ Your favorite channels", favs) }
        if !recent.isEmpty { onNowChannels("Recently watched", recent) }
        ForEach(rows) { row in onNowChannels(row.title + " on now", row.channels) }
        if live.isEmpty && soon.isEmpty && favs.isEmpty && recent.isEmpty && rows.isEmpty && !loading {
            Text("Nothing to show right now — open the Guide for every channel.")
                .foregroundStyle(.secondary).padding(24)
        }
    }

    /// "<Section> on now" rows — only channels with a real schedule (a row of blank
    /// "Live programming" cards helps no one), up to 14 each.
    var onNowRows: [OnNowRow] {
        let secs = (sportsOn && region.isEmpty ? ["Sports"] : []) + LiveTVView.onNowSections
        var out: [OnNowRow] = []
        for sec in secs {
            let list = guide.channels.filter { $0.section == sec && !$0.progs.isEmpty }
            if !list.isEmpty { out.append(OnNowRow(title: sec, channels: Array(list.prefix(14)))) }
        }
        return out
    }

    /// ★ channels — the lineup's own plus starred ones outside it (locals, other regions).
    var onNowFavs: [LiveChannel] {
        let favs = Set(guide.favs)
        var seen = Set<String>(), out: [LiveChannel] = []
        for c in guide.favChannels + shownGuide.channels where favs.contains(c.id) && seen.insert(c.id).inserted {
            out.append(c)
            if out.count >= 20 { break }
        }
        return out
    }

    var onNowRecent: [LiveChannel] {
        var seen = Set<String>(), out: [LiveChannel] = []
        let pool = shownGuide.channels + guide.favChannels
        for id in guide.recent {
            guard let c = pool.first(where: { $0.id == id }), seen.insert(c.id).inserted else { continue }
            out.append(c)
            if out.count >= 14 { break }
        }
        return out
    }

    func onNowChannels(_ title: String, _ list: [LiveChannel]) -> some View {
        onNowStrip(title) {
            ForEach(list) { ch in
                Button { tuneChannel(ch) } label: { OnNowChannelCard(channel: ch, now: now, fav: guide.favs.contains(ch.id)) }
                    .buttonStyle(.plain)
                    .ckMenu {
                        Button(guide.favs.contains(ch.id) ? "Remove from favorites" : "Add to favorites",
                               systemImage: guide.favs.contains(ch.id) ? "star.slash" : "star") { toggleFav(ch) }
                        alsoOnItems(ch)
                    }
            }
        }
    }

    /// For a channel card's menu: the other channels carrying the game it is showing, if any.
    @ViewBuilder func alsoOnItems(_ ch: LiveChannel) -> some View {
        if let g = LiveTV.alsoOn(regionSports, channel: ch.id) {
            Text(g.alsoOnTitle)
            ForEach(g.feeds) { f in Button(f.text) { tune = g.meta(f) } }
        }
    }

    func onNowStrip<Cards: View>(_ title: String, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 16, weight: .bold)).padding(.horizontal, Platform.gutter)
            #if os(macOS)
            // a mouse has no sideways swipe: the cards fill rows down the page (same as the website)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10, alignment: .topLeading)], alignment: .leading, spacing: 10) { cards() }
                .padding(.horizontal, Platform.gutter)
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) { cards() }
                    .padding(.horizontal, Platform.gutter)
            }
            #endif
        }
    }
}

struct OnNowRow: Identifiable {
    let title: String
    let channels: [LiveChannel]
    var id: String { title }
}

/// A game, drawn like a TV scoreboard: status pill (LIVE / HALFTIME / BREAK / FINAL, or the start
/// time — "IN 12 MIN" for the last hour) + the clock ("2nd Qtr · 7:17"), both teams with their
/// scores (a 🏈 after the team with the ball, three small bars for timeouts left), and a bottom
/// line: the down & distance / outs while live (red inside the red zone), else the channel.
struct OnNowGameCard: View {
    @EnvironmentObject var session: Session
    let game: LiveGame
    let live: Bool
    let reminder: Bool
    var now = LiveTV.nowMs()

    static let amber = Color(red: 0.96, green: 0.72, blue: 0.24)   // #F5B83D

    private var pill: (String, Color, Color) {
        let ink = Color(red: 0.11, green: 0.08, blue: 0)
        if !live {
            // the last hour before a game counts down
            let m = (game.s - now + 59_999) / 60_000
            if m >= 1 && m <= 60 { return ("IN \(m) MIN", Theme.accent, .white) }
            return (game.when.isEmpty ? "LATER" : game.when, Theme.panel, Color(red: 0.79, green: 0.76, blue: 0.95))
        }
        let st = game.st.lowercased()
        if st.contains("half") { return ("HALFTIME", OnNowGameCard.amber, ink) }
        if st.contains("end") || st.contains("intermission") || st.contains("delay") { return ("BREAK", OnNowGameCard.amber, ink) }
        if st.contains("final") || game.fin { return ("FINAL", Color(red: 0.23, green: 0.21, blue: 0.34), .white) }
        return ("LIVE", Color(red: 0.9, green: 0.28, blue: 0.3), .white)
    }

    /// "2nd 7:17" → "2nd Qtr · 7:17" (Football / Basketball), "2nd Period · 7:17" (Hockey);
    /// anything else ("Top 5th") stays as the scoreboard sent it.
    private var clockLine: String {
        let c = game.periodClock
        let unit: String
        switch game.sport {
        case "Football", "Basketball": unit = "Qtr"
        case "Hockey": unit = "Period"
        default: return c
        }
        for p in ["1st ", "2nd ", "3rd ", "4th "] where c.hasPrefix(p) && c.count > p.count {
            return p + unit + " \u{00B7} " + String(c.dropFirst(p.count))
        }
        return c
    }

    var body: some View {
        let p = pill
        let showSc = live && session.pref("liveScores", true)
        let inPlay = showSc && p.0 == "LIVE"
        let sit = inPlay ? game.sit : ""
        let pos = inPlay ? game.pos : ""
        let sc = game.teams.map { Int($0.sc) ?? -1 }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(p.0).font(.system(size: 10, weight: .heavy)).foregroundStyle(p.2)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(p.1, in: Capsule())
                if live && p.0 == "LIVE" && !clockLine.isEmpty {
                    Text(clockLine).font(.system(size: 11)).foregroundStyle(Color(red: 0.79, green: 0.76, blue: 0.95)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if reminder { Text("🔔").font(.system(size: 11)) }
            }
            if game.teams.count == 2 {
                ForEach(0..<2, id: \.self) { i in
                    let t = game.teams[i]
                    let lead = showSc && sc[i] >= 0 && sc[i] > sc[1 - i]
                    let bright = lead || !showSc || sc[0] == sc[1]
                    HStack(spacing: 8) {
                        // real team logo (games.json tm[].logo); the coloured code circle
                        // stays as the fallback while it loads or when there is none
                        AsyncImage(url: t.logoURL) { img in
                            img.resizable().scaledToFit().frame(width: 30, height: 30)
                        } placeholder: {
                            Text(String(t.a.prefix(4))).font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                                .minimumScaleFactor(0.7).lineLimit(1)
                                .frame(width: 30, height: 30)
                                .background(OnNowGameCard.badge(t.a.isEmpty ? t.n : t.a), in: Circle())
                        }
                        // the team with the ball gets a football after its name
                        (Text(t.n.isEmpty ? t.a : t.n).font(.system(size: 14, weight: lead ? .bold : .regular))
                            + Text(!pos.isEmpty && pos == t.a ? "  🏈" : "").font(.system(size: 11)))
                            .foregroundStyle(bright ? Color.white : Theme.dim).lineLimit(1)
                        Spacer(minLength: 4)
                        // timeouts left: filled bars = still have them
                        if inPlay && t.to >= 0 && t.to <= 3 {
                            HStack(spacing: 2) {
                                ForEach(0..<3, id: \.self) { k in
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(k < t.to ? OnNowGameCard.amber : OnNowGameCard.amber.opacity(0.22))
                                        .frame(width: 7, height: 3)
                                }
                            }
                            .accessibilityLabel("\(t.to) timeouts left")
                        }
                        if showSc && !t.sc.isEmpty {
                            Text(t.sc).font(.system(size: 18, weight: .bold)).monospacedDigit()
                                .foregroundStyle(bright ? Color.white : Theme.dim)
                        }
                    }
                    .padding(.top, i == 0 ? 9 : 5)
                }
            } else {
                Text(game.t).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                    .padding(.top, 9)
            }
            // bottom line: the situation while the game is live, else the channel it's on
            Text(sit.isEmpty ? (game.ch.isEmpty ? " " : game.ch) : sit).font(.system(size: 11))
                .foregroundStyle(sit.isEmpty ? Theme.dim : (game.rz ? Color(red: 1, green: 0.42, blue: 0.42) : OnNowGameCard.amber))
                .lineLimit(1).padding(.top, 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(minWidth: 210, maxWidth: Platform.isMac ? .infinity : 210, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    /// A steady colour per team code, so the same team wears the same badge every time.
    static func badge(_ s: String) -> Color {
        var h = 0
        for u in s.unicodeScalars { h = (h &* 31 &+ Int(u.value)) & 0xFFFF }
        return Color(hue: Double(h % 360) / 360, saturation: 0.55, brightness: 0.6)
    }
}

/// A channel: logo + name, what's on now (two lines), and when it ends.
struct OnNowChannelCard: View {
    let channel: LiveChannel
    let now: Int
    let fav: Bool
    var body: some View {
        let prog = channel.now(now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AsyncImage(url: URL(string: channel.logo)) { img in
                    img.resizable().aspectRatio(contentMode: .fit)
                } placeholder: { Image(systemName: "tv").font(.caption).foregroundStyle(.secondary) }
                .frame(width: 26, height: 26)
                Text((fav ? "★ " : "") + channel.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(prog?.t.isEmpty == false ? (prog?.t ?? "") : "Live programming")
                .font(.system(size: 14.5, weight: .bold)).lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading).padding(.top, 7)
            Text(prog.map { "Until " + LiveTV.clock($0.e) } ?? " ")
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 5)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(minWidth: 196, maxWidth: Platform.isMac ? .infinity : 196, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}
