import ActivityKit
import SwiftUI
import WidgetKit

// The lock-screen / Dynamic Island face of a live game (iPhone). Draws only what the app
// hands it (LiveScoreAttributes) — text, no pictures: this extension cannot go online.

@main
struct LiveScoreBundle: WidgetBundle {
    var body: some Widget { LiveScoreActivityWidget() }
}

private let ckGold = Color(red: 1.0, green: 0.78, blue: 0.24)

struct LiveScoreActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveScoreAttributes.self) { ctx in
            LockScreenScore(attrs: ctx.attributes, s: ctx.state, stale: ctx.isStale)
                .activityBackgroundTint(Color.black.opacity(0.78))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TeamSide(code: s.awayCode, score: s.awayScore, hasBall: s.possession == s.awayCode, big: false)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TeamSide(code: s.homeCode, score: s.homeScore, hasBall: s.possession == s.homeCode, big: false)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(ctx.isStale ? "Open CouchKing to refresh" : s.status)
                        .font(.caption.weight(.semibold)).foregroundStyle(ckGold).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(s.detail.isEmpty ? ctx.attributes.channel : s.detail)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } compactLeading: {
                Text("\(s.awayCode) \(s.awayScore)").font(.caption2.weight(.bold)).monospacedDigit().lineLimit(1)
            } compactTrailing: {
                Text("\(s.homeScore) \(s.homeCode)").font(.caption2.weight(.bold)).monospacedDigit().lineLimit(1)
            } minimal: {
                Text(s.awayScore + "-" + s.homeScore).font(.caption2.weight(.bold)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1)
            }
        }
    }
}

/// One team: short name over its score, a dot when it has the ball.
struct TeamSide: View {
    let code: String, score: String, hasBall: Bool, big: Bool
    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(code).font((big ? Font.headline : Font.subheadline).weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
                if hasBall { Circle().fill(ckGold).frame(width: 6, height: 6) }
            }
            Text(score.isEmpty ? "–" : score)
                .font(.system(size: big ? 34 : 24, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(.white)
    }
}

struct LockScreenScore: View {
    let attrs: LiveScoreAttributes
    let s: LiveScoreAttributes.ContentState
    let stale: Bool
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            TeamSide(code: s.awayCode, score: s.awayScore, hasBall: s.possession == s.awayCode, big: true)
                .frame(maxWidth: .infinity)
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    if !stale { Circle().fill(.red).frame(width: 7, height: 7) }
                    Text(stale ? "PAUSED" : "LIVE").font(.caption2.weight(.heavy)).foregroundStyle(stale ? Color.gray : Color.red)
                }
                Text(s.status).font(.subheadline.weight(.semibold)).foregroundStyle(ckGold)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if !s.detail.isEmpty {
                    Text(s.detail).font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                } else if !attrs.channel.isEmpty {
                    Text(attrs.channel).font(.caption2).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            TeamSide(code: s.homeCode, score: s.homeScore, hasBall: s.possession == s.homeCode, big: true)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .opacity(stale ? 0.7 : 1)
    }
}
