import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Thin URLSession client for the CouchKing account service. The service lives at
// couchking.app for every client (desktop app.js `SERVICE = 'https://couchking.app'`, the
// Android store build's default service); Settings → Addons can point a power user at another
// service base, which is stored as an override. Streams come from the user's ADDON, which is a
// different host — adding an addon never changes where accounts live.
struct API {
    static let defaultService = "https://couchking.app"

    /// STABLE per-install id so a new build/login isn't logged as a "new device" (the server
    /// keyed iOS by the URLSession UA, which carries the build number → every update pinged).
    static let deviceId: String = {
        let k = "ckDeviceId"
        if let v = UserDefaults.standard.string(forKey: k) { return v }
        #if canImport(UIKit)
        let v = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        #else
        let v = UUID().uuidString
        #endif
        UserDefaults.standard.set(v, forKey: k)
        return v
    }()
    #if os(tvOS)
    static let deviceModel = "Apple TV"
    #elseif os(iOS)
    static let deviceModel = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    #else
    static let deviceModel = "Mac"
    #endif

    /// Stamp the stable-device headers onto every request (read by the server tvRecordDevice).
    static func stampDevice(_ req: inout URLRequest) {
        req.setValue(deviceId, forHTTPHeaderField: "X-CK-Device")
        req.setValue(deviceModel, forHTTPHeaderField: "X-CK-Model")
    }

    /// Stream urls (/tbplay/ · /play/) carry the device id as `&d=` so the server's per-device
    /// slot accounting works even where the X-CK headers can't ride along (AVPlayer's own
    /// media fetches don't go through stampDevice). No-op for any other url; never doubles up.
    static func withDevice(_ url: URL) -> URL {
        let p = url.path
        guard p.contains("/tbplay/") || p.contains("/play/") || p.contains("/live/"),
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let q = c.percentEncodedQuery ?? ""
        guard !q.split(separator: "&").contains(where: { $0.hasPrefix("d=") }) else { return url }
        var add = "d=\(deviceId)"
        // live channels also say who is watching: "Recently watched" is per profile
        if p.contains("/live/"), let who = UserDefaults.standard.string(forKey: "curProfile"),
           !who.isEmpty, who.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) { add += "&p=\(who)" }
        c.percentEncodedQuery = q.isEmpty ? add : q + "&" + add
        return c.url ?? url
    }

    /// The account service base: the user's override when set, else the default.
    static var serviceBase: String {
        get {
            let o = UserDefaults.standard.string(forKey: "serviceBase") ?? ""
            return o.isEmpty ? defaultService : o
        }
        set { UserDefaults.standard.set(newValue, forKey: "serviceBase") }
    }

    /// Raw fetch that keeps the HTTP status (the stream gate answers 429/503/403 with a reason).
    /// `fresh` skips URLCache entirely (never a disk copy) — per-profile payloads like
    /// guide.json must not survive an app kill (the ★ "disappeared" on cold reopen, Nov 14).
    static func fetch(_ path: String, base: String? = nil, timeout: TimeInterval = 20, fresh: Bool = false) async throws -> (Data, Int) {
        let b = base ?? serviceBase
        guard !b.isEmpty, let url = URL(string: b + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        if fresh { req.cachePolicy = .reloadIgnoringLocalCacheData }
        stampDevice(&req)
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func get(_ path: String, base: String? = nil) async throws -> Data {
        let (data, code) = try await fetch(path, base: base)
        guard code == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// POST a JSON body; the reply parsed as JSON (empty dict when the body isn't JSON).
    /// Throws only when the request can't be made at all (no network, bad URL).
    static func postJSON(_ path: String, body: [String: Any], base: String? = nil,
                         timeout: TimeInterval = 20) async throws -> [String: Any] {
        let (r, _) = try await postStatus(path, body: body, base: base, timeout: timeout)
        return r
    }

    /// POST with the HTTP status kept (auth answers 401/403 with an `error` body).
    static func postStatus(_ path: String, body: [String: Any], base: String? = nil,
                           timeout: TimeInterval = 20) async throws -> ([String: Any], Int) {
        let b = base ?? serviceBase
        guard !b.isEmpty, let url = URL(string: b + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = timeout
        stampDevice(&req)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let parsed = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (parsed, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func json(_ path: String, base: String? = nil) async throws -> [String: Any] {
        let d = try await get(path, base: base)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// Status-preserving JSON fetch: (body, status). Body is empty on non-JSON.
    static func jsonStatus(_ path: String, base: String? = nil, fresh: Bool = false) async throws -> ([String: Any], Int) {
        let (d, code) = try await fetch(path, base: base, fresh: fresh)
        return ((try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:], code)
    }

    /// Access-gate probe on a stream URL (Android liveTune gate): a HEAD that surfaces
    /// 429 (device cap) / 503 (capacity) / 403 (not on plan) BEFORE the player spins.
    static func probe(_ url: URL, timeout: TimeInterval = 8) async -> Int {
        // the answer is per device (is THIS one let in?): say which, the way the player's own address does
        var req = URLRequest(url: withDevice(url))
        req.timeoutInterval = timeout
        req.httpMethod = "HEAD"
        stampDevice(&req)
        guard let r = try? await URLSession.shared.data(for: req) else { return 0 }
        return (r.1 as? HTTPURLResponse)?.statusCode ?? 0
    }

    /// Walk a stream url's redirect chain BY HAND — HEAD each hop with redirects STOPPED
    /// (delegate answers nil), read Location ourselves, up to `maxHops` — so the player can
    /// ask "is this url still 302-ing to a notice clip?" without ever starting a second
    /// playback. Returns every url in the chain (start + each Location); nil when the very
    /// first request couldn't be made at all (network blip = inconclusive, NOT "clean").
    static func redirectChain(_ url: URL, maxHops: Int = 4) async -> [String]? {
        var chain = [url.absoluteString]
        var cur = url
        for hop in 0..<maxHops {
            var req = URLRequest(url: cur)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 8
            stampDevice(&req)
            guard let (_, resp) = try? await URLSession.shared.data(for: req, delegate: RedirectStopper.shared),
                  let http = resp as? HTTPURLResponse else { return hop == 0 ? nil : chain }
            guard (300..<400).contains(http.statusCode),
                  let loc = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: loc, relativeTo: cur)?.absoluteURL else { return chain }
            chain.append(next.absoluteString)
            cur = next
        }
        return chain
    }

    /// base64url (IOS_CONTRACTS §4): standard base64 with + → -, / → _, padding stripped.
    static func b64url(_ s: String) -> String {
        Data(s.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The centered CouchKing modal copy for a gate status (Android showTopBanner reasons).
    static func gateReason(_ code: Int) -> String? {
        switch code {
        case 429: return "You're already watching on another device. Stop playback there to watch here."
        case 503: return "CouchKing is at full capacity right now — try again in a few minutes."
        case 403: return "This isn't part of your plan. Upgrade to watch it."
        default: return nil
        }
    }

    /// Task delegate that refuses every redirect, so the 3xx response itself (with its
    /// Location header) comes back to the caller — redirectChain's one moving part.
    final class RedirectStopper: NSObject, URLSessionTaskDelegate {
        static let shared = RedirectStopper()
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Normalise a pasted service / addon address: scheme added, manifest suffix + trailing
    /// slash dropped (desktop addonsPage + Android showAddons do the same).
    static func normalizeAddress(_ raw: String) -> String {
        var u = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.isEmpty { return "" }
        if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") { u = "https://" + u }
        if u.lowercased().hasSuffix("/manifest.json") { u = String(u.dropLast("/manifest.json".count)) }
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }
}
