import SwiftUI
import AVKit

#if os(macOS)

// ⊞ MULTIVIEW — macOS (AJ Dec 8 "mac multiview cmon"): up to FOUR live channels at once, the
// desktop twin of the iPhone/Apple-TV grid (CouchKing/Views/MultiviewView.swift). Same adaptive
// 16:9 layout, same per-tile AVPlayer tuned through /stream/tv/{id}.json, same single access-gate
// probe + decode caps. Mac interaction is mouse-native: CLICK a tile = give it the sound,
// DOUBLE-CLICK = watch it full screen, the ✕ badge (or right-click → Close) closes a tile.
//
// MVTile is copied verbatim from the iOS file (that file is #if os(iOS)); a small copy beats a
// shared-file refactor across three platform guards — same choice the tvOS port made.

@MainActor
final class MVTile: ObservableObject, Identifiable {
    let id = UUID()
    @Published var chId = ""
    @Published var name = ""
    @Published var logo = ""
    @Published var status: String? = nil
    @Published var errored = false
    var retried = false
    let player = AVPlayer()
    private var statusObs: NSKeyValueObservation?

    func watch(_ item: AVPlayerItem, onFail: @escaping () -> Void) {
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                if it.status == .failed { onFail() }
                else if it.status == .readyToPlay { self.status = nil; self.errored = false; self.retried = false }
            }
        }
    }
    func stop() {
        statusObs = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

struct MultiviewView: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    /// Opened from the live player: that channel takes the first tile (iPhone parity).
    var seed: Meta? = nil
    /// Full screen on a channel: the player underneath takes it over and this grid closes.
    var onFull: ((Meta) -> Void)? = nil

    @State private var tiles: [MVTile] = []
    @State private var audioId: UUID? = nil
    @State private var guide = LiveGuide()
    @State private var gatePassed = false
    @State private var gate = ""
    @State private var plan: PlanKind?           // …or a plan message
    @State private var full: Meta? = nil
    @State private var showPicker = false
    @State private var pickQ = ""
    @State private var hint = true
    private let maxTiles = 4
    private let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                let rects = slotRects(count: tiles.count + (tiles.count < maxTiles ? 1 : 0),
                                      w: geo.size.width, h: geo.size.height)
                let ordered: [MVTile] = {
                    guard rects.count == 3, let a = tiles.first(where: { $0.id == audioId }) else { return tiles }
                    return [a] + tiles.filter { $0.id != a.id }
                }()
                ForEach(Array(ordered.enumerated()), id: \.element.id) { i, tile in
                    if i < rects.count {
                        TileView(tile: tile, hasAudio: tile.id == audioId, showBadge: tiles.count > 1,
                                 close: { closeTile(tile) })
                            .frame(width: rects[i].width, height: rects[i].height)
                            .position(x: rects[i].midX, y: rects[i].midY)
                            // mouse: double-click = full screen, single click = take the sound
                            .gesture(TapGesture(count: 2).onEnded { openFull(tile) }
                                .exclusively(before: TapGesture().onEnded { tileTap(tile) }))
                            .ckMenu {
                                Button("Watch full screen") { openFull(tile) }
                                Button("Close this channel", role: .destructive) { closeTile(tile) }
                            }
                    }
                }
                if tiles.count < maxTiles, let slot = rects.last {
                    addTile
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: slot.midY)
                }
                if hint { hintStrip }
                closeButton
                if let plan { PlanCardView(kind: plan, onClose: { dismiss() }).padding(24) }
                else if !gate.isEmpty { GateModal(text: gate) { dismiss() } }
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .onAppear {
            PlaybackAudio.activate()
            Platform.keepAwake(true)
            Task { _ = await LiveTV.guide(session, region: region) }
            Task { try? await Task.sleep(for: .seconds(7)); withAnimation { hint = false } }
            if tiles.isEmpty {
                if let m = seed, m.id.hasPrefix("cklive:") {
                    let was = MVKeep.take(with: m.id)
                    for k in was.isEmpty ? [(id: m.id, name: m.name, logo: m.logo ?? m.poster ?? "")] : was {
                        let t = MVTile(); tiles.append(t)
                        if k.id == m.id { audioId = t.id }
                        tune(t, chId: k.id, name: k.name, logo: k.logo)
                    }
                } else { showPicker = true }
            }
        }
        .onDisappear {
            for t in tiles { t.stop() }
            Platform.keepAwake(false)
        }
        .sheet(isPresented: $showPicker, onDismiss: { pickQ = "" }) { picker }
        .ckFullScreenCover(item: $full, onDismiss: {
            for t in tiles { t.player.play() }
            applyAudio(); applyCaps()
        }) { c in LiveTuneView(channel: c) }
    }

    // MARK: layout — same centered 16:9 slots as iOS/tvOS

    private func slotRects(count: Int, w: CGFloat, h: CGFloat) -> [CGRect] {
        let slots: [CGRect]
        switch count {
        case 0, 1: slots = [CGRect(x: 0, y: 0, width: w, height: h)]
        case 2: slots = [CGRect(x: 0, y: 0, width: w / 2, height: h),
                         CGRect(x: w / 2, y: 0, width: w / 2, height: h)]
        case 3: slots = [CGRect(x: 0, y: 0, width: w * 2 / 3, height: h),
                         CGRect(x: w * 2 / 3, y: 0, width: w / 3, height: h / 2),
                         CGRect(x: w * 2 / 3, y: h / 2, width: w / 3, height: h / 2)]
        default: slots = [CGRect(x: 0, y: 0, width: w / 2, height: h / 2),
                          CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2),
                          CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2),
                          CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2)]
        }
        return slots.map { r in
            let gw = r.width - 8, gh = r.height - 8
            var tw = gw, th = tw * 9 / 16
            if th > gh { th = gh; tw = th * 16 / 9 }
            return CGRect(x: r.midX - tw / 2, y: r.midY - th / 2, width: tw, height: th)
        }
    }

    // MARK: tiles

    private func tileTap(_ t: MVTile) {
        if t.errored { tune(t, chId: t.chId, name: t.name, logo: t.logo); return }
        audioId = t.id
        applyAudio()
    }

    private func closeTile(_ t: MVTile) {
        t.stop()
        tiles.removeAll { $0.id == t.id }
        if audioId == t.id { audioId = tiles.first?.id }
        applyAudio(); applyCaps()
        if tiles.isEmpty { showPicker = true }
    }

    private func openFull(_ t: MVTile) {
        guard !t.chId.isEmpty else { return }
        for x in tiles { x.player.pause(); x.player.isMuted = true }
        let m = Meta(id: t.chId, type: "tv", name: t.name, poster: t.logo.isEmpty ? nil : t.logo)
        if let onFull {
            MVKeep.save(tiles.filter { !$0.chId.isEmpty }.map { (id: $0.chId, name: $0.name, logo: $0.logo) })
            onFull(m); dismiss()
        } else { full = m }
    }

    private func applyAudio() {
        if audioId == nil || !tiles.contains(where: { $0.id == audioId }) { audioId = tiles.first?.id }
        for t in tiles { t.player.isMuted = t.id != audioId }
    }

    private func applyCaps() {
        for t in tiles {
            guard let item = t.player.currentItem else { continue }
            if tiles.count > 1 {
                item.preferredMaximumResolution = CGSize(width: 960, height: 540)
                item.preferredPeakBitRate = 3_000_000
            } else {
                item.preferredMaximumResolution = .zero
                item.preferredPeakBitRate = 0
            }
        }
    }

    private func addChannel(_ c: LiveChannel) {
        guard tiles.count < maxTiles else { return }
        let t = MVTile()
        tiles.append(t)
        tune(t, chId: c.id.hasPrefix("cklive:") ? c.id : "cklive:" + c.id, name: c.name, logo: c.logo)
    }

    private func tune(_ t: MVTile, chId: String, name: String, logo: String) {
        t.chId = chId; t.name = name; t.logo = logo
        t.errored = false
        t.status = "Tuning \(name.isEmpty ? "channel" : name)…"
        Task {
            guard let base = session.addonBase() else { return }
            let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            // only looking (Live TV isn't in the plan): the plan card, and nothing is asked for
            if let k = await LiveTV.noPlay(session) { plan = k; return }
            let r = try? await API.json("/stream/tv/\(chId).json?u=\(u)", base: base)
            if let r, let k = PlanKind.liveNo(r, ended: session.isExpired) { plan = k; return }
            guard let r,
                  let streams = r["streams"] as? [[String: Any]], !streams.isEmpty else {
                tileError(t, "\(name.isEmpty ? "That channel" : name) is down right now"); return
            }
            let loop = chId.contains("24-7")
            let hls = streams.first { !(($0["ckTs"] as? Bool) ?? false) && ($0["url"] as? String)?.isEmpty == false }
            let ts = streams.first { (($0["ckTs"] as? Bool) ?? false) && ($0["url"] as? String)?.isEmpty == false }
            guard let us = ((loop ? (ts ?? hls) : (hls ?? ts))?["url"] as? String), let url = URL(string: us) else {
                tileError(t, "\(name.isEmpty ? "That channel" : name) is down right now"); return
            }
            if !gatePassed {
                let code = await API.probe(url)
                if let k = PlanKind.gate(code, live: true, ended: session.isExpired) { plan = k; return }
                if let reason = API.gateReason(code) { gate = reason; return }
                gatePassed = true
            }
            guard tiles.contains(where: { $0.id == t.id }) else { return }
            let item = AVPlayerItem(url: url)
            t.watch(item) { tileFailed(t) }
            t.player.replaceCurrentItem(with: item)
            t.player.play()
            applyAudio(); applyCaps()
        }
    }

    private func tileFailed(_ t: MVTile) {
        t.player.replaceCurrentItem(with: nil)
        if !t.retried {
            t.retried = true
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                if tiles.contains(where: { $0.id == t.id }) { tune(t, chId: t.chId, name: t.name, logo: t.logo) }
            }
        } else {
            tileError(t, "\(t.name.isEmpty ? "Stream" : t.name) hiccuped — click to retry")
        }
    }

    private func tileError(_ t: MVTile, _ msg: String) {
        t.errored = true
        t.status = "⚠ " + msg
    }

    // MARK: chrome

    private var addTile: some View {
        Button { showPicker = true } label: {
            VStack(spacing: 6) {
                Text("＋").font(.system(size: 30))
                Text("Add channel").font(.system(size: 15))
            }
            .foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.08, green: 0.06, blue: 0.16)))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 2, dash: [9, 7])))
        }
        .buttonStyle(.plain)
    }

    private var hintStrip: some View {
        Text("Click = sound  ·  Double-click = full screen  ·  ✕ = close  ·  ＋ = add a channel")
            .font(.system(size: 12.5)).foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color(red: 0.08, green: 0.06, blue: 0.16).opacity(0.85), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 10)
            .transition(.opacity)
            .allowsHitTesting(false)
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }

    // MARK: channel picker (★ favorites first, then the lineup in guide order)

    private func pickMatch(_ c: LiveChannel) -> Bool {
        let q = pickQ.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        if c.name.localizedCaseInsensitiveContains(q) { return true }
        if let p = c.now(LiveTV.nowMs()), p.t.localizedCaseInsensitiveContains(q) { return true }
        return false
    }

    private var picker: some View {
        let favRows = guide.favChannels.filter { guide.favs.contains($0.id) && pickMatch($0) }
        let allRows = LiveTV.usaFirst(guide.channels.filter(pickMatch), pickQ) { ($0.name, $0.now(LiveTV.nowMs())?.t ?? "") }
        return NavigationStack {
            List {
                if !favRows.isEmpty {
                    Section("★ Favorites") { ForEach(favRows) { pickerRow($0) } }
                }
                Section(favRows.isEmpty ? "Channels" : "All channels") {
                    ForEach(allRows) { pickerRow($0) }
                    if allRows.isEmpty && !guide.channels.isEmpty {
                        Text("Nothing matches “\(pickQ)”").foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $pickQ, prompt: "Search channels")
            .navigationTitle("＋ Add a channel")
            .ckInlineTitle()
            .toolbar { ToolbarItem(placement: .ckTrailing) { Button("Done") { showPicker = false } } }
            .task {
                if case .ok(let g) = await LiveTV.guide(session, region: region) { guide = g }
            }
            .overlay { if guide.channels.isEmpty { ProgressView() } }
        }
        .frame(minWidth: 420, minHeight: 480)
    }

    private func pickerRow(_ c: LiveChannel) -> some View {
        Button {
            showPicker = false
            addChannel(c)
        } label: {
            HStack(spacing: 10) {
                AsyncImage(url: URL(string: c.logo)) { img in
                    img.resizable().aspectRatio(contentMode: .fit)
                } placeholder: { Image(systemName: "tv").foregroundStyle(.secondary) }
                .frame(width: 44, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.name).font(.subheadline).lineLimit(1)
                    if let nowP = c.now(LiveTV.nowMs()) {
                        Text(nowP.t).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// One screen of the grid: the video surface + "Tuning…/⚠" line + 🔊/🔇 badge + name + ✕.
private struct TileView: View {
    @ObservedObject var tile: MVTile
    let hasAudio: Bool
    let showBadge: Bool
    let close: () -> Void
    var body: some View {
        ZStack {
            MVPlayerSurface(player: tile.player)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            if let s = tile.status {
                Text(s)
                    .font(.system(size: 13)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if showBadge {
                    Image(systemName: hasAudio ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.system(size: 12)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                }
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(.black.opacity(0.6), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(6)
        }
        .overlay(alignment: .bottomLeading) {
            if !tile.name.isEmpty {
                Text(tile.name).font(.system(size: 11.5, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                    .padding(6)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(hasAudio && showBadge ? Theme.accent : .clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}

/// A bare AVPlayerLayer surface for a grid tile (AppKit NSView — the grid owns every click).
private struct MVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }
    func updateNSView(_ v: PlayerLayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

#endif
