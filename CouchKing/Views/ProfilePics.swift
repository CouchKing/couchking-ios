import SwiftUI
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if os(iOS)
import PhotosUI
#endif

// Profile pictures (Android 2.0.378–2.0.382 / web parity). A profile's `pic` is either an https
// image URL (an actor's face, a show or movie poster, a character portrait) or a small
// `data:image/jpeg;base64,…` photo from the person's own library. It rides inside the synced
// profile, so every device draws the same face.

/// Draws a `pic` value filling its frame. Nothing is drawn when it can't be read, so whatever
/// sits underneath (the letter on its colour) stays visible. A picture with see-through areas
/// (a character cut-out) gets a soft top-to-bottom gradient in its own main colour behind it, so
/// nobody has to know which pictures are transparent or pick a colour for them.
struct ProfilePic: View {
    let src: String
    @State private var got: (String, PicLoaded)?
    var body: some View {
        let p = got?.0 == src ? got?.1 : PicStore.cached(src)
        Color.clear
            .overlay {
                if let p {
                    ZStack {
                        if let top = p.top, let bot = p.bot {
                            LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom)
                        }
                        Image(decorative: p.image, scale: 1).resizable().scaledToFill()
                    }
                }
            }
            .task(id: src) {
                if let p = await PicStore.load(src) { got = (src, p) }
            }
    }
}

/// A decoded picture and, when it has see-through areas, the two ends of its backdrop gradient.
struct PicLoaded: @unchecked Sendable {
    let image: CGImage
    let top: Color?, bot: Color?
}

/// Loads, shrinks and keeps profile pictures (memory only; URLSession's own cache holds the bytes).
enum PicStore {
    private final class Box { let v: PicLoaded; init(_ v: PicLoaded) { self.v = v } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>(); c.countLimit = 400; return c
    }()

    static func cached(_ src: String) -> PicLoaded? { cache.object(forKey: src as NSString)?.v }

    static func load(_ src: String) async -> PicLoaded? {
        if let c = cached(src) { return c }
        var data: Data?
        if src.hasPrefix("data:") {
            if let comma = src.firstIndex(of: ",") {
                data = Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters)
            }
        // fan-wiki pictures: ask for the TOP crop, not the "smart" one, so heads stay inside the
        // circle. Only the address that is fetched changes — the stored `pic` is left as it is.
        } else if let u = URL(string: src.replacingOccurrences(of: "/smart/width/", with: "/top-crop/width/")) {
            // NO Referer header — fan-wiki image hosts (static.wikia.nocookie.net) answer 404 to
            // any request that carries one. URLSession never adds a Referer by itself and none
            // is set here; keep it that way. The agent names the app: Wikimedia refuses blank
            // or stock agents.
            var req = URLRequest(url: u)
            req.timeoutInterval = 20
            req.setValue("CouchKing/2.0 (iOS)", forHTTPHeaderField: "User-Agent")
            if let r = try? await URLSession.shared.data(for: req),
               ((r.1 as? HTTPURLResponse)?.statusCode ?? 200) == 200 { data = r.0 }
        }
        guard let data, let p = decode(data) else { return nil }
        cache.setObject(Box(p), forKey: src as NSString)
        return p
    }

    /// Decode at avatar size (≤ 360 px, upright) and work out the backdrop.
    private static func decode(_ data: Data) -> PicLoaded? {
        guard let srcRef = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 360]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(srcRef, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(srcRef, 0, nil) else { return nil }
        let t = tint(cg)
        return PicLoaded(image: cg, top: t?.0, bot: t?.1)
    }

    /// SEE-THROUGH pictures (Android picTint): shrink to 16×16; when at least ~5% of it is clear,
    /// average the solid pixels, keep that hue (grey / white art → the app's purple), hold the
    /// saturation between 0.35 and 0.6, and return a lighter top (0.62) and a darker bottom (0.26).
    /// Opaque pictures cover any backdrop, so they get none.
    static func tint(_ cg: CGImage) -> (Color, Color)? {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        guard let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        guard let raw = ctx.data else { return nil }
        let px = raw.bindMemory(to: UInt8.self, capacity: 16 * 16 * 4)
        var clear = 0, n = 0
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<256 {
            let a = Double(px[i * 4 + 3])
            if a < 40 { clear += 1 }
            else if a > 200 {   // stored premultiplied — divide the alpha back out
                n += 1
                r += Double(px[i * 4]) * 255 / a; g += Double(px[i * 4 + 1]) * 255 / a; b += Double(px[i * 4 + 2]) * 255 / a
            }
        }
        guard clear >= 13, n > 0 else { return nil }   // under ~5% transparent = a normal photo
        let rf = min(1, r / Double(n) / 255), gf = min(1, g / Double(n) / 255), bf = min(1, b / Double(n) / 255)
        let mx = max(rf, gf, bf), mn = min(rf, gf, bf), d = mx - mn
        var h = 0.0   // degrees
        if d > 0 {
            if mx == rf { h = 60 * ((gf - bf) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == gf { h = 60 * ((bf - rf) / d + 2) }
            else { h = 60 * ((rf - gf) / d + 4) }
            if h < 0 { h += 360 }
        }
        var sat = mx == 0 ? 0 : d / mx
        if sat < 0.12 { h = 255; sat = 0.35 }   // grey / white art → the app's purple
        sat = min(0.6, max(0.35, sat))
        return (Color(hue: h / 360, saturation: sat, brightness: 0.62),
                Color(hue: h / 360, saturation: sat, brightness: 0.26))
    }
}

/// One pickable picture: `n` = whose face / which title, `u` = the image URL.
struct ArtPick: Identifiable, Hashable {
    let n: String, u: String
    var id: String { u }
}
struct ArtRow: Identifiable {
    let title: String
    var items: [ArtPick]
    var id: String { title }
}

#if os(iOS)
/// "Choose picture": your own photo, a search (characters, shows, movies, people) and rows of
/// faces and posters to pick from — the same sources as the website's chooser.
struct ProfilePicChooser: View {
    @Binding var pic: String
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var query = ""
    @State private var chars: [ArtPick] = []
    @State private var found: [ArtPick] = []
    @State private var searched = ""
    @State private var searching = false
    @State private var photoError = ""
    @State private var rows: [ArtRow] = ProfileArt.shelf.map { ArtRow(title: $0.0, items: []) }
    @State private var charRows: [ArtRow] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Use a photo from this iPhone", systemImage: "photo")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                if !photoError.isEmpty { Text(photoError).font(.footnote).foregroundStyle(.red) }
                HStack(spacing: 8) {
                    TextField("Search a character, show, movie or person", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(Theme.card2, in: RoundedRectangle(cornerRadius: 10))
                    if searching { ProgressView() }
                }
                Text("Want a different picture? Search a name — like Jack Sparrow or Goku — to see more pictures of them.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !searched.isEmpty && !searching && chars.isEmpty && found.isEmpty {
                    Text("Nothing found for \u{201C}\(searched)\u{201D}").font(.footnote).foregroundStyle(.secondary)
                }
                strip("Characters", chars)
                strip("Shows, movies & people", found)
                ForEach(charRows) { r in strip(r.title, r.items) }
                ForEach(rows) { r in strip(r.title, r.items) }
            }
            .padding(16)
        }
        .background(Theme.bg)
        .navigationTitle("Choose picture")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photo) { item in
            guard let item else { return }
            Task { await usePhoto(item) }
        }
        .task { await loadChars() }
        .task { await loadRows() }
    }

    @ViewBuilder
    private func strip(_ title: String, _ items: [ArtPick]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 15, weight: .bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(items) { it in
                            Button { pic = it.u; dismiss() } label: {
                                ProfilePic(src: it.u)
                                    .frame(width: 68, height: 68).background(Theme.card2).clipShape(Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: it.u == pic ? 2.5 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(it.n)
                        }
                    }
                }
            }
        }
    }

    /// Centre-cropped square, 160 px, JPEG — a few KB, small enough to live in the profile.
    private func usePhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else {
            photoError = "Couldn't read that photo — try another one"; return
        }
        let side = min(img.size.width, img.size.height)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let out = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 160), format: fmt).image { _ in
            let k = 160 / side
            img.draw(in: CGRect(x: (160 - img.size.width * k) / 2, y: (160 - img.size.height * k) / 2,
                                width: img.size.width * k, height: img.size.height * k))
        }
        guard let jpg = out.jpegData(compressionQuality: 0.74) else {
            photoError = "Couldn't read that photo — try another one"; return
        }
        pic = "data:image/jpeg;base64," + jpg.base64EncodedString()
        dismiss()
    }

    private func loadChars() async { charRows = await ProfileArt.charRows() }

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
            async let a = ProfileArt.characters(q)
            async let b = ProfileArt.art("search/multi?include_adult=false&query=" + TMDB.enc(q))
            let (ca, fb) = await (a, b)
            chars = ca; found = fb; searched = q; searching = false
        }
    }

}
#endif

/// Where the pictures to choose from come from — shared by the iPhone chooser and the Apple TV /
/// Mac one (ProfilePicsTVMac.swift).
enum ProfileArt {
    /// CHARACTERS FIRST: server-built portrait rows (/tvapp/picrows.json) lead, in this order;
    /// the poster and actor rows follow.
    static let charTitles = ["Movie characters", "Superheroes", "TV characters", "Cartoons",
                             "Animated movie characters", "Anime characters", "Game characters"]

    /// Row title → TMDB path (the website's list, in its order).
    static let shelf: [(String, String)] = [
        ("Popular faces", "person/popular"),
        ("Shows", "trending/tv/week"),
        ("Movies", "trending/movie/week"),
        ("Anime", "discover/tv?with_genres=16&with_original_language=ja&sort_by=vote_count.desc"),
        ("Anime movies", "discover/movie?with_genres=16&with_original_language=ja&sort_by=vote_count.desc"),
        ("Superhero movies", "discover/movie?with_keywords=9715&sort_by=popularity.desc"),
        ("Cartoon shows", "discover/tv?with_genres=16&with_original_language=en&sort_by=popularity.desc"),
        ("Kids & family", "discover/tv?with_genres=10762&sort_by=popularity.desc&with_original_language=en"),
        ("Animated movies", "discover/movie?with_genres=16&sort_by=popularity.desc&with_original_language=en&certification_country=US&certification.lte=PG"),
        ("Comedy", "discover/tv?with_genres=35&with_original_language=en&sort_by=vote_count.desc"),
        ("Sci-fi & fantasy", "discover/tv?with_genres=10765&with_original_language=en&sort_by=vote_count.desc"),
        ("Action", "discover/movie?with_genres=28&sort_by=vote_count.desc"),
        ("Horror", "discover/movie?with_genres=27&sort_by=vote_count.desc&with_original_language=en"),
        ("Classics", "discover/movie?primary_release_date.lte=1999-12-31&sort_by=vote_count.desc"),
        ("Reality", "discover/tv?with_genres=10764&with_original_language=en&sort_by=popularity.desc")]

    /// The character rows, in `charTitles` order; a row the server didn't send is left out.
    static func charRows() async -> [ArtRow] {
        guard let j = try? await API.json("/tvapp/picrows.json"),
              let rs = j["rows"] as? [[String: Any]] else { return [] }
        var got: [String: [ArtPick]] = [:]
        for r in rs {
            guard let title = r["title"] as? String else { continue }
            var seen = Set<String>(), out: [ArtPick] = []
            for x in r["items"] as? [[String: Any]] ?? [] {
                guard let u = x["img"] as? String, u.hasPrefix("http"), seen.insert(u).inserted else { continue }
                out.append(ArtPick(n: x["n"] as? String ?? "", u: u))
            }
            got[title] = out
        }
        return charTitles.compactMap { t in
            guard let items = got[t], !items.isEmpty else { return nil }
            return ArtRow(title: t, items: items)
        }
    }

    /// Search by name: characters (fan-wiki portraits) and shows / movies / people together.
    static func search(_ q: String) async -> ([ArtPick], [ArtPick]) {
        async let a = characters(q)
        async let b = art("search/multi?include_adult=false&query=" + TMDB.enc(q))
        return await (a, b)
    }

    /// TMDB faces / posters for a path ("person/popular", "discover/tv?…").
    static func art(_ path: String) async -> [ArtPick] {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        let q = (parts.count > 1 ? parts[1] + "&" : "") + "language=en-US"
        guard let d = await TMDB.get("/" + parts[0], q) else { return [] }
        var seen = Set<String>(), out: [ArtPick] = []
        for r in TMDB.results(d) {
            if r["adult"] as? Bool == true { continue }
            guard let p = (r["profile_path"] as? String) ?? (r["poster_path"] as? String), !p.isEmpty else { continue }
            let u = "https://image.tmdb.org/t/p/w185" + p
            if seen.insert(u).inserted {
                out.append(ArtPick(n: (r["name"] as? String) ?? (r["title"] as? String) ?? "", u: u))
            }
            if out.count >= 40 { break }
        }
        return out
    }

    /// Characters by name ("Jack Sparrow", "Goku"): fan-wiki portraits through our server, then
    /// Wikipedia page pictures when that has too few.
    static func characters(_ q: String) async -> [ArtPick] {
        if let j = try? await API.json("/tvapp/charart?q=" + TMDB.enc(q)),
           let items = j["items"] as? [[String: Any]], items.count >= 4 {
            var seen = Set<String>(), out: [ArtPick] = []
            for x in items {
                guard let u = x["img"] as? String, !u.isEmpty, seen.insert(u).inserted else { continue }
                out.append(ArtPick(n: x["n"] as? String ?? "", u: u))
            }
            if !out.isEmpty { return out }
        }
        let raw = "https://en.wikipedia.org/w/api.php?action=query&generator=search&gsrlimit=12&prop=pageimages&piprop=thumbnail&pithumbsize=300&pilicense=any&format=json&gsrsearch=" + TMDB.enc(q)
        guard let url = URL(string: raw),
              let res = try? await URLSession.shared.data(from: url),
              let j = (try? JSONSerialization.jsonObject(with: res.0)) as? [String: Any],
              let pages = (j["query"] as? [String: Any])?["pages"] as? [String: Any] else { return [] }
        let sorted = pages.values.compactMap { $0 as? [String: Any] }
            .sorted { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }
        var seen = Set<String>(), out: [ArtPick] = []
        for p in sorted {
            guard let title = p["title"] as? String, !title.hasPrefix("List of"),
                  let src = (p["thumbnail"] as? [String: Any])?["source"] as? String,
                  !src.lowercased().contains(".svg.png") else { continue }
            let u = String(src.split(separator: "?").first ?? Substring(src))
            if seen.insert(u).inserted {
                out.append(ArtPick(n: String(title.split(separator: "(").first ?? Substring(title)).trimmingCharacters(in: .whitespaces), u: u))
            }
        }
        return out
    }
}
