#if os(tvOS) || os(macOS)
import SwiftUI

// Settings on Apple TV + Mac — the hub BOTH reference apps draw (Firestick MainActivity
// showSettings / showPlayerSettings / showAddons / showAbout / showShelfPicker /
// showShelfReorder + settingRow2; desktop app.js renderSettings / settingsSub + style.css
// .user-card / .ssection / .srow): title, user card (avatar letter · email · access line),
// account rows, a SETTINGS section of value rows, and category sub-pages — not one long form.
// Apple TV: 1dp = 2pt, rows fill #2C2649 on focus (no ring). Mac: rows max 560px, hover #241F3D.
// Sub-pages are value routes so the Apple TV shell's Menu button pops them one at a time.

enum HubRoute: Hashable { case signIn, forgot, player, addons, about, terms, privacy, shelves, reorder, accent }

struct SettingsHub: View {
    @EnvironmentObject var session: Session
    @Environment(\.ckClose) private var ckClose
    @State private var syncMsg = ""
    @State private var err = ""
    @State private var confirmDelete = false
    @State private var confirmOut = false

    @State private var showReport = false

    // Same organisation as the iPhone settings (SettingsView.sec): Account first, then
    // Home · Live TV & Sports · Playback · Look · Help & About, with real switches. Apple TV has no
    // Notifications (alerts are for phones); the Mac has the website's switch for them, in its two panes.
    var body: some View {
        Group {
            #if os(macOS)
            macPanes
            #else
            HubPage(title: "Settings", root: true, onBack: ckClose) {
                accountRows
                homeRows
                liveRows
                playbackRows
                lookRows
                helpRows
            }
            #endif
        }
        .navigationDestination(for: HubRoute.self) { r in
            switch r {
            case .signIn: HubSignIn()
            case .forgot: HubForgot()
            case .player: HubPlayer()
            case .addons: HubAddons()
            case .about: HubAbout()
            case .terms: HubText(title: "Terms & Conditions", text: Legal.terms)
            case .privacy: HubText(title: "Privacy Policy", text: Legal.privacy)
            case .shelves: HubShelves()
            case .reorder: HubReorder()
            case .accent: HubAccent()
            }
        }
        // silent service-assignment refresh on open (showSettings)
        .task { await session.checkAccess() }
        .confirmSignOut($confirmOut) { session.signOut() }
        .overlay {
            if confirmDelete {
                ConfirmCard(title: "Delete account?",
                            text: "This permanently deletes your account and synced library on the server.",
                            confirm: "Delete") {
                    confirmDelete = false
                    Task { if !(await session.deleteAccount()) { err = "Couldn't delete — check your connection" } }
                } cancel: { confirmDelete = false }
            }
            #if os(macOS)
            if showReport {
                ReportProblemCard(ctx: "Settings", dismiss: { showReport = false })
                    .environmentObject(session)
            }
            #endif
        }
    }

    @ViewBuilder private var accountRows: some View {
        HubSection(text: "ACCOUNT")
        HubUserCard(accessLine: accessLine)
        if session.signedIn {
            HubRow(label: "Sync library now", value: syncMsg) {
                syncMsg = "Syncing…"
                Task {
                    await session.pull(); await session.checkAccess(); await session.detectLiveTv()
                    syncMsg = "Library synced"
                    try? await Task.sleep(for: .seconds(2))
                    syncMsg = ""
                }
            }
            HubRow(label: "Sign out") { confirmOut = true }
            HubRow(label: "Delete account") { confirmDelete = true }
            if !err.isEmpty { HubDim(text: err) }
        }
    }

    @ViewBuilder private var homeRows: some View {
        HubSection(text: "HOME")
        HubLink(label: "Shelves", value: "\(session.enabledShelves().count) shelves", route: .shelves)
        HubLink(label: "Shelf order", value: "", route: .reorder)
        // Top 10 Today row toggle — addon users only (a home row the shell never has)
        if session.hasAddon { HubSwitch(label: "Top 10 Today on Home", key: "top10Row", def: true) }
        HubSwitch(label: "Hide watched titles", key: "hideWatched", def: false)
        HubRow(label: "Open app on", value: landingValue) {
            let opts = landingOptions
            let i = opts.firstIndex(of: landingValue) ?? 0
            session.setPref("landingTab", opts[(i + 1) % opts.count])
        }
    }

    /// The sports master switch: off = no live games, no upcoming games, no sports sections
    /// anywhere in Live TV. Live-TV plans only — display-only either way; access is decided
    /// server-side on every request.
    @ViewBuilder private var liveRows: some View {
        if session.liveTvOn && session.canStream {
            HubSection(text: "LIVE TV & SPORTS")
            HubSwitch(label: "Sports", key: "guideSports", def: true)
            HubSwitch(label: "Live scores on games", key: "liveScores", def: true)
            HubDim(text: "Games, scores and sports channels. Turn off to hide them everywhere in Live TV.")
        }
    }

    /// Player settings only exist when there's something to play; guests never see addons.
    @ViewBuilder private var playbackRows: some View {
        if session.hasAddon || session.signedIn {
            HubSection(text: "PLAYBACK")
            if session.hasAddon { HubLink(label: "Player", value: "Subtitles, audio, autoplay", route: .player) }
            if session.signedIn { HubLink(label: "Addons", value: "\(session.addons.count) added", route: .addons) }
        }
    }

    @ViewBuilder private var lookRows: some View {
        HubSection(text: "LOOK")
        HubLink(label: "Accent color", value: session.pref("accentName", "Royal (default)"), route: .accent)
        HubSwitch(label: "Show titles under posters", key: "showTitles", def: true)
        HubSwitch(label: "Blur unwatched episode images", key: "blurUnwatched", def: false)
    }

    @ViewBuilder private var helpRows: some View {
        HubSection(text: "HELP & ABOUT")
        #if os(macOS)
        HubRow(label: "Report a problem", value: "Type what's wrong") { showReport = true }
        #endif
        HubLink(label: "Legal & About", route: .about)
    }

    #if os(macOS)
    // THE NEW LAYOUT (the website's and the TV app's since Dec 26; the Mac still had the one long list —
    // AJ Dec 31): the categories down the left, Account first, and the picked one's options beside them.
    // Same categories, order and wording as the website; Playback is right on the page, not a page further in.
    private static var lastCat = "Account"            // the one that was open, for the next visit in this run
    @State private var cat = SettingsHub.lastCat
    private var cats: [String] {
        var out = ["Account", "Home"]
        if session.liveTvOn && session.canStream { out.append("Live TV & Sports") }
        if session.hasAddon { out.append("Playback") }
        out += ["Look", "Notifications", "Help & About"]
        return out
    }
    private static let catIcon: [String: String] = [
        "Account": "person.crop.circle", "Home": "house",
        "Live TV & Sports": "dot.radiowaves.left.and.right", "Playback": "play.circle",
        "Look": "paintbrush", "Notifications": "bell", "Help & About": "questionmark.circle"]

    private var macPanes: some View {
        let open = cats.contains(cat) ? cat : "Account"
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings").font(.system(size: 24, weight: .bold)).foregroundStyle(Desk.fg)
                    .padding(.top, 6.4).padding(.bottom, 12).padding(.leading, 12)
                ForEach(cats, id: \.self) { c in
                    Hovering { hover in
                        Button { cat = c; SettingsHub.lastCat = c } label: {
                            HStack(spacing: 12) {
                                Image(systemName: SettingsHub.catIcon[c] ?? "circle").font(.system(size: 15)).frame(width: 22)
                                Text(c).font(.system(size: 15.2, weight: .bold)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(c == open || hover ? Desk.fg : Desk.muted)
                            .padding(.horizontal, 12).padding(.vertical, 10.4)
                            .background(c == open ? Desk.card2 : (hover ? Desk.card : Color.clear),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(width: 236, alignment: .leading)
            .padding(.top, Desk.pageTop).padding(.leading, Desk.pageSide - 12).padding(.trailing, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(open).font(.system(size: 19.2, weight: .heavy)).foregroundStyle(Desk.fg)
                        .padding(.top, 10).padding(.bottom, 6)
                    pane(open)
                }
                .padding(.top, Desk.pageTop).padding(.trailing, Desk.pageSide).padding(.bottom, Desk.pageBottom)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Desk.bg.ignoresSafeArea())
    }

    @ViewBuilder private func pane(_ c: String) -> some View {
        switch c {
        case "Home": homePane
        case "Live TV & Sports": livePane
        case "Playback": playbackPane
        case "Look": lookPane
        case "Notifications": notifyPane
        case "Help & About": helpPane
        default: accountPane
        }
    }

    @ViewBuilder private var accountPane: some View {
        HubUserCard(accessLine: accessLine)
        if session.signedIn {
            HubRow(label: "Sync library now", value: syncMsg) {
                syncMsg = "Syncing…"
                Task {
                    await session.pull(); await session.checkAccess(); await session.detectLiveTv()
                    syncMsg = "Library synced"
                    try? await Task.sleep(for: .seconds(2))
                    syncMsg = ""
                }
            }
            HubRow(label: "Sign out") { confirmOut = true }
            HubRow(label: "Delete account") { confirmDelete = true }
            if !err.isEmpty { HubDim(text: err) }
        }
    }

    @ViewBuilder private var homePane: some View {
        HubLink(label: "Shelves", value: "\(session.enabledShelves().count) shelves", route: .shelves)
        HubLink(label: "Shelf order", value: "", route: .reorder)
        if session.hasAddon { HubSwitch(label: "Top 10 Today on Home", key: "top10Row", def: true) }
        HubChoice(label: "Open app on", options: landingOptions.map { ($0, $0) }, value: landingValue) {
            session.setPref("landingTab", $0)
        }
        HubSwitch(label: "Hide watched titles", key: "hideWatched", def: false)
    }

    @ViewBuilder private var livePane: some View {
        HubSwitch(label: "Live scores on games", key: "liveScores", def: true)
        HubSwitch(label: "Sports (games, scores, sports channels)", key: "guideSports", def: true)
    }

    /// The website's Playback page, row for row: how episodes start, then subtitles with the live sample.
    /// The Mac's own extras (subtitle background / outline / position, audio language, the player engine)
    /// follow in the same groups.
    @ViewBuilder private var playbackPane: some View {
        let ask: Int = min(10, max(0, session.pref("stillEps", 3)))
        let seek: Int = session.pref("seekStep", 10)
        HubSwitch(label: "Autoplay next episode", key: "autoplayNext", def: true)
        HubChoice(label: "Ask \"Are you still watching?\"", options: (0...10).map { ($0, PlayerSettingsView.askName($0)) },
                  value: ask) { session.setPref("stillEps", $0) }
        HubSwitch(label: "Play Buttons Instead of Streams List", key: "playButtons", def: true)
        HubChoice(label: "Continue Watching opens", options: [(false, "Play"), (true, "Episode list")],
                  value: session.pref("cwTitlePage", false)) { session.setPref("cwTitlePage", $0) }
        HubChoice(label: "Seek step", options: [5, 10, 15, 30].map { ($0, "\($0) seconds") },
                  value: [5, 10, 15, 30].contains(seek) ? seek : 10) { session.setPref("seekStep", $0) }
        if NativeEngine.available {
            let eng: Bool = session.pref("nativePlayer", true)
            HubToggle(label: "New player engine", on: eng) {
                session.setPref("nativePlayer", $0)
                if $0 { NativeEngine.resetTrip() }
            }
        }
        subtitleRows
        HubSection(text: "AUDIO")
        let audio: String = session.pref("audioLang", "en")
        HubChoice(label: "Audio language",
                  options: PlayerSettingsView.audioCodes.map { ($0, PlayerSettingsView.audioName($0)) },
                  value: PlayerSettingsView.audioCodes.contains(audio) ? audio : "en") { session.setPref("audioLang", $0) }
        HubChoice(label: "Anime audio", options: PlayerSettingsView.animeChoices,
                  value: session.animeAudio) { session.setAnimeAudio($0) }
    }

    @ViewBuilder private var subtitleRows: some View {
        let sizes: [(Double, String)] = [(0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Huge")]
        let scale: Double = session.pref("subScale", 1.0)
        let size: Double = sizes.first { abs($0.0 - scale) < 0.01 }?.0 ?? 1.0
        let subLang: String = session.pref("subLang", "off")
        let pos: Int = min(2, max(0, session.pref("subPos", 0)))
        HubSection(text: "SUBTITLES")
        HubToggle(label: "Subtitles (English)", on: subLang != "off") { session.setPref("subLang", $0 ? "en" : "off") }
        HubChoice(label: "Subtitle size", options: sizes, value: size) { session.setPref("subScale", $0) }
        HubSwitch(label: "Background", key: "subBg", def: false)
        HubSwitch(label: "Outline", key: "subOutline", def: true)
        HubChoice(label: "Position", options: [(0, "Normal"), (1, "Raised"), (2, "High")], value: pos) {
            session.setPref("subPos", $0)
        }
        HubSubSample()
    }

    @ViewBuilder private var lookPane: some View {
        HubLink(label: "Accent color", value: session.pref("accentName", "Royal (default)"), route: .accent)
        HubSwitch(label: "Show titles under posters", key: "showTitles", def: true)
        HubSwitch(label: "Blur unwatched episode images", key: "blurUnwatched", def: false)
    }

    /// The same synced switch as the website's: the alerts themselves arrive on the phone.
    @ViewBuilder private var notifyPane: some View {
        HubSwitch(label: "New episode notifications", key: "notifNewEps", def: false)
        HubDim(text: "Alerts for new episodes arrive on your phone.")
    }

    @ViewBuilder private var helpPane: some View {
        HubRow(label: "Report a problem", value: "Type what's wrong") { showReport = true }
        HubLink(label: "Addons", value: session.signedIn ? "\(session.addons.count) added" : "sign in to add", route: .addons)
        HubLink(label: "Legal & About", route: .about)
    }
    #endif

    private var landingOptions: [String] {
        (session.liveTvOn && session.canStream) ? ["Home", "Live TV", "Library"] : ["Home", "Library"]
    }
    private var landingValue: String {
        let v = session.pref("landingTab", "Home")
        return landingOptions.contains(v) ? v : "Home"
    }

    private var accessLine: String {
        if !session.signedIn { return "Tap to sign in" }
        let dev = session.accessDevices > 0 ? " · \(session.accessDevices) device\(session.accessDevices == 1 ? "" : "s")" : ""
        if session.accessDaysLeft > 3650 { return "Lifetime access" + dev }
        if !session.accessExpiry.isEmpty && session.accessDaysLeft <= 0 { return "⛔ Subscription expired — renew to keep watching" }
        if !session.accessExpiry.isEmpty { return "Access through \(session.accessExpiry) · \(session.accessDaysLeft) days left" + dev }
        return "Signed in" + dev
    }
}

// MARK: - building blocks

enum HubRowGap {
    #if os(tvOS)
    static let v = TV.dp(4)
    #else
    static let v: CGFloat = 7.2
    #endif
}

enum Hub {
    #if os(tvOS)
    static let bg = TV.bg, card = TV.card, dim = TV.dim, accent = TV.accent
    #else
    static let bg = Desk.bg, card = Desk.card, dim = Desk.muted, accent = Desk.accent
    #endif
}

/// Page shell: Apple TV = "‹" icon button (44dp #2C2649 circle) + 24sp bold title, 16dp padding;
/// Mac = "‹ Back" ghost (sub-pages) + h2, `.page` padding.
struct HubPage<Content: View>: View {
    let title: String
    var root = false
    var onBack: (() -> Void)? = nil
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                if root {
                    HStack(spacing: 0) {
                        backButton
                        Text("  " + title).font(.system(size: TV.sp(24), weight: .bold)).foregroundStyle(.white)
                    }
                } else {
                    backButton
                    Text(title).font(.system(size: TV.sp(24), weight: .bold)).foregroundStyle(.white)
                        .padding(.top, TV.dp(8)).padding(.bottom, TV.dp(6))
                }
                content
                #else
                if !root { DeskBack() }
                Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(Desk.fg)
                    .padding(.top, 6.4).padding(.bottom, 9.6)
                content
                #endif
            }
            #if os(tvOS)
            .padding(TV.dp(16))
            #else
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Hub.bg.ignoresSafeArea())
        #if os(macOS)
        .navigationBarBackButtonHidden(true)
        #endif
    }

    #if os(tvOS)
    private var backButton: some View {
        Button { if let onBack { onBack() } else { dismiss() } } label: {
            Text("‹").font(.system(size: TV.sp(18))).foregroundStyle(.white)
                .frame(width: TV.dp(44), height: TV.dp(44))
                .background(TV.chip, in: RoundedRectangle(cornerRadius: TV.dp(20)))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(20)))
    }
    #endif
}

/// settingRow2 / `.srow`: label · value · ›. Apple TV: card r10, 14/13dp padding, 16sp / 14sp,
/// focused fill #2C2649. Mac: card r12, .85rem 1rem padding, bold label, muted bold value,
/// hover #241F3D; a static row hides its chevron and never highlights.
struct HubRowLabel: View {
    let label: String
    var value = ""
    var isStatic = false
    var body: some View {
        #if os(tvOS)
        HStack(spacing: 0) {
            Text(label).font(.system(size: TV.sp(16))).foregroundStyle(.white)
            Spacer(minLength: TV.dp(8))
            if !value.isEmpty {
                Text(value).font(.system(size: TV.sp(14))).foregroundStyle(TV.dim).padding(.trailing, TV.dp(8))
            }
            Text("›").font(.system(size: TV.sp(18))).foregroundStyle(TV.dim)
        }
        .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(13))
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        HStack(spacing: 12.8) {
            Text(label).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !value.isEmpty {
                Text(value).font(.system(size: 14.4, weight: .bold)).foregroundStyle(Desk.muted)
            }
            Text("›").font(.system(size: 16, weight: .black)).foregroundStyle(Desk.muted).opacity(isStatic ? 0 : 1)
        }
        .padding(.horizontal, 16).padding(.vertical, 13.6)
        .frame(maxWidth: 560, alignment: .leading)
        .contentShape(Rectangle())
        #endif
    }
}

struct HubRowStyle: ButtonStyle {
    var isStatic = false
    func makeBody(configuration: Configuration) -> some View {
        Filled(label: configuration.label, pressed: configuration.isPressed, isStatic: isStatic)
    }
    private struct Filled<L: View>: View {
        let label: L
        let pressed: Bool
        let isStatic: Bool
        #if os(tvOS)
        @Environment(\.isFocused) private var focused
        var body: some View {
            label.background(pressed ? TV.pressFill : (focused ? TV.chip : TV.card),
                             in: RoundedRectangle(cornerRadius: TV.dp(10)))
        }
        #else
        @State private var hover = false
        var body: some View {
            label.background(hover && !isStatic ? Desk.card2 : Desk.card, in: RoundedRectangle(cornerRadius: 12))
                .onHover { hover = $0 }
        }
        #endif
    }
}

struct HubRow: View {
    let label: String
    var value = ""
    var isStatic = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { HubRowLabel(label: label, value: value, isStatic: isStatic) }
            .buttonStyle(HubRowStyle(isStatic: isStatic))
            .padding(.vertical, HubRowGap.v)
    }
}

/// A real on/off switch row. Mac: the system switch at the row's trailing end (the whole row
/// clicks too). Apple TV: a focusable row that draws the switch and flips it on select — tvOS
/// has no switch control of its own.
struct HubToggle: View {
    let label: String
    let on: Bool
    let set: (Bool) -> Void
    var body: some View {
        #if os(tvOS)
        Button { set(!on) } label: {
            HStack(spacing: 0) {
                Text(label).font(.system(size: TV.sp(16))).foregroundStyle(.white)
                Spacer(minLength: TV.dp(8))
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule().fill(on ? TV.accent : TV.rgb(0x443E66))
                    Circle().fill(.white).frame(width: TV.dp(18), height: TV.dp(18)).padding(TV.dp(2))
                }
                .frame(width: TV.dp(40), height: TV.dp(22))
                .animation(.easeOut(duration: 0.12), value: on)
            }
            .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(11))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(HubRowStyle())
        .padding(.vertical, HubRowGap.v)
        .accessibilityValue(on ? "On" : "Off")
        #else
        HStack(spacing: 12.8) {
            Text(label).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: Binding(get: { on }, set: { set($0) }))
                .labelsHidden().toggleStyle(.switch).tint(Desk.accent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10.4)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture { set(!on) }
        .padding(.vertical, HubRowGap.v)
        #endif
    }
}

#if os(macOS)
/// A setting picked from a list (the website's select): the choices drop down from the value.
struct HubChoice<T: Hashable>: View {
    let label: String
    let options: [(T, String)]
    let value: T
    let set: (T) -> Void
    var body: some View {
        HStack(spacing: 12.8) {
            Text(label).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(options, id: \.0) { v, name in
                    Button { set(v) } label: {
                        if v == value { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                Text(options.first { $0.0 == value }?.1 ?? "")
                    .font(.system(size: 14.4, weight: .bold)).foregroundStyle(Desk.fg)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Desk.card2, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 16).padding(.vertical, 9.6)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.vertical, HubRowGap.v)
    }
}
#endif

/// A switch bound to a per-profile synced pref (same keys and defaults as the iPhone's
/// SettingSwitch — writes the profile state and pushes right away).
struct HubSwitch: View {
    @EnvironmentObject var session: Session
    let label: String, key: String, def: Bool
    var body: some View {
        HubToggle(label: label, on: session.pref(key, def)) { session.setPref(key, $0) }
    }
}

struct HubLink: View {
    let label: String
    var value = ""
    let route: HubRoute
    var body: some View {
        NavigationLink(value: route) { HubRowLabel(label: label, value: value) }
            .buttonStyle(HubRowStyle())
            .padding(.vertical, HubRowGap.v)
    }
}

/// Firestick sectionText (16sp bold white) / desktop `.ssection` (muted .78rem 800, tracked).
struct HubSection: View {
    let text: String
    var body: some View {
        #if os(tvOS)
        Text(text).font(.system(size: TV.sp(16), weight: .bold)).foregroundStyle(.white)
            .padding(.top, TV.dp(14)).padding(.bottom, TV.dp(6))
        #else
        Text(text).font(.system(size: 12.5, weight: .heavy)).kerning(1).foregroundStyle(Desk.muted)
            .padding(.top, 17.6).padding(.bottom, 4.8)
        #endif
    }
}

struct HubDim: View {
    let text: String
    var body: some View {
        #if os(tvOS)
        Text(text).font(.system(size: TV.sp(13))).foregroundStyle(TV.dim).padding(.vertical, TV.dp(4))
        #else
        Text(text).font(.system(size: 14)).foregroundStyle(Desk.muted).padding(.vertical, 6).frame(maxWidth: 560, alignment: .leading)
        #endif
    }
}

/// Accent pill (Firestick `pill`, 24dp radius) / desktop primary button.
struct HubPill: View {
    let text: String
    let action: () -> Void
    var body: some View {
        #if os(tvOS)
        Button(action: action) {
            Text(text).font(.system(size: TV.sp(14))).foregroundStyle(.white)
                .padding(.horizontal, TV.dp(20)).padding(.vertical, TV.dp(10))
                .background(TV.accent, in: RoundedRectangle(cornerRadius: TV.dp(24)))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(24)))
        .padding(.vertical, TV.dp(6))
        #else
        Button(text, action: action).buttonStyle(DeskButton(kind: .primary)).padding(.vertical, 6)
        #endif
    }
}

/// Firestick `field` (card r8, accent ring on focus) / desktop input.
struct HubField: View {
    let hint: String
    @Binding var text: String
    var secure = false
    var body: some View {
        #if os(tvOS)
        Group {
            if secure { SecureField(hint, text: $text) } else { TextField(hint, text: $text) }
        }
        .font(.system(size: TV.sp(14)))
        .padding(TV.dp(12))
        .background(TV.card, in: RoundedRectangle(cornerRadius: TV.dp(8)))
        .padding(.vertical, TV.dp(6))
        #else
        Group {
            if secure { SecureField(hint, text: $text) } else { TextField(hint, text: $text) }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 16))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Desk.border, lineWidth: 1))
        .frame(maxWidth: 480)
        .padding(.vertical, 6)
        #endif
    }
}

/// User card: 52 avatar circle (accent, first letter) · email (Guest) · access line
/// (red when expired). Guests tap it to sign in.
struct HubUserCard: View {
    @EnvironmentObject var session: Session
    let accessLine: String
    var body: some View {
        let letter = String((session.email.first ?? "G")).uppercased()
        let expired = session.signedIn && !session.accessExpiry.isEmpty && session.accessDaysLeft <= 0
        #if os(tvOS)
        let card = HStack(spacing: TV.dp(14)) {
            Text(letter).font(.system(size: TV.sp(22), weight: .bold)).foregroundStyle(.white)
                .frame(width: TV.dp(52), height: TV.dp(52)).background(TV.accent, in: Circle())
            VStack(alignment: .leading, spacing: TV.dp(2)) {
                Text(session.signedIn ? session.email : "Guest").font(.system(size: TV.sp(17), weight: .bold)).foregroundStyle(.white)
                Text(accessLine).font(.system(size: TV.sp(13))).foregroundStyle(expired ? TV.rgb(0xE2574C) : TV.dim)
            }
            Spacer(minLength: 0)
        }
        .padding(TV.dp(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if session.signedIn {
                Button {} label: { card }.buttonStyle(TVRingButton(radius: TV.dp(14)))
                    .background(TV.card, in: RoundedRectangle(cornerRadius: TV.dp(14)))
            } else {
                NavigationLink(value: HubRoute.signIn) { card }.buttonStyle(TVRingButton(radius: TV.dp(14)))
                    .background(TV.card, in: RoundedRectangle(cornerRadius: TV.dp(14)))
            }
        }
        .padding(.top, TV.dp(10)).padding(.bottom, TV.dp(6))
        #else
        let card = HStack(spacing: 14.4) {
            Text(letter).font(.system(size: 21.6, weight: .heavy)).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(Desk.accent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(session.signedIn ? session.email : "Guest").font(.system(size: 16.8, weight: .heavy)).foregroundStyle(Desk.fg)
                Text(accessLine).font(.system(size: 13.6)).foregroundStyle(expired ? Desk.danger : Desk.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14.4)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        Group {
            if session.signedIn { card }
            else { NavigationLink(value: HubRoute.signIn) { card }.buttonStyle(.plain) }
        }
        .padding(.vertical, 9.6)
        #endif
    }
}

// MARK: - sub-pages

/// Player: SUBTITLES (live sample, size, English/Off) · PLAYBACK (autoplay next, seek step).
struct HubPlayer: View {
    @EnvironmentObject var session: Session
    private let sizes: [(String, Double)] = [("Small", 0.8), ("Normal", 1.0), ("Large", 1.3), ("Huge", 1.6)]
    var body: some View {
        let scale: Double = session.pref("subScale", 1.0)
        let cur: Int = sizes.firstIndex { abs($0.1 - scale) < 0.01 } ?? 1
        let subLang: String = session.pref("subLang", "off")
        let subOff = subLang == "off"
        let subBg: Bool = session.pref("subBg", false)
        let subOutline: Bool = session.pref("subOutline", true)
        let subPos: Int = session.pref("subPos", 0)
        let posNames = ["Normal", "Raised", "High"]
        let audioLang: String = session.pref("audioLang", "en")
        let autoNext: Bool = session.pref("autoplayNext", true)
        let seek: Int = session.pref("seekStep", 10)
        HubPage(title: "Player") {
            HubSection(text: "SUBTITLES")
            Group {
                HubSubSample()
                HubRow(label: "Subtitle size", value: sizes[cur].0) {
                    session.setPref("subScale", sizes[(cur + 1) % sizes.count].1)
                }
                HubToggle(label: "Subtitles (English)", on: !subOff) { session.setPref("subLang", $0 ? "en" : "off") }
                HubToggle(label: "Background", on: subBg) { session.setPref("subBg", $0) }
                HubToggle(label: "Outline", on: subOutline) { session.setPref("subOutline", $0) }
                HubRow(label: "Position", value: posNames[min(subPos, 2)]) {
                    session.setPref("subPos", (subPos + 1) % 3)
                }
            }
            HubSection(text: "AUDIO")
            HubRow(label: "Audio language", value: PlayerSettingsView.audioName(audioLang)) {
                let codes = PlayerSettingsView.audioCodes
                let i = codes.firstIndex(of: audioLang) ?? 0
                session.setPref("audioLang", codes[(i + 1) % codes.count])
            }
            HubRow(label: "Anime audio", value: PlayerSettingsView.animeName(session.animeAudio)) {
                session.setAnimeAudio(session.animeAudio == "sub" ? "dub" : "sub")
            }
            HubSection(text: "PLAYBACK")
            HubToggle(label: "Autoplay next episode", on: autoNext) { session.setPref("autoplayNext", $0) }
            let ask: Int = min(10, max(0, session.pref("stillEps", 3)))
            HubRow(label: "Ask \"Are you still watching?\"", value: PlayerSettingsView.askName(ask)) {
                session.setPref("stillEps", (ask + 1) % 11)
            }
            HubSwitch(label: "Play Buttons Instead of Streams List", key: "playButtons", def: true)
            HubRow(label: "Continue Watching opens", value: session.pref("cwTitlePage", false) ? "Episode list" : "Play") {
                session.setPref("cwTitlePage", !session.pref("cwTitlePage", false))
            }
            HubRow(label: "Seek step", value: "\(seek)s") {
                let steps = [5, 10, 15, 30]
                let i = steps.firstIndex(of: seek) ?? 1
                session.setPref("seekStep", steps[(i + 1) % steps.count])
            }
            // plays the original file instead of asking the server to convert it; off = the old way
            if NativeEngine.available {
                let eng: Bool = session.pref("nativePlayer", true)
                HubToggle(label: "New player engine", on: eng) {
                    session.setPref("nativePlayer", $0)
                    if $0 { NativeEngine.resetTrip() }
                }
            }
        }
    }

}

/// The live subtitle sample: black r10, 110 tall, "This is what subtitles will look like" at 15 × scale.
struct HubSubSample: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let scale: Double = session.pref("subScale", 1.0)
        let outline: Bool = session.pref("subOutline", true)
        let pos: Int = session.pref("subPos", 0)
        let boxed: Bool = session.pref("subBg", false)
        let unit: CGFloat = Platform.isTV ? 2 : 1
        let size: CGFloat = 15 * unit * CGFloat(scale)
        let lift: CGFloat = pos == 1 ? 26 : (pos == 2 ? 46 : 10)
        let maxW: CGFloat = Platform.isMac ? 560 : .infinity
        let shade: Double = outline ? 1 : 0
        ZStack(alignment: .bottom) {
            Color.black
            Text("This is what subtitles will look like")
                .font(.system(size: size)).foregroundStyle(.white)
                .shadow(color: Color.black.opacity(shade), radius: 2.5)
                .shadow(color: Color.black.opacity(shade), radius: 1, x: 1, y: 1)
                .padding(.horizontal, 8 * unit).padding(.vertical, 2 * unit)
                .background(boxed ? Color.black.opacity(0.7) : Color.clear)
                .padding(.bottom, lift * unit)
        }
        .frame(maxWidth: maxW)
        .frame(height: 110 * unit)
        .clipShape(RoundedRectangle(cornerRadius: 10 * unit))
        .padding(.vertical, 6 * unit)
    }
}

/// Addons (showAddons): built-ins, YOUR ADDONS (select = remove), code/URL field + Add, OFFICIAL.
struct HubAddons: View {
    @EnvironmentObject var session: Session
    @State private var code = ""
    @State private var msg = ""
    @State private var probing = false
    var body: some View {
        HubPage(title: "Addons") {
            if !session.signedIn {
                HubDim(text: "Sign in to add addons and start streaming.")
                NavigationLink(value: HubRoute.signIn) { HubPillLabel(text: "Sign in") }
                    .modifier(HubPillStyle())
            } else {
                HubSection(text: "OFFICIAL — BUILT IN")
                HubRow(label: "Cinemeta", value: "Movie & show info · built in", isStatic: true) {}
                HubRow(label: "OpenSubtitles v3", value: "Subtitles · built in", isStatic: true) {}
                HubSection(text: "YOUR ADDONS")
                if session.addons.isEmpty { HubDim(text: "Paste your addon code or URL below to start streaming.") }
                ForEach(session.addons) { a in
                    HubRow(label: a.name, value: "Tap to remove") { session.removeAddon(a.url) }
                }
                HubField(hint: "Addon code or URL", text: $code)
                if !msg.isEmpty { HubDim(text: msg) }
                HubPill(text: probing ? "Adding…" : "Add") { add() }
            }
        }
    }

    /// Probe the manifest and take ITS name — nothing is added until the addon answers.
    private func add() {
        var c = code.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty, !probing else { if c.isEmpty { msg = "Enter your addon code or URL" }; return }
        if !c.hasPrefix("http") { c = "https://" + c }
        if c.hasSuffix("/manifest.json") { c = String(c.dropLast("/manifest.json".count)) }
        probing = true; msg = ""
        Task {
            guard let m = try? await API.json("/manifest.json", base: c),
                  m["catalogs"] is [[String: Any]] || m["resources"] != nil else {
                msg = "Couldn't add that — check the code or URL"
                probing = false; return
            }
            if let u = URL(string: c), let host = u.host { API.serviceBase = "https://" + host }
            let name = (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Addon"
            if !session.addons.contains(where: { $0.url == c }) {
                session.addons.append(Addon(url: c, name: name))
                var st = session.state
                st["addons"] = session.addons.map { ["url": $0.url, "name": $0.name] }
                session.state = st
                session.push()
            }
            await session.detectLiveTv(); await session.checkAccess()
            msg = "Added"; code = ""; probing = false
        }
    }
}

struct HubPillLabel: View {
    let text: String
    var body: some View {
        #if os(tvOS)
        Text(text).font(.system(size: TV.sp(14))).foregroundStyle(.white)
            .padding(.horizontal, TV.dp(20)).padding(.vertical, TV.dp(10))
            .background(TV.accent, in: RoundedRectangle(cornerRadius: TV.dp(24)))
        #else
        Text(text)
        #endif
    }
}

struct HubPillStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        content.buttonStyle(TVRingButton(radius: TV.dp(24))).padding(.vertical, TV.dp(6))
        #else
        content.buttonStyle(DeskButton(kind: .primary)).padding(.vertical, 6)
        #endif
    }
}

/// Legal & About: Terms · Privacy · Version.
struct HubAbout: View {
    var body: some View {
        HubPage(title: "Legal & About") {
            HubLink(label: "Terms & Conditions", route: .terms)
            HubLink(label: "Privacy Policy", route: .privacy)
            HubRow(label: "Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
                   isStatic: true) {}
        }
    }
}

/// Accent color (Android showAccentPicker): the 8 choices as swatch + name rows; the pick writes
/// the synced accentColor/accentName prefs and re-themes the app live (follows the profile).
struct HubAccent: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let cur: String = session.pref("accentColor", "#7B5BF5")
        HubPage(title: "Accent color") {
            ForEach(Theme.accentChoices, id: \.hex) { choice in
                let on = cur.lowercased() == choice.hex.lowercased()
                Button {
                    session.setPref("accentColor", choice.hex)
                    session.setPref("accentName", choice.name)
                    session.applyAccentFromPrefs(force: false)
                } label: {
                    #if os(tvOS)
                    HStack(spacing: TV.dp(14)) {
                        Circle().fill(Color(hex: choice.hex)).frame(width: TV.dp(26), height: TV.dp(26))
                        Text(choice.name).font(.system(size: TV.sp(16))).foregroundStyle(.white)
                        Spacer(minLength: TV.dp(8))
                        if on { Text("✓").font(.system(size: TV.sp(16), weight: .bold)).foregroundStyle(.white) }
                    }
                    .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #else
                    HStack(spacing: 14) {
                        Circle().fill(Color(hex: choice.hex)).frame(width: 24, height: 24)
                        Text(choice.name).font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.fg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if on { Text("✓").font(.system(size: 16, weight: .black)).foregroundStyle(Desk.accent) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 13.6)
                    .frame(maxWidth: 560, alignment: .leading)
                    .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(HubRowStyle())
                .padding(.vertical, HubRowGap.v)
            }
        }
    }
}

struct HubText: View {
    let title: String, text: String
    var body: some View {
        HubPage(title: title) {
            #if os(tvOS)
            // focusable paragraphs so the remote can scroll the long text
            ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, para in
                Button {} label: {
                    Text(para).font(.system(size: TV.sp(13))).foregroundStyle(TV.detailDesc)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(TV.dp(6))
                }
                .buttonStyle(TVRingButton(radius: TV.dp(8), ring: .clear))
            }
            #else
            Text(text).font(.system(size: 14)).foregroundStyle(Desk.text2).textSelection(.enabled)
                .frame(maxWidth: 760, alignment: .leading)
            #endif
        }
    }
}

/// Shelves (showShelfPicker): chips numbered in the order you turn them on — accent + bold when
/// on, #241F3D / muted when off. Firestick: two per line; desktop: wrapping chip grid.
struct HubShelves: View {
    @EnvironmentObject var session: Session
    var onDone: (() -> Void)? = nil     // first run: "Start watching"
    var body: some View {
        let order = session.shelfLabels()
        HubPage(title: onDone != nil ? "Pick your shelves" : "Shelves", root: onDone != nil) {
            HubDim(text: "Pick the rows you want on Home. For You is always on."
                   + (onDone != nil ? " You can change these any time in Settings." : ""))
            ForEach(ShelfCatalog.groups, id: \.0) { title, shelves in
                HubSection(text: title)
                #if os(tvOS)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: TV.dp(6)), GridItem(.flexible(), spacing: TV.dp(6))],
                          spacing: TV.dp(6)) {
                    ForEach(shelves, id: \.label) { sh in chip(sh.label, order) }
                }
                #else
                FlowRow(spacing: 8) { ForEach(shelves, id: \.label) { sh in chip(sh.label, order) } }
                #endif
            }
            if let onDone { HubPill(text: "Start watching", action: onDone) }
            else { HubLink(label: "Change the order", value: "", route: .reorder) }
        }
    }

    private func chip(_ label: String, _ order: [String]) -> some View {
        let on = order.contains(label)
        let mark = Image(systemName: on ? "checkmark.circle.fill" : "circle")
        return Button {
            var keys = order
            if on { keys.removeAll { $0 == label } } else { keys.append(label) }
            session.setShelves(keys)
        } label: {
            #if os(tvOS)
            HStack { Text(label).lineLimit(1); Spacer(minLength: 0); mark.foregroundStyle(on ? TV.accent : TV.dim) }
                .font(.system(size: TV.sp(14.5), weight: on ? .bold : .regular)).foregroundStyle(on ? .white : TV.dim)
                .padding(.horizontal, TV.dp(10)).padding(.vertical, TV.dp(12))
                .background(TV.card2.opacity(on ? 1 : 0.5), in: RoundedRectangle(cornerRadius: TV.dp(14)))
            #else
            HStack(spacing: 8) { Text(label); mark.foregroundStyle(on ? Desk.accent : Desk.muted) }
                .font(.system(size: 14.4, weight: .bold)).foregroundStyle(on ? .white : Desk.muted)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Desk.chip.opacity(on ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 16))
            #endif
        }
        #if os(tvOS)
        .buttonStyle(TVRingButton(radius: TV.dp(14)))
        #else
        .buttonStyle(.plain)
        #endif
    }
}

/// Reorder shelves (showShelfReorder): numbered #241F3D rows with ▲ ▼.
struct HubReorder: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let shelves = session.enabledShelves()
        HubPage(title: "Shelf order") {
            HubDim(text: Platform.isTV
                   ? "Move a shelf with ▲ ▼ — the whole row highlights so you know which one. This is the order they show on Home."
                   : "Move a shelf with ▲ ▼ to change where it shows on Home. For You always stays on top.")
            if shelves.isEmpty { HubDim(text: "No shelves on yet — add some in Settings → Shelves.") }
            ForEach(Array(shelves.enumerated()), id: \.element.id) { i, c in
                HStack(spacing: 0) {
                    Text("\(i + 1).  \(c.name)").lineLimit(1)
                        #if os(tvOS)
                        .font(.system(size: TV.sp(15))).foregroundStyle(.white)
                        #else
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Desk.fg)
                        #endif
                        .frame(maxWidth: .infinity, alignment: .leading)
                    moveButton("▲", enabled: i > 0) { move(i, by: -1) }
                    moveButton("▼", enabled: i < shelves.count - 1) { move(i, by: 1) }
                }
                #if os(tvOS)
                .padding(.leading, TV.dp(14)).padding(.trailing, TV.dp(8)).padding(.vertical, TV.dp(11))
                .background(TV.card2, in: RoundedRectangle(cornerRadius: TV.dp(12)))
                .focusSection()
                .padding(.vertical, TV.dp(4))
                #else
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: 560)
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 12))
                .padding(.vertical, 4)
                #endif
            }
        }
    }

    @ViewBuilder private func moveButton(_ sym: String, enabled: Bool, _ act: @escaping () -> Void) -> some View {
        #if os(tvOS)
        Button(action: act) {
            Text(sym).font(.system(size: TV.sp(20))).foregroundStyle(enabled ? .white : TV.rgb(0x443E66))
                .padding(.horizontal, TV.dp(16)).padding(.vertical, TV.dp(6))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(10)))
        .disabled(!enabled)
        #else
        Button(sym, action: act).buttonStyle(DeskButton(kind: .ghost, small: true)).disabled(!enabled)
            .opacity(enabled ? 1 : 0.35).padding(.leading, 6)
        #endif
    }

    private func move(_ i: Int, by d: Int) {
        var keys = session.enabledShelves().map(\.id)
        let j = i + d
        guard keys.indices.contains(i), keys.indices.contains(j) else { return }
        keys.swapAt(i, j)
        session.setShelves(keys)
    }
}

/// Sign in / create account (the guest user card and Addons both land here).
struct HubSignIn: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""
    @State private var creating = false
    @State private var err = ""
    var body: some View {
        HubPage(title: creating ? "Create account" : "Sign in") {
            HubField(hint: "Email", text: $email)
            HubField(hint: "Password", text: $password, secure: true)
            if creating { HubField(hint: "Your name", text: $name) }
            if !err.isEmpty { HubDim(text: err) }
            HubPill(text: creating ? "Create account" : "Sign in") {
                Task {
                    err = await session.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password,
                                               create: creating, name: name) ?? ""
                    if err.isEmpty && session.signedIn { dismiss() }
                }
            }
            HubRow(label: creating ? "Have an account? Sign in" : "New here? Create one") { creating.toggle(); err = "" }
            HubLink(label: "Forgot password?", route: .forgot)
        }
    }
}

struct HubForgot: View {
    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            DeskBack().padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide)
            ForgotPasswordView()
        }
        .background(Desk.bg)
        .navigationBarBackButtonHidden(true)
        #else
        ForgotPasswordView()
        #endif
    }
}
#endif
