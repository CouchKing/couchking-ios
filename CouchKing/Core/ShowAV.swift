import Foundation
import AVFoundation

// PER-SHOW AUDIO + SUBTITLE MEMORY.
//
// Pick an audio language or a subtitle choice (a language, or Off) while watching a series
// and every later episode of THAT show opens the same way — on both player engines. Movies
// (and shows nobody has touched) keep the profile's global default from Settings.
//
// Where it lives: the active profile's synced content blob, under its own key
//   showAV: { "<series id>": { "a": "ja", "s": "off", "ts": <ms> } }
// — NOT inside `prefs`, because other apps rebuild `prefs` from a fixed list of settings on
// every push and would wipe it. A key of its own rides the existing /tvapp/state sync
// untouched (unknown keys are carried along by every merge), so the memory follows the
// profile to the person's other Apple devices with no new endpoint.

/// Language codes as files, the system and people spell them → one short form.
enum Lang {
    private static let table: [String: String] = [
        "en": "en", "eng": "en", "english": "en",
        "es": "es", "spa": "es", "spanish": "es", "espanol": "es", "español": "es",
        "fr": "fr", "fre": "fr", "fra": "fr", "french": "fr",
        "de": "de", "ger": "de", "deu": "de", "german": "de",
        "it": "it", "ita": "it", "italian": "it",
        "pt": "pt", "por": "pt", "portuguese": "pt",
        "ja": "ja", "jpn": "ja", "japanese": "ja",
        "ko": "ko", "kor": "ko", "korean": "ko",
        "zh": "zh", "chi": "zh", "zho": "zh", "chinese": "zh",
        "ru": "ru", "rus": "ru", "russian": "ru",
        "ar": "ar", "ara": "ar", "arabic": "ar",
        "hi": "hi", "hin": "hi", "hindi": "hi",
        "nl": "nl", "dut": "nl", "nld": "nl", "dutch": "nl",
        "sv": "sv", "swe": "sv", "swedish": "sv",
        "no": "no", "nor": "no", "nob": "no", "norwegian": "no",
        "da": "da", "dan": "da", "danish": "da",
        "fi": "fi", "fin": "fi", "finnish": "fi",
        "pl": "pl", "pol": "pl", "polish": "pl",
        "tr": "tr", "tur": "tr", "turkish": "tr",
        "he": "he", "heb": "he", "hebrew": "he",
        "el": "el", "gre": "el", "ell": "el", "greek": "el",
        "cs": "cs", "cze": "cs", "ces": "cs", "czech": "cs",
        "hu": "hu", "hun": "hu", "hungarian": "hu",
        "ro": "ro", "rum": "ro", "ron": "ro", "romanian": "ro",
        "th": "th", "tha": "th", "thai": "th",
        "vi": "vi", "vie": "vi", "vietnamese": "vi",
        "id": "id", "ind": "id", "indonesian": "id",
        "uk": "uk", "ukr": "uk", "ukrainian": "uk",
    ]

    /// "eng" / "English (OpenSubtitles 2)" / "en-US" → "en". Unknown codes pass through
    /// lowercased; nothing usable ("", "und") → "".
    static func canon(_ raw: String) -> String {
        let head = String(raw.lowercased().trimmingCharacters(in: .whitespaces).prefix { $0.isLetter })
        if head.isEmpty || head == "und" || head == "unknown" { return "" }
        return table[head] ?? head
    }

    /// Every code a file might use for this language, comma-joined ("en,eng") — the native
    /// engine's preferred-audio list. "" for "any" / nothing.
    static func variants(_ code: String) -> String {
        let c = canon(code)
        if c.isEmpty || c == "any" { return "" }
        let codes = table.filter { $0.value == c && $0.key.count <= 3 }.map(\.key).sorted {
            $0.count != $1.count ? $0.count < $1.count : $0 < $1
        }
        return codes.isEmpty ? c : codes.joined(separator: ",")
    }
}

extension Session {
    /// What this profile last chose for a show: audio language, and subtitle language or "off".
    /// nil = never chosen (the global default applies).
    func showAV(_ seriesId: String) -> (audio: String?, sub: String?) {
        guard let e = (pstate()["showAV"] as? [String: Any])?[seriesId] as? [String: Any] else { return (nil, nil) }
        let a = e["a"] as? String, s = e["s"] as? String
        return ((a ?? "").isEmpty ? nil : a, (s ?? "").isEmpty ? nil : s)
    }

    /// Remember a choice for a show (only the part that is passed changes).
    func setShowAV(_ seriesId: String, audio: String? = nil, sub: String? = nil) {
        guard !seriesId.isEmpty, audio != nil || sub != nil else { return }
        var ps = pstate()
        var all = ps["showAV"] as? [String: Any] ?? [:]
        var e = all[seriesId] as? [String: Any] ?? [:]
        if let audio, !audio.isEmpty { e["a"] = audio }
        if let sub, !sub.isEmpty { e["s"] = sub }
        e["ts"] = Int(Date().timeIntervalSince1970 * 1000)
        all[seriesId] = e
        // keep the blob small: the 200 most recently touched shows
        if all.count > 200 {
            let keep = all.sorted { StateMerge.showAVStamp($0.value) > StateMerge.showAVStamp($1.value) }.prefix(200)
            all = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        ps["showAV"] = all
        setPstate(ps)
    }
}

extension StateMerge {
    static func showAVStamp(_ v: Any) -> Int {
        let t = (v as? [String: Any])?["ts"]
        return (t as? Int) ?? Int((t as? Double) ?? 0)
    }
    /// Two devices' show memories: per show, the more recent choice wins.
    static func showAVUnion(_ a: [String: Any]?, _ b: [String: Any]?) -> [String: Any]? {
        guard a != nil || b != nil else { return nil }
        var out = b ?? [:]
        for (k, v) in a ?? [:] {
            if let cur = out[k], showAVStamp(cur) >= showAVStamp(v) { continue }
            out[k] = v
        }
        return out
    }
}

extension AVMediaSelectionOption {
    /// The option's language as a short code ("" when the file doesn't say).
    var ckLang: String {
        let code = locale?.language.languageCode?.identifier ?? extendedLanguageTag ?? ""
        return Lang.canon(code)
    }
}
