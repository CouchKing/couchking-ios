#if os(tvOS) || os(macOS)
import SwiftUI

// Side-branch render check only (CK_UI_SELFTEST in the environment): the shared On Now cards and
// the drawn guide on canned data, so a build-machine screenshot shows how they paint here.
struct UISelfTest: View {
    @EnvironmentObject var session: Session
    @State private var headers: [String] = []
    private let now = LiveTV.nowMs()

    private var games: [LiveGame] {
        let gb = "https://a.espncdn.com/i/teamlogos/nfl/500/gb.png", chi = "https://a.espncdn.com/i/teamlogos/nfl/500/chi.png"
        let raw: [[String: Any]] = [
            ["chid": "cklive:c0", "t": "Packers @ Bears", "ch": "ESPN", "s": now - 3_600_000, "e": now + 3_600_000,
             "st": "7:17 - 2nd", "sp": "Football", "pos": "GB", "sit": "2nd & 7 at CHI 18", "rz": true,
             "tm": [["a": "GB", "n": "Packers", "sc": "13", "logo": gb, "to": 2], ["a": "CHI", "n": "Bears", "sc": "21", "logo": chi, "to": 3]]],
            ["chid": "cklive:c1", "t": "Heat @ Celtics", "ch": "TNT", "s": now - 3_600_000, "e": now + 3_600_000,
             "st": "Halftime", "sp": "Basketball",
             "tm": [["a": "MIA", "n": "Heat", "sc": "48"], ["a": "BOS", "n": "Celtics", "sc": "55"]]],
            ["chid": "cklive:c2", "t": "Rangers @ Bruins", "ch": "NHL Network", "s": now + 25 * 60_000, "e": now + 4 * 3_600_000,
             "when": "8:15 PM", "sp": "Hockey",
             "tm": [["a": "NYR", "n": "Rangers", "sc": ""], ["a": "BOS", "n": "Bruins", "sc": ""]]],
            ["fin": true, "t": "Jets @ Bills", "s": now - 5 * 3_600_000, "e": now + 3_600_000, "st": "Final", "sp": "Football",
             "tm": [["a": "NYJ", "n": "Jets", "sc": "10"], ["a": "BUF", "n": "Bills", "sc": "27"]]]]
        return raw.compactMap { LiveGame($0) }
    }

    private var guide: LiveGuide {
        let start = LiveTV.dayStart(0, now: now)
        var chans: [[String: Any]] = []
        var n = 0
        for sec in ["Sports", "News", "Movies", "Kids", "General"] {
            for i in 0..<3 {
                var progs: [[String: Any]] = []
                let len = (i + 1) * 30 * 60_000
                var t = start - 3_600_000
                var k = 0
                while t < start + 8 * 3_600_000 {
                    progs.append(["s": t, "e": t + len, "t": "\(sec) programme \(k + 1) with a long title"])
                    t += len; k += 1
                }
                chans.append(["id": "c\(n)", "name": "\(sec) Channel \(i + 1)", "section": sec, "progs": progs,
                              "logo": n == 0 ? "https://a.espncdn.com/i/teamlogos/nfl/500/gb.png" : ""])
                n += 1
            }
        }
        return LiveGuide(["at": now, "favs": ["c4"], "channels": chans])
    }

    private var extras: [LiveChannel] {
        [LiveChannel(id: "x1", name: "Local News 16", logo: "", section: "Local",
                     progs: [LiveProg(s: now - 3_600_000, e: now + 3_600_000, t: "Evening news")]),
         LiveChannel(id: "x2", name: "Classic Sitcoms", logo: "", section: "24/7",
                     progs: [LiveProg(s: now - 12 * 3_600_000, e: now + 96 * 3_600_000, t: "On all day")])]
    }

    @ViewBuilder private func card(_ g: LiveGame, live: Bool) -> some View {
        #if os(tvOS)
        Button {} label: { CKScaled(k: 2) { OnNowGameCard(game: g, live: live, reminder: false, now: now) } }
            .buttonStyle(TVRingButton(radius: TV.dp(14)))
        #else
        OnNowGameCard(game: g, live: live, reminder: false, now: now)
        #endif
    }

    var body: some View {
        let gs = games
        let g = guide
        let start = LiveTV.dayStart(0, now: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(gs.enumerated()), id: \.offset) { i, game in card(game, live: i != 2) }
                #if os(tvOS)
                CKScaled(k: 2) { OnNowChannelCard(channel: g.channels[3], now: now, fav: true) }
                #else
                OnNowChannelCard(channel: g.channels[3], now: now, fav: true)
                #endif
            }
            Text("JUMP TO: " + headers.joined(separator: " · ")).font(.caption).foregroundStyle(.white)
            GuideCanvasView(guide: g, dayStart: start, winEnd: start + 72 * 3_600_000, now: now,
                            onTune: { _ in }, onFav: { _ in },
                            full: true, extras: extras, onHeaders: { headers = $0 })
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg.ignoresSafeArea())
    }
}
#endif
