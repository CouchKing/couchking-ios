import SwiftUI

// Settings — item for item the Android app's settings page (MainActivity showSettings /
// showPlayerSettings / showAddons / showAbout / settingRow2): user card (avatar letter · email or
// Guest · access line) → Sync library now · Sign out · Delete account → SETTINGS: Profile ·
// Shelves · Reorder shelves · Blur unwatched episode images · Show titles under posters ·
// Player · Addons · Legal & About. Apple TV + Mac draw the same hub (SettingsHub.swift).
struct SettingsView: View {
    @EnvironmentObject var session: Session
    @State private var err = ""
    @State private var showLogin = false
    @State private var confirmDelete = false
    @State private var confirmOut = false
    @State private var syncMsg = ""
    @State private var showReport = false

    /// Apple TV hosts Settings in the shell's own navigation stack (so the Menu button knows
    /// when it's at the root); everywhere else it brings its own.
    var embedded = false
    init(embedded: Bool = false) { self.embedded = embedded }

    var body: some View {
        if embedded { page } else { NavigationStack { page } }
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS) || os(macOS)
        SettingsHub()
        #else
        content
        #endif
    }

    #if os(iOS)
    /// The categories this account actually has, in order (Account always first).
    private var cats: [String] {
        var out = ["Account"]
        // no Profile here (AJ Dec 28): your picture at the top of Home does it
        out.append("Home")
        if session.liveTvOn && session.canStream { out.append("Live TV & Sports") }
        if session.hasAddon || session.signedIn { out.append("Playback") }
        out += ["Look", "Notifications", "Help & About"]
        return out
    }
    private static let catIcon: [String: String] = [
        "Account": "person.crop.circle", "Home": "house",
        "Live TV & Sports": "dot.radiowaves.left.and.right", "Playback": "play.circle",
        "Look": "paintbrush", "Notifications": "bell", "Help & About": "questionmark.circle"]
    @State private var cat = "Account"
    @Environment(\.horizontalSizeClass) private var hSize

    /// One category's rows. iPhone stacks them all in one list; iPad shows one at a time.
    @ViewBuilder private func sec(_ c: String) -> some View {
        switch c {
        case "Account":
            Section("ACCOUNT") {
                userCard
                if session.signedIn {
                    SettingRow(label: syncMsg.isEmpty ? "Sync library now" : syncMsg) {
                        syncMsg = "Syncing…"
                        Task {
                            await session.pull(); await session.checkAccess(); await session.detectLiveTv()
                            syncMsg = "Library synced"
                            try? await Task.sleep(for: .seconds(2))
                            syncMsg = ""
                        }
                    }
                    SettingRow(label: "Sign out") { confirmOut = true }
                    SettingRow(label: "Delete account") { confirmDelete = true }
                    if !err.isEmpty { Text(err).font(.caption).foregroundStyle(.red) }
                }
            }
        case "Home":
            Section("HOME") {
                NavigationLink { ShelfPickerView() } label: {
                    SettingRowLabel(label: "Shelves", value: "\(session.shelfLabels().count) shelves")
                }
                NavigationLink { ShelfReorderView() } label: {
                    SettingRowLabel(label: "Shelf order")
                }
                // Top 10 Today row toggle — addon users only (a home row the shell never has)
                if session.hasAddon { SettingSwitch(label: "Top 10 Today on Home", key: "top10Row", def: true) }
                SettingSwitch(label: "Hide watched titles", key: "hideWatched", def: false)
                PrefPicker(label: "Open app on", key: "landingTab", def: "Home", options: landingOptions.map { ($0, $0) })
            }
        case "Live TV & Sports":
            // The sports master switch (AJ Dec 26 "like a switch in settings remove sports"): off =
            // no live games, no upcoming games, no sports sections or tabs, nothing sporty on On Now.
            // Live-TV plans only — display-only either way; access is decided server-side.
            if session.liveTvOn && session.canStream {
                Section {
                    SettingSwitch(label: "Sports", key: "guideSports", def: true)
                    SettingSwitch(label: "Live scores on games", key: "liveScores", def: true)
                } header: { Text("LIVE TV & SPORTS") } footer: {
                    Text("Games, scores and sports channels. Turn off to hide them everywhere in Live TV.")
                }
            }
        case "Playback":
            // Player settings only exist when there's something to PLAY; guests never see the
            // addon system at all (store-shell rule)
            if session.hasAddon || session.signedIn {
                Section("PLAYBACK") {
                    if session.hasAddon {
                        NavigationLink { PlayerSettingsView() } label: { SettingRowLabel(label: "Player", value: "Subtitles, audio, autoplay") }
                    }
                    if session.signedIn {
                        NavigationLink { AddonsView() } label: {
                            SettingRowLabel(label: "Addons", value: "\(session.addons.count) added")
                        }
                    }
                }
            }
        case "Look":
            Section("LOOK") {
                NavigationLink { AccentPickerView() } label: {
                    SettingRowLabel(label: "Accent color", value: session.pref("accentName", "Royal (default)"))
                }
                SettingSwitch(label: "Show titles under posters", key: "showTitles", def: true)
                SettingSwitch(label: "Blur unwatched episode images", key: "blurUnwatched", def: false)
            }
        case "Notifications":
            // New-episode push: writes the synced `notifNewEps` pref the server gates push on,
            // and asks iOS for notification permission the moment it's switched on.
            Section("NOTIFICATIONS") {
                SettingSwitch(label: "New episode notifications", key: "notifNewEps", def: false) { on in
                    if on { Push.register() }
                }
            }
        case "Help & About":
            // 🛟 say or type what's wrong, it reaches us right away (AJ Oct 17)
            Section("HELP & ABOUT") {
                SettingRow(label: "🛟 Report a problem", value: "Say or type it") { showReport = true }
                NavigationLink { LegalView() } label: { SettingRowLabel(label: "Legal & About", value: "") }
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var layout: some View {
        if hSize == .regular {
            // iPad: categories down the left, the chosen one's rows on the right (TV / web layout)
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(cats, id: \.self) { c in
                            Button { cat = c } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: SettingsView.catIcon[c] ?? "circle").frame(width: 24)
                                    Text(c).font(.body.weight(cat == c ? .semibold : .regular))
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 12)
                                .foregroundStyle(cat == c ? Color.white : Theme.dim)
                                .background(cat == c ? Theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 12)
                }
                .frame(width: 280)
                List { sec(cats.contains(cat) ? cat : "Account") }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: 640)
                Spacer(minLength: 0)
            }
        } else {
            List { ForEach(cats, id: \.self) { c in sec(c) } }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
        }
    }

    private var content: some View {
        layout
        .background(Theme.bg)
        .navigationTitle("Settings")
        // silent service-assignment refresh on open (Android showSettings)
        .task { await session.checkAccess() }
        .confirmSignOut($confirmOut) { session.signOut() }
        .fullScreenCover(isPresented: $showLogin) {
            LoginView { showLogin = false }.environmentObject(session)
        }
        // CouchKing-styled centered confirm card instead of the system alert (Sheets.kt)
        .overlay {
            if confirmDelete {
                ConfirmCard(title: "Delete account?",
                            text: "This permanently deletes your account and synced library on the server.",
                            confirm: "Delete") {
                    confirmDelete = false
                    Task {
                        if !(await session.deleteAccount()) {
                            err = "Couldn't delete — check your connection"
                        }
                    }
                } cancel: { confirmDelete = false }
            }
            if showReport {
                ReportProblemCard(ctx: "Settings", dismiss: { showReport = false })
                    .environmentObject(session)
            }
        }
    }

    /// Android user card: 52dp avatar circle with the first letter, email (or Guest), the
    /// access line; a guest taps it to sign in.
    private var userCard: some View {
        let letter = String((session.email.first ?? "G")).uppercased()
        let expired = session.signedIn && !session.accessExpiry.isEmpty && session.accessDaysLeft <= 0
        return Button { if !session.signedIn { showLogin = true } } label: {
            HStack(spacing: 14) {
                Text(letter).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).background(Theme.accent, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.signedIn ? session.email : "Guest").font(.system(size: 17, weight: .bold)).foregroundStyle(.primary)
                    Text(accessLine).font(.system(size: 13))
                        .foregroundStyle(expired ? Color(red: 0xE2 / 255.0, green: 0x57 / 255.0, blue: 0x4C / 255.0) : Theme.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    /// Landing tab options (Android landingTab): Live TV only offered when the tab exists.
    private var landingOptions: [String] {
        (session.liveTvOn && session.canStream) ? ["Home", "Live TV", "Library"] : ["Home", "Library"]
    }
    #endif

    /// Account card status line — Android Settings card parity: lifetime / expired /
    /// "Access through … · N days left" / plain signed-in.
    private var accessLine: String {
        if !session.signedIn { return "Tap to sign in" }
        let dev = session.accessDevices > 0 ? " · 🖥️ \(session.accessDevices) device\(session.accessDevices == 1 ? "" : "s")" : ""
        if session.accessDaysLeft > 3650 { return "Lifetime access" + dev }
        // ≤ 0 days = EXPIRED/REVOKED — no ambiguous "expires today" (revoked should read
        // as gone, not like they still have access today)
        if !session.accessExpiry.isEmpty && session.accessDaysLeft <= 0 {
            return "⛔ Subscription expired — renew to keep watching"
        }
        if !session.accessExpiry.isEmpty {
            return "Access through \(session.accessExpiry) · \(session.accessDaysLeft) days left" + dev
        }
        return "Signed in" + dev
    }
}

/// Android settingRow2: label 16sp · value 14sp dim · ›.
struct SettingRowLabel: View {
    let label: String
    var value = ""
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 16)).foregroundStyle(.primary)
            Spacer(minLength: 8)
            if !value.isEmpty {
                Text(value).font(.system(size: 14)).foregroundStyle(Theme.dim).lineLimit(1).multilineTextAlignment(.trailing)
            }
        }
    }
}

/// A real on/off switch bound to a per-profile synced pref (writes the profile state + pushes
/// right away, so the next sync pull can't flip it back).
struct SettingSwitch: View {
    @EnvironmentObject var session: Session
    let label: String, key: String, def: Bool
    var onChange: ((Bool) -> Void)? = nil
    var body: some View {
        Toggle(isOn: Binding(
            get: { session.pref(key, def) },
            set: { session.setPref(key, $0); onChange?($0) }
        )) {
            Text(label).font(.system(size: 16)).foregroundStyle(.primary)
        }
        .tint(Theme.accent)
    }
}

struct SettingRow: View {
    let label: String
    var value = ""
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SettingRowLabel(label: label, value: value)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Player page (Android showPlayerSettings): SUBTITLES — live sample, Subtitle size, Subtitles
/// (English / Off); PLAYBACK — Autoplay next episode, Seek step. Keys/values/defaults match
/// Store.kt so cross-device prefs agree.
struct PlayerSettingsView: View {
    @EnvironmentObject var session: Session
    private let sizes: [(String, Double)] = [("Small", 0.8), ("Normal", 1.0), ("Large", 1.3), ("Huge", 1.6)]
    /// Settings → Playback → Anime audio (per profile, synced): which copy Play takes for anime.
    static let animeChoices: [(String, String)] = [("dub", "English (dub)"), ("sub", "Japanese with English subtitles")]
    static func animeName(_ v: String) -> String { v == "sub" ? animeChoices[1].1 : animeChoices[0].1 }

    /// Audio-track preference codes (Android audioLang): the language the player defaults to,
    /// "any" = whatever the file's first/original track is. Matched by language-code prefix.
    static let audioCodes = ["en", "es", "fr", "de", "it", "pt", "ja", "any"]
    /// "Are you still watching?" choices: 0 = Off, else after that many hands-off episodes.
    static func askName(_ n: Int) -> String { n == 0 ? "Off" : n == 1 ? "After 1 episode" : "After \(n) episodes" }
    static func audioName(_ c: String) -> String {
        ["en": "English", "es": "Spanish", "fr": "French", "de": "German", "it": "Italian",
         "pt": "Portuguese", "ja": "Japanese", "any": "Original"][c] ?? "English"
    }
    var body: some View {
        let scale: Double = session.pref("subScale", 1.0)
        let cur: Int = sizes.firstIndex { abs($0.1 - scale) < 0.01 } ?? 1
        let subLang: String = session.pref("subLang", "off")
        let subBg: Bool = session.pref("subBg", false)
        let subOutline: Bool = session.pref("subOutline", true)
        let subPos: Int = session.pref("subPos", 0)
        let posNames = ["Normal", "Raised", "High"]
        let audioLang: String = session.pref("audioLang", "en")
        let autoNext: Bool = session.pref("autoplayNext", true)
        let seek: Int = session.pref("seekStep", 10)
        List {
            Section("SUBTITLES") {
                SubtitlePreview().listRowInsets(EdgeInsets())
                SettingRow(label: "Subtitle size", value: sizes[cur].0) {
                    session.setPref("subScale", sizes[(cur + 1) % sizes.count].1)
                }
                SettingRow(label: "Subtitles", value: subLang == "off" ? "Off" : "English") {
                    session.setPref("subLang", subLang == "off" ? "en" : "off")
                }
                SettingRow(label: "Background", value: subBg ? "On" : "Off") {
                    session.setPref("subBg", !subBg)
                }
                SettingRow(label: "Outline", value: subOutline ? "On" : "Off") {
                    session.setPref("subOutline", !subOutline)
                }
                SettingRow(label: "Position", value: posNames[min(subPos, 2)]) {
                    session.setPref("subPos", (subPos + 1) % 3)
                }
            }
            Section("AUDIO") {
                SettingRow(label: "Audio language", value: PlayerSettingsView.audioName(audioLang)) {
                    let codes = PlayerSettingsView.audioCodes
                    let i = codes.firstIndex(of: audioLang) ?? 0
                    session.setPref("audioLang", codes[(i + 1) % codes.count])
                }
                PrefPickerRow(label: "Anime audio", options: PlayerSettingsView.animeChoices,
                              value: session.animeAudio) { session.setAnimeAudio($0) }
            }
            Section("PLAYBACK") {
                SettingRow(label: "Autoplay next episode", value: autoNext ? "On" : "Off") {
                    session.setPref("autoplayNext", !autoNext)
                }
                PrefPicker(label: "Ask \"Are you still watching?\"", key: "stillEps", def: 3,
                           options: (0...10).map { ($0, PlayerSettingsView.askName($0)) })
                SettingSwitch(label: "Play Buttons Instead of Streams List", key: "playButtons", def: true)
                PrefPicker(label: "Continue Watching opens", key: "cwTitlePage", def: false,
                           options: [(false, "Play"), (true, "Episode list")])
                SettingRow(label: "Seek step", value: "\(seek)s") {
                    let steps = [5, 10, 15, 30]
                    let i = steps.firstIndex(of: seek) ?? 1
                    session.setPref("seekStep", steps[(i + 1) % steps.count])
                }
                // Plays the original file (MKV, every audio / subtitle track) instead of asking
                // the server to convert it. Off = the old way. Flipping it back on also clears
                // the automatic safety trip on this device.
                if NativeEngine.available {
                    let nativeOn: Bool = session.pref("nativePlayer", true)
                    SettingRow(label: "New player engine",
                               value: !nativeOn ? "Off" : (NativeEngine.tripped ? "Paused on this device" : "On")) {
                        session.setPref("nativePlayer", !nativeOn)
                        if !nativeOn { NativeEngine.resetTrip() }
                    }
                    // sound carries on with the phone locked / the app left (new engine only —
                    // the standard player pops out into a small window instead)
                    if nativeOn {
                        let bg: Bool = session.pref("nativeBgAudio", true)
                        SettingRow(label: "Keep playing when locked", value: bg ? "On" : "Off") {
                            session.setPref("nativeBgAudio", !bg)
                        }
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        #endif
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("Player")
    }
}

/// Accent color picker (Android showAccentPicker): the 8 choices as swatch + name rows; the
/// pick writes the synced `accentColor`/`accentName` prefs and re-themes the app live. Follows
/// the profile across every device (setPref syncs).
struct AccentPickerView: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let cur: String = session.pref("accentColor", "#7B5BF5")
        List {
            Section {
                ForEach(Theme.accentChoices, id: \.hex) { choice in
                    Button {
                        session.setPref("accentColor", choice.hex)
                        session.setPref("accentName", choice.name)
                        session.applyAccentFromPrefs(force: false)
                    } label: {
                        HStack(spacing: 14) {
                            Circle().fill(Color(hex: choice.hex)).frame(width: 26, height: 26)
                                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                            Text(choice.name).font(.system(size: 16)).foregroundStyle(.primary)
                            Spacer()
                            if cur.lowercased() == choice.hex.lowercased() {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        #endif
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("Accent color")
    }
}

/// Addons page (Android showAddons): OFFICIAL — BUILT IN · YOUR ADDONS (tap to remove) · the
/// code/URL field + Add. Guests get the sign-in pill. Addons are account data: what's added
/// here syncs to every device, and what any device added shows up here.
struct AddonsView: View {
    @EnvironmentObject var session: Session
    @State private var code = ""
    @State private var msg = ""
    @State private var busy = false
    @State private var showLogin = false
    @State private var confirmRemove: Addon?
    var body: some View {
        List {
            if !session.signedIn {
                Section {
                    Text("Sign in to add addons to your account.").foregroundStyle(.secondary)
                    Button("Sign in") { showLogin = true }
                }
            } else {
                Section("OFFICIAL — BUILT IN") {
                    SettingRowLabel(label: "Cinemeta", value: "Movie & show info · built in")
                    SettingRowLabel(label: "OpenSubtitles v3", value: "Subtitles · built in")
                }
                Section("YOUR ADDONS") {
                    if session.addons.isEmpty {
                        Text("Paste your addon code or URL below.").foregroundStyle(.secondary)
                    }
                    ForEach(session.addons) { a in
                        SettingRow(label: a.name, value: "Tap to remove") { confirmRemove = a }
                    }
                    TextField("Addon code or URL", text: $code).ckCodeField()
                    if !msg.isEmpty { Text(msg).font(.caption).foregroundStyle(.secondary) }
                    Button(busy ? "Adding…" : "Add") {
                        busy = true; msg = ""
                        Task {
                            let e = await session.addAddon(code)
                            msg = e ?? "Added"
                            if e == nil { code = "" }
                            busy = false
                        }
                    }
                    .disabled(busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        #endif
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("Addons")
        #if os(iOS)
        .fullScreenCover(isPresented: $showLogin) { LoginView { showLogin = false }.environmentObject(session) }
        #endif
        .overlay {
            if let a = confirmRemove {
                ConfirmCard(title: "Remove \(a.name)?", text: "It leaves your account on every device.", confirm: "Remove") {
                    session.removeAddon(a.url); confirmRemove = nil
                } cancel: { confirmRemove = nil }
            }
        }
    }
}

/// Toggle bound to a per-profile synced pref (writes the profile state + pushes).
struct PrefToggle: View {
    @EnvironmentObject var session: Session
    let label: String, key: String, def: Bool
    var body: some View {
        Toggle(label, isOn: Binding(
            get: { session.pref(key, def) },
            set: { session.setPref(key, $0) }
        ))
    }
}

struct PrefPicker<T: Hashable>: View {
    @EnvironmentObject var session: Session
    let label: String, key: String, def: T
    let options: [(T, String)]
    var body: some View {
        Picker(label, selection: Binding(
            get: { session.pref(key, def) },
            set: { session.setPref(key, $0) }
        )) {
            ForEach(options, id: \.0) { v, name in Text(name).tag(v) }
        }
    }
}

/// A picker row whose value the caller reads and writes itself (not a plain pref).
struct PrefPickerRow<T: Hashable>: View {
    let label: String
    let options: [(T, String)]
    let value: T
    let set: (T) -> Void
    var body: some View {
        Picker(label, selection: Binding(get: { value }, set: { set($0) })) {
            ForEach(options, id: \.0) { v, name in Text(name).tag(v) }
        }
    }
}

/// Forgot password (Android showForgotPassword parity): email → 6-digit code (15 min) →
/// new password. The service resets the account token, so other devices just re-prompt.
struct ForgotPasswordView: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    var prefill: String = ""
    @State private var email = ""
    @State private var code = ""
    @State private var pass = ""
    @State private var pass2 = ""
    @State private var sent = false
    @State private var msg = ""

    var body: some View {
        Form {
            Section {
                Text("We'll email you a 6-digit code — it expires in 15 minutes.")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Email", text: $email)
                    .ckEmailField()
                Button("Email me the code") { sendCode() }
                    .disabled(!email.contains("@") || !email.contains("."))
            }
            if sent {
                Section {
                    TextField("6-digit code", text: $code).ckNumberField()
                    SecureField("New password (4+ characters)", text: $pass)
                    SecureField("Confirm new password", text: $pass2)
                    Button("Set new password") { reset() }
                }
            }
            if !msg.isEmpty {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Reset password")
        .onAppear { if email.isEmpty { email = prefill } }
    }

    private func sendCode() {
        msg = "Sending…"
        Task {
            _ = try? await API.postJSON("/tvapp/reset-request", body: ["email": email.trimmingCharacters(in: .whitespaces)])
            msg = "If that email has an account, the code is on its way"
            sent = true
        }
    }

    private func reset() {
        let addr = email.trimmingCharacters(in: .whitespaces)
        if code.trimmingCharacters(in: .whitespaces).count != 6 { msg = "Enter the 6-digit code from the email"; return }
        if pass.count < 4 { msg = "Password needs 4+ characters"; return }
        if pass != pass2 { msg = "Passwords don't match"; return }
        Task {
            let r = try? await API.postJSON("/tvapp/reset", body: [
                "email": addr, "code": code.trimmingCharacters(in: .whitespaces), "password": pass])
            guard r?["ok"] as? Bool == true else {
                msg = (r?["error"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Wrong or expired code"
                return
            }
            msg = "Password updated — signing you in"
            if await session.signIn(email: addr, password: pass, create: false) == nil { dismiss() }
            else { msg = "Password updated — sign in with your new password" }
        }
    }
}

struct ProfileEditView: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    let profile: Profile?
    /// First run (Android showProfileCreate(first = true)): "Create your profile" → the new
    /// profile becomes active and `onDone` continues to the shelves picker.
    var first = false
    var onDone: (() -> Void)? = nil
    @State private var name = ""
    @State private var avatar = ""
    @State private var color = ""
    @State private var pic = ""
    @State private var kid = false
    @State private var pin = ""
    @State private var pinError = ""
    @State private var loaded = false
    @State private var toDelete: Profile?

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    FaceCircle(profile: nil, size: 84,
                               glyph: Profile.isLetterAvatar(avatar) ? Profile.letter(for: name) : avatar,
                               tint: color, pic: pic)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                if first {
                    Text("Your watchlist, progress, and picks stay yours.")
                        .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
                }
                TextField("Name", text: $name)
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
            }
            #if os(iOS)
            // No emoji / colour pickers any more (Android 2.0.382): a new profile shows its first
            // letter on an automatic colour until a picture is chosen.
            Section {
                NavigationLink { ProfilePicChooser(pic: $pic) } label: {
                    Label(pic.isEmpty ? "Choose picture" : "Change picture", systemImage: "photo.on.rectangle")
                }
                if !pic.isEmpty {
                    Button("Remove picture", role: .destructive) { pic = "" }
                }
            }
            #endif
            if !first {
                // 🧒 Kids profile + optional PIN (Android / web parity)
                Section {
                    Toggle("Kids profile", isOn: $kid)
                    if kid {
                        TextField("PIN — 4 numbers (optional)", text: $pin)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        if !pinError.isEmpty { Text(pinError).font(.footnote).foregroundStyle(.red) }
                    }
                } footer: {
                    if kid {
                        Text("Only G and PG movies and kids' shows. Add a PIN if you want one to be needed to leave this profile or change its settings; leave it empty for no PIN.")
                    }
                }
            }
            Section {
                Button(first ? "Start watching" : (profile == nil ? "Create" : "Save")) { save() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                if let p = profile, session.profiles.count > 1 {
                    Button("Delete profile", role: .destructive) { toDelete = p }
                }
            }
        }
        .confirmDeleteProfile($toDelete) { session.deleteProfile($0.id); dismiss() }
        .navigationTitle(first ? "Create your profile" : (profile == nil ? "Add a profile" : "Edit profile"))
        .onAppear {
            guard !loaded else { return }   // coming back from the picture chooser must not reset the form
            loaded = true
            if let p = profile { name = p.name; avatar = p.avatar; color = p.color; pic = p.pic; kid = p.kid; pin = p.pin }
            else { color = ProfileChoices.colors[session.profiles.count % ProfileChoices.colors.count] }
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let code = kid ? pin.trimmingCharacters(in: .whitespaces) : ""
        if !code.isEmpty && !(code.count == 4 && code.allSatisfy { $0.isNumber }) {
            pinError = "The PIN needs 4 numbers — or leave it empty for no PIN"; return
        }
        // a letter avatar follows the name; a chosen emoji (older profiles) is kept
        let face = Profile.isLetterAvatar(avatar) ? Profile.letter(for: n) : avatar
        if let p = profile {
            session.renameProfile(p.id, name: n, avatar: face, color: color, pic: pic)
            if kid != p.kid || code != p.pin { session.setKid(p.id, kid: kid, pin: code) }
        } else {
            let id = session.addProfile(name: n, avatar: face, color: color, pic: pic)
            if let id, kid { session.setKid(id, kid: true, pin: code) }
            if first, let id { session.switchProfile(id) }
        }
        if first { onDone?() } else { dismiss() }
    }
}

struct SubtitlePreview: View {
    @EnvironmentObject var session: Session
    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Theme.panel, .black], startPoint: .top, endPoint: .bottom)
            SubtitleText(text: "This is how your subtitles will look.")
                .padding(.bottom, { () -> CGFloat in
                    switch session.pref("subPos", 0) { case 2: return 40; case 1: return 22; default: return 8 }
                }())
        }
        .frame(height: 110)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .listRowInsets(EdgeInsets())
    }
}

/// The subtitle cue as the player renders it: scale, background, outline (shadow ring).
struct SubtitleText: View {
    @EnvironmentObject var session: Session
    let text: String
    var base: CGFloat = 17   // "Normal"
    /// "Normal" grows with the picture. It was 17 points on every screen, so a full-screen Mac or an
    /// Apple TV got phone-sized words and Huge looked like Normal (AJ Dec 29).
    static func base(_ screen: CGSize) -> CGFloat {
        let h = min(screen.height, screen.width * 9 / 16)
        return max(17, h * (Platform.isTV ? 0.045 : 0.04))
    }
    var body: some View {
        let outline = session.pref("subOutline", true)
        let scale: Double = session.pref("subScale", 1.0)
        Text(text)
            .font(SubFont.font(base * CGFloat(scale * SubFont.sizeFactor)))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 1, x: 1, y: 1)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 1, x: -1, y: -1)
            .shadow(color: .black.opacity(outline ? 0.9 : 0), radius: 2)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(session.pref("subBg", false) ? .black.opacity(0.6) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Shelves picker (Android showShelfPicker): grouped sections of chips that flip IN PLACE and
/// have a check on the right (same as the TV, phone and web).
/// For You is always on (pinned above), so it isn't listed. `onDone` = first run right after
/// creating a profile ("Start watching").
struct ShelfPickerView: View {
    @EnvironmentObject var session: Session
    var onDone: (() -> Void)? = nil
    // iPhone: two per line. iPad: as many ~200pt chips as fit, in a centred column.
    private let cols = Platform.isPad
        ? [GridItem(.adaptive(minimum: 200), spacing: 8)]
        : [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
    var body: some View {
        let order = session.shelfLabels()
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(onDone != nil ? "We already picked a good set for you. Add or remove any you like. You can change these any time in Settings."
                     : "Pick the rows you want on Home. For You is always on.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(ShelfCatalog.groups, id: \.0) { title, shelves in
                    Text(title).font(.subheadline.bold())
                    LazyVGrid(columns: cols, spacing: 6) {
                        ForEach(shelves, id: \.label) { sh in
                            let idx = order.firstIndex(of: sh.label)
                            Button {
                                var keys = order
                                if let i = idx { keys.remove(at: i) } else { keys.append(sh.label) }
                                session.setShelves(keys)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(sh.label).font(.footnote.weight(idx != nil ? .bold : .regular))
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                    Spacer(minLength: 0)
                                    Image(systemName: idx != nil ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(idx != nil ? Theme.accent : .secondary)
                                }
                                    .padding(.horizontal, 10).padding(.vertical, 12)
                                    .background(idx != nil ? Color(red: 0x2C / 255.0, green: 0x26 / 255.0, blue: 0x49 / 255.0) : Color(red: 0x17 / 255.0, green: 0x14 / 255.0, blue: 0x2A / 255.0),
                                                in: RoundedRectangle(cornerRadius: 14))
                                    .foregroundStyle(idx != nil ? .white : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let onDone {
                    Button("Start watching", action: onDone)
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(Theme.accent, in: Capsule())
                        .padding(.top, 8)
                } else {
                    NavigationLink { ShelfReorderView() } label: {
                        HStack { Text("Change the order").bold(); Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                        .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .ckPadColumn(860)
        }
        .background(Theme.bg)
        .navigationTitle(onDone != nil ? "Pick your shelves" : "Shelves")
        #if os(iOS)
        .navigationBarBackButtonHidden(onDone != nil)
        #endif
    }
}

/// Reorder screen (Android showShelfReorder, TV + mobile): numbered rows, ▲ ▼ move a shelf,
/// saved with the debounced push so every device gets the order.
struct ShelfReorderView: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let labels = session.shelfLabels()
        List {
            Section {
                Text("Move a shelf with ▲ ▼. This is the order they show on Home.")
                    .font(.footnote).foregroundStyle(.secondary)
                if labels.isEmpty { Text("No shelves on yet — add some in Settings → Shelves.").foregroundStyle(.secondary) }
                ForEach(Array(labels.enumerated()), id: \.element) { i, label in
                    HStack(spacing: 8) {
                        Text("\(i + 1).  \(label)").font(.system(size: 15)).lineLimit(1)
                        Spacer()
                        Button { move(i, by: -1) } label: { Text("▲").font(.system(size: 18)).padding(.horizontal, 8) }
                            .buttonStyle(.plain).disabled(i == 0).opacity(i == 0 ? 0.3 : 1)
                        Button { move(i, by: 1) } label: { Text("▼").font(.system(size: 18)).padding(.horizontal, 8) }
                            .buttonStyle(.plain).disabled(i == labels.count - 1).opacity(i == labels.count - 1 ? 0.3 : 1)
                    }
                    .listRowBackground(Theme.card2)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        #endif
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("Shelf order")
    }

    private func move(_ i: Int, by d: Int) {
        var keys = session.shelfLabels()
        let j = i + d
        guard keys.indices.contains(i), keys.indices.contains(j) else { return }
        keys.swapAt(i, j)
        session.setShelves(keys)
    }
}

/// Legal & About (Android showAbout): Terms & Conditions · Privacy Policy · Version.
struct LegalView: View {
    var body: some View {
        List {
            NavigationLink { LegalTextView(title: "Terms & Conditions", text: Legal.terms) } label: {
                SettingRowLabel(label: "Terms & Conditions")
            }
            NavigationLink { LegalTextView(title: "Privacy Policy", text: Legal.privacy) } label: {
                SettingRowLabel(label: "Privacy Policy")
            }
            SettingRowLabel(label: "Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        #endif
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("Legal & About")
    }
}

struct LegalTextView: View {
    let title: String, text: String
    var body: some View {
        ScrollView { Text(text).font(.callout).padding(16).frame(maxWidth: .infinity, alignment: .leading).ckPadColumn(820) }
            .background(Theme.bg)
            .navigationTitle(title)
            .ckInlineTitle()
    }
}

/// Mandatory store update gate (Android showStoreMandatoryUpdate): BLOCKING screen, one
/// button deep-linking to the App Store listing the service points at (nothing baked).
struct UpdateGateView: View {
    let info: StoreVersion
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image("Logo").resizable().scaledToFit().frame(height: 96)
            Text("Update required").font(.title2.bold())
            Text("This version of CouchKing is no longer supported. Update to \(info.latest) to keep watching.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            if let u = URL(string: info.url.isEmpty ? "itms-apps://apps.apple.com" : info.url) {
                Link(destination: u) {
                    Text("Update on the App Store").font(.headline).frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: 440)   // iPad: a button, not a bar across the screen
                .padding(.horizontal, 28).padding(.bottom, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}

extension View {
    /// iPad: hold a list or form to a readable centred column instead of stretching it edge to
    /// edge. iPhone, Apple TV and Mac are untouched.
    @ViewBuilder func ckPadColumn(_ width: CGFloat = 720) -> some View {
        if Platform.isPad { self.frame(maxWidth: width).frame(maxWidth: .infinity) } else { self }
    }
}


/// Centered confirm card with the purple focus ring (Android Sheets.kt confirm card).
struct ConfirmCard: View {
    let title: String, text: String, confirm: String
    let action: () -> Void
    let cancel: () -> Void
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture(perform: cancel)
            VStack(spacing: 14) {
                Image("Logo").resizable().scaledToFit().frame(height: 44)
                Text(title).font(.title3.bold())
                Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button(action: cancel) {
                        Text("Cancel").font(.headline).padding(.horizontal, 20).padding(.vertical, 10)
                            .background(Theme.card, in: Capsule())
                    }
                    Button(action: action) {
                        Text(confirm).font(.headline).padding(.horizontal, 20).padding(.vertical, 10)
                            .background(.red.opacity(0.85), in: Capsule()).foregroundStyle(.white)
                    }
                }
            }
            .padding(26)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
            .padding(30)
        }
    }
}

/// 🛟 Report a problem (AJ Oct 17, parity with Android/web/player): say it (dictation mic on
/// the keyboard) or type it, Send → the server's Problem Reports channel with who/where/
/// version attached. `ctx` says the screen/title they were on. Used from Settings, the detail
/// page, and the player.
struct ReportProblemCard: View {
    @EnvironmentObject var session: Session
    let ctx: String
    let dismiss: () -> Void
    @State private var text = ""
    @State private var sending = false
    @State private var done: Bool? = nil
    @FocusState private var focused: Bool
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture(perform: dismiss)
            VStack(alignment: .leading, spacing: 14) {
                Text("🛟 Report a problem").font(.title3.bold())
                if let ok = done {
                    Text(ok ? "Sent — thank you!" : "Couldn't send — try again in a minute")
                        .foregroundStyle(.secondary)
                } else {
                    TextField("What's wrong? Tap the mic on the keyboard to say it", text: $text, axis: .vertical)
                        .lineLimit(3...5).textFieldStyle(.plain).focused($focused)
                        .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    HStack(spacing: 12) {
                        Button {
                            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !t.isEmpty, !sending else { return }
                            sending = true
                            Task { let ok = await session.reportProblem(text: t, ctx: ctx)
                                done = ok
                                try? await Task.sleep(for: .seconds(ok ? 1.4 : 2.2)); dismiss() }
                        } label: {
                            Text(sending ? "Sending…" : "Send").font(.headline)
                                .padding(.horizontal, 20).padding(.vertical, 10)
                                .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
                        }
                        Button(action: dismiss) {
                            Text("Cancel").font(.headline).padding(.horizontal, 20).padding(.vertical, 10)
                                .background(Theme.card, in: Capsule())
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 460)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
            .padding(24)
        }
        .onAppear { focused = true }
    }
}
