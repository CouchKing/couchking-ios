#if os(macOS)
import SwiftUI
import AVKit
import AppKit

// The desktop player chrome (reference/desktop ck-web.js webPlay() + style.css 211-277):
// in-window black overlay; top gradient bar "‹ Back" · title · clock / "Ends h:mm"; bottom
// gradient: 6px purple scrubber with a 14px white knob (click to seek), times row, then a
// centered row of #241F3DCC buttons each with a small muted label ABOVE it:
// Back 10s · Play/Pause · Forward 10s · [Next] · Subtitles · Sub Size · Size · Speed · Info ·
// Volume · Fullscreen. Mouse idle 3s (while playing) fades the UI over .25s. Click the video =
// play/pause. Keys: Space, ←, →, Esc only. Skip pill and Up Next card bottom-right. No PiP / AirPlay / audio menu (the desktop has none).
extension PlayerView {
    var deskOverlay: some View {
        ZStack {
            VStack(spacing: 0) {
                deskTop
                Spacer()
                deskBottom
            }
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.easeInOut(duration: 0.25), value: controlsVisible)

            if !currentCue.isEmpty {
                GeometryReader { geo in
                    VStack { Spacer()
                        SubtitleText(text: currentCue, base: SubtitleText.base(geo.size)).frame(maxWidth: geo.size.width * (skipKey.isEmpty ? 0.8 : 0.5))   // clear of the Skip pill
                            .padding(.bottom, deskCueBottom)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .allowsHitTesting(false)
            }
            // skip + dismiss — bottom right like the TV app, above the icons, down in the corner once they fade
            if !placeholder, !notice, let st = skipState {
                VStack { Spacer()
                    HStack(spacing: 8) {
                        Spacer()
                        DeskPill(text: deskSkipLabel(st.0)) {
                            epTouched = true
                            if st.0 == "Skip Recap" { recapHandled = true }
                            if st.0 == "Skip Intro" { introHandled = true }
                            seek(ms: st.1)
                        }
                        DeskPill(text: "Dismiss") { epTouched = true; dismissSkip(st.0) }
                    }
                    .padding(.trailing, 24).padding(.bottom, deskCorner + (showNextUp ? 116 : 0))
                }
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)
            }
            if speedMenu { deskSpeedMenu }
            if audioMenu { deskAudioMenu }
            if showSubPanel { deskSubPanel }
            if showStats { deskInfoBox }
            if !flash.isEmpty || !toast.isEmpty {
                VStack { Spacer()
                    Text(flash.isEmpty ? toast : flash).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 19.2).padding(.vertical, 9.6)
                        .background(Desk.card2.opacity(0xF2 / 255.0), in: Capsule())
                        .padding(.bottom, 220)
                }
                .allowsHitTesting(false)
            }
        }
        .ckHeight { stageH = $0 }
    }

    /// Where Skip and Up Next sit: just above the icons, or near the edge when those are hidden.
    private var deskCorner: CGFloat { controlsVisible ? 150 : 28 }

    private var deskCueBottom: CGFloat {
        // captions sit above the icons and the time line (the bar's own top 40 is only shade)
        let up: CGFloat = controlsVisible ? max(150, barH - 28) : 0
        switch session.pref("subPos", 0) {
        case 2: return max(up, 1080 * 0.24)
        case 1: return max(up, 1080 * 0.16)
        default: return max(up, 1080 * 0.09)
        }
    }

    private func deskSkipLabel(_ s: String) -> String {
        switch s {
        case "Skip Intro": return "Skip intro"
        case "Skip Recap": return "Skip recap"
        default: return s
        }
    }

    // MARK: top bar (.wp-top)
    private var deskTop: some View {
        HStack(alignment: .top, spacing: 16) {
            Button("‹ Back") { close() }.buttonStyle(DeskPlayerButton())
            VStack(alignment: .leading, spacing: 2) {
                Text(request.meta.name).font(.system(size: 19, weight: .heavy)).foregroundStyle(.white).lineLimit(1)
                if !underTitle.isEmpty {
                    Text(underTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(Desk.text2).lineLimit(1)
                }
            }
                .shadow(color: .black, radius: 3, y: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                if isLive {
                    CKLiveTag(size: 12)
                }
                Text(Date.now, format: .dateTime.hour().minute()).font(.system(size: 16, weight: .heavy)).foregroundStyle(.white)
                if durMs > 1000 && !isLive && !placeholder && !notice {
                    Text(endsText).font(.system(size: 12.8, weight: .bold)).foregroundStyle(Desk.text2)
                }
            }
        }
        .padding(.horizontal, 19.2).padding(.vertical, 16)
        .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom))
    }

    // MARK: bottom (.wp-bottom)
    private var deskBottom: some View {
        VStack(spacing: 0) {
            if !isLive && !placeholder && !notice && durMs > 0 {
                deskScrubber.padding(.bottom, 6.4)
                HStack {
                    Text(clock(deskShownMs)); Spacer(); Text(durMs > 0 ? clock(durMs) : "–:––")
                }
                .font(.system(size: 13.6, weight: .bold)).foregroundStyle(Desk.text2)
                .padding(.bottom, 8)
            }
            // closer together in a small window, so no button is squeezed or cut off
            ViewThatFits(in: .horizontal) {
                deskButtons(spacing: 25.6)
                deskButtons(spacing: 12)
                deskButtons(spacing: 2)
            }
            .buttonStyle(DeskPlayerButton())
        }
        .padding(.horizontal, 22.4).padding(.bottom, 16).padding(.top, 40)
        .background(LinearGradient(colors: [.black.opacity(0.87), .clear], startPoint: .bottom, endPoint: .top))
        .ckHeight { barH = $0 }
    }

    private func deskIcon(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 21)).frame(height: 28) }
    }

    private func deskButtons(spacing: CGFloat) -> some View {
            HStack(alignment: .bottom, spacing: spacing) {
                if !isLive && !placeholder && !notice {
                    let step = session.pref("seekStep", 10)
                    deskCell("Back \(step)s") { deskIcon("backward.fill") { epTouched = true; remoteSeek(-1) } }
                }
                deskCell(playing ? "Pause" : "Play") { deskIcon(playing ? "pause.fill" : "play.fill") { togglePlay() } }
                if !isLive && !placeholder && !notice {
                    let step = session.pref("seekStep", 10)
                    deskCell("Forward \(step)s") { deskIcon("forward.fill") { epTouched = true; remoteSeek(1) } }
                }
                if request.season != nil, let ep = nextEp {
                    deskCell("Next") { deskIcon("forward.end.fill") { playNextByHand(ep) } }
                }
                // in-player episode list (iPhone panel parity: ✓, progress, Playing badge, blur)
                if !isLive, request.season != nil, !allEpisodes.isEmpty {
                    deskCell("Episodes") { deskIcon("list.bullet") { showEpisodes = true; showSubPanel = false; speedMenu = false } }
                }
                // ⊞ Multiview lives in the live player (owner rule; iPhone parity)
                if isLive, session.canStream, !placeholder, !notice {
                    deskCell("Multiview") {
                        deskIcon("square.grid.2x2") {
                            hideTask?.cancel()
                            player.pause(); playing = false
                            showMultiviewFromPlayer = true
                        }
                    }
                }
                if !isLive {
                    deskCell("Subtitles") {
                        deskIcon("captions.bubble") { showSubPanel.toggle(); speedMenu = false }
                            .buttonStyle(DeskPlayerButton(on: subIndex >= 0))
                    }
                    deskCell("Sub Size") { Button("Aa") { cycleSubSize() } }
                    deskCell("Size") { deskIcon("aspectratio") { cycleDeskSize() } }
                    deskCell("Speed") {
                        Button(rate == 1 ? "1×" : String(format: "%g×", rate)) { speedMenu.toggle(); showSubPanel = false }
                    }
                    if nativeOn && nativeAudio.count > 1 {
                        deskCell("Audio") { deskIcon("waveform") { audioMenu.toggle(); speedMenu = false; showSubPanel = false } }
                    }
                    deskCell("Info") { deskIcon("info.circle") { showStats.toggle() }.buttonStyle(DeskPlayerButton(on: showStats)) }
                }
                deskCell("Volume") {
                    Slider(value: Binding(get: { volume }, set: { volume = $0; player.volume = Float($0); nativeEngine?.setVolume($0) }),
                           in: 0...1, step: 0.05)
                        .frame(width: 110).tint(Desk.accent)
                }
                deskCell("Fullscreen") { deskIcon("arrow.up.left.and.arrow.down.right") { NSApp.keyWindow?.toggleFullScreen(nil) } }
            }
    }

    /// `.wp-cell`: muted .72rem/700 label ABOVE the control.
    private func deskCell<C: View>(_ label: String, @ViewBuilder _ control: () -> C) -> some View {
        VStack(spacing: 4.8) {
            Text(label).font(.system(size: 11.5, weight: .bold)).foregroundStyle(Desk.muted)
                .lineLimit(1).fixedSize()
            control()
        }
    }

    /// `.wp-bar` 6px #FFFFFF3A pill, accent fill, 14px white knob; click or drag. While dragging only the
    /// knob and the time move; the jump happens once, on release (iPhone parity).
    private var deskScrubber: some View {
        GeometryReader { g in
            let frac = CGFloat(min(1, max(0, Double(deskShownMs) / Double(max(durMs, 1)))))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0x3A / 255.0)).frame(height: 6)
                Capsule().fill(Desk.accent).frame(width: max(0, g.size.width * frac), height: 6)
                Circle().fill(.white).frame(width: scrubbing ? 18 : 14, height: scrubbing ? 18 : 14)
                    .shadow(color: .black.opacity(0.67), radius: 3)
                    .offset(x: max(0, g.size.width * frac - (scrubbing ? 9 : 7)))
            }
            .frame(height: 26)               // easier to grab than the thin line itself
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { d in
                    if !scrubbing { scrubbing = true; epTouched = true; hideTask?.cancel() }
                    scrubMs = Double(min(1, max(0, d.location.x / max(1, g.size.width)))) * Double(durMs)
                }
                .onEnded { _ in
                    scrubbing = false
                    seek(ms: Int(scrubMs), rough: true); scheduleHide()
                })
        }
        .frame(height: 26)
    }
    private var deskShownMs: Int { scrubbing ? Int(scrubMs) : posMs }

    /// Sub Size cycles Small → Normal → Large → Huge (label flashes 1200ms).
    private func cycleSubSize() {
        let steps: [(Double, String)] = [(0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Huge")]
        let cur = session.pref("subScale", 1.0)
        let i = steps.firstIndex { $0.0 == cur } ?? 1
        let n = steps[(i + 1) % steps.count]
        session.setPref("subScale", n.0)
        flashLabel("Subtitles: \(n.1)")
    }

    /// Size cycles Fit (contain) → Fill (cover) → Stretch (fill) — stored in the shared scaleMode
    /// pref as fit / zoom / fill.
    private func cycleDeskSize() {
        let order: [(String, String)] = [("fit", "Fit"), ("zoom", "Fill"), ("fill", "Stretch")]
        let i = order.firstIndex { $0.0 == scaleMode } ?? 0
        let n = order[(i + 1) % order.count]
        scaleMode = n.0
        session.setPref("scaleMode", n.0)
        flashLabel("Size: \(n.1)")
    }

    // MARK: menus / panels
    /// `.wp-menu` Speed: centered above the bar; current = accent + "   ✓"; closes on pick.
    private var deskSpeedMenu: some View {
        VStack { Spacer()
            DeskMenuCard(title: "Speed", width: 230) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { r in
                    DeskMenuItem(text: r == 1 ? "Normal" : String(format: "%g×", r), on: rate == Float(r)) {
                        setRate(Float(r)); speedMenu = false
                    }
                }
            }
            .padding(.bottom, 150)
        }
    }

    /// The file's own audio tracks (iPhone parity).
    private var deskAudioMenu: some View {
        VStack { Spacer()
            DeskMenuCard(title: "Audio", width: 320) {
                ForEach(Array(zip(nativeAudio, nativeAudioNames)), id: \.0.id) { t, label in
                    DeskMenuItem(text: label, on: t.id == nativeAudioSelected) { pickNativeAudio(t); audioMenu = false; scheduleHide() }
                }
            }
            .padding(.bottom, 150)
        }
    }

    /// `.wp-subpanel`: pinned to the right edge, 280px, stays open while picking.
    private var deskSubPanel: some View {
        HStack { Spacer()
            DeskMenuCard(title: "Subtitles", width: 280, rightEdge: true) {
                DeskMenuItem(text: "✕  Close", on: false) { showSubPanel = false; scheduleHide() }
                DeskMenuItem(text: "Subtitles off", on: subIndex < 0) { userPickSub(-1, global: false) }
                let names = TrackNames.subs(subTracks)
                ForEach(subTracks.indices, id: \.self) { i in
                    DeskMenuItem(text: names[i], on: subIndex == i) { userPickSub(i, global: false) }
                }
                Text("LOOK").font(.system(size: 11.5, weight: .heavy)).tracking(0.9).foregroundStyle(Desk.muted)
                    .padding(.horizontal, 14.4).padding(.top, 10)
                DeskMenuItem(text: "Background", on: session.pref("subBg", false)) { session.setPref("subBg", !session.pref("subBg", false)) }
                DeskMenuItem(text: "Outline", on: session.pref("subOutline", true)) { session.setPref("subOutline", !session.pref("subOutline", true)) }
                let pos = session.pref("subPos", 0)
                DeskMenuItem(text: "Position: " + (pos == 2 ? "High" : pos == 1 ? "Raised" : "Normal"), on: false) {
                    session.setPref("subPos", (pos + 1) % 3)
                }
            }
        }
    }

    /// `.wp-infobox` top 76 / right 1.2rem.
    private var deskInfoBox: some View {
        VStack { HStack { Spacer()
            Text(stats.isEmpty ? "—" : stats).font(.system(size: 13.6, weight: .bold)).foregroundStyle(Desk.text2)
                .padding(.horizontal, 16).padding(.vertical, 12.8)
                .background(Desk.hex(0x16132A, 0xDD / 255.0), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Desk.border, lineWidth: 1))
        }; Spacer() }
        .padding(.top, 76).padding(.trailing, 19.2)
        .allowsHitTesting(false)
    }

    /// `.wp-next` Up Next card — the TV app's: small, picture on the left, bottom right.
    func deskNextUp(_ ep: Episode) -> some View {
        VStack { Spacer()
            HStack { Spacer()
                HStack(spacing: 12) {
                    nextPicture(ep, Desk.card2)
                        .frame(width: 150, height: 84).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 0) {
                    Text("UP NEXT").font(.system(size: 11, weight: .black)).tracking(1.5).foregroundStyle(Desk.muted)
                    Text("S\(ep.season) E\(ep.episode) • \(ep.name)")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                        .padding(.top, 3).padding(.bottom, 7)
                    HStack(spacing: 8) {
                        Button("▶ Play now") { playNextByHand(ep) }
                            .buttonStyle(DeskButton(kind: .primary, small: true))
                        Button("Dismiss") { epTouched = true; showNextUp = false; nextUpDismissed = true }
                            .buttonStyle(DeskButton(kind: .ghost, small: true))
                    }
                    }
                }
                .padding(10)
                .frame(maxWidth: 400, alignment: .leading)
                .background(Desk.hex(0x1B1830, 0xE6 / 255.0), in: RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.8), radius: 13, y: 6)
            }
            .padding(.trailing, 24).padding(.bottom, deskCorner)
        }
        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
    }

    /// "Are you still watching?": the shared full-screen stage; Return = keep watching.
    var deskStillWatching: some View {
        stillStage {
            Button("Keep watching") { keepWatching() }
                .buttonStyle(DeskPillButton(fill: Desk.accent)).frame(width: 180).keyboardShortcut(.defaultAction)
            Button("I'm done") { close() }
                .buttonStyle(DeskPillButton(fill: Desk.hex(0x2C2649))).frame(width: 180)
        }
    }

    /// Desktop keys: Space = play/pause, ← / → = seek step, Esc = exit full screen, else close.
    var deskKeys: some View {
        ZStack {
            Button("") { togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("") { epTouched = true; remoteSeek(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { epTouched = true; remoteSeek(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") {
                // Esc peels one layer: an open panel first, then full screen, then the player
                if showSubPanel || speedMenu || showStats || audioMenu { showSubPanel = false; speedMenu = false; showStats = false; audioMenu = false; scheduleHide() }
                else if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
                else { close() }
            }
            .keyboardShortcut(.cancelAction)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

/// `.wp-btn`: just the icon, nothing behind it (AJ Dec 28); hover / `.on` = accent.
struct DeskPlayerButton: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 24)).foregroundStyle(hover || on ? Desk.accent : .white)
                .padding(.horizontal, 12).padding(.vertical, 8.8)
                .contentShape(Rectangle())
                .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
        }
    }
}

/// `.wp-skip`: #241F3DE6, 1px #FFFFFF3A, white 800 1rem, pill, hover = accent.
struct DeskPill: View {
    let text: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 16, weight: .heavy)).foregroundStyle(.white)
                .padding(.horizontal, 20.8).padding(.vertical, 11.2)
                .background(hover ? Desk.accent : Desk.card2.opacity(0xE6 / 255.0), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0x3A / 255.0), lineWidth: 1))
                .shadow(color: .black.opacity(0.67), radius: 7, y: 3)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Full-width pill button (still-watching dialog).
struct DeskPillButton: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// `.wp-menu` card: #1B1830, 1px #37315C, r16, uppercase muted title.
struct DeskMenuCard<Content: View>: View {
    let title: String
    let width: CGFloat
    var rightEdge = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 3.2) {
            Text(title.uppercased()).font(.system(size: 11.5, weight: .heavy)).tracking(0.9).foregroundStyle(Desk.muted)
                .padding(.horizontal, 14.4).padding(.top, 3.2).padding(.bottom, 8)
            ScrollView { VStack(alignment: .leading, spacing: 3.2) { content() } }
                .frame(maxHeight: 520)
        }
        .padding(11.2)
        .frame(width: width)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Desk.border, lineWidth: 1))
        .padding(.trailing, rightEdge ? -16 : 0)   // right-edge panel: flush, corners off-screen
        .shadow(color: .black.opacity(0.8), radius: 20, y: 12)
    }
}

struct DeskMenuItem: View {
    let text: String
    let on: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(on ? text + "   ✓" : text)
                .font(.system(size: 15.2, weight: on ? .heavy : .regular))
                .foregroundStyle(on ? Desk.accent : .white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14.4).padding(.vertical, 8.8)
                .background(hover ? Desk.menuHover : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
#endif
