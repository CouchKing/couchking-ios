import Foundation
#if os(iOS)
import MediaPlayer
import UIKit

/// Lock-screen / Control Center "Now Playing" card and its buttons for the native engine.
/// (AVPlayer gets these from the system by itself; the native engine has to say what is
/// playing and answer the buttons.) Lives only while the native engine is the one playing —
/// `stop()` takes every button handler back out, so the AVPlayer path is left exactly as it was.
final class NowPlayingBridge {
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onSkip: ((Int) -> Void)?       // -1 back / +1 forward, by the profile's seek step
    var onSeek: ((Int) -> Void)?       // absolute, ms

    private var targets: [(MPRemoteCommand, Any)] = []
    private var info: [String: Any] = [:]
    private var active = false
    private var artTask: Task<Void, Never>?
    // what the card was last told — it runs its own clock from there, so it only needs a
    // nudge when something really changes (pause, speed, a jump)
    private var pushedAt: TimeInterval = 0
    private var pushedPos = -1
    private var pushedDur = -1
    private var pushedPlaying = false
    private var pushedRate: Float = 0

    func start(title: String, subtitle: String, artwork: String?, skipSecs: Int) {
        stop()
        active = true
        info = [MPMediaItemPropertyTitle: title,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue]
        if !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        let cc = MPRemoteCommandCenter.shared()
        func add(_ c: MPRemoteCommand, _ h: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            c.isEnabled = true
            targets.append((c, c.addTarget(handler: h)))
        }
        func main(_ work: @escaping () -> Void) { DispatchQueue.main.async(execute: work) }
        add(cc.playCommand) { [weak self] _ in main { self?.onPlay?() }; return .success }
        add(cc.pauseCommand) { [weak self] _ in main { self?.onPause?() }; return .success }
        add(cc.togglePlayPauseCommand) { [weak self] _ in main { self?.onToggle?() }; return .success }
        let step = NSNumber(value: max(5, skipSecs))
        cc.skipForwardCommand.preferredIntervals = [step]
        cc.skipBackwardCommand.preferredIntervals = [step]
        add(cc.skipForwardCommand) { [weak self] _ in main { self?.onSkip?(1) }; return .success }
        add(cc.skipBackwardCommand) { [weak self] _ in main { self?.onSkip?(-1) }; return .success }
        add(cc.changePlaybackPositionCommand) { [weak self] ev in
            guard let e = ev as? MPChangePlaybackPositionCommandEvent, e.positionTime.isFinite else { return .commandFailed }
            let ms = Int(max(0, e.positionTime) * 1000)
            main { self?.onSeek?(ms) }
            return .success
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        // poster on the card — a nicety, never waited on
        if let artwork, let u = URL(string: artwork) {
            artTask = Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: u),
                      let img = UIImage(data: data), !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.active else { return }
                    self.info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
                }
            }
        }
    }

    /// Called a few times a second; only talks to the system when the card would be wrong.
    func update(posMs: Int, durMs: Int, playing: Bool, rate: Float) {
        guard active else { return }
        let now = Date().timeIntervalSince1970
        let expected = pushedPos + (pushedPlaying ? Int((now - pushedAt) * 1000 * Double(pushedRate)) : 0)
        let drifted = pushedPos < 0 || abs(posMs - expected) > 1500
        guard drifted || durMs != pushedDur || playing != pushedPlaying || rate != pushedRate else { return }
        pushedAt = now; pushedPos = posMs; pushedDur = durMs; pushedPlaying = playing; pushedRate = rate
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(posMs) / 1000
        if durMs > 0 { info[MPMediaItemPropertyPlaybackDuration] = Double(durMs) / 1000 }
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? Double(rate) : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(rate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func stop() {
        artTask?.cancel(); artTask = nil
        for (c, t) in targets { c.removeTarget(t) }
        targets = []
        if active { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        active = false
        info = [:]
        pushedPos = -1; pushedDur = -1; pushedAt = 0; pushedPlaying = false; pushedRate = 0
    }

    deinit { for (c, t) in targets { c.removeTarget(t) } }
}
#else
/// Apple TV / Mac never run the native engine — nothing to publish.
final class NowPlayingBridge {
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onSkip: ((Int) -> Void)?
    var onSeek: ((Int) -> Void)?
    func start(title: String, subtitle: String, artwork: String?, skipSecs: Int) {}
    func update(posMs: Int, durMs: Int, playing: Bool, rate: Float) {}
    func stop() {}
}
#endif
