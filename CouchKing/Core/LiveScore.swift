#if os(iOS)
import ActivityKit
import UIKit

/// Starts, refreshes and ends the lock-screen score for the live game being watched.
/// Everything is local: the player hands over the game from the feed each time it refreshes
/// (every 30 seconds while a game is live) and says when the channel is left.
///
/// iPhone only. It needs the lock-screen extension inside the app (LiveScoreWidget/); a build
/// without it, a phone with Live Activities switched off, or an iPad simply never shows one —
/// every call here is then a quiet no-op.
@MainActor
enum LiveScore {
    private static var activity: Activity<LiveScoreAttributes>?
    private static var gameId = ""
    private static var misses = 0

    private static var allowed: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// The game on the channel being watched right now (nil = none / not in the live list).
    static func show(_ game: LiveGame?) async {
        guard allowed else { await end(); return }
        guard let g = game, g.teams.count == 2 else {
            // one empty refresh (a blip in the feed) is forgiven; two in a row = it's over
            misses += 1
            if misses < 2, activity != nil { return }
            await end()
            return
        }
        misses = 0
        let state = LiveScoreAttributes.ContentState(
            awayCode: code(g.teams[0]), awayScore: g.teams[0].sc,
            homeCode: code(g.teams[1]), homeScore: g.teams[1].sc,
            status: g.clock.isEmpty ? g.st : g.clock, detail: g.sit, possession: g.pos)
        // if the app stops refreshing (suspended, signal lost) the card says so after 3 minutes
        // instead of showing an old score as current
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(180))
        if let a = activity, gameId == g.id, a.activityState == .active || a.activityState == .stale {
            await a.update(content)
            return
        }
        await end()
        // a new card can only be put up while the app is on screen
        guard UIApplication.shared.applicationState != .background else { return }
        let attrs = LiveScoreAttributes(title: g.t, channel: g.ch)
        activity = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        gameId = activity == nil ? "" : g.id
    }

    /// The channel was left (or the game ended): take the score off the Lock Screen now.
    static func end() async {
        misses = 0
        gameId = ""
        guard let a = activity else { return }
        activity = nil
        await a.end(nil, dismissalPolicy: .immediate)
    }

    /// App launch: a score left over from a run that was killed mid-game has nobody updating it.
    static func sweep() async {
        for a in Activity<LiveScoreAttributes>.activities where a.id != activity?.id {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func code(_ t: LiveTeam) -> String {
        let c = t.a.isEmpty ? t.n : t.a
        return String(c.prefix(12))
    }
}
#endif
