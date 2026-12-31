#if os(macOS)
import SwiftUI

/// Rows of 15 poster strips (Discover / Library): label only on the first row.
/// Each row is ONE view with its own name ("Shows#2"). Before, the first row of a section was two views
/// (label + strip) and the rest one, and every section numbered its rows 0, 1, 2…: inside a lazy stack
/// that is how the Shows rows came up blank or showing the Movies rows (AJ Dec 31).
struct DeskChunkedRows: View {
    let label: String
    let metas: [Meta]
    var newEps: [String: NewEpsInfo] = [:]
    private struct Row: Identifiable { let id: String; let first: Bool; let metas: [Meta] }
    var body: some View {
        let rows = stride(from: 0, to: metas.count, by: 15).map { at in
            Row(id: "\(label)#\(at / 15)", first: at == 0, metas: Array(metas[at..<min(at + 15, metas.count)]))
        }
        ForEach(rows) { row in
            VStack(alignment: .leading, spacing: 0) {
                if row.first { DeskRowLabel(text: label) }
                DeskStrip {
                    ForEach(row.metas) { m in
                        NavigationLink(value: m) { DeskPoster(meta: m, newEps: newEps[m.id]?.count ?? 0) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// Search (app.js): the input at top-left (max 480, autofocused), 400ms debounce, ≥2 chars;
// People strip (≤8 person cards) · Shows strip · Movies strip (25 each). No results → muted line.
struct MacSearch: View {
    @EnvironmentObject var session: Session
    @State private var q = ""
    @State private var people: [TMDB.Person] = []
    @State private var cast: [TMDB.Person] = []   // who is in the title it thinks you mean
    @State private var castName = ""
    @State private var shows: [Meta] = []
    @State private var movies: [Meta] = []
    @State private var searched = false
    @State private var shown = ""   // the search on screen: a new one starts at the first title
    @State private var task: Task<Void, Never>?

    private var peopleLead: Bool { !people.isEmpty && TMDB.peopleLead(shown, people, shows + movies) }
    @ViewBuilder private var peopleStrip: some View {
        DeskRowLabel(text: "People")
        DeskStrip {
            ForEach(people.prefix(8)) { p in
                NavigationLink(value: p) { DeskPersonCard(person: p) }.buttonStyle(.plain)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DeskField(placeholder: "Search movies & shows…", text: $q)
                    .padding(.top, 6.4)
                if peopleLead { peopleStrip }
                if !shows.isEmpty {
                    DeskRowLabel(text: "Shows")
                    DeskStrip { ForEach(shows.prefix(25)) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) } }.id("s|" + shown)
                }
                if !movies.isEmpty {
                    DeskRowLabel(text: "Movies")
                    DeskStrip { ForEach(movies.prefix(25)) { m in NavigationLink(value: m) { DeskPoster(meta: m) }.buttonStyle(.plain) } }.id("m|" + shown)
                }
                if !people.isEmpty && !peopleLead { peopleStrip }
                if !cast.isEmpty {
                    DeskRowLabel(text: "Cast of " + castName)
                    DeskStrip {
                        ForEach(cast) { p in
                            NavigationLink(value: p) { DeskPersonCard(person: p) }.buttonStyle(.plain)
                        }
                    }.id("c|" + shown)
                }
                if searched && people.isEmpty && shows.isEmpty && movies.isEmpty {
                    Text("No results for “\(q)”").foregroundStyle(Desk.muted).padding(.top, 16)
                }
            }
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Desk.bg)
        .onChange(of: q) { v in
            task?.cancel()
            let text = v.trimmingCharacters(in: .whitespaces)
            guard text.count >= 2 else { people = []; cast = []; shows = []; movies = []; searched = false; shown = ""; return }
            task = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await run(text)
            }
        }
    }

    private func run(_ text: String) async {
        async let ppl = TMDB.people(text)
        // same lookup as the iPhone: the other list missed whole films (Beverly Hills Chihuahua 2 and 3)
        async let m = TMDB.search(kind: "movie", text)
        async let s = TMDB.search(kind: "tv", text)
        let mv = TMDB.bestFirst(text, await m), sv = TMDB.bestFirst(text, await s)
        let pv = await ppl
        guard q.trimmingCharacters(in: .whitespaces) == text else { return }
        let lead = TMDB.peopleLead(text, pv, sv + mv)
        let meant = lead ? nil : TMDB.meant(text, shows: sv, movies: mv)
        cast = []
        shown = text; shows = sv; movies = mv; searched = true
        people = lead ? pv : TMDB.peopleBelow(text, pv, meant: meant)
        if let meant {
            let (whose, c) = await TMDB.castFor(text, meant: meant, movies: mv)
            if shown == text { castName = whose.name; cast = c }
        }
    }
}

/// `.person-card`: 110px, 96px circle photo (accent outline on hover), name, muted role.
struct DeskPersonCard: View {
    let person: TMDB.Person
    @State private var hover = false
    var body: some View {
        VStack(spacing: 5.6) {
            AsyncImage(url: URL(string: person.profile ?? "")) { img in
                img.resizable().aspectRatio(contentMode: .fill)
            } placeholder: { Desk.card.overlay(Image(systemName: "person.fill").font(.system(size: 32)).foregroundStyle(Desk.muted)) }
            .frame(width: 96, height: 96).clipShape(Circle())
            .overlay(Circle().stroke(Desk.accent, lineWidth: hover ? 2 : 0))
            Text(person.name).font(.system(size: 12.8, weight: .semibold)).foregroundStyle(Desk.text2)
                .lineLimit(1).frame(width: 110)
            Text(person.line).lineLimit(1)
                .font(.system(size: 11.5, weight: .bold)).foregroundStyle(Desk.muted)
        }
        .frame(width: 110)
        .onHover { hover = $0 }
    }
}

// Discover (app.js): `.pickers` — Type · Catalog · Genre · Year selects with muted labels;
// results in rows of 15, first label "Catalog · Genre · Year", up to 400 items.
struct MacDiscover: View {
    @EnvironmentObject var session: Session
    @State private var type: String
    @State private var catalog = ""
    @State private var genre: String
    private let pushed: Bool      // opened from a genre on a title page: it needs its own Back
    init(type: String? = nil, genre: String = "") {
        _type = State(initialValue: type ?? "movie"); _genre = State(initialValue: genre)
        pushed = type != nil
    }
    @State private var year = 0
    @State private var metas: [Meta] = []
    @State private var loading = false
    @State private var shownFor = ""     // the pick the rows on screen answer
    @State private var nothing = false   // that pick came back with no titles
    @State private var again = 0         // "Try again"

    /// The account's own catalogs, once its list is in. Until then (and for an account without a
    /// service) the two open ones, so the page is never an empty box waiting on that list.
    private var viaAddon: Bool { session.canStream && session.catalogs.contains { $0.type == type && !$0.isLive && !$0.searchOnly } }
    private var catalogs: [AddonCatalog] {
        if viaAddon { return session.catalogs.filter { $0.type == type && !$0.isLive && !$0.searchOnly } }
        return [AddonCatalog(["type": type, "id": "top", "name": "Popular"]),
                AddonCatalog(["type": type, "id": "year", "name": "New"])].compactMap { $0 }
    }
    private var current: AddonCatalog? { catalogs.first { $0.cid == catalog } ?? catalogs.first }
    private var genres: [String] {
        let g = current?.genres ?? []
        return g.isEmpty ? (type == "series" ? TMDB.tvGenres : TMDB.movieGenres).map { $0.0 } : g
    }
    /// What is being asked for; the rows are loaded once per answer to this.
    private var pick: String { "\(type)|\(current?.cid ?? "")|\(genre)|\(year)|\(viaAddon)" }

    var body: some View {
        ScrollView {
            // not a lazy stack: its rows are few (27 at most) and each strip is lazy inside
            VStack(alignment: .leading, spacing: 0) {
                if pushed { DeskBack().padding(.bottom, 8) }
                HStack(spacing: 11.2) {
                    picker("Type", selection: $type, options: [("movie", "Movies"), ("series", "TV Series")])
                    picker("Catalog", selection: $catalog, options: catalogs.map { ($0.cid, $0.name) })
                    picker("Genre", selection: $genre, options: [("", "All genres")] + genres.map { ($0, $0) })
                    picker("Year", selection: $year, options: [(0, "All years")] + TMDB.years.map { ($0, String($0)) })
                    Spacer()
                }
                .padding(.top, 4.8).padding(.bottom, 9.6)
                if !metas.isEmpty {
                    DeskChunkedRows(label: resultLabel, metas: Array(metas.prefix(400)))
                        .opacity(loading ? 0.45 : 1)      // the last answer stays, dimmed, while the next one loads
                }
                if loading && metas.isEmpty { ProgressView().padding(24) }
                if nothing && !loading {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Nothing here.").font(.system(size: 16, weight: .bold)).foregroundStyle(Desk.fg)
                        Text("Nothing came back for this pick. Try another catalog, genre or year, or try again.")
                            .font(.system(size: 14.4)).foregroundStyle(Desk.muted)
                        Button("Try again") { again += 1 }.buttonStyle(DeskButton(kind: .ghost, small: true))
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Desk.bg)
        .navigationBarBackButtonHidden(pushed)
        .task(id: pick + "|\(again)") { await load() }
        .onChange(of: type) { _ in catalog = catalogs.first?.cid ?? ""; genre = "" }
    }

    private var resultLabel: String {
        [current?.name ?? "", genre.isEmpty ? nil : genre, year == 0 ? nil : String(year)].compactMap { $0 }.joined(separator: " · ")
    }

    /// `<label>` muted .85rem/700 + `<select>` (card bg, 1px #37315C, r10, .95rem/700).
    private func picker<T: Hashable>(_ label: String, selection: Binding<T>, options: [(T, String)]) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 13.6, weight: .bold)).foregroundStyle(Desk.muted)
            Menu {
                ForEach(options, id: \.0) { v, name in Button(name) { selection.wrappedValue = v } }
            } label: {
                Text(options.first { $0.0 == selection.wrappedValue }?.1 ?? options.first?.1 ?? "")
                    .font(.system(size: 15.2, weight: .bold)).foregroundStyle(.white)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 14.4).padding(.vertical, 9.6)
            .background(Desk.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Desk.border, lineWidth: 1))
        }
    }

    /// One answer per pick. Every loop here has an end of its own: the account's For You catalog answers the
    /// SAME list whatever `skip` asks for, so "keep asking until there are 120" never ended — the page spun
    /// for ever and nothing was shown (AJ Dec 31). Now a page that brings nothing new is the last one.
    private func load() async {
        let want = pick + "|\(again)"
        if want == shownFor, !metas.isEmpty { return }      // back from a title: the rows are already these
        guard let c = current else { metas = []; nothing = true; loading = false; return }
        let addon = viaAddon, type = self.type, genre = self.genre, year = self.year
        loading = true; nothing = false
        var out: [Meta] = []
        var seen = Set<String>()
        func add(_ batch: [Meta]) -> Int {
            var n = 0
            for m in batch where seen.insert(m.id).inserted { out.append(m); n += 1 }
            return n
        }
        if year > 0 {
            let kind = type == "series" ? "tv" : "movie"
            var q = TMDB.yearQuery(kind: kind, year: year, catalog: c.cid)
            if !genre.isEmpty, let gid = TMDB.genreId(genre, kind: kind) { q += "&with_genres=\(gid)" }
            for page in 1...4 {
                let batch = await TMDB.discover(kind: kind, q, page: page)
                if Task.isCancelled { return }
                if batch.isEmpty { break }
                _ = add(batch)
            }
        } else {
            var skip = 0, asked = 0
            while out.count < 120 && asked < 8 {
                asked += 1
                var extras: [String] = []
                if !genre.isEmpty { extras.append("genre=" + (genre.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? genre)) }
                if skip > 0 { extras.append("skip=\(skip)") }
                let extra = extras.joined(separator: "&")
                let batch = addon
                    ? await Catalog.fetch(session: session, type: type, cid: c.cid, extra: extra)
                    : await Catalog.guestRow(type, extra.isEmpty ? c.cid : c.cid + "/" + extra)
                if Task.isCancelled { return }       // a newer pick (or leaving the page) owns the screen now
                if batch.isEmpty || add(batch) == 0 { break }
                skip += batch.count
            }
        }
        if Task.isCancelled { return }
        metas = out
        shownFor = out.isEmpty ? "" : want
        nothing = out.isEmpty
        loading = false
    }
}

// Library (app.js): search input · chips All/Movies/Shows + "↕ <sort>" chip cycling Recent →
// New episodes → A–Z → Z–A → Watched → Unwatched · rows of 15, Movies first then Shows, +N badges.
struct MacLibrary: View {
    @EnvironmentObject var session: Session
    @State private var q = ""
    @State private var filter = "all"
    @State private var sort = 0
    @State private var newEps: [String: NewEpsInfo] = [:]
    private let sorts = ["Recent", "New episodes", "A–Z", "Z–A", "Watched", "Unwatched"]

    /// Each title once (the website's rule): one saved twice put two posters with the same name in a row.
    private var watchlist: [Meta] {
        var seen = Set<String>()
        return (session.pstate()["watchlist"] as? [[String: Any]] ?? []).compactMap { Meta($0, type: "movie") }
            .filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        ScrollView {
            // a plain stack, as on the iPhone: a lazy one left whole rows blank until scrolled into, and
            // mixed the Shows rows up with the Movies rows. The posters inside each row are still lazy.
            VStack(alignment: .leading, spacing: 0) {
                if !session.signedIn {
                    Text("Your library lives on your account — sign in to see it.").foregroundStyle(Desk.muted).padding(.top, 16)
                } else {
                    DeskField(placeholder: "Search your library…", text: $q).padding(.top, 6.4)
                    HStack(spacing: 0) {
                        ForEach([("all", "All"), ("movie", "Movies"), ("series", "Shows")], id: \.0) { k, label in
                            DeskChip(text: label, on: filter == k) { filter = k }.padding(.trailing, 8)
                        }
                        DeskChip(text: "↕ " + sorts[sort], white: true) { sort = (sort + 1) % sorts.count }
                    }
                    .padding(.top, 11.2).padding(.bottom, 3.2)
                    // a label only over a row that has something in it
                    let movies = filter == "series" ? [] : visible("movie")
                    let shows = filter == "movie" ? [] : visible("series")
                    if !movies.isEmpty { DeskChunkedRows(label: "Movies", metas: movies, newEps: newEps) }
                    if !shows.isEmpty { DeskChunkedRows(label: "Shows", metas: shows, newEps: newEps) }
                    if movies.isEmpty && shows.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "books.vertical").font(.system(size: 40)).foregroundStyle(Desk.muted)
                                .padding(.bottom, 6)
                            Text(watchlist.isEmpty ? "Your library is empty" : "Nothing here")
                                .font(.system(size: 17.6, weight: .heavy)).foregroundStyle(Desk.fg)
                            Text(watchlist.isEmpty ? "Open a movie or show and click “My List” to keep it here."
                                                   : "No title in your library fits this search or filter.")
                                .font(.system(size: 14.4)).foregroundStyle(Desk.muted)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 110)
                    }
                }
            }
            .padding(.top, Desk.pageTop).padding(.horizontal, Desk.pageSide).padding(.bottom, Desk.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Desk.bg)
        .task(id: watchlist.map(\.id).joined()) {
            newEps = await session.libraryNewEps(watchlist)
        }
    }

    private func visible(_ type: String) -> [Meta] {
        // Shows = series; everything else is a movie (the website's split), so no title falls between the two
        var list = watchlist.filter { ($0.type == "series") == (type == "series") }
        // "Hide watched titles" (Android Store.hideWatched) — the Watched sort still shows them.
        if session.pref("hideWatched", false) && sort != 4 { list = list.filter { !session.hiddenAsWatched($0) } }
        let text = q.trimmingCharacters(in: .whitespaces).lowercased()
        if !text.isEmpty { list = list.filter { $0.name.lowercased().contains(text) } }
        let added = session.pstate()["addedTs"] as? [String: Any] ?? [:]
        switch sort {
        case 1: list = list.filter { (newEps[$0.id]?.count ?? 0) > 0 }.sorted { (newEps[$0.id]?.count ?? 0) > (newEps[$1.id]?.count ?? 0) }
        case 2: list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case 3: list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending }
        case 4: list = list.filter { session.isWatched($0.id) }
        case 5: list = list.filter { !session.eyeOn($0.id) }
        default: list.sort { StateMerge.stamp(added["wl:" + $0.id]) > StateMerge.stamp(added["wl:" + $1.id]) }
        }
        return list
    }
}
#endif
