#if os(macOS)
import SwiftUI

// `#shell` (index.html / style.css 32-50): a Firestick-style rail on the left that expands on
// pointer hover (64 → 200px, .18s; icons stay, labels fade + slide in from −6px after 50ms) and
// slides over the content (Dec 28; it used to push it). Items top→bottom: brand, profile, Search,
// Home (default), Discover, Library, [Live TV], Settings. No Downloads (App Store build).
struct MacShell: View {
    @EnvironmentObject var session: Session
    enum Nav: String, CaseIterable, Hashable {
        case search = "Search", home = "Home", discover = "Discover", library = "Library"
        case live = "Live TV", downloads = "Downloads", settings = "Settings"
        var icon: String {
            switch self {
            case .search: return "magnifyingglass"
            case .home: return "house.fill"
            case .discover: return "safari.fill"
            case .library: return "books.vertical.fill"
            case .live: return "tv"
            case .downloads: return "arrow.down.circle.fill"
            case .settings: return "gearshape.fill"
            }
        }
    }
    @State private var nav: Nav = .home
    @State private var landed = false
    @State private var open = false
    @ObservedObject private var overlayHost = MacOverlayHost.shared
    @ObservedObject private var dl = Downloads.shared   // Downloads tab appears once entitled (Dec 8)

    /// The `landingTab` pref as a Nav (Android showMain(landingTab)); Live TV only when it exists.
    private func landingNav() -> Nav? {
        switch session.pref("landingTab", "Home") {
        case "Live TV": return session.liveTvOn ? .live : .home
        case "Library": return .library
        case "Home": return .home
        default: return nil
        }
    }

    var body: some View {
        ZStack {
            // the rail opens OVER the page: pushing it re-laid out every row for each step of the slide
            ZStack(alignment: .leading) {
                ZStack {
                    Desk.bg.ignoresSafeArea()
                    page
                }
                .padding(.leading, Desk.rail)
                rail
            }
            // `#web-player`: the in-window player covers the rail + content
            if let v = overlayHost.content {
                v.transition(.opacity).zIndex(100)
            }
        }
        .background(Desk.bg)
        .scrollIndicators(.never)      // no scroll bars anywhere: with a mouse plugged in macOS drew them all the time
        .overlay { DeskToastView() }
        .toolbar(.hidden, for: .windowToolbar)
        .onAppear {
            if !landed { landed = true; if let n = landingNav() { nav = n } }
            dl.refreshAllowed(session: session)   // populate the Downloads-tab gate on launch
        }
        .onChange(of: session.liveTvOn) { on in if !on && nav == .live { nav = .home } }
        .onChange(of: dl.allowed) { on in if !on && nav == .downloads { nav = .home } }
    }

    // Downloads tab shows only once the server confirms this key may download (Dec 8, iOS parity).
    private var items: [Nav] { Nav.allCases.filter {
        ($0 != .live || session.liveTvOn) && ($0 != .downloads || (Downloads.ENABLED && dl.allowed))
    } }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 5.6) {
            // `.rail-brand`
            HStack(spacing: 9.6) {
                Image("Logo").resizable().scaledToFit().frame(width: 30, height: 30)
                DeskWordmark().lineLimit(1).minimumScaleFactor(0.7).opacity(open ? 1 : 0).offset(x: open ? 0 : -6)
            }
            .padding(.horizontal, 8).padding(.top, 6.4).padding(.bottom, 16)
            // profile item: avatar circle in the profile colour (opens the "Who's watching?" gate)
            railItem(icon: AnyView(profileIcon), label: profileName, selected: false) {
                // desktop: the profile manager card over the window (switch / add / edit / delete)
                if session.signedIn {
                    let host = MacOverlayHost.shared
                    host.present(AnyView(MacProfileManager(onClose: { host.close() }).environmentObject(session)),
                                 onClose: {})
                }
                else { nav = .settings }
            }
            ForEach(items, id: \.self) { n in
                railItem(icon: AnyView(Image(systemName: n.icon).font(.system(size: 16))),
                         label: n.rawValue, selected: nav == n) { nav = n }
            }
            Spacer()
        }
        .padding(.vertical, 16).padding(.horizontal, 8.8)
        // always laid out at the open width; only the window onto it slides. Squeezed into 64px the
        // wordmark wrapped onto several lines and pushed every icon down, so they jumped up on opening
        .frame(width: Desk.railOpen, alignment: .leading)
        .frame(width: open ? Desk.railOpen : Desk.rail, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(open ? Desk.railBg : Color.clear)
        .clipped()
        .contentShape(Rectangle())     // the hidden part takes no clicks and no hover
        .animation(.easeInOut(duration: 0.18), value: open)
        .onHover { open = $0 }
        .zIndex(20)
    }

    private var profileName: String {
        guard session.signedIn else { return "Guest" }
        return session.profiles.first { $0.id == session.currentProfile }?.name ?? "Profile"
    }

    @ViewBuilder private var profileIcon: some View {
        if let p = session.profiles.first(where: { $0.id == session.currentProfile }) {
            FaceCircle(profile: p, size: 24)   // the profile picture, else its letter
        } else {
            Image(systemName: "person.crop.circle.fill").font(.system(size: 18.4))
        }
    }

    /// `.rail-item`: 12px radius, muted → white; the selected pill (#332D55) only while expanded.
    private func railItem(icon: AnyView, label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Hovering { hover in
                HStack(spacing: 12.8) {
                    icon.frame(width: 24)
                    Text(label).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        .opacity(open ? 1 : 0).offset(x: open ? 0 : -6)
                        .animation(.easeOut(duration: 0.15).delay(0.05), value: open)
                }
                .foregroundStyle(selected || hover ? Desk.fg : Desk.muted)
                .padding(.horizontal, 11.2).padding(.vertical, 10.9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected && open ? Desk.menuHover : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var page: some View {
        switch nav {
        case .home: MacStack { MacHome() }
        case .search: MacStack { MacSearch() }
        case .discover: MacStack { MacDiscover() }
        case .library: MacStack { MacLibrary() }
        case .live: MacStack { LiveTVView() }
        case .downloads: DownloadsView()   // carries its own NavigationStack, like SettingsView
        case .settings: SettingsView()
        }
    }
}

/// A section's navigation stack with the desktop's in-page pages (details, person, episode).
/// No window toolbar — pages carry their own "‹ Back" (desktop has no global top bar).
struct MacStack<Root: View>: View {
    @ViewBuilder let root: () -> Root
    var body: some View {
        NavigationStack {
            root()
                .navigationDestination(for: Meta.self) { MacDetail(meta: $0) }
                .navigationDestination(for: TMDB.Person.self) { MacPerson(person: $0) }
        }
    }
}

/// `‹ Back` — ghost small button (detail / person / episode pages).
struct DeskBack: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button("‹ Back") { dismiss() }.buttonStyle(DeskButton(kind: .ghost, small: true))
    }
}
#endif
