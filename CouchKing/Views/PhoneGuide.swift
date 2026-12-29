#if os(iOS)
import SwiftUI
import UIKit

/// The guide inside the live player on iPhone and iPad (Android showPhoneGuide, AJ Dec 28 "hard because
/// it's sideways and cramped"): the phone turns upright, the picture runs across the top and big channel
/// rows sit under it. A wide screen gets the picture and the list side by side.
struct PhoneGuide: View {
    @EnvironmentObject var session: Session
    let guide: LiveGuide
    let now: Int
    let playing: String          // channel id without "cklive:"
    let playingName: String
    let tuning: Bool
    let broken: Bool
    let flash: String
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel) -> Void
    let onClose: () -> Void
    @State private var rows: [PhoneGuideRow] = []
    @State private var games: [PhoneGuideRow] = []
    @State private var built = 0

    private static var insets: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
    }
    /// Where the live picture goes; the player lays its one video surface out here.
    static func picture(_ size: CGSize) -> CGRect {
        if size.height > size.width {
            return CGRect(x: 0, y: insets.top, width: size.width, height: size.width * 9 / 16)
        }
        let w = size.width * 0.52
        return CGRect(x: 0, y: 0, width: w, height: w * 9 / 16)
    }

    private var channel: LiveChannel? {
        guide.channels.first { $0.id == playing } ?? guide.favChannels.first { $0.id == playing }
    }

    var body: some View {
        GeometryReader { geo in
            let pic = Self.picture(geo.size)
            let tall = geo.size.height > geo.size.width
            ZStack(alignment: .topLeading) {
                // everything but the picture
                if tall {
                    Color.black.frame(width: geo.size.width, height: pic.minY)
                } else {
                    Color.black.frame(width: pic.width, height: max(0, geo.size.height - pic.maxY))
                        .offset(y: pic.maxY)
                }
                pictureCover
                    .frame(width: pic.width, height: pic.height)
                    .offset(x: pic.minX, y: pic.minY)
                VStack(spacing: 0) {
                    header
                    if rows.isEmpty {
                        ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        PhoneGuideList(rows: rows, built: built, playing: playing, now: now, favs: Set(guide.favs),
                                       onTune: onTune, onFav: onFav)
                            .equatable()
                    }
                }
                .padding(.top, tall ? 0 : 8)
                .padding(.trailing, tall ? 0 : Self.insets.right)
                .frame(width: tall ? geo.size.width : geo.size.width - pic.width,
                       height: tall ? max(0, geo.size.height - pic.maxY) : geo.size.height)
                .background(Theme.bg)
                .offset(x: tall ? 0 : pic.maxX, y: tall ? pic.maxY : 0)
            }
        }
        .ignoresSafeArea()
        .onAppear { rebuild() }
        .onChange(of: guide.at) { _ in rebuild() }
        .onChange(of: guide.channels.count) { _ in rebuild() }
        .onChange(of: guide.favs) { _ in rebuild() }
        .task { await gamesLoop() }
    }

    /// Tap the picture = full screen; the wait or a bad channel is said right on it.
    private var pictureCover: some View {
        ZStack {
            if broken || tuning { Color.black }
            if broken {
                Text("This channel isn't working right now. Pick another one.")
                    .font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center).padding(24)
            } else if tuning {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(ckCleanChannelName(playingName)).font(.subheadline.bold()).foregroundStyle(.white)
                }
            }
            if !flash.isEmpty {
                VStack { Spacer()
                    Text(flash).font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.75), in: Capsule())
                }
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onClose() }
    }

    private var header: some View {
        let c = channel
        let p = c?.now(now)
        let name = ckCleanChannelName(c?.name ?? playingName)
        let fav = guide.favs.contains(playing)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p?.t ?? name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(p.map { "\(name)  ·  \(LiveTV.clock($0.s)) – \(LiveTV.clock($0.e))" } ?? "Live")
                    .font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let c {
                Button { onFav(c) } label: {
                    Image(systemName: fav ? "star.fill" : "star").font(.system(size: 18))
                        .foregroundStyle(fav ? Theme.gold : .white)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(fav ? "Remove from favorites" : "Add to favorites")
            }
            Button(action: onClose) {
                Text("Full screen").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 16).frame(height: 44)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 12).padding(.bottom, 10)
    }

    /// Favorites, games on now, recently watched, then every section in guide order.
    private func rebuild() {
        var byId: [String: LiveChannel] = [:]
        for c in guide.channels + guide.favChannels where byId[c.id] == nil { byId[c.id] = c }
        let favs = Set(guide.favs)
        var out: [PhoneGuideRow] = []
        func section(_ name: String, _ list: [PhoneGuideRow]) {
            guard !list.isEmpty else { return }
            out.append(PhoneGuideRow(id: "h|" + name, header: name)); out += list
        }
        var used = Set<String>()
        section("Favorites", guide.favs.compactMap { id -> PhoneGuideRow? in
            guard used.insert(id).inserted, let c = byId[id] else { return nil }
            return PhoneGuideRow(id: "f|" + id, ch: c)
        })
        section("Live now", games)
        used = []
        section("Recent", Array(guide.recent.compactMap { id -> PhoneGuideRow? in
            guard !favs.contains(id), used.insert(id).inserted, let c = byId[id] else { return nil }
            return PhoneGuideRow(id: "r|" + id, ch: c)
        }.prefix(6)))
        var order: [String] = [], bySec: [String: [PhoneGuideRow]] = [:]
        used = []
        for c in guide.channels where !favs.contains(c.id) && used.insert(c.id).inserted {
            let s = c.section.isEmpty ? "More Channels" : c.section
            if bySec[s] == nil { order.append(s) }
            bySec[s, default: []].append(PhoneGuideRow(id: "c|" + c.id, ch: c))
        }
        for s in order { section(s, bySec[s] ?? []) }
        rows = out; built += 1   // channels compare by id only, so new programme times need their own signal
    }

    private func gamesLoop() async {
        while !Task.isCancelled {
            if session.pref("guideSports", true), !session.kidMode {
                let scores = session.pref("liveScores", true)
                var seen = Set<String>(), out: [PhoneGuideRow] = []
                for sport in await LiveTV.games(session) {
                    for g in sport.live {
                        let id = g.chid.replacingOccurrences(of: "cklive:", with: "")
                        guard let c = guide.channels.first(where: { $0.id == id }), seen.insert(id).inserted else { continue }
                        let line = scores && !g.score.isEmpty ? g.score + (g.clock.isEmpty ? "" : "  ·  " + g.clock) : g.t
                        out.append(PhoneGuideRow(id: "g|" + id, ch: c, line: line))
                    }
                }
                if out != games { games = out; rebuild() }
            }
            // the guide itself can still be on its way the first time round
            try? await Task.sleep(for: .seconds(guide.channels.isEmpty ? 2 : 30))
        }
    }
}

struct PhoneGuideRow: Identifiable, Equatable {
    let id: String
    var header = ""
    var ch: LiveChannel? = nil
    var line = ""
}

/// Its own view, compared by value: the player redraws twice a second and this list is long.
private struct PhoneGuideList: View, Equatable {
    let rows: [PhoneGuideRow]
    let built: Int
    let playing: String
    let now: Int
    let favs: Set<String>
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel) -> Void
    @State private var touched = false

    static func == (a: PhoneGuideList, b: PhoneGuideList) -> Bool {
        a.playing == b.playing && a.now == b.now && a.favs == b.favs && a.built == b.built
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(rows.filter { !$0.header.isEmpty }) { r in
                            Button { touched = true; proxy.scrollTo(r.id, anchor: .top) } label: {
                                Text(r.header).font(.system(size: 14)).foregroundStyle(.white)
                                    .padding(.horizontal, 15).frame(height: 38)
                                    .background(Theme.card2, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { r in
                            if let c = r.ch { channelRow(c, r.line) } else {
                                Text(r.header).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 6)
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 40)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in if !touched { touched = true } })
            }
            .task {
                // open on the channel that's playing; again once the phone has finished turning
                for wait in [50, 700] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    guard !touched, let r = rows.first(where: { $0.ch?.id == playing }) else { continue }
                    proxy.scrollTo(r.id, anchor: .center)
                }
            }
        }
    }

    private func channelRow(_ c: LiveChannel, _ line: String) -> some View {
        let p = c.now(now)
        let name = ckCleanChannelName(c.name)
        let on = c.id == playing
        let fav = favs.contains(c.id)
        return HStack(spacing: 0) {
            Button { onTune(c) } label: {
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: c.logo)) { img in
                        img.resizable().aspectRatio(contentMode: .fit)
                    } placeholder: { Image(systemName: "tv").foregroundStyle(.secondary) }
                    .padding(8).frame(width: 72, height: 54)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(!line.isEmpty ? line : (p?.t ?? name))
                            .font(.system(size: 15.5, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        Text(name + (line.isEmpty ? (p.map { "  ·  until " + LiveTV.clock($0.e) } ?? "") : ""))
                            .font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1)
                        if line.isEmpty, let p, p.e > p.s {
                            ProgressView(value: min(1, max(0, Double(now - p.s) / Double(p.e - p.s))))
                                .tint(Theme.accent).padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { onFav(c) } label: {
                Image(systemName: fav ? "star.fill" : "star").font(.system(size: 17))
                    .foregroundStyle(fav ? Theme.gold : Theme.dim)
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fav ? "Remove from favorites" : "Add to favorites")
        }
        .padding(.leading, 8).padding(.vertical, 8).frame(minHeight: 72)
        .background(on ? Theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Theme.accent : .clear, lineWidth: 1))
    }
}
#endif
