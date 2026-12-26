import SwiftUI

// "On Now" — the first Live TV button on iPhone (Android liveRenderOnNow parity, AJ Dec 26):
// what is on right now, at a glance. Top → bottom: AJ's Twitch stream when he's live (the banner
// above the buttons), Live games with both teams and the score, Coming up (next 12 hours),
// ★ favorite channels, Recently watched, then "<Section> on now" rows. Sports rows vanish when
// sports are switched off in Settings. Scores refresh every minute while this page is showing.
#if os(iOS)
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
                    Button { tune = g.meta } label: { OnNowGameCard(game: g, live: true, reminder: false) }
                        .buttonStyle(.plain)
                }
            }
        }
        if !soon.isEmpty {
            onNowStrip("Coming up") {
                ForEach(Array(soon.prefix(12))) { g in
                    let hasRem = reminders.contains(LiveTV.gameRemID(g))
                    Button { tune = g.meta } label: { OnNowGameCard(game: g, live: false, reminder: hasRem) }
                        .buttonStyle(.plain)
                        .ckGameReminderMenu(show: true, on: hasRem) { toggleReminder(g) }
                }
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
                    .contextMenu {
                        Button(guide.favs.contains(ch.id) ? "Remove from favorites" : "Add to favorites",
                               systemImage: guide.favs.contains(ch.id) ? "star.slash" : "star") { toggleFav(ch) }
                    }
            }
        }
    }

    func onNowStrip<Cards: View>(_ title: String, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 16, weight: .bold)).padding(.horizontal, Platform.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) { cards() }
                    .padding(.horizontal, Platform.gutter)
            }
        }
    }
}

struct OnNowRow: Identifiable {
    let title: String
    let channels: [LiveChannel]
    var id: String { title }
}

/// A game: status pill (LIVE / HALFTIME / BREAK / FINAL, or the start time) + clock, both teams
/// with their scores, and the channel it's on.
struct OnNowGameCard: View {
    @EnvironmentObject var session: Session
    let game: LiveGame
    let live: Bool
    let reminder: Bool

    private var pill: (String, Color, Color) {
        let gold = Color(red: 0.96, green: 0.72, blue: 0.24), ink = Color(red: 0.11, green: 0.08, blue: 0)
        if !live { return (game.when.isEmpty ? "LATER" : game.when, Theme.panel, Color(red: 0.79, green: 0.76, blue: 0.95)) }
        let st = game.st.lowercased()
        if st.contains("half") { return ("HALFTIME", gold, ink) }
        if st.contains("end") || st.contains("intermission") || st.contains("delay") { return ("BREAK", gold, ink) }
        if st.contains("final") { return ("FINAL", Theme.card2, .white) }
        return ("LIVE", Color(red: 0.9, green: 0.28, blue: 0.3), .white)
    }

    var body: some View {
        let p = pill
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(p.0).font(.system(size: 10, weight: .heavy)).foregroundStyle(p.2)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(p.1, in: Capsule())
                if live && p.0 == "LIVE" && !game.clock.isEmpty {
                    Text(game.clock).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if reminder { Text("🔔").font(.system(size: 11)) }
            }
            if game.teams.count == 2 {
                ForEach(0..<2, id: \.self) { i in
                    let t = game.teams[i]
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
                        Text(t.n.isEmpty ? t.a : t.n).font(.system(size: 14)).lineLimit(1)
                        Spacer(minLength: 4)
                        if live && !t.sc.isEmpty && session.pref("liveScores", true) {
                            Text(t.sc).font(.system(size: 18, weight: .bold)).monospacedDigit()
                        }
                    }
                    .padding(.top, i == 0 ? 9 : 5)
                }
            } else {
                Text(game.t).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                    .padding(.top, 9)
            }
            Text(game.ch).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 210, alignment: .leading)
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
        .frame(width: 196, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}
#endif
