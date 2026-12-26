import SwiftUI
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
/// sits underneath (the letter on its colour) stays visible.
struct ProfilePic: View {
    let src: String
    var body: some View {
        if src.hasPrefix("data:") {
            if let img = ProfilePic.decode(src) { img.resizable().scaledToFill() }
        } else if let u = URL(string: src) {
            AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
        }
    }
    static func decode(_ s: String) -> Image? {
        guard let comma = s.firstIndex(of: ","),
              let d = Data(base64Encoded: String(s[s.index(after: comma)...]), options: .ignoreUnknownCharacters)
        else { return nil }
        #if canImport(UIKit)
        guard let ui = UIImage(data: d) else { return nil }
        return Image(uiImage: ui)
        #elseif canImport(AppKit)
        guard let ns = NSImage(data: d) else { return nil }
        return Image(nsImage: ns)
        #else
        return nil
        #endif
    }
}

#if os(iOS)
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
    @State private var rows: [ArtRow] = ProfilePicChooser.shelf.map { ArtRow(title: $0.0, items: []) }

    /// Row title → TMDB path (the website's list, in its order).
    static let shelf: [(String, String)] = [
        ("Popular faces", "person/popular"),
        ("Shows", "trending/tv/week"),
        ("Movies", "trending/movie/week"),
        ("Anime", "discover/tv?with_genres=16&with_original_language=ja&sort_by=vote_count.desc"),
        ("Anime movies", "discover/movie?with_genres=16&with_original_language=ja&sort_by=vote_count.desc"),
        ("Superheroes", "discover/movie?with_keywords=9715&sort_by=popularity.desc"),
        ("Cartoons", "discover/tv?with_genres=16&with_original_language=en&sort_by=popularity.desc"),
        ("Kids & family", "discover/tv?with_genres=10762&sort_by=popularity.desc&with_original_language=en"),
        ("Animated movies", "discover/movie?with_genres=16&sort_by=popularity.desc&with_original_language=en&certification_country=US&certification.lte=PG"),
        ("Comedy", "discover/tv?with_genres=35&with_original_language=en&sort_by=vote_count.desc"),
        ("Sci-fi & fantasy", "discover/tv?with_genres=10765&with_original_language=en&sort_by=vote_count.desc"),
        ("Action", "discover/movie?with_genres=28&sort_by=vote_count.desc"),
        ("Horror", "discover/movie?with_genres=27&sort_by=vote_count.desc&with_original_language=en"),
        ("Classics", "discover/movie?primary_release_date.lte=1999-12-31&sort_by=vote_count.desc"),
        ("Reality", "discover/tv?with_genres=10764&with_original_language=en&sort_by=popularity.desc")]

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
                if !searched.isEmpty && !searching && chars.isEmpty && found.isEmpty {
                    Text("Nothing found for \u{201C}\(searched)\u{201D}").font(.footnote).foregroundStyle(.secondary)
                }
                strip("Characters", chars)
                strip("Shows, movies & people", found)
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
                                AsyncImage(url: URL(string: it.u)) { img in img.resizable().scaledToFill() }
                                    placeholder: { Theme.card2 }
                                    .frame(width: 68, height: 68).clipShape(Circle())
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

    private func loadRows() async {
        await withTaskGroup(of: (Int, [ArtPick]).self) { g in
            for (i, row) in ProfilePicChooser.shelf.enumerated() {
                g.addTask { (i, await ProfilePicChooser.art(row.1)) }
            }
            for await (i, items) in g where i < rows.count { rows[i].items = items }
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2, !searching else { return }
        searching = true
        Task {
            async let a = ProfilePicChooser.characters(q)
            async let b = ProfilePicChooser.art("search/multi?include_adult=false&query=" + TMDB.enc(q))
            let (ca, fb) = await (a, b)
            chars = ca; found = fb; searched = q; searching = false
        }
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
#endif
