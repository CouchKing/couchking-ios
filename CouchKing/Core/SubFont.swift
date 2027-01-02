import SwiftUI
import CoreText

/// The subtitle font, the same on every platform (Jan 2 2027): Inter SemiBold, bundled. It is registered with the
/// system at start so both the app's own subtitle text and the player engine (for subtitles inside the file) can
/// find it by name. If the file is ever missing, both fall back to the system font and nothing breaks.
enum SubFont {
    static let postScript = "Inter-SemiBold"
    static let fullName = "Inter SemiBold"
    private(set) static var ready = false
    /// With the new font, what used to be Small is Normal: every size step is a fifth smaller (AJ Jan 2).
    static let sizeFactor: Double = 0.8
    static func register() {
        guard !ready, let url = Bundle.main.url(forResource: "InterSemiBold", withExtension: "ttf") else { return }
        ready = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
    static func font(_ size: CGFloat) -> Font {
        ready ? .custom(postScript, fixedSize: size) : .system(size: size, weight: .semibold)
    }
}
