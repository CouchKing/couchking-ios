import SwiftUI

/// ALL-CAPS BUILT-IN SUBTITLES (AJ Jan 2 2027, "sucks the one with the copy is all caps"; Android 2.0.455 twin).
/// Old TV shows carry the broadcast captions, typed in capitals. The server marks one downloaded file `fit: 1`
/// when it was made for the same version as this copy and is normal-case. When the in-file track that came on
/// turns out to be capitals (read off its first lines), the player moves to that file once, and remembers it for
/// the show so the next episodes start on it. A track picked by hand afterwards is left alone for that play.
final class CapsWatch {
    var done = false, letters = 0, upper = 0, lines = 0, last = ""
    func reset() { done = false; letters = 0; upper = 0; lines = 0; last = "" }
}

extension PlayerView {
    private var capsShowKey: String { "capsfit:" + request.meta.id }
    var fitSubIndex: Int? {
        subTracks.firstIndex { ($0["fit"] as? Int) == 1 && $0["nsid"] == nil && $0["embedded"] == nil && $0["url"] != nil }
    }
    /// This show's built-in subtitles were already found to be capitals: the file to start on, if this copy has one.
    var capsRememberedIndex: Int? {
        guard request.season != nil, UserDefaults.standard.bool(forKey: capsShowKey) else { return nil }
        return fitSubIndex
    }
    func capsTick(_ n: NativeEngine) {
        guard !caps.done, !isLive, subIndex >= 0, subIndex < subTracks.count,
              subTracks[subIndex]["nsid"] != nil, let fit = fitSubIndex else { return }
        let t = n.subText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != caps.last else { return }
        caps.last = t
        for ch in t where ch.isLetter { caps.letters += 1; if ch.isUppercase { caps.upper += 1 } }
        caps.lines += 1
        guard caps.lines >= 5, caps.letters >= 80 else { return }
        caps.done = true
        guard Double(caps.upper) >= Double(caps.letters) * 0.9 else { return }
        if request.season != nil { UserDefaults.standard.set(true, forKey: capsShowKey) }
        pickSub(fit)
    }
}
