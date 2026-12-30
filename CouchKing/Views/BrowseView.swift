import SwiftUI

// Discover (Android buildDiscover): Movies / Shows / Anime, a catalog dropdown (Discovery
// MOVIE_CATS / TV_CATS — Popular · Trending · For You · New · Top Rated · New in Theaters …
// providers), a genre dropdown (accurate TMDB ids), a year dropdown (TMDB discover reroute),
// and the results as ROWS of 15 — "rows, like everywhere else (AJ: grids are stupid)" — so
// nothing ever overflows a phone width. More rows load as you reach the last one.
struct DiscoverCat: Hashable {
    let label: String
    var cine: String = ""          // Cinemeta catalog id
    var tmdb: String? = nil        // TMDB path + params
    var forYou = false
}

enum DiscoverCats {
    private static func prov(_ kind: String, _ ids: String) -> String {
        "discover/\(kind)?with_watch_providers=\(ids)&watch_region=US&sort_by=popularity.desc"
    }
    static let movie: [DiscoverCat] = [
        DiscoverCat(label: "Popular", cine: "top"),
        DiscoverCat(label: "Trending", tmdb: "trending/movie/week"),
        DiscoverCat(label: "For You", forYou: true),
        DiscoverCat(label: "New", cine: "year"),
        DiscoverCat(label: "Top Rated", cine: "imdbRating"),
        DiscoverCat(label: "New in Theaters", tmdb: ShelfCatalog.nowPlaying()),
        DiscoverCat(label: "🍅 Certified Fresh", tmdb: "discover/movie?vote_average.gte=7.4&vote_count.gte=300&sort_by=popularity.desc"),
        DiscoverCat(label: "Netflix", tmdb: prov("movie", "8")),
        DiscoverCat(label: "Hulu", tmdb: prov("movie", "15")),
        DiscoverCat(label: "Max", tmdb: prov("movie", "1899")),
        DiscoverCat(label: "Prime Video", tmdb: prov("movie", "9")),
        DiscoverCat(label: "Apple TV+", tmdb: prov("movie", "350")),
        DiscoverCat(label: "Disney+", tmdb: prov("movie", "337")),
        DiscoverCat(label: "Paramount+", tmdb: prov("movie", "2303|2616|531")),
        DiscoverCat(label: "Peacock", tmdb: prov("movie", "386")),
        DiscoverCat(label: "Acorn TV", tmdb: prov("movie", "87")),
        DiscoverCat(label: "BritBox", tmdb: prov("movie", "151")),
    ]
    static let tv: [DiscoverCat] = [
        DiscoverCat(label: "Popular", cine: "top"),
        DiscoverCat(label: "Trending", tmdb: "trending/tv/week"),
        DiscoverCat(label: "For You", forYou: true),
        DiscoverCat(label: "New", cine: "year"),
        DiscoverCat(label: "Top Rated", cine: "imdbRating"),
        DiscoverCat(label: "New Shows", tmdb: "discover/tv?sort_by=first_air_date.desc&vote_count.gte=25"),
        DiscoverCat(label: "Anime", tmdb: "discover/tv?with_genres=16&with_origin_country=JP&sort_by=popularity.desc"),
        DiscoverCat(label: "Netflix", tmdb: prov("tv", "8")),
        DiscoverCat(label: "Hulu", tmdb: prov("tv", "15")),
        DiscoverCat(label: "Max", tmdb: prov("tv", "1899")),
        DiscoverCat(label: "Prime Video", tmdb: prov("tv", "9")),
        DiscoverCat(label: "Apple TV+", tmdb: prov("tv", "350")),
        DiscoverCat(label: "Disney+", tmdb: prov("tv", "337")),
        DiscoverCat(label: "Paramount+", tmdb: prov("tv", "2303|2616|531")),
        DiscoverCat(label: "Peacock", tmdb: prov("tv", "386")),
        DiscoverCat(label: "Acorn TV", tmdb: prov("tv", "87")),
        DiscoverCat(label: "BritBox", tmdb: prov("tv", "151")),
    ]
    static let movieGenres = ["Action", "Adventure", "Animation", "Comedy", "Crime", "Documentary",
                              "Drama", "Family", "Fantasy", "History", "Horror", "Music", "Mystery", "Romance",
                              "Sci-Fi", "Thriller", "War", "Western"]
    static let tvGenres = ["Action & Adventure", "Animation", "Comedy", "Crime", "Documentary",
                           "Drama", "Family", "Kids", "Mystery", "Reality", "Sci-Fi & Fantasy", "Soap", "Talk",
                           "War & Politics", "Western"]
}

struct BrowseView: View {
    @EnvironmentObject var session: Session
    var initialType: String = "movie"
    var initialGenre: String = ""
    @State private var type = "movie"                    // movie | series | anime
    @State private var catIdx = 0
    @State private var genre = ""
    @State private var year = 0                          // 0 = All years (TMDB discover reroute)
    @State private var anime: [(String, [Meta])] = []
    @State private var stacked: [(String, [Meta])] = []   // movie/series as Home-style rows (AJ Oct 27)
    @State private var metas: [Meta] = []
    @State private var page = 0
    @State private var loading = false
    @State private var done = false
    @State private var booted = false
    @State private var gen = 0

    private var cats: [DiscoverCat] { type == "series" ? DiscoverCats.tv : DiscoverCats.movie }
    private var cat: DiscoverCat { cats[min(catIdx, cats.count - 1)] }
    private var genres: [String] { type == "series" ? DiscoverCats.tvGenres : DiscoverCats.movieGenres }

    var body: some View {
        VStack(spacing: 10) {
            Picker("", selection: $type) {
                Text("Movies").tag("movie"); Text("Shows").tag("series"); Text("Anime").tag("anime")
            }
            .pickerStyle(.segmented)
            // iPad: a compact control at the left, not three segments stretched across the screen
            .frame(maxWidth: Platform.isPad ? 440 : .infinity)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Platform.gutter)
            .onChange(of: type) { _ in
                if type == "anime" { loadAnime(); return }
                genre = ""
                loadStacked()
            }
            // GENRE + YEAR (AJ Dec 23 "on discover there are none of the options to sort"):
            // the Oct 27 stacked layout dropped these menus; they now filter every row.
            #if !os(tvOS)
            if type != "anime" {
                HStack(spacing: 8) {
                    Menu {
                        Button("All genres") { genre = ""; loadStacked() }
                        ForEach(genres, id: \.self) { g in Button(g) { genre = g; loadStacked() } }
                    } label: { dropdown(genre.isEmpty ? "All genres" : genre) }
                    Menu {
                        Button("All years") { year = 0; loadStacked() }
                        ForEach(Array(stride(from: Calendar.current.component(.year, from: Date()), through: 1950, by: -1)), id: \.self) { y in
                            Button(String(y)) { year = y; loadStacked() }
                        }
                    } label: { dropdown(year == 0 ? "All years" : String(year)) }
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, Platform.gutter)
            }
            #endif
            if type == "anime" {
                // Anime = TMDB Animation ∩ Japanese origin (Android "Anime" tab rows)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if let first = anime.first?.1, !first.isEmpty { HeroPager(metas: Array(first.prefix(6))) }
                        ForEach(anime, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                        if anime.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    }
                    .padding(.bottom, 28)
                }
            } else {
                // STACKED Discover (AJ Oct 27 "discover rows & catalogs should be long, like
                // home … longer rows and columns"): one row PER category — same model as the
                // Anime tab above — instead of a single dropdown-picked catalog.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if let first = stacked.first?.1, !first.isEmpty { HeroPager(metas: Array(first.prefix(6))) }
                        ForEach(stacked, id: \.0) { row in PosterRow(title: row.0, metas: row.1) }
                        if stacked.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    }
                    .padding(.bottom, 28)
                }
            }
        }
        .background(Theme.bg)
        .task {
            if !booted {
                booted = true
                type = initialType; genre = initialGenre
                if type == "anime" { loadAnime() }
            }
            if stacked.isEmpty && type != "anime" { loadStacked() }
        }
    }

    private func dropdown(_ label: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.panel, in: Capsule())
    }

    private func reload() {
        page = 0; done = false; metas = []; gen += 1; loading = false
        loadMore()
    }

    /// Build movie/series Discover as stacked Home-style rows — one per catalog (AJ Oct 27).
    private func loadStacked() {
        gen += 1
        let myType = type, myCats = cats, myGen = gen, g = genre, y = year
        stacked = []
        Task {
            let kind = myType == "series" ? "tv" : "movie"
            let gid: Int? = g.isEmpty ? nil : TMDB.genreId(g, kind: kind)
            let filtered = gid != nil || y > 0
            // genre/year suffix for a TMDB discover path
            func filt(_ base: String) -> String {
                var p = base
                if let gid { p += (p.contains("?") ? "&" : "?") + "with_genres=\(gid)" }
                if y > 0 { p += (p.contains("?") ? "&" : "?") + (kind == "tv" ? "first_air_date_year=\(y)" : "primary_release_year=\(y)") }
                return p
            }
            var out: [(String, [Meta])] = []
            if filtered {
                let top = await TMDB.rowPage(kind: kind, filt("discover/\(kind)?sort_by=popularity.desc&vote_count.gte=40"), page: 1)
                guard myGen == gen, type == myType else { return }
                let label = (g.isEmpty ? "Popular" : g) + (y > 0 ? " · \(y)" : "")
                if !top.isEmpty { out.append((label, top)); stacked = out }
            }
            for c in myCats where !c.forYou {   // For You lives on Home, not the browse grid
                let items: [Meta]
                if let path = c.tmdb {
                    // TMDB's trending/ ignores filters; only discover rows can honor them
                    if filtered && !path.hasPrefix("discover/") { continue }
                    items = await TMDB.rowPage(kind: kind, filtered ? filt(path) : path, page: 1)
                } else {
                    if y > 0 { continue }   // Cinemeta catalogs can't year-filter
                    items = await Catalog.cinemetaPage(type: myType, id: c.cine.isEmpty ? "top" : c.cine,
                                                       genre: g.isEmpty ? nil : g, page: 0)
                }
                guard myGen == gen, type == myType else { return }
                if !items.isEmpty { out.append((c.label, items)); stacked = out }
            }
            // nothing matched: stop the spinner with an honest empty row instead of loading forever
            if out.isEmpty, myGen == gen { stacked = [("Nothing found for this filter", [])] }
        }
    }

    private func loadAnime() {
        guard anime.isEmpty else { return }
        Task {
            // Android animeDefs: Trending · Top Rated · Anime Movies · New Anime
            let defs: [(String, String, String)] = [
                ("Trending Anime", "tv", "with_genres=16&with_origin_country=JP&sort_by=popularity.desc"),
                ("Top Rated Anime", "tv", "with_genres=16&with_origin_country=JP&sort_by=vote_average.desc&vote_count.gte=500"),
                ("Anime Movies", "movie", "with_genres=16&with_origin_country=JP&sort_by=popularity.desc"),
                ("New Anime", "tv", "with_genres=16&with_origin_country=JP&sort_by=first_air_date.desc&vote_count.gte=25")]
            var out: [(String, [Meta])] = []
            for (label, kind, q) in defs {
                let items = await TMDB.row(kind: kind, "discover/\(kind)?" + q, pages: 1)
                if !items.isEmpty { out.append((label, items)); anime = out }
            }
        }
    }

    private func loadMore() {
        guard !loading, !done, type != "anime" else { return }
        loading = true
        let t = type, c = cat, pg = page, g = genre, y = year, myGen = gen
        Task {
            var batch: [Meta] = []
            let kind = t == "series" ? "tv" : "movie"
            if c.forYou {
                // For You never pages: the addon algo / rec graph / trending row (Android)
                if pg == 0 {
                    let (m, s) = await Catalog.forYouRows(session: session)
                    batch = t == "series" ? s : m
                }
            } else if y > 0 {
                // year reroutes through TMDB discover (Cinemeta can't year-filter, §1d)
                var q = "sort_by=popularity.desc&vote_count.gte=40&"
                q += kind == "tv" ? "first_air_date_year=\(y)" : "primary_release_year=\(y)"
                if !g.isEmpty, let gid = TMDB.genreId(g, kind: kind) { q += "&with_genres=\(gid)" }
                batch = await TMDB.discover(kind: kind, q, page: pg + 1)
            } else if var path = c.tmdb {
                if !g.isEmpty, let gid = TMDB.genreId(g, kind: kind) {
                    // TMDB's trending/ ignores with_genres — a genre-filtered trending row goes
                    // through discover, which honors it (Android tmdbRow)
                    if path.hasPrefix("trending/") { path = "discover/\(kind)?sort_by=popularity.desc&vote_count.gte=40&with_genres=\(gid)" }
                    else { path += (path.contains("?") ? "&" : "?") + "with_genres=\(gid)" }
                }
                batch = await TMDB.rowPage(kind: kind, path, page: pg + 1)
            } else {
                batch = await Catalog.cinemetaPage(type: t, id: c.cine.isEmpty ? "top" : c.cine,
                                                   genre: g.isEmpty ? nil : g, page: pg)
            }
            guard myGen == gen else { return }
            let fresh = batch.filter { b in !metas.contains { $0.id == b.id } }
            metas += fresh
            page += 1
            if batch.isEmpty || c.forYou { done = true }
            loading = false
        }
    }
}

/// The Discover tab (Android navTabs: Search · Home · Discover · …).
struct DiscoverTab: View {
    var body: some View {
        NavigationStack {
            BrowseView()
                .navigationTitle("Discover")
                .ckInlineTitle()
                .navigationDestination(for: Meta.self) { DetailView(meta: $0) }
        }
    }
}
