#if os(tvOS) || os(macOS)
import SwiftUI

// Apple TV + Mac halves of two iPhone features:
// • the profile PICTURE CHOOSER (ProfilePics.swift): search a name, or pick from the character
//   rows the server builds (/tvapp/picrows.json) and the poster / actor rows — the same sources
//   and order as iPhone; there is no "use my own photo" here (no photo library on Apple TV);
// • KIDS PROFILES (KidsView.swift): the Kids page a Kids profile gets instead of the whole app,
//   and the PIN prompt shown when leaving one ("Forgot PIN?" takes the account password).

// MARK: - picture chooser

/// The chooser's content: search + rows of round pictures. `onPicked` fires after a pick (or
/// "Remove picture") so the host can close.
struct PicChooserBody: View {
    @Binding var pic: String
    let onPicked: () -> Void
    @State private var query = ""
    @State private var chars: [ArtPick] = []
    @State private var found: [ArtPick] = []
    @State private var searched = ""
    @State private var searching = false
    @State private var rows: [ArtRow] = ProfileArt.shelf.map { ArtRow(title: $0.0, items: []) }
    @State private var charRows: [ArtRow] = []

    #if os(tvOS)
    private static let face = TV.dp(66), gap = TV.dp(14), ring = TV.dp(3), pad = TV.dp(10)
    #else
    private static let face: CGFloat = 66, gap: CGFloat = 10, ring: CGFloat = 2.5, pad: CGFloat = 6
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HubField(hint: "Search a character, show, movie or person", text: $query)
                .onSubmit { runSearch() }
            HubPill(text: searching ? "Searching…" : "Search") { runSearch() }
            HubDim(text: "Want a different picture? Search a name — like Jack Sparrow or Goku — to see more pictures of them.")
            if !pic.isEmpty {
                HubRow(label: "Remove picture", value: "Back to the letter") { pic = ""; onPicked() }
            }
            if !searched.isEmpty && !searching && chars.isEmpty && found.isEmpty {
                HubDim(text: "Nothing found for \u{201C}\(searched)\u{201D}")
            }
            strip("Characters", chars)
            strip("Shows, movies & people", found)
            ForEach(charRows) { r in strip(r.title, r.items) }
            ForEach(rows) { r in strip(r.title, r.items) }
        }
        .task { charRows = await ProfileArt.charRows() }
        .task { await loadRows() }
    }

    @ViewBuilder
    private func strip(_ title: String, _ items: [ArtPick]) -> some View {
        if !items.isEmpty {
            HubSection(text: title)
            ScrollView(.horizontal, showsIndicators: Platform.isMac) {
                LazyHStack(spacing: Self.gap) {
                    ForEach(items) { it in
                        Button { pic = it.u; onPicked() } label: {
                            ProfilePic(src: it.u)
                                .frame(width: Self.face, height: Self.face)
                                .background(Hub.card)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white, lineWidth: it.u == pic ? Self.ring : 0))
                        }
                        .ckPicButton()
                        .accessibilityLabel(it.n)
                    }
                }
                .padding(.horizontal, Self.pad).padding(.vertical, Self.pad)
            }
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func loadRows() async {
        await withTaskGroup(of: (Int, [ArtPick]).self) { g in
            for (i, row) in ProfileArt.shelf.enumerated() {
                g.addTask { (i, await ProfileArt.art(row.1)) }
            }
            for await (i, items) in g where i < rows.count { rows[i].items = items }
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2, !searching else { return }
        searching = true
        Task {
            let (ca, fb) = await ProfileArt.search(q)
            chars = ca; found = fb; searched = q; searching = false
        }
    }
}

private extension View {
    /// A pickable picture: grows under the remote's focus on Apple TV (no ring — the white ring
    /// means "this is the one in use"), plain under the pointer on Mac.
    @ViewBuilder func ckPicButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(TVScaleButton(scale: 1.16, duration: 0.11))
        #else
        self.buttonStyle(.plain)
        #endif
    }
}

/// The chooser as a pushed page (Apple TV forms, and the Mac's first-run form).
struct HubPicChooser: View {
    @Binding var pic: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HubPage(title: "Choose picture") {
            PicChooserBody(pic: $pic) { dismiss() }
        }
    }
}

// MARK: - kids PIN

/// "Enter the PIN" — asked when leaving a Kids profile that has one. Apple TV shows it as a full
/// page (present it in a cover), Mac as a card over a scrim (put it in a ZStack).
struct HubKidPin: View {
    @EnvironmentObject var session: Session
    let request: KidPinRequest
    let onClose: () -> Void
    @State private var pin = ""
    @State private var password = ""
    @State private var forgot = false
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        #if os(tvOS)
        ScrollView {
            form
                .frame(width: TV.dp(520), alignment: .leading)
                .padding(.top, TV.dp(60))
                .frame(maxWidth: .infinity)
        }
        .background(TV.bg.ignoresSafeArea())
        #else
        ZStack {
            Color.black.opacity(0.67).ignoresSafeArea().onTapGesture { onClose() }
            form
                .padding(22.4)
                .frame(width: 440, alignment: .leading)
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 16))
        }
        #endif
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            HubTitleText(text: forgot ? "Forgot the PIN?" : "Enter the PIN")
            if forgot {
                HubDim(text: "Type the password for this account and the PIN comes off \(request.profile.name)'s profile.")
                HubField(hint: "Account password", text: $password, secure: true)
                if !error.isEmpty { HubErrorText(text: error) }
                HubPill(text: busy ? "Checking…" : "Remove PIN") { removePin() }
                HubRow(label: "Back") { forgot = false; error = "" }
            } else {
                HubDim(text: "\(request.profile.name) is a Kids profile. Its PIN is needed to \(request.why).")
                HubField(hint: "PIN", text: $pin, secure: true).ckNumberField()
                if !error.isEmpty { HubErrorText(text: error) }
                HubPill(text: "Unlock") { unlock() }
                HubRow(label: "Forgot PIN?") { forgot = true; error = "" }
            }
            HubRow(label: "Cancel") { onClose() }
        }
    }

    private func finish() {
        if request.leaving { session.setKidLock("") }
        let go = request.go
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { go() }   // after the prompt is gone
    }
    private func unlock() {
        let typed = pin.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        if typed == request.profile.pin { finish() }
        else { error = "That's not the PIN — try again"; pin = "" }
    }
    private func removePin() {
        guard !busy, !password.isEmpty else { return }
        busy = true
        Task {
            let err = await session.checkPassword(password)
            busy = false
            if let err { error = err; password = ""; return }
            session.setKid(request.profile.id, kid: true, pin: "")
            finish()
        }
    }
}

/// A card / page heading in the hub look.
struct HubTitleText: View {
    let text: String
    var body: some View {
        #if os(tvOS)
        Text(text).font(.system(size: TV.sp(24), weight: .bold)).foregroundStyle(.white).padding(.bottom, TV.dp(6))
        #else
        Text(text).font(.system(size: 18.7, weight: .bold)).foregroundStyle(Desk.fg).padding(.bottom, 6)
        #endif
    }
}

struct HubErrorText: View {
    let text: String
    var body: some View {
        #if os(tvOS)
        Text(text).font(.system(size: TV.sp(13))).foregroundStyle(TV.rgb(0xE2574C)).padding(.vertical, TV.dp(4))
        #else
        Text(text).font(.system(size: 14)).foregroundStyle(Desk.danger).padding(.vertical, 4)
            .frame(maxWidth: 480, alignment: .leading)
        #endif
    }
}

/// A Kids profile's own settings (AJ Dec 29): color, playing on, "Are you still watching?",
/// subtitles. Behind the profile's PIN; only touches this profile.
struct HubKidsSettings: View {
    @EnvironmentObject var session: Session
    @State private var colors = false
    private let sizes: [(String, Double)] = [("Small", 0.8), ("Normal", 1.0), ("Large", 1.3), ("Huge", 1.6)]
    var body: some View {
        let scale: Double = session.pref("subScale", 1.0)
        let cur: Int = sizes.firstIndex { abs($0.1 - scale) < 0.01 } ?? 1
        let subLang: String = session.pref("subLang", "off")
        let ask: Int = min(10, max(0, session.pref("stillEps", 3)))
        let locked = !(session.activeProfile?.pin ?? "").isEmpty
        HubPage(title: "\(session.activeProfile?.name ?? "Kids")'s settings") {
            HubDim(text: locked ? "Only for this profile. Locked with its PIN."
                                : "Only for this profile. Add a PIN in Edit profile to lock this page.")
            HubRow(label: "Color", value: session.pref("accentName", "Royal (default)")) { colors = true }
            HubSwitch(label: "Autoplay next episode", key: "autoplayNext", def: true)
            HubRow(label: "Ask \"Are you still watching?\"", value: PlayerSettingsView.askName(ask)) {
                session.setPref("stillEps", (ask + 1) % 11)
            }
            HubRow(label: "Continue Watching opens", value: session.pref("cwTitlePage", false) ? "Title page" : "Resume") {
                session.setPref("cwTitlePage", !session.pref("cwTitlePage", false))
            }
            HubRow(label: "Clicking an episode", value: session.pref("epPlays", false) ? "Plays it" : "Shows streams") {
                session.setPref("epPlays", !session.pref("epPlays", false))
            }
            HubToggle(label: "Subtitles", on: subLang != "off") { session.setPref("subLang", $0 ? "en" : "off") }
            HubRow(label: "Subtitle size", value: sizes[cur].0) {
                session.setPref("subScale", sizes[(cur + 1) % sizes.count].1)
            }
        }
        .navigationDestination(isPresented: $colors) { HubAccent() }
    }
}

// MARK: - kids home

#if os(tvOS)
/// The Kids page on Apple TV: the board + rows of kid-rated posters, a kid search, and the way
/// back to "Who's watching?" (the PIN, when there is one, is asked there). No rail, no Live TV,
/// no Settings.
struct TVKidsHome: View {
    @EnvironmentObject var session: Session
    @StateObject private var board = BoardModel()
    @State private var rows: [(String, [Meta])] = []
    @State private var loading = true
    @State private var q = ""
    @State private var results: [Meta] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var pinAsk: KidPinRequest?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            TVBoard(model: board) {
                TVRows { page in
                    HStack(spacing: TV.dp(12)) {
                        TextField("Search kids' movies and shows", text: $q)
                            .font(.system(size: TV.sp(15)))
                            .padding(TV.dp(12))
                            .background(TV.card, in: RoundedRectangle(cornerRadius: TV.dp(8)))
                            .frame(width: TV.dp(420))
                        Button { openSettings() } label: {
                            Text("Settings").font(.system(size: TV.sp(13.5))).foregroundStyle(.white)
                                .padding(.horizontal, TV.dp(16)).padding(.vertical, TV.dp(12))
                                .background(TV.card2, in: RoundedRectangle(cornerRadius: TV.dp(22)))
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(22)))
                        Button { session.switchProfile("") } label: {
                            HStack(spacing: TV.dp(8)) {
                                FaceCircle(profile: session.activeProfile, size: TV.dp(28))
                                Text("Switch profile").font(.system(size: TV.sp(13.5))).foregroundStyle(.white)
                            }
                            .padding(.horizontal, TV.dp(12)).padding(.vertical, TV.dp(7))
                            .background(TV.card2, in: RoundedRectangle(cornerRadius: TV.dp(22)))
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(22)))
                    }
                    .padding(.leading, TV.dp(14)).padding(.top, TV.dp(8)).padding(.bottom, TV.dp(8))
                    .focusSection()
                    let term = q.trimmingCharacters(in: .whitespaces)
                    if term.count >= 2 {
                        if searching {
                            kidNote("Searching…")
                        } else if results.isEmpty {
                            kidNote("Nothing for kids matched \u{201C}\(term)\u{201D}.")
                        } else {
                            TVRow(id: "kids-results", label: "Results", page: page) {
                                ForEach(results) { m in TVTile(meta: m, rowId: "kids-results", page: page, model: board) }
                            }
                        }
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                            TVRow(id: "kids-\(i)", label: row.0, page: page) {
                                ForEach(row.1) { m in TVTile(meta: m, rowId: "kids-\(i)", page: page, model: board) }
                            }
                        }
                        if loading { kidNote("Loading…") }
                    }
                }
            }
            .navigationDestination(for: Meta.self) { TVDetail(meta: $0) }
            .navigationDestination(isPresented: $showSettings) { HubKidsSettings() }
        }
        .fullScreenCover(item: $pinAsk) { r in
            HubKidPin(request: r, onClose: { pinAsk = nil }).environmentObject(session)
        }
        .onAppear { board.session = session }
        .onChange(of: q) { _ in runSearch() }
        .task(id: session.currentProfile) {
            if let p = session.activeProfile, p.kid, !p.pin.isEmpty { session.setKidLock(p.id) }
            loading = true
            rows = await KidsCatalog.loadRows()
            loading = false
            if let first = rows.first?.1.first { board.narrate(first, user: false) }
        }
    }

    private func kidNote(_ t: String) -> some View {
        Text(t).font(.system(size: TV.sp(13))).foregroundStyle(TV.dim)
            .padding(.leading, TV.dp(14)).padding(.vertical, TV.dp(12))
    }

    /// The grown-up's page: PIN first, when there is one.
    private func openSettings() {
        guard let p = session.activeProfile else { return }
        if p.pin.isEmpty { showSettings = true }
        else { pinAsk = KidPinRequest(profile: p, why: "change its settings", leaving: false) { showSettings = true } }
    }

    private func runSearch() {
        searchTask?.cancel()
        let term = q.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else { results = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
            let found = await KidsCatalog.search(term)
            if Task.isCancelled { return }
            results = found; searching = false
        }
    }
}
#endif

#if os(macOS)
/// The Kids page on Mac: a kid search, the profile button (back to the profile card, where the
/// PIN is asked) and rows of kid-rated posters. No rail, no Live TV, no Settings. It hosts the
/// in-window player overlay itself, because the shell that normally does is not on screen.
struct MacKidsHome: View {
    @EnvironmentObject var session: Session
    @ObservedObject private var overlayHost = MacOverlayHost.shared
    @State private var rows: [(String, [Meta])] = []
    @State private var loading = true
    @State private var q = ""
    @State private var results: [Meta] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var pinAsk: KidPinRequest?
    @State private var showSettings = false

    var body: some View {
        ZStack {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            DeskField(placeholder: "Search kids' movies and shows", text: $q)
                            Spacer(minLength: 0)
                            Button("Settings") { openSettings() }
                                .buttonStyle(DeskButton(kind: .ghost, small: true))
                            Button { session.switchProfile("") } label: {
                                HStack(spacing: 8) {
                                    FaceCircle(profile: session.activeProfile, size: 26)
                                    Text(session.activeProfile?.name ?? "Kids")
                                }
                            }
                            .buttonStyle(DeskButton(kind: .ghost, small: true))
                            .help("Switch profile")
                        }
                        .padding(.top, 6.4)
                        let term = q.trimmingCharacters(in: .whitespaces)
                        if term.count >= 2 {
                            if searching {
                                Text("Searching…").foregroundStyle(Desk.muted).padding(.top, 16)
                            } else if results.isEmpty {
                                Text("Nothing for kids matched \u{201C}\(term)\u{201D}.").foregroundStyle(Desk.muted).padding(.top, 16)
                            } else {
                                DeskRowLabel(text: "Results")
                                DeskStrip {
                                    ForEach(results) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) }
                                }
                            }
                        } else {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                DeskRowLabel(text: row.0)
                                DeskStrip {
                                    ForEach(row.1) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) }
                                }
                            }
                            if loading { Text("Loading…").foregroundStyle(Desk.muted).padding(.top, 16) }
                        }
                    }
                    .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Desk.bg)
                .navigationDestination(for: Meta.self) { MacDetail(meta: $0) }
                .navigationDestination(isPresented: $showSettings) { HubKidsSettings() }
            }
            if let r = pinAsk { HubKidPin(request: r, onClose: { pinAsk = nil }).zIndex(50) }
            // the in-window player covers the page (MacShell does this for the normal app)
            if let v = overlayHost.content {
                v.transition(.opacity).zIndex(100)
            }
        }
        .background(Desk.bg)
        .overlay { DeskToastView() }
        .toolbar(.hidden, for: .windowToolbar)
        .onChange(of: q) { _ in runSearch() }
        .task(id: session.currentProfile) {
            if let p = session.activeProfile, p.kid, !p.pin.isEmpty { session.setKidLock(p.id) }
            loading = true
            rows = await KidsCatalog.loadRows()
            loading = false
        }
    }

    /// The grown-up's page: PIN first, when there is one.
    private func openSettings() {
        guard let p = session.activeProfile else { return }
        if p.pin.isEmpty { showSettings = true }
        else { pinAsk = KidPinRequest(profile: p, why: "change its settings", leaving: false) { showSettings = true } }
    }

    private func runSearch() {
        searchTask?.cancel()
        let term = q.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else { results = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
            let found = await KidsCatalog.search(term)
            if Task.isCancelled { return }
            results = found; searching = false
        }
    }
}
#endif
#endif
