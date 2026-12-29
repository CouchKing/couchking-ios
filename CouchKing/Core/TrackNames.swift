import Foundation
import AVFoundation

/// What the audio and subtitle menus call each track: the language plus what the file says
/// about it (SDH, Forced, Commentary, 5.1, the release a downloaded file was made for), never
/// a bare "English 7". Two different tracks that would read the same get "(2)", "(3)" …;
/// only the very same file listed twice is dropped (`unique`).
enum TrackNames {
    private static func has(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "eng" → "English", "pt-BR" → "Portuguese (BR)", "" / "und" → "".
    static func language(_ raw: String) -> String {
        let code = Lang.canon(raw)
        guard !code.isEmpty else { return "" }
        let name = (Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code).ckFirstUpper
        let parts = raw.split(separator: "-")
        guard parts.count == 2, parts[0].count <= 3, (2...4).contains(parts[1].count) else { return name }
        return "\(name) (\(parts[1].uppercased()))"
    }

    /// "Portuguese (BR)" → "Portuguese".
    static func plain(_ language: String) -> String { language.components(separatedBy: " (")[0] }

    /// The same label twice → "X", "X (2)" … so every row can be told apart.
    static func distinct(_ labels: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return labels.map { l in
            let n = (seen[l] ?? 0) + 1
            seen[l] = n
            return n == 1 ? l : "\(l) (\(n))"
        }
    }

    // MARK: subtitles

    static func isCommentary(_ t: [String: Any]) -> Bool { has(t["name"] as? String ?? "", "commentary") }

    /// Drops a downloaded file that is already in the list (same address). Tracks inside the
    /// video are always kept.
    static func unique(_ subs: [[String: Any]]) -> [[String: Any]] {
        var seen = Set<String>()
        return subs.filter { s in
            guard s["embedded"] == nil, s["nsid"] == nil, let u = s["url"] as? String, !u.isEmpty else { return true }
            return seen.insert(u).inserted
        }
    }

    static func subs(_ tracks: [[String: Any]]) -> [String] { distinct(tracks.map(sub)) }

    private static func sub(_ t: [String: Any]) -> String {
        let inVideo = t["embedded"] != nil || t["nsid"] != nil
        let name = t["name"] as? String ?? "", langRaw = t["lang"] as? String ?? ""
        let file = (t["file"] as? String ?? "") + " " + (t["rel"] as? String ?? "")
        var lang = language(langRaw)
        if lang.isEmpty, has(name, "english") { lang = "English" }
        var title = name.hasPrefix("Embedded · ") ? String(name.dropFirst(11)) : name
        // "English 7", "English (OpenSubtitles 3) (HI)", "eng": a number or a code says nothing
        if has(title, #"^\p{L}+( \d+)?( \(OpenSubtitles \d+\))?( \((HI|SDH)\))?$"#), !lang.isEmpty,
           title.lowercased() == langRaw.lowercased() || has(title, "^" + NSRegularExpression.escapedPattern(for: plain(lang))) {
            title = ""
        }
        var parts: [String] = []
        if title.isEmpty { parts.append(lang.isEmpty ? "Subtitles" : lang) }
        else if lang.isEmpty || has(title, NSRegularExpression.escapedPattern(for: plain(lang))) { parts.append(title) }
        else { parts += [lang, title] }
        if t["forced"] as? Bool == true || has(name, "forced") || has(file, #"[. _-]forced[. _-]"#), !has(title, "forced") {
            parts.append("Forced")
        }
        if t["hi"] as? Bool == true || has(name, #"\b(sdh|hi|cc)\b|hearing"#) || has(file, #"\bsdh\b|[.-](hi|cc)\.|hearing"#),
           !has(file, #"\bnon-?(hi|sdh)\b"#),   // "NonHI.cc.en.srt" says it is the plain one
           !has(title, #"\b(sdh|hi|cc)\b|hearing"#) {
            parts.append("SDH")
        }
        if has(file, "commentary"), !has(title, "commentary") { parts.append("Commentary") }
        if !inVideo {
            let r = release(file, format: t["fmt"] as? String ?? "", group: t["grp"] as? String ?? "")
            if !r.isEmpty { parts.append(r) }
        }
        return (inVideo ? "Embedded · " : "") + parts.joined(separator: " · ")
    }

    /// The copy a downloaded file was timed for: "BluRay REWARD", "WEB NTb", "DVD".
    private static func release(_ file: String, format: String, group: String) -> String {
        var f = format
        if f.isEmpty {
            if has(file, #"blu-?ray|b[dr]-?rip"#) { f = "BluRay" }
            else if has(file, #"web-?(dl|rip)|[. _-]web[. _-]"#) { f = "WEB" }
            else if has(file, "hdtv") { f = "HDTV" }
            else if has(file, #"dvd"#) { f = "DVD" }
        }
        return [f, group].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: audio (AVPlayer's own menu)

    /// Names for the player's audio options. Channels come from the file's audio tracks, only
    /// when they line up one to one with the options.
    static func audio(_ opts: [AVMediaSelectionOption], asset: AVAsset) async -> [String] {
        var channels: [Int] = []
        if let tracks = try? await asset.loadTracks(withMediaType: .audio), tracks.count == opts.count {
            for t in tracks {
                let d = (try? await t.load(.formatDescriptions))?.first
                channels.append(d.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }.map { Int($0) } ?? 0)
            }
        }
        return distinct(opts.enumerated().map { i, o in
            var parts = [o.displayName]
            let shown = o.displayName
            if o.hasMediaCharacteristic(.isAuxiliaryContent), !has(shown, "commentary") { parts.append("Commentary") }
            if o.hasMediaCharacteristic(.describesVideoForAccessibility), !has(shown, "descri") { parts.append("Audio description") }
            if i < channels.count, let c = channelText(channels[i]), !has(shown, NSRegularExpression.escapedPattern(for: c)) { parts.append(c) }
            return parts.joined(separator: " · ")
        })
    }

    static func channelText(_ n: Int) -> String? {
        n >= 8 ? "7.1" : n >= 6 ? "5.1" : n == 2 ? "Stereo" : nil
    }
}

private extension String {
    var ckFirstUpper: String { prefix(1).uppercased() + dropFirst() }
}
