import SwiftUI

// 🧒 KIDS PROFILES on iPhone / iPad (Android 2.0.369 + web parity).
// A Kids profile gets ONE page built only from kid-rated lists: movies rated G or PG, shows
// from the Kids category. No tabs, no Live TV; its few settings sit behind the PIN. The optional PIN is asked on the
// "Who's watching?" screen when leaving; "Forgot PIN?" takes the account password.
// Apple TV and Mac draw the same thing with their own pages (TV/KidsTVMac.swift); the lists,
// the kid search and the PIN request below are shared.

struct KidPinRequest: Identifiable {
    let id = UUID()
    let profile: Profile
    var why = "leave it"
    /// false = the PIN only opens this profile's settings; the device stays locked into it
    var leaving = true
    let go: () -> Void
}

#if os(iOS)
struct KidPinSheet: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    let request: KidPinRequest
    @State private var pin = ""
    @State private var password = ""
    @State private var forgot = false
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if forgot {
                    Section {
                        SecureField("Account password", text: $password)
                        if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
                    } footer: {
                        Text("Type the password for \(session.email) and the PIN comes off \(request.profile.name)'s profile.")
                    }
                    Section {
                        Button(busy ? "Checking…" : "Remove PIN") { removePin() }.disabled(busy || password.isEmpty)
                        Button("Back") { forgot = false; error = "" }
                    }
                } else {
                    Section {
                        SecureField("PIN", text: $pin).keyboardType(.numberPad)
                        if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
                    } footer: {
                        Text("\(request.profile.name) is a Kids profile. Its PIN is needed to \(request.why).")
                    }
                    Section {
                        Button("Unlock") { unlock() }.disabled(pin.isEmpty)
                        Button("Forgot PIN?") { forgot = true; error = "" }
                    }
                }
            }
            .navigationTitle(forgot ? "Forgot the PIN?" : "Enter the PIN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }

    private func finish() {
        if request.leaving { session.setKidLock("") }
        let go = request.go
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { go() }   // after the sheet is gone
    }
    private func unlock() {
        if pin.trimmingCharacters(in: .whitespaces) == request.profile.pin { finish() }
        else { error = "That's not the PIN — try again"; pin = "" }
    }
    private func removePin() {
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

#endif

enum KidsCatalog {
    static let movie = "certification_country=US&certification.gte=G&certification.lte=PG&include_adult=false"
    static let tv = "discover/tv?with_genres=10762&with_original_language=en"
    /// (label, tmdb kind, path) — same rows and order as the Android / web Kids page
    static let rows: [(String, String, String)] = [
        ("Popular Kids Movies", "movie", "discover/movie?with_genres=10751&sort_by=popularity.desc&\(movie)"),
        ("Kids Shows", "tv", "\(tv)&sort_by=popularity.desc"),
        ("Animated Movies", "movie", "discover/movie?with_genres=16&sort_by=popularity.desc&\(movie)"),
        ("Disney", "movie", "discover/movie?with_companies=2&sort_by=popularity.desc&\(movie)"),
        ("Pixar", "movie", "discover/movie?with_companies=3&sort_by=popularity.desc&\(movie)"),
        ("Nickelodeon", "tv", "\(tv)&with_networks=13&sort_by=popularity.desc"),
        ("DreamWorks", "movie", "discover/movie?with_companies=521&sort_by=popularity.desc&\(movie)"),
        ("Disney Channel & Disney Junior", "tv", "\(tv)&with_networks=54|281&sort_by=popularity.desc"),
        ("Family Adventures", "movie", "discover/movie?with_genres=12,10751&sort_by=popularity.desc&\(movie)"),
        ("Cartoon Network", "tv", "\(tv)&with_networks=56&sort_by=popularity.desc"),
        ("Funny Movies", "movie", "discover/movie?with_genres=35,10751&sort_by=popularity.desc&\(movie)"),
        ("Top Rated Kids Shows", "tv", "\(tv)&sort_by=vote_average.desc&vote_count.gte=80"),
        ("Magic & Fantasy", "movie", "discover/movie?with_genres=14,10751&sort_by=popularity.desc&\(movie)"),
        ("PBS Kids", "tv", "\(tv)&with_networks=14&sort_by=popularity.desc"),
        ("All-Time Favorites", "movie", "discover/movie?with_genres=10751&sort_by=vote_count.desc&\(movie)"),
        ("Classic Cartoons", "tv", "\(tv)&first_air_date.lte=2005-12-31&sort_by=vote_count.desc"),
    ]

    /// Kid search: every hit must PROVE a kid rating (movies G/PG, shows TV-Y…TV-PG);
    /// nothing on file = hidden.
    static func search(_ q: String) async -> [Meta] {
        let query = "query=\(TMDB.enc(q))&include_adult=false"
        async let mvRaw = TMDB.get("/search/movie", query)
        async let tvRaw = TMDB.get("/search/tv", query)
        let mv = Array(TMDB.results(await mvRaw).prefix(10)), tv = Array(TMDB.results(await tvRaw).prefix(10))
        let okShow: Set<String> = ["TV-Y", "TV-Y7", "TV-Y7-FV", "TV-G", "TV-PG"]
        var keepM: [[String: Any]] = [], keepT: [[String: Any]] = []
        for o in mv {
            guard let id = o["id"] as? Int, let d = await TMDB.get("/movie/\(id)/release_dates") else { continue }
            let us = (d["results"] as? [[String: Any]] ?? []).first { $0["iso_3166_1"] as? String == "US" }
            let certs = (us?["release_dates"] as? [[String: Any]] ?? [])
                .compactMap { $0["certification"] as? String }.filter { !$0.isEmpty }
            if !certs.isEmpty && certs.allSatisfy({ $0 == "G" || $0 == "PG" }) { keepM.append(o) }
        }
        for o in tv {
            guard let id = o["id"] as? Int, let d = await TMDB.get("/tv/\(id)/content_ratings") else { continue }
            let us = (d["results"] as? [[String: Any]] ?? []).first { $0["iso_3166_1"] as? String == "US" }
            if okShow.contains(us?["rating"] as? String ?? "") { keepT.append(o) }
        }
        let m = await TMDB.metas(keepM, kind: "movie"), t = await TMDB.metas(keepT, kind: "tv")
        var out: [Meta] = []
        for i in 0..<max(m.count, t.count) {
            if i < m.count { out.append(m[i]) }
            if i < t.count { out.append(t[i]) }
        }
        return out.filter { !($0.poster ?? "").isEmpty }
    }
}

extension KidsCatalog {
    /// Every row, fetched together and laid out top to bottom so a title never shows twice
    /// (the Apple TV / Mac Kids pages; the iPhone page does the same inline).
    static func loadRows() async -> [(String, [Meta])] {
        let lists: [[Meta]] = await withTaskGroup(of: (Int, [Meta]).self) { g in
            for (i, r) in rows.enumerated() {
                g.addTask { (i, await TMDB.row(kind: r.1, r.2, pages: 2)) }
            }
            var out = Array(repeating: [Meta](), count: rows.count)
            for await (i, m) in g { out[i] = m }
            return out
        }
        var seen = Set<String>()
        var built: [(String, [Meta])] = []
        for (i, r) in rows.enumerated() {
            let fresh = lists[i].filter { !($0.poster ?? "").isEmpty && seen.insert($0.type + $0.id).inserted }
            if fresh.count >= 5 { built.append((r.0, Array(fresh.prefix(40)))) }
        }
        return built
    }
}

#if os(iOS)
struct KidsHomeView: View {
    @EnvironmentObject var session: Session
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                        TextField("Search kids' movies and shows", text: $q)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, Platform.gutter + 8).padding(.top, 8)

                    let term = q.trimmingCharacters(in: .whitespaces)
                    if term.count >= 2 {
                        if searching { ProgressView().frame(maxWidth: .infinity).padding(.top, 30) }
                        else if results.isEmpty {
                            Text("Nothing for kids matched \u{201C}\(term)\u{201D}.")
                                .font(.footnote).foregroundStyle(.secondary).padding(24)
                        } else { PosterRow(title: "Results", metas: results) }
                    } else {
                        ForEach(rows, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                        if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    }
                }
                .padding(.bottom, 28)
            }
            .background(Theme.bg)
            .navigationTitle(session.activeProfile?.name ?? "Kids")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { openSettings() } label: { Image(systemName: "gearshape.fill").foregroundStyle(Theme.dim) }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { session.switchProfile("") } label: {   // back to "Who's watching?" (PIN asked there)
                        FaceCircle(profile: session.activeProfile, size: 30)
                    }
                }
            }
            .navigationDestination(for: Meta.self) { DetailView(meta: $0) }
            .navigationDestination(isPresented: $showSettings) { KidsSettingsView() }
            .sheet(item: $pinAsk) { r in KidPinSheet(request: r) }
            .onChange(of: q) { _ in runSearch() }
            .task(id: session.currentProfile) {
                if let p = session.activeProfile, p.kid, !p.pin.isEmpty { session.setKidLock(p.id) }
                await load()
            }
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

    /// Rows are fetched together and laid out top to bottom, so a title never shows twice.
    private func load() async {
        loading = true
        let lists: [[Meta]] = await withTaskGroup(of: (Int, [Meta]).self) { g in
            for (i, r) in KidsCatalog.rows.enumerated() {
                g.addTask { (i, await TMDB.row(kind: r.1, r.2, pages: 2)) }
            }
            var out = Array(repeating: [Meta](), count: KidsCatalog.rows.count)
            for await (i, m) in g { out[i] = m }
            return out
        }
        var seen = Set<String>()
        var built: [(String, [Meta])] = []
        for (i, r) in KidsCatalog.rows.enumerated() {
            let fresh = lists[i].filter { !($0.poster ?? "").isEmpty && seen.insert($0.type + $0.id).inserted }
            if fresh.count >= 5 { built.append((r.0, Array(fresh.prefix(40)))) }
        }
        rows = built
        loading = false
    }
}

/// A Kids profile's own settings (AJ Dec 29): color, playing on, "Are you still watching?",
/// subtitles. Only touches this profile.
struct KidsSettingsView: View {
    @EnvironmentObject var session: Session
    var body: some View {
        let subLang: String = session.pref("subLang", "off")
        List {
            Section {
                NavigationLink { AccentPickerView() } label: {
                    SettingRowLabel(label: "Color", value: session.pref("accentName", "Royal (default)"))
                }
                SettingSwitch(label: "Autoplay next episode", key: "autoplayNext", def: true)
                PrefPicker(label: "Ask \"Are you still watching?\"", key: "stillEps", def: 3,
                           options: (0...10).map { ($0, PlayerSettingsView.askName($0)) })
                PrefPicker(label: "Continue Watching opens", key: "cwTitlePage", def: false,
                           options: [(false, "Resume"), (true, "Title page")])
                PrefPicker(label: "Clicking an episode", key: "epPlays", def: false,
                           options: [(false, "Shows streams"), (true, "Plays it")])
                SettingRow(label: "Subtitles", value: subLang == "off" ? "Off" : "English") {
                    session.setPref("subLang", subLang == "off" ? "en" : "off")
                }
                PrefPicker(label: "Subtitle size", key: "subScale", def: 1.0,
                           options: [(0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Huge")])
            } footer: {
                Text((session.activeProfile?.pin ?? "").isEmpty
                     ? "Only for this profile. Add a PIN in Edit profile to lock this page."
                     : "Only for this profile. Locked with its PIN.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .ckPadColumn()
        .background(Theme.bg)
        .navigationTitle("\(session.activeProfile?.name ?? "Kids")'s settings")
    }
}
#endif
