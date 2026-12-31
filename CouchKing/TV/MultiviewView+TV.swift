#if os(tvOS)
import SwiftUI
import AVKit

// ⊞ MULTIVIEW on the remote (Dec 6 — iPhone Views/MultiviewView.swift + Android TV 2.0.306
// parity): up to FOUR live channels at once, the sports-Sunday screen. Each tile is its own
// AVPlayer tuned through the exact same /stream/tv/{id}.json pick the normal tune uses, so
// server slot accounting is untouched — the access gate is probed ONCE and every tile rides
// this device's household IP slot.
//
// The tile model, tune path, decode caps and retry ladder MIRROR the iPhone file verbatim
// (that file is #if os(iOS); a copy beats a shared-file refactor that could wobble the
// shipped iPhone build) — fix a bug here, fix it there too.
//
//  - REMOTE UX (no touch): moving focus draws the white ring (the TVRingButton look, stroke
//    only — no focus fill over live video) · OK on a tile = give it the SOUND (🔊/🔇 badges,
//    accent border follows the audio owner) · OK AGAIN on the sound's tile = watch that
//    channel FULL SCREEN in the real player (the iPhone double-tap) · HOLD OK = the system
//    context menu with "Watch full screen" / "Close this channel" (how TVLiveRow does ★ —
//    a visible ✕ would be one more focus stop between every tile) · ⏯ PLAY/PAUSE = channel
//    picker (★ favorites first, guide order) · MENU = leave the grid, every player released.
//  - LAYOUT: adaptive, always-centered 16:9 tiles. 1 = full screen, 2 = side-by-side,
//    3 = one big left + two stacked right (the BIG slot follows the AUDIO owner), 4 = 2x2.
//    A ghost "＋ Add channel" tile occupies the next empty slot until the grid is full.
//  - LAG: muted tiles are decode-capped 960×540 / 3 Mbps exactly like iPhone/Android
//    (capDecode) — an Apple TV HD runs out of decoder long before 4 full-rate 1080p streams.
//  - RESILIENCE: a dying stream never takes the grid down — one silent re-resolve+retune
//    (live URLs go stale), then a visible "press OK to retry" state.

@MainActor
final class MVTile: ObservableObject, Identifiable {
    let id = UUID()
    @Published var chId = ""          // "cklive:<id>"
    @Published var name = ""
    @Published var logo = ""
    @Published var status: String? = nil   // "Tuning…" / "⚠ …" overlay line
    @Published var errored = false
    var retried = false               // one silent retune per failure before the visible state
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
    @State private var gate = ""                 // non-empty = the access-gate modal
    @State private var plan: PlanKind?           // …or a plan message
    @State private var full: Meta? = nil         // OK on the audio owner → the real player
    @State private var showPicker = false
    @State private var hint = true
    private let maxTiles = 4
    private let region = UserDefaults.standard.string(forKey: "liveRegion") ?? ""

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                let rects = slotRects(count: tiles.count + (tiles.count < maxTiles ? 1 : 0),
                                      w: geo.size.width, h: geo.size.height)
                // the 3-slot layout's BIG screen belongs to whoever owns the SOUND, not to
                // whoever was added first (equal-size layouts never shuffle)
                let ordered: [MVTile] = {
                    guard rects.count == 3, let a = tiles.first(where: { $0.id == audioId }) else { return tiles }
                    return [a] + tiles.filter { $0.id != a.id }
                }()
                ForEach(Array(ordered.enumerated()), id: \.element.id) { i, tile in
                    if i < rects.count {
                        Button { tileClick(tile) } label: {
                            TileView(tile: tile, hasAudio: tile.id == audioId, showBadge: tiles.count > 1)
                        }
                        .buttonStyle(MVTileStyle())
                        // HOLD OK — the discoverable close lives here (TVLiveRow ★ pattern)
                        .contextMenu {
                            Button("Watch full screen", systemImage: "play.rectangle") { openFull(tile) }
                            Button("Close this channel", systemImage: "xmark", role: .destructive) { closeTile(tile) }
                        }
                        .frame(width: rects[i].width, height: rects[i].height)
                        .position(x: rects[i].midX, y: rects[i].midY)
                    }
                }
                if tiles.count < maxTiles, let slot = rects.last {
                    addTile
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: slot.midY)
                }
                if hint { hintStrip }
                if let plan { PlanCardView(kind: plan, onClose: { dismiss() }).padding(24) }
                else if !gate.isEmpty { GateModal(text: gate) { dismiss() } }
            }
        }
        .onPlayPauseCommand { showPicker = true }     // ⏯ = add/replace a channel
        .onExitCommand { dismiss() }                  // MENU = leave the grid
        .onAppear {
            PlaybackAudio.activate()
            Platform.keepAwake(true)
            Task { _ = await LiveTV.guide(session, region: region) }   // warm the picker lineup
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
        .fullScreenCover(isPresented: $showPicker) { picker }
        .fullScreenCover(item: $full, onDismiss: {
            // back from the real player: the grid is still here — resume every tile
            for t in tiles { t.player.play() }
            applyAudio(); applyCaps()
        }) { c in LiveTuneView(channel: c) }
    }

    // MARK: layout — Android slotRects, centered 16:9 inside each slot (iPhone copy)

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
        // largest centered 16:9 inside each slot, minus a small gutter (room for the focus ring)
        return slots.map { r in
            let gw = r.width - TV.dp(8), gh = r.height - TV.dp(8)
            var tw = gw, th = tw * 9 / 16
            if th > gh { th = gh; tw = th * 16 / 9 }
            return CGRect(x: r.midX - tw / 2, y: r.midY - th / 2, width: tw, height: th)
        }
    }

    // MARK: tiles

    /// OK on a tile: retry when errored · the audio owner goes FULL SCREEN (iPhone double-tap)
    /// · anyone else gets the sound.
    private func tileClick(_ t: MVTile) {
        if t.errored { tune(t, chId: t.chId, name: t.name, logo: t.logo); return }
        if t.id == audioId { openFull(t); return }
        audioId = t.id
        applyAudio()
    }

    /// Close this screen: its decoder frees immediately, the grid re-flows, ＋ returns.
    private func closeTile(_ t: MVTile) {
        t.stop()
        tiles.removeAll { $0.id == t.id }
        if audioId == t.id { audioId = tiles.first?.id }
        applyAudio(); applyCaps()
        if tiles.isEmpty { showPicker = true }
    }

    /// Leave the grid's tile and watch that channel in the real player.
    private func openFull(_ t: MVTile) {
        guard !t.chId.isEmpty else { return }
        for x in tiles { x.player.pause(); x.player.isMuted = true }   // free the pipes first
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

    /// Brandon's "laggy" fix (Android capDecode): with 2+ tiles each one is a half/quarter of
    /// the screen — cap every tile's decode so ABR serves the small variant; a lone tile is
    /// uncapped. Applied on every add/close.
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
            // same source pick as the normal tune: hub .ts only for 24/7 loops, HLS otherwise
            let loop = chId.contains("24-7")
            let hls = streams.first { !(($0["ckTs"] as? Bool) ?? false) && ($0["url"] as? String)?.isEmpty == false }
            let ts = streams.first { (($0["ckTs"] as? Bool) ?? false) && ($0["url"] as? String)?.isEmpty == false }
            guard let us = ((loop ? (ts ?? hls) : (hls ?? ts))?["url"] as? String), let url = URL(string: us) else {
                tileError(t, "\(name.isEmpty ? "That channel" : name) is down right now"); return
            }
            // ACCESS GATE once per session — the gate is per-KEY+IP and every tile is this
            // one device, so the first probe covers the whole grid.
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

    /// One tile dying must never take the grid down: one silent re-resolve+retune (live URLs
    /// go stale), then the visible retry state.
    private func tileFailed(_ t: MVTile) {
        t.player.replaceCurrentItem(with: nil)
        if !t.retried {
            t.retried = true
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                if tiles.contains(where: { $0.id == t.id }) { tune(t, chId: t.chId, name: t.name, logo: t.logo) }
            }
        } else {
            tileError(t, "\(t.name.isEmpty ? "Stream" : t.name) hiccuped — press OK to retry")
        }
    }

    private func tileError(_ t: MVTile, _ msg: String) {
        t.errored = true
        t.status = "⚠ " + msg
    }

    // MARK: chrome

    private var addTile: some View {
        Button { showPicker = true } label: {
            VStack(spacing: TV.dp(5)) {
                Text("＋").font(.system(size: TV.sp(26)))
                Text("Add channel").font(.system(size: TV.sp(13)))
            }
            .foregroundStyle(TV.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: TV.dp(5)).fill(TVLive.cell))
            .overlay(RoundedRectangle(cornerRadius: TV.dp(5))
                .strokeBorder(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 2, dash: [9, 7])))
        }
        .buttonStyle(MVTileStyle())
    }

    private var hintStrip: some View {
        Text("OK = sound  ·  OK again = full screen  ·  hold OK = close  ·  ⏯ = add a channel  ·  BACK = exit")
            .font(.system(size: TV.sp(12))).foregroundStyle(.white)
            .padding(.horizontal, TV.dp(14)).padding(.vertical, TV.dp(6))
            .background(TVLive.cell.opacity(0.85), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, TV.dp(8))
            .transition(.opacity)
            .allowsHitTesting(false)
    }

    // MARK: channel picker (★ favorites first, then the lineup in guide order — no search
    // field here: remote typing is its own screen, the sections cover the Sunday use)

    private var picker: some View {
        let favRows = guide.favChannels.filter { guide.favs.contains($0.id) }
        return ZStack {
            TV.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: TV.dp(6)) {
                Text("＋ Add a channel").font(.system(size: TV.sp(20), weight: .bold)).foregroundStyle(.white)
                    .padding(.bottom, TV.dp(4))
                if guide.channels.isEmpty && favRows.isEmpty {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: TV.dp(4)) {
                            if !favRows.isEmpty {
                                pickerHeader("★ Favorites")
                                ForEach(favRows) { pickerRow($0) }
                                pickerHeader("All channels")
                            }
                            ForEach(guide.channels) { pickerRow($0) }
                        }
                        .padding(.vertical, TV.dp(4))
                    }
                }
            }
            .padding(.horizontal, TV.dp(160)).padding(.top, TV.dp(32)).padding(.bottom, TV.dp(16))
        }
        .onExitCommand { showPicker = false }
        .task {
            if case .ok(let g) = await LiveTV.guide(session, region: region) { guide = g }
        }
    }

    private func pickerHeader(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: TV.sp(11), weight: .bold)).foregroundStyle(TVLive.secFg)
            .padding(.top, TV.dp(8)).padding(.bottom, TV.dp(2))
    }

    private func pickerRow(_ c: LiveChannel) -> some View {
        Button {
            showPicker = false
            addChannel(c)
        } label: {
            HStack(spacing: TV.dp(8)) {
                AsyncImage(url: URL(string: c.logo)) { img in
                    img.resizable().aspectRatio(contentMode: .fit)
                } placeholder: { Image(systemName: "tv").foregroundStyle(TV.dim) }
                .frame(width: TV.dp(44), height: TV.dp(26))
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.name).font(.system(size: TV.sp(13.5))).foregroundStyle(.white).lineLimit(1)
                    if let nowP = c.now(LiveTV.nowMs()) {
                        Text(nowP.t).font(.system(size: TV.sp(11))).foregroundStyle(TV.dim).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, TV.dp(10)).padding(.vertical, TV.dp(6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TVLive.searchBg, in: RoundedRectangle(cornerRadius: TV.dp(10)))
        }
        .buttonStyle(TVRingButton(radius: TV.dp(10)))
    }
}

/// One screen of the grid: the video surface + "Tuning…/⚠" line + 🔊/🔇 badge + name label.
/// No ✕ here — close lives in the HOLD-OK context menu (one fewer focus stop per tile).
private struct TileView: View {
    @ObservedObject var tile: MVTile
    let hasAudio: Bool
    let showBadge: Bool
    var body: some View {
        ZStack {
            MVPlayerSurface(player: tile.player)
                .clipShape(RoundedRectangle(cornerRadius: TV.dp(5)))
            if let s = tile.status {
                Text(s)
                    .font(.system(size: TV.sp(13))).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, TV.dp(12)).padding(.vertical, TV.dp(7))
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: TV.dp(5)))
            }
        }
        .overlay(alignment: .topTrailing) {
            if showBadge {
                Text(hasAudio ? "🔊" : "🔇").font(.system(size: TV.sp(13)))
                    .padding(.horizontal, TV.dp(5)).padding(.vertical, TV.dp(2))
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: TV.dp(4)))
                    .padding(TV.dp(5))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !tile.name.isEmpty {
                Text(tile.name).font(.system(size: TV.sp(11.5), weight: .bold)).foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, TV.dp(6)).padding(.vertical, TV.dp(2))
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: TV.dp(4)))
                    .padding(TV.dp(5))
            }
        }
        // the AUDIO owner wears the accent border; the FOCUS ring (white) is the button style's
        .overlay(RoundedRectangle(cornerRadius: TV.dp(5))
            .stroke(hasAudio && showBadge ? Theme.accent : .clear, lineWidth: TV.dp(1.5)))
        .contentShape(Rectangle())
    }
}

/// The tile focus look: white ring + a whisper of scale, NO focus fill — a translucent wash
/// over live video (TVRingButton's focusFill) reads as a brightness glitch.
private struct MVTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Focusable(label: configuration.label, pressed: configuration.isPressed)
    }
    private struct Focusable<L: View>: View {
        let label: L
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            label
                .overlay(RoundedRectangle(cornerRadius: TV.dp(5))
                    .stroke(.white, lineWidth: focused ? TV.dp(2) : 0))
                .scaleEffect(pressed ? 1.0 : (focused ? 1.015 : 1))
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

/// A bare AVPlayerLayer surface for a grid tile (no controls — the grid owns the remote).
private struct MVPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ v: PlayerLayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

#endif
