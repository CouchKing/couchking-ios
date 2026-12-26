#if os(iOS)
import ActivityKit
import Foundation

// LOCK-SCREEN LIVE SCORE (iPhone). The one type the app and its lock-screen extension
// (LiveScoreWidget/) both compile: what a live game looks like on the Lock Screen and in the
// Dynamic Island. The app fills it from the games feed it already fetches; nothing here talks
// to a server.
struct LiveScoreAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var awayCode: String      // short names, as the feed orders them ("MIA", "BOS")
        var awayScore: String
        var homeCode: String
        var homeScore: String
        var status: String        // "2nd 7:17", "Halftime", "Final"
        var detail: String        // down & distance / outs when the feed has it, else ""
        var possession: String    // code of the side with the ball, else ""
    }
    var title: String             // "Heat at Celtics"
    var channel: String           // where it is on
}
#endif
