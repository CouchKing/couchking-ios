import SwiftUI

// The shared look of everything that loads (Dec 28) — same as Android 2.0.412 and the website:
// one purple circle, a full picture behind the title while a stream opens, and a real progress
// bar once there is a percentage to show.

private enum CKSize {
    #if os(tvOS)
    static let ring: CGFloat = 60, line: CGFloat = 6
    static let logoW: CGFloat = 680, logoH: CGFloat = 240
    static let title: CGFloat = 52, sub: CGFloat = 30, big: CGFloat = 36, small: CGFloat = 26
    static let barW: CGFloat = 720, barH: CGFloat = 14, gap: CGFloat = 28
    #elseif os(macOS)
    static let ring: CGFloat = 34, line: CGFloat = 3.5
    static let logoW: CGFloat = 380, logoH: CGFloat = 140
    static let title: CGFloat = 30, sub: CGFloat = 16, big: CGFloat = 20, small: CGFloat = 14
    static let barW: CGFloat = 380, barH: CGFloat = 8, gap: CGFloat = 18
    #else
    static let ring: CGFloat = 30, line: CGFloat = 3
    static let logoW: CGFloat = 280, logoH: CGFloat = 120
    static let title: CGFloat = 26, sub: CGFloat = 15, big: CGFloat = 19, small: CGFloat = 13
    static let barW: CGFloat = 280, barH: CGFloat = 8, gap: CGFloat = 16
    #endif
}

/// The loading circle: a faint ring with a moving arc in the profile's colour.
struct CKRing: View {
    var size: CGFloat = CKSize.ring
    @State private var turning = false
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: CKSize.line)
            Circle().trim(from: 0, to: 0.28)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: CKSize.line, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: size, height: size)
        .onAppear { turning = true }
        .accessibilityLabel("Loading")
    }
}

/// Rounded progress bar.
struct CKBar: View {
    let value: Double   // 0…1
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(Theme.accent)
                    .frame(width: max(height, g.size.width * CGFloat(min(1, max(0, value)))))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.4), value: value)
    }
}

/// Turns every plain ProgressView in the app into the circle (or the bar when it has a value).
struct CKProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        if let f = configuration.fractionCompleted { CKBar(value: f) } else { CKRing() }
    }
}

/// Opening a stream / getting one ready: the title's picture at full strength, darkened only
/// where the words sit, with its logo, the episode, and either the circle or a progress bar.
struct CKStage: View {
    let art: String?
    let logo: String?
    let name: String
    var episode = ""
    var quality: String? = nil    // the copy that is starting: "1080p", "4K", "CAM" (red) — a small tag under the lines
    var status = ""
    var note = ""
    var percent = -1
    var ring = true               // false = nothing is loading ("Are you still watching?")
    var extra: AnyView? = nil     // buttons under the words

    private var title: some View {
        Text(name).font(.system(size: CKSize.title, weight: .bold)).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
    }

    var body: some View {
        ZStack {
            Color.black
            if let a = art, let u = URL(string: a) {
                Color.clear.overlay {
                    AsyncImage(url: u, transaction: Transaction(animation: .easeOut(duration: 0.35))) { phase in
                        if case .success(let img) = phase {
                            img.resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                        } else { Color.clear }
                    }
                }
                .clipped()
            }
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.35), .black.opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { g in
                RadialGradient(colors: [.black.opacity(0.6), .clear], center: .center,
                               startRadius: 0, endRadius: max(g.size.width, g.size.height) * 0.45)
            }
            VStack(spacing: CKSize.gap) {
                if let l = logo, let u = URL(string: l) {
                    AsyncImage(url: u) { phase in
                        switch phase {
                        case .success(let img): img.resizable().aspectRatio(contentMode: .fit)
                        case .failure: title
                        default: Color.clear
                        }
                    }
                    .frame(width: CKSize.logoW, height: CKSize.logoH)
                } else { title }
                if !episode.isEmpty {
                    Text(episode).font(.system(size: CKSize.sub, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92)).multilineTextAlignment(.center).lineLimit(2)
                }
                if let q = quality, !q.isEmpty {
                    Text(q).font(.system(size: CKSize.small, weight: .heavy)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, CKSize.small * 0.8).padding(.vertical, CKSize.small * 0.3)
                        .background(PlayButtons.rough(q) ? Color(red: 0.86, green: 0.15, blue: 0.2) : Color.white.opacity(0.18),
                                    in: Capsule())
                }
                if percent > 0 {
                    CKBar(value: Double(percent) / 100, height: CKSize.barH).frame(width: CKSize.barW)
                } else if ring { CKRing() }
                if !status.isEmpty {
                    Text(status).font(.system(size: CKSize.big, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white).multilineTextAlignment(.center)
                }
                if !note.isEmpty {
                    Text(note).font(.system(size: CKSize.small)).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                if let x = extra { x }
            }
            .padding(.horizontal, 28)
            .shadow(color: .black.opacity(0.7), radius: 8)
        }
        .ignoresSafeArea()
    }
}

/// "Stops by itself in 4:59" under the still-watching buttons.
struct CKStopsIn: View {
    @State private var until = Date().addingTimeInterval(300)
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let s = max(0, Int(until.timeIntervalSince(t.date).rounded(.up)))
            Text(String(format: "Stops by itself in %d:%02d", s / 60, s % 60))
                .font(.system(size: CKSize.small).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
        }
    }
}

/// Small red LIVE tag used by every player.
struct CKLiveTag: View {
    var size: CGFloat = 11
    var body: some View {
        Text("LIVE").font(.system(size: size, weight: .heavy)).tracking(0.6)
            .padding(.horizontal, size * 0.6).padding(.vertical, size * 0.28)
            .background(Color(red: 0.88, green: 0.16, blue: 0.2), in: RoundedRectangle(cornerRadius: size * 0.36))
            .foregroundStyle(.white)
    }
}

/// The watched mark, the same everywhere: a gold eye on a dark circle. The purple check only
/// ever means "in your library".
struct CKWatchedEye: View {
    var size: CGFloat = 24
    var body: some View {
        Image(systemName: "eye.fill").font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(Color(red: 0xF5 / 255.0, green: 0xC5 / 255.0, blue: 0x18 / 255.0))
            .frame(width: size, height: size).background(.black.opacity(0.85), in: Circle())
            .accessibilityLabel("Watched")
    }
}
