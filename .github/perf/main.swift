import Foundation
func ms(_ f: () -> Void) -> Double { let t = DispatchTime.now().uptimeNanoseconds; f(); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }
func stable(_ o: Any) -> Int { var h = 5381; for b in (try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) { h = (h &* 33) ^ Int(b) }; return h }
func blob(_ off: Int) -> [String: Any] {
    let ids = (0..<5000).map { "tt\(1000 + ($0 + off) / 40):\((($0 + off) / 10) % 9 + 1):\(($0 + off) % 40)" }
    var added: [String: Any] = [:], pos: [String: Any] = [:]
    for (i, x) in ids.enumerated() where i % 3 == 0 { added["wt:" + x] = 1_790_000_000_000 + i + off; pos[x] = "\(i)|2600000|\(1_790_000_000_000 + i + off)" }
    let s: [String: Any] = ["watchedIds": ids, "addedTs": added, "removedTs": ["wt:" + ids[7]: 1_799_000_000_000], "positions": pos,
                            "watchlist": (0..<300).map { ["id": "tt\($0 + off)", "type": "movie", "name": "N\($0)"] as [String: Any] }]
    return ["v": 2, "profiles": [["id": "p1", "name": "A"]], "states": ["p1": s]]
}
let a = blob(0), b = blob(400)
var m: [String: Any] = [:]
let t = (0..<5).map { _ in ms { m = StateMerge.merge(local: a, remote: b) } }.min()!
let again = StateMerge.merge(local: m, remote: b)
print("MERGE hash \(stable(m)) ids \(((m["states"] as! [String: Any])["p1"] as! [String: Any]).count) ms \(t) settles \(NSDictionary(dictionary: again).isEqual(to: m))")
let days = (0..<3000).map { i -> String in let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let s = f.string(from: Date(timeIntervalSince1970: Double(-700_000_000 + i * 830_000))); return i % 3 == 0 ? String(s.prefix(10)) : i % 3 == 1 ? s : String(s.prefix(19)) + "Z" }
    + ["", "bad", "2024-13-40", "2024-02-30T00:00:00.000Z", "2024-05-01T10:00:00", "2024-05-01T10:00:00+02:00", "2024-05-01T10:00:00.5Z"]
var out: [Int] = []
let d = ms { out = days.map { Session.airMs($0) } }
print("DATES hash \(stable(out)) ms \(d) odd \(out.suffix(7))")
func showAVUnion(_ a: [String: Any]?, _ b: [String: Any]?) -> [String: Any]? { b ?? a }
