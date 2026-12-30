#if os(tvOS)
import SwiftUI

// Firestick shell (showMain ~1059, railView ~1396): a left icon RAIL floating over the board.
// Collapsed: 64dp, transparent, entries vertically centered, selected tab = white icon, others
// #A9A5C0, no labels. Any rail entry focused → snaps (no animation) to 190dp on #EE0D0B18 with
// labels (15.5sp), the wordmark, and a #332D55 pill behind the selected tab. Tab pages only.
// Order: Search · Home · Discover · Library · [Live TV] · Settings (last tab saved, else Home).
// Menu/BACK: pops the page → non-Home tab goes Home (Live TV returns to where you came from) →
// Home focuses the rail → from the rail, the system exits the app.
struct TVShell: View {
    @EnvironmentObject var session: Session
    enum Tab: String, CaseIterable, Hashable {
        case search = "Search", home = "Home", discover = "Discover", library = "Library"
        case live = "Live TV", settings = "Settings"
        var icon: String {
            switch self {
            case .search: return "magnifyingglass"
            case .home: return "house.fill"
            case .discover: return "safari.fill"
            case .library: return "books.vertical.fill"
            case .live: return "tv"
            case .settings: return "gearshape.fill"
            }
        }
    }
    @State private var tab: Tab = Tab(rawValue: UserDefaults.standard.string(forKey: "lastTab") ?? "") ?? .home
    @State private var landed = false
    @State private var cameFrom: Tab = .home
    @State private var paths: [Tab: NavigationPath] = [:]
    @FocusState private var railFocus: String?      // "profile" or a Tab rawValue
    @State private var leaving = false
    @Namespace private var pageNS
    @Environment(\.resetFocus) private var resetFocus
    @State private var picker = false               // rail profile → "Who's watching?"
    @ObservedObject private var focusLock = TVFocusLock.shared   // the Live guide holds the remote

    private var expanded: Bool { railFocus != nil }
    private var tabs: [Tab] { Tab.allCases.filter { $0 != .live || session.liveTvOn } }

    /// The `landingTab` pref as a Tab (Android showMain(landingTab)); Live TV only when it exists.
    private func landingTab() -> Tab? {
        switch session.pref("landingTab", "Home") {
        case "Live TV": return session.liveTvOn ? .live : .home
        case "Library": return .library
        case "Home": return .home
        default: return nil
        }
    }
    private var atRoot: Bool { (paths[tab]?.count ?? 0) == 0 }

    var body: some View {
        ZStack(alignment: .leading) {
            TV.bg.ignoresSafeArea()
            // one focus area as tall as the screen, so → from ANY rail entry finds the page; without it
            // Search and Profile had nothing beside them and → did nothing
            if tab == .live { page } else { page.focusSection() }
            // only at the top of a tab: a title or episode page starts at the left edge, right under
            // the icons. Settings is a full-screen page with no rail at all.
            if tab != .settings && atRoot { rail }
        }
        .onExitCommand(perform: interceptExit ? handleExit : nil)
        .onAppear { if !landed { landed = true; if let t = landingTab() { tab = t } } }
        .onChange(of: session.liveTvOn) { on in if !on && tab == .live { select(.home) } }
        .fullScreenCover(isPresented: $picker) {
            // somebody was picked: start on the page, not back in the open menu
            TVWhoIsWatching(onDone: {
                picker = false
                Task { try? await Task.sleep(for: .milliseconds(700)); if railFocus != nil { await pushOut() } }
            }).environmentObject(session)
        }
    }

    // MARK: pages
    @ViewBuilder private var page: some View {
        let path = Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
        NavigationStack(path: path) {
            Group {
                switch tab {
                case .home: TVHome()
                case .search: TVSearch()
                case .discover: TVDiscover()
                case .library: TVLibrary()
                case .live: LiveTVView()
                case .settings: SettingsView(embedded: true).environment(\.ckClose, { select(.home) })   // "‹" = back to Home
                }
            }
            .navigationDestination(for: Meta.self) { TVDetail(meta: $0) }
            .navigationDestination(for: TMDB.Person.self) { TVPerson(person: $0) }
        }
        .id(tab)
        .focusScope(pageNS)
    }

    // MARK: rail
    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            HStack(spacing: TV.dp(10)) {
                Image("Logo").resizable().scaledToFit().frame(width: TV.dp(36), height: TV.dp(36))
                if expanded { TVWordmark() }
            }
            .padding(.leading, TV.dp(6)).padding(.bottom, TV.dp(18))
            if session.signedIn { profileEntry.padding(.bottom, TV.dp(14)) }
            ForEach(tabs, id: \.self) { t in tabEntry(t).padding(.vertical, TV.dp(10)) }
            Spacer()
        }
        .padding(.horizontal, TV.dp(8)).padding(.vertical, TV.dp(18))
        .frame(width: TV.dp(expanded ? 190 : 64), alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(expanded ? TV.railOpen : .clear)
        .disabled(leaving || (focusLock.rail && tab == .live))   // inside the drawn guide ← walks programmes, not here
        .focusSection()
        .onMoveCommand { if $0 == .right { leaveRail() } }
        .ignoresSafeArea()
    }

    /// → on the rail. Normally the remote has already moved into the page by itself; when nothing
    /// sits beside this entry the page's own first item takes it, so → always closes the rail.
    private func leaveRail() {
        guard let at = railFocus else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard railFocus == at else { return }
            await pushOut()
        }
    }

    /// The rail steps aside for a moment, so the remote has only the page to land on. Asking the page
    /// to take it (resetFocus) did nothing from Search, Home and the profile picture.
    @MainActor private func pushOut() async {
        leaving = true
        try? await Task.sleep(for: .milliseconds(120))
        if railFocus != nil { resetFocus(in: pageNS) }
        try? await Task.sleep(for: .milliseconds(250))
        leaving = false
    }

    private var profileEntry: some View {
        let p = session.profiles.first { $0.id == session.currentProfile }
        return Button { picker = true } label: {
            HStack(spacing: TV.dp(11)) {
                FaceCircle(profile: p, size: TV.dp(26))   // the profile picture, else its letter
                if expanded {
                    Text(p?.name ?? "Profile").font(.system(size: TV.sp(15.5))).foregroundStyle(TV.dim).lineLimit(1)
                }
            }
            .padding(.leading, TV.dp(11)).padding(.trailing, TV.dp(12)).padding(.vertical, TV.dp(9))
            .frame(maxWidth: expanded ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(TVRingButton(radius: TV.dp(12)))
        .focused($railFocus, equals: "profile")
    }

    private func tabEntry(_ t: Tab) -> some View {
        let selected = tab == t
        return Button { select(t) } label: {
            HStack(spacing: TV.dp(13)) {
                Image(systemName: t.icon).font(.system(size: TV.dp(18)))
                    .frame(width: TV.dp(22), height: TV.dp(22))
                    .foregroundStyle(selected ? .white : TV.dim)
                if expanded {
                    Text(t.rawValue).font(.system(size: TV.sp(15.5), weight: selected ? .bold : .regular))
                        .foregroundStyle(selected ? .white : TV.dim).lineLimit(1)
                }
            }
            .padding(.leading, TV.dp(13)).padding(.trailing, TV.dp(12)).padding(.vertical, TV.dp(11))
            .frame(maxWidth: expanded ? .infinity : nil, alignment: .leading)
            .background(selected && expanded ? TV.railSelected : .clear, in: RoundedRectangle(cornerRadius: TV.dp(12)))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(12)))
        .focused($railFocus, equals: t.rawValue)
    }

    private func select(_ t: Tab) {
        if t == .live && tab != .live { cameFrom = tab }
        if t == .home { paths[.home] = NavigationPath() }   // Home resets to the top
        tab = t
        if t != .settings { UserDefaults.standard.set(t.rawValue, forKey: "lastTab") }
    }

    // MARK: Menu / BACK
    /// Intercept only at a tab's root; deeper pages pop through the navigation stack, and on
    /// Home with the rail already focused the system handles it (exits the app).
    private var interceptExit: Bool {
        guard atRoot else { return false }
        if tab == .home { return railFocus == nil }
        return true
    }
    private func handleExit() {
        switch tab {
        case .home: railFocus = Tab.home.rawValue
        case .live: select(cameFrom == .live ? .home : cameFrom)
        default: select(.home)
        }
    }
}
#endif
