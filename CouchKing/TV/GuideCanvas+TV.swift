import SwiftUI
import ImageIO
#if canImport(UIKit)
import UIKit
#else
import AppKit   // Mac: the UIKit names this file uses are mapped in Mac/GuideCanvasKit+Mac.swift
#endif

// GUIDE V3 (Nov 7) — the iPhone TOUCH port of Android's canvas guide (couchking-tv
// GuideCanvas.kt + GUIDE-V3-SPEC.md): every program cell is painted in ONE draw(_:) pass from
// two camera values (scrollYpx, shiftPx) + a cursor that is pure state — no per-lane scrollers,
// no view churn, so panning both axes is one setNeedsDisplay and the cursor can never desync.
// Drag pans both axes, tap = select + tune, long-press = ★ favorite. On tvOS (Nov 15) the
// SAME canvas is driven by the remote instead: the host feeds arrows/OK straight into the
// dpad* funcs (Android sendKey pattern — zero focus dependence). Row model (Android
// liveRenderGuideRecycler): ★ Favorites FIRST, then 🔴 per-sport LIVE sections from games.json
// (refreshed every 60s, sig-gated, finished games fall off), then the lineup grouped under
// purple uppercase section headers. A fixed-height detail card above the grid shows the
// cursor's channel/title/time/progress + a lazily-fetched description (epgdesc.json, 250ms
// debounce, per-channel cache). Flip `ckUseGuideV3 = false` to fall back to the old GuideGrid
// page + mini-guide strip.

/// A logo decoded once, at the size it is drawn (never the full-size original on every repaint).
func ckSmallLogo(_ d: Data) -> UIImage? {
    guard let cg = PosterArt.decode(d, max: Platform.isTV ? 160 : 96) else { return UIImage(data: d) }
    #if os(macOS)
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    #else
    return UIImage(cgImage: cg)
    #endif
}

/// Master switch: the new canvas guide on the Live TV page + the corner-player guide overlay
/// in the live player. false = the old GuideGrid + side-strip mini guide, untouched.
let ckUseGuideV3 = true

/// Event-feed channel names carry provider junk — "UFC: UFC Fight Night : English
/// 2026-11-07 22:00" → "UFC Fight Night" (Android ckCleanChannelName, AJ Nov 7 "name it
/// properly please").
private let ckCleanNames = NSCache<NSString, NSString>()
func ckCleanChannelName(_ n: String) -> String {
    if let k = ckCleanNames.object(forKey: n as NSString) { return k as String }   // five patterns per name otherwise
    let c = ckCleanNameNow(n)
    ckCleanNames.setObject(c as NSString, forKey: n as NSString)
    return c
}
private func ckCleanNameNow(_ n: String) -> String {
    var s = n
    func rep(_ pat: String, _ with: String) {
        s = s.replacingOccurrences(of: pat, with: with, options: [.regularExpression, .caseInsensitive])
    }
    rep("\\s*[:\\-–]?\\s*\\(?English\\)?(?=\\s|$)", " ")
    rep("\\(?\\d{4}-\\d{2}-\\d{2}[ T]?[\\d:]*\\)?", "")
    rep("^\\(\\d+\\)\\s*", "")
    rep("^(UFC|NFL|NBA|MLB|NHL|NCAAF?B?\\s*\\d*|BOXING\\s*\\d*)\\s*:\\s*", "")
    rep("\\s{2,}", " ")
    s = s.trimmingCharacters(in: .whitespaces)
    while let last = s.last, last == ":" || last == "-" || last == "–" { s.removeLast() }
    return s.trimmingCharacters(in: .whitespaces)
}

// MARK: - model

/// One guide line: a section header band OR a channel lane (Android GuideGrid.GuideRow).
struct CKGuideRow {
    var header: String? = nil
    var channel: LiveChannel? = nil
    var display = ""          // cleaned channel name, computed once at assembly
    init(header: String) { self.header = header }
    init(channel: LiveChannel) { self.channel = channel; display = ckCleanChannelName(channel.name) }
}

struct CKGuideModel {
    var rows: [CKGuideRow] = []
    var favs: Set<String> = []
    var dayStart = 0
    var winEnd = 0
    /// Change signature — the canvas only resubmits (cursor preserved by channel id) when
    /// this moves: day change, fav flip, section flip, a 🔴 game starting/ending.
    var sig = ""

    /// ★ Favorites first, then the 🔴 live sections (`top`), then the lineup under section
    /// headers — Android liveRenderGuideRecycler assemble(). A fav toggle re-sorts instantly
    /// because the host patches guide.favs and this rebuilds (AJ "can that be instant?").
    /// `grouped` (Dec 26, Android 2.0.388 / web guide parity — the iPhone + iPad Live TV page):
    /// every section appears ONCE, in a fixed order — Upcoming near the top, the everyday
    /// sections, then General / More Channels, and Local + 24/7 (`extras`) at the very end.
    static let secWant = ["Upcoming", "Recently Watched", "Sports", "NFL", "NBA", "NHL", "MLB", "News",
                          "Entertainment", "Movies", "Kids", "Documentary", "Lifestyle", "Music", "Faith",
                          "Weather", "Shopping"]
    static let secLast = ["General", "More Channels", "Local", "24/7"]
    static let watchingNow = "Watching now"
    static let recentSec = "Recently Watched"
    /// `recent` (iPhone / iPad Live TV page, Android GuideGrid.withRecent): the last channels watched become the
    /// Recently Watched section, right under Upcoming, in place of the strip that sat above the guide. Up to 8,
    /// never a favorite (those are already on top), and each one keeps its usual place further down too.
    static func build(guide: LiveGuide, top: [CKGuideRow], dayStart: Int, winEnd: Int,
                      grouped: Bool = false, upcoming: [LiveChannel] = [], extras: [LiveChannel] = [],
                      playing: LiveChannel? = nil, recent: [String]? = nil) -> CKGuideModel {
        let favs = Set(guide.favs)
        var rows: [CKGuideRow] = []
        // the guide inside the player: what you are watching is always the first line (Dec 29). It also
        // keeps its usual place further down.
        if let playing {
            rows.append(CKGuideRow(header: watchingNow))
            rows.append(CKGuideRow(channel: (guide.channels + guide.favChannels).first { $0.id == playing.id } ?? playing))
        }
        // favorited channels OUTSIDE the lineup (starred locals): the server ships them WHOLE
        // in favChannels exactly for this — merge before splitting fav/rest, or a starred
        // local saved fine but never showed in ★ Favorites (GuideGrid / Android Nov 14 merge)
        var all = guide.channels
        var seen = Set(all.map(\.id))
        for fc in guide.favChannels where favs.contains(fc.id) && !seen.contains(fc.id) {
            all.append(fc); seen.insert(fc.id)
        }
        let favList = all.filter { favs.contains($0.id) }
        if !favList.isEmpty {
            rows.append(CKGuideRow(header: "★ Favorites"))
            rows += favList.map { CKGuideRow(channel: $0) }
        }
        rows += top
        if grouped {
            var by: [String: [LiveChannel]] = [:]
            var order: [String] = []
            func add(_ c: LiveChannel) {
                let sec = !c.section.isEmpty ? c.section : (!c.genre.isEmpty ? c.genre : "More Channels")
                if by[sec] == nil { order.append(sec) }
                by[sec, default: []].append(c)
            }
            for c in upcoming { add(c) }
            if let recent {
                var byId: [String: LiveChannel] = [:]
                for c in all + extras where byId[c.id] == nil { byId[c.id] = c }
                var ids = recent.map { $0.replacingOccurrences(of: "cklive:", with: "") }
                ids += all.filter { $0.section == recentSec }.map(\.id)      // the server's own
                var got = Set<String>()
                for id in ids where !favs.contains(id) && got.count < 8 {
                    guard let c = byId[id], got.insert(id).inserted else { continue }
                    add(LiveChannel(id: c.id, name: c.name, logo: c.logo, section: recentSec, progs: c.progs))
                }
            }
            for c in all where !favs.contains(c.id) && !(recent != nil && c.section == recentSec) { add(c) }
            for c in extras where !favs.contains(c.id) && !seen.contains(c.id) { add(c) }
            let mid = order.filter { !secWant.contains($0) && !secLast.contains($0) }
            for sec in secWant.filter({ by[$0] != nil }) + mid + secLast.filter({ by[$0] != nil }) {
                rows.append(CKGuideRow(header: sec))
                rows += (by[sec] ?? []).map { CKGuideRow(channel: $0) }
            }
        } else {
        var lastSec = ""
        for c in all where !favs.contains(c.id) {
            let sec = !c.section.isEmpty ? c.section : (!c.genre.isEmpty ? c.genre : "More Channels")
            if sec != lastSec { rows.append(CKGuideRow(header: sec)); lastSec = sec }
            rows.append(CKGuideRow(channel: c))
        }
        }
        var m = CKGuideModel(rows: rows, favs: favs, dayStart: dayStart, winEnd: winEnd)
        m.sig = "\(dayStart)|"
            + rows.map { $0.header ?? ($0.channel?.id ?? "") }.joined(separator: ",")
            + "|" + favs.sorted().joined(separator: ",")
        return m
    }
}

/// What a 🔴 live-game row shows in the cell that is on right now: the score line
/// ("GB 13 – CHI 21 · 4th 3:45") and, when both are known, each team's logo.
struct CKLiveCell: Equatable {
    let title: String, logoA: String, logoB: String
}

// MARK: - the canvas (UIKit, CoreGraphics)

// 10-foot scale: every canvas metric is phone-scale × ckGk — tvOS uses the repo's 1dp = 2pt
// convention (TV.dp), so the drawn guide matches Android GuideCanvas.kt sizes (AJ Nov 15)
#if os(tvOS)
fileprivate let ckGk: CGFloat = 2
#else
fileprivate let ckGk: CGFloat = 1
#endif

/// tvOS d-pad bridge: the SwiftUI focus surface forwards arrows/OK INTO the UIKit canvas —
/// Android's host→sendKey pattern, no focus dependence (AJ Nov 15).
final class GuideCanvasProxy { weak var view: GuideCanvasUIView? }

fileprivate func ckRGB(_ v: Int) -> UIColor {
    UIColor(red: CGFloat((v >> 16) & 255) / 255.0, green: CGFloat((v >> 8) & 255) / 255.0,
            blue: CGFloat(v & 255) / 255.0, alpha: 1)
}
fileprivate func ckBlend(_ a0: UIColor, _ b0: UIColor, _ t: CGFloat) -> UIColor {
    #if os(macOS)
    // AppKit only hands out components for a colour that is already in an RGB space
    let a = a0.usingColorSpace(.sRGB) ?? UIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    let b = b0.usingColorSpace(.sRGB) ?? UIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    #else
    let a = a0, b = b0
    #endif
    var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
    a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
    b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    return UIColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t, blue: ab + (bb - ab) * t, alpha: 1)
}

/// The drawn grid itself. Pure port of GuideCanvas.kt minus the d-pad half (touch only):
/// ruler (date cell + 30-min ticks), section header bands (🔴 headers draw RED #E64545),
/// channel column (logo + ★ name), program cells (live = accent tint, live-in-red-section =
/// red tint, past dimmed, label PINS to the viewport edge while a long cell scrolls past),
/// red now-line. Gestures: pan (both axes, the canvas owns the drag so the page scroller
/// can't steal it), tap = cursor + tune, long-press on the channel's own cell = ★ toggle.
final class GuideCanvasUIView: UIView {
    // callbacks (host wiring — resubmit after a fav patch keeps the star + row order honest)
    var onTune: ((LiveChannel) -> Void)?
    var onFav: ((LiveChannel, Bool) -> Void)?          // desired new state
    var onCursor: ((LiveChannel, LiveProg?) -> Void)?
    // 🔔 REMINDERS (Dec 26, Android GuideCanvas.onProgHold): a hold on a programme that hasn't
    // started asks the host first (true = it set/cleared a reminder).
    // `reminders` holds the ids ("cklive:<channel>:<startMs>") that draw a bell.
    var onProgHold: ((LiveChannel, LiveProg) -> Bool)?
    var reminders: Set<String> = [] { didSet { if reminders != oldValue { setNeedsDisplay() } } }
    // a hold on what is playing (never a ★): the host lists the other channels carrying that
    // game, or says where the favorite hold is
    var onPlayingHold: ((LiveChannel) -> Void)?
    // live score + team logos for the 🔴 rows, by channel id
    var liveCells: [String: CKLiveCell] = [:] { didSet { if liveCells != oldValue { setNeedsDisplay() } } }

    // metrics (phone-scale × ckGk; the old GuideGrid used 4px/min · 56pt rows too)
    let pxPerMin: CGFloat = 4 * ckGk
    let rowH: CGFloat = 56 * ckGk
    let hdrRowH: CGFloat = 26 * ckGk
    #if os(iOS)
    // iPhone / iPad = the Android phone guide, dp for pt (GuideCanvas.kt): 150 channel column with a 34 x 24
    // logo and the name beside it, 28 time strip. A narrow phone gives the column 42% so the lane keeps an hour.
    var chColW: CGFloat { bounds.width >= 358 ? 150 : max(112, floor(bounds.width * 0.42)) }
    let rulerH: CGFloat = 28
    private let logoW: CGFloat = 34, logoH: CGFloat = 24
    #else
    let chColW: CGFloat = 104 * ckGk
    let rulerH: CGFloat = 26 * ckGk
    private let logoW: CGFloat = 24 * ckGk, logoH: CGFloat = 24 * ckGk
    #endif

    // palette = Android GuideCanvas.kt
    private let bgCol = ckRGB(0x0C0B14)
    private let cellBase = ckRGB(0x1C202B)
    private let cellPast = ckRGB(0x15181F)
    private let cellLine = ckRGB(0x2A2F3B)
    private let chColBg = ckRGB(0x13101F)
    private let fgCol = UIColor.white
    private let dimCol = ckRGB(0xA9A5C0)
    private let pastTxt = ckRGB(0x6F6A85)
    private let secCol = ckRGB(0xA08EF0)
    private let secBgCol = ckRGB(0x1B1636)
    private let nowLineCol = ckRGB(0xE94B6A)
    private let redCol = ckRGB(0xE64545)
    private let timeCol = ckRGB(0x8E88AA)
    private let amberCol = ckRGB(0xF5B83D)
    private let amberTxt = ckRGB(0x1B1400)
    private let finalCol = ckRGB(0x3A3557)
    private let soonCol = ckRGB(0x2C2649)    // the time tag on a game that hasn't started
    private let soonTxt = ckRGB(0xC9C2F2)
    var accent = ckRGB(0x7B5BF5) { didSet { setNeedsDisplay() } }

    private let titleFont = UIFont.boldSystemFont(ofSize: 12 * ckGk)
    private let timeFont = UIFont.systemFont(ofSize: 10 * ckGk)
    private let chFont = UIFont.systemFont(ofSize: 12 * ckGk)
    private let secFont = UIFont.boldSystemFont(ofSize: 10 * ckGk)
    private let rulerFont = UIFont.systemFont(ofSize: 11 * ckGk)
    private let pillFont = UIFont.systemFont(ofSize: 9 * ckGk, weight: .heavy)
    private let letterFont = UIFont.boldSystemFont(ofSize: 12 * ckGk)
    private let letterBg = ckRGB(0x2C2649)
    private let letterCol = ckRGB(0xCFC8F0)

    private static let clockFmt: DateFormatter = {
        let f = DateFormatter(); f.timeZone = LiveTV.et; f.dateFormat = "h:mm a"; return f
    }()
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.timeZone = LiveTV.et; f.dateFormat = "EEE M/d"; return f
    }()
    private static func clock(_ ms: Int) -> String {
        clockFmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    // model + geometry
    private(set) var modelSig = ""
    private var rows: [CKGuideRow] = []
    private var favs: Set<String> = []
    private var redRow: [Bool] = []      // rows under a 🔴 header draw live cells RED
    private var rowY: [CGFloat] = [0]    // prefix y of each row (content coords, below ruler)
    private var contentH: CGFloat = 0
    private var dayStart = 0
    private var winEnd = 0

    // cursor (pure state) + camera
    private var cursorChannel: String?
    private var keepRowOnSubmit = false   // set by the ★ long-press; consumed by the next submit
    private var curRow = -1
    private var curEntry = 0
    private var inChannelCol = true
    private var shiftPx: CGFloat = 0     // horizontal camera (px into the timeline)
    private var scrollYpx: CGFloat = 0   // vertical camera (px into the row stack)

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        #else
        backgroundColor = bgCol
        isOpaque = true
        contentMode = .redraw   // rotation / layout changes repaint instead of stretching
        #endif
        #if os(iOS)
        // touch is iPhone-only — tvOS feeds the dpad* funcs instead (AJ Nov 15)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .all   // iPad trackpad / mouse wheel scrolls the guide too
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(onTap(_:))))
        let long = UILongPressGestureRecognizer(target: self, action: #selector(onLong(_:)))
        long.minimumPressDuration = 0.45
        addGestureRecognizer(long)
        // iPad with a mouse / trackpad: a right-click does what a hold does
        let right = UITapGestureRecognizer(target: self, action: #selector(onRight(_:)))
        right.buttonMaskRequired = .secondary
        right.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        addGestureRecognizer(right)
        #endif
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func submit(_ model: CKGuideModel) {
        // Dec 28: a new half hour (same day, clock moved on) slides the page along and keeps
        // your row and place; picking another day still starts at the top.
        let step = model.dayStart - dayStart
        let rolled = dayStart > 0 && step > 0 && step <= 2 * 3_600_000
        var litStart: Int?
        if rolled {
            shiftPx = max(0, shiftPx - CGFloat(step) / 60_000 * pxPerMin)
            if !inChannelCol, rows.indices.contains(curRow), let c = rows[curRow].channel,
               c.progs.indices.contains(curEntry) { litStart = c.progs[curEntry].s }
        } else if step != 0 { shiftPx = 0; scrollYpx = 0; curEntry = 0; inChannelCol = true; travelMs = -1 }
        dayStart = model.dayStart; winEnd = model.winEnd
        modelSig = model.sig
        // keepRowIndex (AJ Nov 15 "it brings my cursor all the way up there with it"): a ★
        // toggle moves the CHANNEL into Favorites but the PERSON stays on the row where they
        // were — id-tracking (default) is for refreshes, where following the channel is right.
        // Only honored when the favs set really moved (a gated double-fire leaves no resubmit).
        let keepIdx = keepRowOnSubmit && model.favs != favs
        keepRowOnSubmit = false
        rows = model.rows; favs = model.favs
        redRow = []; rowY = [0]
        var red = false
        for r in rows {
            if let h = r.header { red = h.hasPrefix("🔴") }
            redRow.append(red)
            rowY.append(rowY[rowY.count - 1] + (r.channel != nil ? rowH + 2 * ckGk : hdrRowH))
        }
        contentH = rowY[rowY.count - 1]
        // cursor follows the channel by id across resubmits (fav re-sort, 🔴 section swap)
        // (still on the same line = stay: a channel can be on more than one, "Watching now" on top)
        if !keepIdx, let keep = cursorChannel,
           !(rows.indices.contains(curRow) && rows[curRow].channel?.id == keep) {
            let from = rows.first?.header == CKGuideModel.watchingNow ? 2 : 0
            if let idx = rows.indices.first(where: { $0 >= from && rows[$0].channel?.id == keep })
                ?? rows.firstIndex(where: { $0.channel?.id == keep }) { curRow = idx }
        }
        if !rows.indices.contains(curRow) || rows[curRow].channel == nil {
            curRow = rows.firstIndex(where: { $0.channel != nil }) ?? 0
            inChannelCol = true
        }
        cursorChannel = rows.indices.contains(curRow) ? rows[curRow].channel?.id : nil
        if let s = litStart, !inChannelCol, rows.indices.contains(curRow), let c = rows[curRow].channel {
            // same show if it is still on the page, else whatever took its place
            curEntry = entryAtTime(c, max(s, dayStart + 60_000))
            travelMs = entryStart(c, curEntry)
        }
        clampCamera()
        notifyCursor()
        setNeedsDisplay()
    }

    /// JUMP TO (Dec 26): bring a section's header band to the top of the grid and put the cursor
    /// on its first channel, so the detail card follows.
    func jump(toHeader h: String) {
        guard let i = rows.firstIndex(where: { $0.header == h }) else { return }
        scrollYpx = min(max(0, rowY[i]), maxScrollY)
        let n = nextChannelRow(i, 1)
        if n >= 0 {
            curRow = n; cursorChannel = rows[n].channel?.id
            inChannelCol = true
            notifyCursor()
        }
        setNeedsDisplay()
    }
    /// One screen of time earlier (-1) or later (1).
    func slide(_ dir: Int) {
        let half = 30 * pxPerMin, lane = max(120, bounds.width - chColW)
        shiftPx = min(max(0, shiftPx + CGFloat(dir) * max(half, floor(lane * 0.8 / half) * half)), maxShift)
        setNeedsDisplay()
    }
    /// Back to what is on now.
    func goNow() { shiftPx = 0; travelMs = -1; setNeedsDisplay() }
    /// Section titles in grid order (the Jump To list).
    var headers: [String] { rows.compactMap { $0.header } }

    #if os(macOS)
    override func layout() {
        super.layout()
        clampCamera()
        setNeedsDisplay()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        clampCamera()
        setNeedsDisplay()
    }
    #endif

    // ── mapping ──
    private var timelinePx: CGFloat { CGFloat(winEnd - dayStart) / 60_000 * pxPerMin }
    private var maxShift: CGFloat { max(0, timelinePx - (bounds.width - chColW)) }
    private var maxScrollY: CGFloat { max(0, contentH - (bounds.height - rulerH)) }
    private func xOfTime(_ t: Int) -> CGFloat { chColW + CGFloat(t - dayStart) / 60_000 * pxPerMin - shiftPx }
    private func viewLeftMs() -> Int { dayStart + Int(shiftPx / pxPerMin) * 60_000 }
    private func clampCamera() {
        shiftPx = min(max(0, shiftPx), maxShift)
        scrollYpx = min(max(0, scrollYpx), maxScrollY)
    }

    /// The row whose band holds content-y `y` (rows.count when past the end). rowY only ever grows, so this
    /// is a halving search: with Local and 24/7 the guide is ~8,000 rows and this runs on every frame.
    private func rowAt(_ y: CGFloat) -> Int {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rowY[mid + 1] > y { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    private func entryAtTime(_ c: LiveChannel, _ t: Int) -> Int {
        guard !c.progs.isEmpty else { return 0 }
        for (i, p) in c.progs.enumerated() where p.e > t { return i }
        return c.progs.count - 1
    }
    private func nowProg(_ c: LiveChannel) -> LiveProg? {
        let n = LiveTV.nowMs()
        return c.progs.first { $0.s <= n && $0.e > n }
    }
    private func notifyCursor() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        let p = inChannelCol ? nowProg(c) : (c.progs.indices.contains(curEntry) ? c.progs[curEntry] : nil)
        let cb = onCursor
        // async: submits run inside SwiftUI view updates — never mutate state mid-update
        DispatchQueue.main.async { cb?(c, p) }
    }

    /// While the grid is moving, the card above follows about 8 times a second, not on every row that passes.
    private var cursorDue = false
    private func notifyCursorSoon() {
        guard !cursorDue else { return }
        cursorDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.cursorDue = false
            self?.notifyCursor()
        }
    }

    // ── touch (iOS only): drag pans BOTH axes (the canvas owns the gesture, same job as
    // Android's requestDisallowInterceptTouchEvent — the page scroller can't steal vertical
    // drags), tap = cursor + tune, long-press = ★ toggle ──
    #if os(iOS)
    /// ONE DIRECTION PER DRAG (Dec 31, "scrolling is odd"): the drag used to move both ways at once, so going
    /// down the channels also slid the times away from now, and a flick drifted sideways. The way the finger
    /// first moves picks the direction (0 = not picked yet, 1 = through time, 2 = through channels) and the
    /// drag and its glide stay on it until the finger lifts.
    private var panAxis = 0
    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        if g.state == .began { stopFling(); stoppedFling = false; panAxis = 0 }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if panAxis == 0 {
            let v = g.velocity(in: self)
            let ax = abs(v.x) + abs(v.y) > 0 ? v : t
            if abs(ax.x) + abs(ax.y) > 0 { panAxis = abs(ax.x) > abs(ax.y) ? 1 : 2 }
        }
        if panAxis == 1 { pan(t.x, 0) } else if panAxis == 2 { pan(0, t.y) }
        if g.state == .ended {
            let v = g.velocity(in: self)
            startFling(CGPoint(x: panAxis == 1 ? v.x : 0, y: panAxis == 2 ? v.y : 0))
        }
    }
    private func pan(_ dx: CGFloat, _ dy: CGFloat) {
        shiftPx = min(max(0, shiftPx - dx), maxShift)
        scrollYpx = min(max(0, scrollYpx - dy), maxScrollY)
        syncCursorToCamera()
        setNeedsDisplay()
    }

    // GLIDE after a flick, like every other list on the phone (it used to stop dead under the finger)
    private var flingV = CGPoint.zero
    private var flingLink: CADisplayLink?
    private var stoppedFling = false
    private func startFling(_ v: CGPoint) {
        stopFling()
        flingV = v
        guard max(abs(flingV.x), abs(flingV.y)) > 120 else { return }
        let l = CADisplayLink(target: self, selector: #selector(flingStep(_:)))
        l.add(to: .main, forMode: .common)
        flingLink = l
    }
    private func stopFling() { flingLink?.invalidate(); flingLink = nil }
    @objc private func flingStep(_ l: CADisplayLink) {
        let dt = min(0.05, max(0.001, l.targetTimestamp - l.timestamp))
        let x0 = shiftPx, y0 = scrollYpx
        pan(flingV.x * dt, flingV.y * dt)
        let k = CGFloat(pow(0.998, dt * 1000))     // the system's normal scroll slow-down
        flingV.x *= k; flingV.y *= k
        if max(abs(flingV.x), abs(flingV.y)) < 15 || (shiftPx == x0 && scrollYpx == y0) { stopFling() }
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stoppedFling = flingLink != nil
        stopFling()
        super.touchesBegan(touches, with: event)
    }
    override func willMove(toWindow w: UIWindow?) {
        super.willMove(toWindow: w)
        if w == nil { stopFling() }     // the display link holds on to this view until it is stopped
    }
    #endif
    #if os(iOS) || os(macOS)

    /// PHONE-ONLY (Nov 27, "scrolling the guide the program info doesn't change"): on tvOS
    /// every d-pad move goes through moveRow/notifyCursor so the detail card follows the
    /// cursor. Touch panning only moved the CAMERA (shiftPx/scrollYpx) — the cursor was never
    /// touched, so the detail card sat on the first row forever. After each pan, re-aim the
    /// cursor at the topmost visible channel row + the entry under the viewport's left edge,
    /// and notify only when it actually moved. tvOS is untouched by construction: this lives
    /// inside `#if os(iOS)` and the pan recognizer is never installed on tvOS.
    private func syncCursorToCamera() {
        // the first channel row that is WHOLLY in view (Android Nov 27): a row cut off by the top edge used to
        // take the highlight, so it sat half off the screen while scrolling
        var found = rowAt(scrollYpx)
        while found < rows.count, rows[found].channel == nil || rowY[found] < scrollYpx { found += 1 }
        guard found < rows.count, let c = rows[found].channel else { return }
        let entry = entryAtTime(c, viewLeftMs() + 60_000)
        if found == curRow && !inChannelCol && entry == curEntry { return }
        curRow = found; cursorChannel = c.id
        inChannelCol = false
        curEntry = entry
        travelMs = entryStart(c, entry)
        notifyCursorSoon()
    }
    #endif
    #if os(iOS)
    @objc private func onTap(_ g: UITapGestureRecognizer) {
        if stoppedFling { stoppedFling = false; return }   // a touch on a gliding guide only stops it
        let p = g.location(in: self)
        tapAt(p.x, p.y, tune: true)
    }
    @objc private func onLong(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let p = g.location(in: self)
        guard tapAt(p.x, p.y, tune: false),
              rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        hold(c)
    }
    @objc private func onRight(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        guard tapAt(p.x, p.y, tune: false),
              rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        hold(c)
    }
    #endif
    #if os(iOS) || os(macOS)

    /// Map a touch point to the cursor (row + entry); optionally tune. false = header/gap band.
    @discardableResult
    private func tapAt(_ x: CGFloat, _ y: CGFloat, tune: Bool) -> Bool {
        guard y >= rulerH, !rows.isEmpty else { return false }
        let cy = y - rulerH + scrollYpx
        let found = rowAt(cy)
        guard cy >= 0, found < rows.count, let c = rows[found].channel else { return false }
        curRow = found; cursorChannel = c.id
        inChannelCol = x < chColW
        if !inChannelCol {
            let t = viewLeftMs() + Int((x - chColW) / pxPerMin * 60_000)
            curEntry = entryAtTime(c, t)
            travelMs = entryStart(c, curEntry)   // travel axis follows the tap (Android tapAt)
        }
        if tune { notifyCursor() } else { notifyCursorSoon() }   // pointer moving over the grid (Mac)
        setNeedsDisplay()
        if tune, let ch = rows[curRow].channel { onTune?(ch) }
        return true
    }
    #endif

    // ── Mac pointer: the wheel / trackpad pans both axes (shift + wheel = sideways), the cell
    // under the pointer becomes the cursor so the detail card follows it, click = watch,
    // right-click on the channel's own cell = ★ favorite ──
    #if os(macOS)
    override var isFlipped: Bool { true }            // top-left origin, same as the phone canvas
    override var acceptsFirstResponder: Bool { true }
    /// The arrow keys work as soon as the guide is there, without a click first (never out of a text box).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, !(w.firstResponder is NSText) else { return }
            w.makeFirstResponder(self)
        }
    }
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }
    override func scrollWheel(with e: NSEvent) {
        var dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if !e.hasPreciseScrollingDeltas { dx *= 14; dy *= 14 }
        if e.modifierFlags.contains(.shift) && dx == 0 { dx = dy; dy = 0 }
        shiftPx = min(max(0, shiftPx - dx), maxShift)
        scrollYpx = min(max(0, scrollYpx - dy), maxScrollY)
        let p = convert(e.locationInWindow, from: nil)
        if !hover(p) { setNeedsDisplay() }
    }
    override func mouseMoved(with e: NSEvent) { hover(convert(e.locationInWindow, from: nil)) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        tapAt(p.x, p.y, tune: true)
    }
    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard tapAt(p.x, p.y, tune: false),
              rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        hold(c)
    }
    /// Arrow keys walk the grid like the TV remote; Return watches.
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 126: dpadVertical(-1)
        case 125: dpadVertical(1)
        case 123: dpadLeft()
        case 124: dpadRight()
        case 36, 76: dpadSelect()
        default: super.keyDown(with: e)
        }
    }
    /// Put the cursor on whatever is under the pointer; true when it moved (and repainted).
    @discardableResult
    private func hover(_ p: CGPoint) -> Bool {
        guard bounds.contains(p), p.y >= rulerH, !rows.isEmpty else { return false }
        let cy = p.y - rulerH + scrollYpx
        guard let found = rows.indices.first(where: { cy >= rowY[$0] && cy < rowY[$0 + 1] }),
              let c = rows[found].channel else { return false }
        let col = p.x < chColW
        let entry = col ? curEntry : entryAtTime(c, viewLeftMs() + Int((p.x - chColW) / pxPerMin * 60_000))
        if found == curRow && col == inChannelCol && entry == curEntry { return false }
        return tapAt(p.x, p.y, tune: false)
    }
    #endif

    /// Where the cursor sits — the Apple TV Live page hands the remote back to the buttons around
    /// the grid when it is pushed past an edge.
    var cursorAtTop: Bool { nextChannelRow(curRow, -1) < 0 }
    var cursorInChannelColumn: Bool { inChannelCol }

    // ── tvOS d-pad (Android GuideCanvas.sendKey port, AJ Nov 15): the host's focus surface
    // feeds arrows/OK straight in. ↑/↓ hop channel rows (headers skipped), ←/→ walk entries
    // (← past the first entry = the channel column), the camera follows the cursor ──
    private var travelMs = -1   // travel axis: the time ↑/↓ keeps you at (AOSP/Kodi)

    func dpadVertical(_ dir: Int) {
        let nxt = nextChannelRow(curRow, dir)
        guard nxt >= 0 else { return }   // top/bottom edge: stay put (overlay has no escape-up)
        moveRow(nxt)
    }
    func dpadLeft() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel, !inChannelCol else { return }
        if curEntry > 0 { curEntry -= 1; travelMs = entryStart(c, curEntry); ensureEntryVisible() }
        else { inChannelCol = true }
        notifyCursor(); setNeedsDisplay()
    }
    func dpadRight() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        if inChannelCol {
            inChannelCol = false
            curEntry = entryAtTime(c, viewLeftMs() + 60_000)
            travelMs = entryStart(c, curEntry)
        } else if curEntry < entryCount(c) - 1 {
            curEntry += 1; travelMs = entryStart(c, curEntry)
        }
        ensureEntryVisible(); notifyCursor(); setNeedsDisplay()
    }
    /// OK: tune the cursored channel (the host decides fullscreen-vs-retune, like onTap).
    func dpadSelect() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        onTune?(c)
    }
    /// Long-press OK / ⏯: ★ toggle on the channel column — the resubmit keeps the ROW, not the
    /// channel (AJ Nov 15). On a programme it is never a ★ (see hold).
    func dpadFav() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        hold(c)
    }

    /// A hold (touch long-press / right-click / long OK): on a programme that hasn't started —
    /// or anywhere on an Upcoming game row — it is a 🔔 reminder toggle where the host has
    /// reminders. ★ ONLY ON THE CHANNEL (AJ Dec 30: "so i dont accidentally add a channel to
    /// favorites when i hold down on a game trying to see the other channels games are on"):
    /// the channel's own cell = ★ favorite; what is playing = the host's list of the other
    /// channels carrying that game, never a favorite.
    private func hold(_ c: LiveChannel) {
        let now = LiveTV.nowMs()
        let up = c.section == "Upcoming"
        let tgt: LiveProg? = up ? c.progs.last
            : (!inChannelCol && c.progs.indices.contains(curEntry) ? c.progs[curEntry] : nil)
        if let tgt, tgt.s > now, onProgHold?(c, tgt) == true { setNeedsDisplay(); return }
        guard inChannelCol && !up else { onPlayingHold?(c); return }
        keepRowOnSubmit = true   // the ★ resubmit keeps the ROW, not the channel (AJ Nov 15)
        onFav?(c, !favs.contains(c.id))
    }

    private func nextChannelRow(_ from: Int, _ dir: Int) -> Int {
        var i = from + dir
        while rows.indices.contains(i) { if rows[i].channel != nil { return i }; i += dir }
        return -1
    }
    private func moveRow(_ target: Int) {
        curRow = target
        cursorChannel = rows.indices.contains(target) ? rows[target].channel?.id : nil
        if !inChannelCol, rows.indices.contains(target), let c = rows[target].channel {
            // travel axis (AOSP): land on the entry at the time you were browsing
            curEntry = entryAtTime(c, travelMs > 0 ? travelMs : viewLeftMs() + 60_000)
        }
        ensureRowVisible(); notifyCursor(); setNeedsDisplay()
    }
    private func ensureRowVisible() {
        guard rows.indices.contains(curRow) else { return }
        let viewH = max(1, bounds.height - rulerH)
        let top = rowY[curRow], bot = rowY[curRow + 1]
        // keep one row of context above when possible
        if top - scrollYpx < rowH / 2 { scrollYpx = max(0, top - rowH - 2 * ckGk) }
        else if bot - scrollYpx > viewH { scrollYpx = min(bot - viewH, max(0, contentH - viewH)) }
    }
    private func ensureEntryVisible() {
        guard rows.indices.contains(curRow), let c = rows[curRow].channel else { return }
        let laneW = max(1, bounds.width - chColW)
        let l = xOfTime(entryStart(c, curEntry)) + shiftPx - chColW   // absolute px
        let r = xOfTime(entryEnd(c, curEntry)) + shiftPx - chColW
        var target = shiftPx
        if r - shiftPx > laneW { target = r - l >= laneW ? l : r - laneW }
        if l - target < 0 { target = l }
        shiftPx = min(max(0, target), maxShift)
    }
    // gap-as-entry: a channel with no progs gets ONE full-span synthetic entry (Android)
    private func entryCount(_ c: LiveChannel) -> Int { c.progs.isEmpty ? 1 : c.progs.count }
    private func entryStart(_ c: LiveChannel, _ i: Int) -> Int {
        guard !c.progs.isEmpty else { return dayStart }
        return max(c.progs[min(max(i, 0), c.progs.count - 1)].s, dayStart)
    }
    private func entryEnd(_ c: LiveChannel, _ i: Int) -> Int {
        guard !c.progs.isEmpty else { return winEnd }
        return min(c.progs[min(max(i, 0), c.progs.count - 1)].e, winEnd)
    }

    /// The look that follows the Android phone guide; Apple TV and Mac keep their own.
    #if os(iOS)
    private let touchLook = true
    #else
    private let touchLook = false
    #endif

    // ── logos: async decode → cache → setNeedsDisplay (Android logoFor) ──
    private var logos: [String: UIImage] = [:]
    private var logoPending = Set<String>()
    private var noLogo = Set<String>()      // the logo didn't load: the channel gets its letter
    private func logoFor(_ c: LiveChannel) -> UIImage? {
        if let img = logos[c.id] { return img }
        guard !logoPending.contains(c.id), !c.logo.isEmpty, let u = URL(string: c.logo) else { return nil }
        logoPending.insert(c.id)
        if logos.count > 400 { logos.removeAll(); logoPending = [c.id] }
        let id = c.id
        Task { [weak self] in
            let img = (try? await URLSession.shared.data(from: u).0).flatMap { ckSmallLogo($0) }
            await MainActor.run {
                guard let self else { return }
                if let img { self.logos[id] = img } else { self.noLogo.insert(id) }
                self.setNeedsDisplay()
            }
        }
        return nil
    }

    // ── team logos for the live-score cells: by URL, same async decode → cache → repaint ──
    private var urlLogos: [String: UIImage] = [:]
    private var urlPending = Set<String>()
    private func urlLogo(_ u: String) -> UIImage? {
        if let img = urlLogos[u] { return img }
        guard !u.isEmpty, !urlPending.contains(u), let url = URL(string: u) else { return nil }
        urlPending.insert(u)
        if urlLogos.count > 200 { urlLogos.removeAll(); urlPending = [u] }
        Task { [weak self] in
            guard let d = try? await URLSession.shared.data(from: url).0, let img = ckSmallLogo(d) else { return }
            await MainActor.run {
                guard let self else { return }
                self.urlLogos[u] = img
                self.setNeedsDisplay()
            }
        }
        return nil
    }
    private func textW(_ s: String, _ font: UIFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    // ── text: single line, tail-truncated, inside a rect ──
    private static let oneLine: NSParagraphStyle = {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p
    }()
    private func drawText(_ s: String, in rect: CGRect, font: UIFont, color: UIColor) {
        guard rect.width > 4 else { return }
        let para = Self.oneLine
        (s as NSString).draw(with: rect,
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para],
                             context: nil)
    }

    // ── draw (the whole guide, every frame, visible rows only) ──
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), !rows.isEmpty else { return }
        let now = LiveTV.nowMs()
        let w = bounds.width, h = bounds.height
        #if os(iOS)
        // paint on whole screen pixels: a glide leaves the camera between two, which made the words shimmer
        let rawX = shiftPx, rawY = scrollYpx, px = max(1, contentScaleFactor)
        shiftPx = (rawX * px).rounded() / px; scrollYpx = (rawY * px).rounded() / px
        defer { shiftPx = rawX; scrollYpx = rawY }
        #endif
        let cellLive = ckBlend(cellBase, accent, 0.20)
        // 🔴 live-sports rows read RED, not accent — "so they know this is live now" (AJ Nov 7)
        let cellLiveRed = ckBlend(cellBase, redCol, 0.30)
        let cellFocus = ckBlend(cellBase, accent, 0.60)
        let focusStroke = ckBlend(accent, .white, 0.45)
        ctx.setFillColor(bgCol.cgColor); ctx.fill(bounds)

        // ── ruler: date cell (tracks the pan across midnight) + 30-min ticks ──
        ctx.setFillColor(secBgCol.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: chColW, height: rulerH))
        let leftMs = viewLeftMs()
        drawText(Self.dayFmt.string(from: Date(timeIntervalSince1970: Double(leftMs) / 1000)),
                 in: CGRect(x: 8 * ckGk, y: (rulerH - 14 * ckGk) / 2, width: chColW - 12 * ckGk, height: 14 * ckGk),
                 font: rulerFont, color: fgCol)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: chColW, y: 0, width: w - chColW, height: rulerH))
        var tick = dayStart - dayStart % 1_800_000
        while tick < winEnd {
            let x = xOfTime(tick)
            if x > w { break }
            if x + 80 * ckGk > chColW {
                drawText(Self.clock(tick), in: CGRect(x: x + 4 * ckGk, y: (rulerH - 13 * ckGk) / 2 + 0.5 * ckGk, width: 76 * ckGk, height: 13 * ckGk),
                         font: rulerFont, color: dimCol)
            }
            tick += 1_800_000
        }
        ctx.restoreGState()

        // ── rows (visible window only) ──
        let viewTop = scrollYpx, viewBot = scrollYpx + (h - rulerH)
        var i = rowAt(viewTop)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: rulerH, width: w, height: h - rulerH))
        while i < rows.count && rowY[i] < viewBot {
            let y0 = rowY[i] - scrollYpx + rulerH
            let row = rows[i]
            if let hdr = row.header {   // section header band (🔴 live sections draw RED)
                ctx.setFillColor(secBgCol.cgColor)
                ctx.fill(CGRect(x: 0, y: y0, width: w, height: hdrRowH - 2 * ckGk))
                drawText(hdr.uppercased(), in: CGRect(x: 8 * ckGk, y: y0 + 6 * ckGk, width: w - 16 * ckGk, height: 13 * ckGk),
                         font: secFont, color: hdr.hasPrefix("🔴") ? redCol : secCol)
                i += 1; continue
            }
            guard let c = row.channel else { i += 1; continue }
            let focusRow = i == curRow
            // channel cell
            let chRect = CGRect(x: ckGk, y: y0, width: chColW - 3 * ckGk, height: rowH)
            let chPath = UIBezierPath(roundedRect: chRect, cornerRadius: 6 * ckGk)
            (focusRow && inChannelCol ? cellFocus : chColBg).setFill()
            chPath.fill()
            if focusRow && inChannelCol {
                focusStroke.setStroke(); chPath.lineWidth = 2 * ckGk; chPath.stroke()
            }
            var tx: CGFloat = 7 * ckGk
            let box = CGRect(x: tx, y: y0 + (rowH - logoH) / 2, width: logoW, height: logoH)
            if let bm = logoFor(c), bm.size.width > 0, bm.size.height > 0 {
                // keep the logo's shape (Android): wide ones (MSNBC, ESPN) were squeezed into a square
                let k = min(box.width / bm.size.width, box.height / bm.size.height)
                let dw = bm.size.width * k, dh = bm.size.height * k
                bm.draw(in: CGRect(x: box.midX - dw / 2, y: box.midY - dh / 2, width: dw, height: dh))
            } else if touchLook, c.logo.isEmpty || noLogo.contains(c.id) {
                // no logo: its first letter on a tile, not a hole (Android)
                let tile = CGRect(x: box.midX - logoH / 2, y: box.minY, width: logoH, height: logoH)
                letterBg.setFill()
                UIBezierPath(roundedRect: tile, cornerRadius: 6 * ckGk).fill()
                let ch = row.display.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "\u{2022}"
                let lw = textW(ch, letterFont)
                drawText(ch, in: CGRect(x: tile.midX - lw / 2, y: tile.midY - 8 * ckGk, width: lw + 2, height: 16 * ckGk),
                         font: letterFont, color: letterCol)
            }
            // iPhone / iPad: every name starts at the same place, logo or not (Android)
            if touchLook { tx += logoW + 5 } else if !c.logo.isEmpty { tx += 30 * ckGk }
            let nm = (favs.contains(c.id) ? "★ " : "") + row.display
            drawText(nm, in: CGRect(x: tx, y: y0 + rowH / 2 - 8 * ckGk, width: chColW - tx - 6 * ckGk, height: 16 * ckGk),
                     font: chFont, color: fgCol)
            // programme cells (clipped to the lane)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: chColW, y: rulerH, width: w - chColW, height: h - rulerH))
            let red = redRow.indices.contains(i) && redRow[i]
            if c.progs.isEmpty {
                // gap-as-entry: a channel with no listings gets ONE full-span filler cell
                drawCell(x0: xOfTime(dayStart), x1: xOfTime(winEnd), y0: y0, title: "Live programming",
                         startMs: dayStart, live: red, past: false,
                         focused: focusRow && !inChannelCol, showTime: false, red: red,
                         cellLive: cellLive, cellLiveRed: cellLiveRed, cellFocus: cellFocus, focusStroke: focusStroke)
            } else {
                for (pi, p) in c.progs.enumerated() {
                    if p.e <= dayStart || p.s >= winEnd { continue }
                    let x0 = xOfTime(max(p.s, dayStart))
                    let x1 = xOfTime(min(p.e, winEnd))
                    if x1 < chColW { continue }
                    if x0 > w { break }
                    let liveNow = p.s <= now && p.e > now
                    var title = p.t
                    var teams: CKLiveCell? = nil
                    var soonLogos: [String] = []
                    if p.s > now, !reminders.isEmpty, reminders.contains(LiveTV.progRemID(c, p)) {
                        title = "🔔 " + p.t   // a reminder is set on this programme
                    } else if p.t.hasPrefix("📅 ") {
                        // Upcoming rows: the lead-in cell is a time tag + the two teams. The tag is worked
                        // out here, every frame, so "Tomorrow" turns into "Today" and the last hour counts down.
                        let body = String(p.t.dropFirst(2))
                        let who = body.range(of: " \u{00B7} ").map { String(body[$0.upperBound...]) } ?? body
                        let tag = p.e > now && p.e - now <= 3_600_000
                            ? "Starts in \((p.e - now + 59_999) / 60_000) min" : LiveTV.whenTag(p.e, now: now)
                        title = "📅 " + tag + " \u{00B7} " + who
                        soonLogos = p.lg
                        // …and carries the bell too — the game's own cell is usually off-screen
                        if !reminders.isEmpty, let g = c.progs.last, g.s > now, reminders.contains(LiveTV.progRemID(c, g)) {
                            title = "🔔 " + title
                        }
                    } else if red && liveNow, let lc = liveCells[c.id] {
                        title = "🔴 " + lc.title   // live score rides the cell that is on right now
                        teams = lc
                    }
                    drawCell(x0: x0, x1: x1, y0: y0, title: title, startMs: p.s,
                             live: liveNow, past: p.e <= now,
                             focused: focusRow && !inChannelCol && pi == curEntry, showTime: true, red: red,
                             cellLive: cellLive, cellLiveRed: cellLiveRed, cellFocus: cellFocus, focusStroke: focusStroke,
                             teams: teams, soonLogos: soonLogos)
                }
            }
            ctx.restoreGState()
            i += 1
        }
        ctx.restoreGState()

        // ── now line across the grid ──
        let nowX = xOfTime(now)
        if nowX >= chColW && nowX <= w {
            if touchLook {
                // Android: solid in the time strip, see-through over the rows (it ran straight through names and scores)
                ctx.setFillColor(nowLineCol.cgColor)
                ctx.fill(CGRect(x: nowX, y: rulerH - 8, width: 2, height: 8))
                ctx.setFillColor(nowLineCol.withAlphaComponent(1.0 / 3).cgColor)
                ctx.fill(CGRect(x: nowX, y: rulerH, width: 2, height: h - rulerH))
            } else {
                ctx.setFillColor(nowLineCol.cgColor)
                ctx.fill(CGRect(x: nowX, y: rulerH, width: 2 * ckGk, height: h - rulerH))
            }
        }
    }

    private func drawCell(x0: CGFloat, x1: CGFloat, y0: CGFloat, title: String, startMs: Int,
                          live: Bool, past: Bool, focused: Bool, showTime: Bool, red: Bool,
                          cellLive: UIColor, cellLiveRed: UIColor, cellFocus: UIColor, focusStroke: UIColor,
                          teams: CKLiveCell? = nil, soonLogos: [String] = []) {
        let l = x0 + ckGk, r = x1 - ckGk
        guard r - l >= 3 * ckGk else { return }
        let rect = CGRect(x: l, y: y0, width: r - l, height: rowH)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 6 * ckGk)
        let fill: UIColor = focused ? cellFocus : live ? (red ? cellLiveRed : cellLive) : past ? cellPast : cellBase
        fill.setFill(); path.fill()
        (focused ? focusStroke : cellLine).setStroke()
        path.lineWidth = (focused ? 2 : 1) * ckGk
        path.stroke()
        guard r - l >= 52 * ckGk else { return }
        // LABEL PINNING (Kodi): text starts at the viewport edge while the cell hangs off-left
        let textL = max(l, chColW) + 6 * ckGk
        let avail = r - textL - 6 * ckGk
        guard avail >= 30 * ckGk else { return }
        let titleCol = focused || live ? fgCol : past ? pastTxt : dimCol
        // LIVE SCORE CELLS ("🔴 GB 13 – CHI 21 · 4th 3:45"): the dot becomes a state pill so
        // live / halftime / final read differently at a glance, and each team's logo sits right
        // before ITS OWN name + score.
        var t = title, tL = textL, tAvail = avail, line2 = showTime && title != "On all day"
        var clockLine: String? = nil
        if title.hasPrefix("📅 ") || title.hasPrefix("🔔 📅 ") {
            // A GAME THAT HASN'T STARTED ("📅 Tomorrow 12:00 PM · Drexel Dragons vs William & Mary Tribe"):
            // the time is a tag, then each team's logo before its full name. No second line.
            let bell = title.hasPrefix("🔔 ")
            t = String(title.dropFirst(bell ? 4 : 2))
            line2 = false
            if let k = t.range(of: " \u{00B7} ") {
                let pill = (bell ? "🔔 " : "") + String(t[..<k.lowerBound])
                t = String(t[k.upperBound...])
                let count = pill.contains("Starts in")
                let pw = textW(pill, pillFont) + 12 * ckGk
                if tAvail > pw + 36 * ckGk {
                    (count ? accent : soonCol).setFill()
                    UIBezierPath(roundedRect: CGRect(x: tL, y: y0 + 9 * ckGk, width: pw, height: 15 * ckGk),
                                 cornerRadius: 7.5 * ckGk).fill()
                    drawText(pill, in: CGRect(x: tL + 6 * ckGk, y: y0 + 11 * ckGk, width: pw - 6 * ckGk, height: 12 * ckGk),
                             font: pillFont, color: count ? fgCol : soonTxt)
                    tL += pw + 6 * ckGk; tAvail -= pw + 6 * ckGk
                } else if bell { t = "🔔 " + t }
            }
            // logos only when both names fit beside them; otherwise the plain "A vs B" text
            if soonLogos.count == 2, let cut = t.range(of: " vs "),
               tAvail > textW(t, titleFont) + 2 * 23 * ckGk + 12 * ckGk {
                drawTeams([(soonLogos[0], String(t[..<cut.lowerBound]) + "  vs"), (soonLogos[1], String(t[cut.upperBound...]))],
                          x: &tL, room: &tAvail, y0: y0, gap: 7 * ckGk, color: titleCol)
                t = ""
            }
        } else if title.hasPrefix("🔴 ") {
            t = String(title.dropFirst(2))
            let low = t.lowercased()
            let pill: String, pc: UIColor, ptc: UIColor
            if low.contains("halftime") || low.hasSuffix("half") { pill = "HALFTIME"; pc = amberCol; ptc = amberTxt }
            else if low.contains("end of") || low.contains("intermission") || low.contains("delay") { pill = "BREAK"; pc = amberCol; ptc = amberTxt }
            else if low.contains("final") { pill = "FINAL"; pc = finalCol; ptc = fgCol }
            else { pill = "LIVE"; pc = redCol; ptc = fgCol }
            let pw = textW(pill, pillFont) + 12 * ckGk
            // a short block (Android): both teams' numbers matter more than the clock, so the clock moves to
            // the second line; with no room for the tag either, the red block says it is live
            var noPill = false
            if let dot = t.range(of: " \u{00B7} "), textW(t, titleFont) > tAvail - pw - 6 * ckGk {
                let tail = String(t[dot.upperBound...]), tl = tail.lowercased()
                if tl != "final" && tl != "halftime" { clockLine = tail }
                t = String(t[..<dot.lowerBound])
                noPill = textW(t, titleFont) > tAvail - pw - 6 * ckGk
            }
            if !noPill && tAvail > pw + 40 * ckGk {
                pc.setFill()
                UIBezierPath(roundedRect: CGRect(x: tL, y: y0 + 9 * ckGk, width: pw, height: 15 * ckGk),
                             cornerRadius: 7.5 * ckGk).fill()
                drawText(pill, in: CGRect(x: tL + 6 * ckGk, y: y0 + 11 * ckGk, width: pw - 6 * ckGk, height: 12 * ckGk),
                         font: pillFont, color: ptc)
                tL += pw + 6 * ckGk; tAvail -= pw + 6 * ckGk
            }
            if let ct = teams, !ct.logoA.isEmpty, !ct.logoB.isEmpty, let cut = t.range(of: " \u{2013} "),
               tAvail > 40 * ckGk + 120 * ckGk {
                drawTeams([(ct.logoA, String(t[..<cut.lowerBound]) + " \u{2013} "), (ct.logoB, String(t[cut.upperBound...]))],
                          x: &tL, room: &tAvail, y0: y0, gap: 4 * ckGk, color: titleCol)
                t = ""
            }
        }
        if !t.isEmpty {
            drawText(t, in: CGRect(x: tL, y: y0 + 9 * ckGk, width: tAvail, height: 15 * ckGk), font: titleFont, color: titleCol)
        }
        if line2 {
            drawText(clockLine ?? Self.clock(startMs), in: CGRect(x: textL, y: y0 + 27 * ckGk, width: avail, height: 13 * ckGk),
                     font: timeFont, color: past ? pastTxt : timeCol)
        }
    }

    /// Each team's logo right before its own text (the live score cells and the not-started game blocks).
    /// A logo that hasn't loaded yet, or isn't there, just leaves the text.
    private func drawTeams(_ parts: [(String, String)], x: inout CGFloat, room: inout CGFloat, y0: CGFloat,
                           gap: CGFloat, color: UIColor) {
        let ls = 18 * ckGk
        for (u, txt) in parts {
            if let bm = urlLogo(u), bm.size.width > 0, bm.size.height > 0 {
                let k = min(ls / bm.size.width, ls / bm.size.height)   // fit, never stretch
                let dw = bm.size.width * k, dh = bm.size.height * k
                bm.draw(in: CGRect(x: x + (ls - dw) / 2, y: y0 + 7.5 * ckGk + (ls - dh) / 2, width: dw, height: dh))
                x += ls + 5 * ckGk; room -= ls + 5 * ckGk
            }
            let tw = min(textW(txt, titleFont), max(0, room))
            drawText(txt, in: CGRect(x: x, y: y0 + 9 * ckGk, width: tw, height: 15 * ckGk), font: titleFont, color: color)
            x += tw + gap; room -= tw + gap
        }
    }
}

/// SwiftUI bridge: resubmits only when the model signature moves (cursor preserved by channel
/// id); every other update is just a repaint so the now-line/live tints track the 60s clock.
struct GuideCanvasRep: UIViewRepresentable {
    let model: CKGuideModel
    let now: Int
    var proxy: GuideCanvasProxy? = nil   // tvOS d-pad bridge (nil on the phone)
    var reminders: Set<String> = []
    var liveCells: [String: CKLiveCell] = [:]
    var onProgHold: ((LiveChannel, LiveProg) -> Bool)? = nil
    var onPlayingHold: ((LiveChannel) -> Void)? = nil
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel, Bool) -> Void
    let onCursor: (LiveChannel, LiveProg?) -> Void

    func makeUIView(context: Context) -> GuideCanvasUIView {
        let v = GuideCanvasUIView()
        wire(v)
        v.accent = UIColor(Theme.accent)
        v.submit(model)
        return v
    }
    func updateUIView(_ v: GuideCanvasUIView, context: Context) {
        wire(v)   // fresh closures every update — no stale captured state
        let a = UIColor(Theme.accent)   // per-profile accent can change while the view lives
        if a != v.accent { v.accent = a }
        if v.modelSig != model.sig { v.submit(model) }
        v.setNeedsDisplay()   // `now` tick: now-line + live tints realign, zero rebuild
    }
    private func wire(_ v: GuideCanvasUIView) {
        proxy?.view = v   // re-point every update — a re-created host proxy heals itself
        v.onTune = onTune
        v.onFav = onFav
        v.onCursor = onCursor
        v.onProgHold = onProgHold
        v.onPlayingHold = onPlayingHold
        v.reminders = reminders
        v.liveCells = liveCells
    }
}

// MARK: - the guide view (detail card + 🔴 sections loop + canvas)

/// The shared guide v3 surface: detail card pinned above the drawn grid. Hosts: the Live TV
/// page (GuideV3Panel) and the live player's corner-player overlay (cornerReserve > .zero
/// keeps the top band clear of the shrunk video).
struct GuideCanvasView: View {
    @EnvironmentObject var session: Session
    let guide: LiveGuide
    let dayStart: Int
    let winEnd: Int
    let now: Int
    var cornerReserve: CGSize = .zero     // corner-player overlay: space for the video top-right
    var proxy: GuideCanvasProxy? = nil    // tvOS: the host's focus surface drives the cursor
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel) -> Void      // host patches favs + resubmits (instant ★ re-sort)
    // Live TV page only (Dec 26): sections once each + Upcoming + Local / 24-7 at the end
    var full = false
    var extras: [LiveChannel] = []
    var onHeaders: (([String]) -> Void)? = nil
    var playing: LiveChannel? = nil       // the guide inside the player: "Watching now" on top
    var recentSection = false             // iPhone / iPad page: Recently Watched is a section of the guide
    var card = true                       // false = no detail card (a phone on its side: the rows get its height)

    @State private var upRows: [LiveChannel] = []
    @State private var upSig = ""
    /// The row model is built OFF the main thread and kept — with Local + 24/7 it is ~8,000
    /// rows, far too much to rebuild on every cursor move (each one re-evaluates this body).
    @State private var built = CKGuideModel()
    private var buildKey: String {
        "\(guide.at)|\(guide.channels.count)|\(guide.channels.first?.id ?? "")|\(guide.favs.joined(separator: ","))|\(guide.favChannels.count)|\(dayStart)|\(winEnd)|\(topSig)|\(upSig)|\(extras.count)|\(full)|\(playing?.id ?? "")|\(recentSection ? guide.recent.joined(separator: ",") : "-")"
    }

    // 🔴 per-sport LIVE sections (games.json, 60s refresh, sig-gated — finished games fall off)
    @State private var topRows: [CKGuideRow] = []
    @State private var topSig = ""
    // live score + team logos for the 🔴 rows (same 60s refresh), by channel id
    @State private var liveCells: [String: CKLiveCell] = [:]
    // 🔔 hold a programme that hasn't started = reminder (shared per-profile set)
    @ObservedObject private var rem = LiveReminderStore.shared
    @State private var flash = ""
    @State private var flashGen = 0
    // the game whose other channels are being listed (a hold on what is playing)
    @State private var feedGame: LiveGame?
    // detail-card cursor + lazy description (epgdesc.json, 250ms debounce, per-channel cache)
    @State private var selCh: LiveChannel?
    @State private var selProg: LiveProg?
    @State private var selDesc = ""

    private var model: CKGuideModel { built }
    /// Reminders are a phone thing: on Apple TV and Mac a hold on a programme never sets one.
    private var holdHandler: ((LiveChannel, LiveProg) -> Bool)? {
        #if os(iOS)
        return { ch, p in holdProg(ch, p); return true }
        #else
        return nil
        #endif
    }
    private func rebuild() async {
        let g = guide, top = topRows, ds = dayStart, we = winEnd, f = full, up = upRows, ex = extras, pl = playing
        let rc: [String]? = recentSection ? guide.recent : nil
        let m = await Task.detached(priority: .userInitiated) {
            CKGuideModel.build(guide: g, top: top, dayStart: ds, winEnd: we, grouped: f, upcoming: up, extras: ex, playing: pl, recent: rc)
        }.value
        guard !Task.isCancelled else { return }
        built = m
        if let cb = onHeaders {
            var seen = Set<String>()
            cb(m.rows.compactMap { $0.header }.filter { seen.insert($0).inserted })
        }
    }
    private var descKey: String { (selCh?.id ?? "") + ":" + String(selProg?.s ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if cornerReserve == .zero {
                if card { detailCard }
            } else {
                // corner-player overlay: detail card left, the punched video hole right
                HStack(alignment: .top, spacing: 12) {
                    detailCard
                    Color.clear.frame(width: cornerReserve.width)
                }
                .frame(minHeight: cornerReserve.height, alignment: .top)
            }
            GuideCanvasRep(model: model, now: now, proxy: proxy,
                           reminders: rem.ids, liveCells: liveCells,
                           onProgHold: holdHandler,
                           onPlayingHold: { ch in holdPlaying(ch) },
                           onTune: { ch in onTune(ch) },
                           onFav: { ch, _ in onFav(ch) },
                           onCursor: { ch, p in
                               if ch.id != selCh?.id || p?.s != selProg?.s { selDesc = "" }
                               selCh = ch; selProg = p
                           })
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottom) {
                    if !flash.isEmpty {   // what the hold just did ("🔔 Reminder set — …")
                        Text(flash).font(.system(size: 13 * gk, weight: .semibold)).foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14 * gk).padding(.vertical, 9 * gk)
                            .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 12 * gk))
                            .padding(12 * gk)
                            .allowsHitTesting(false)
                    }
                }
        }
        .confirmationDialog(feedGame?.alsoOnTitle ?? "",
                            isPresented: Binding(get: { feedGame != nil }, set: { if !$0 { feedGame = nil } }),
                            titleVisibility: .visible, presenting: feedGame) { g in
            ForEach(g.feeds) { f in Button(f.text) { tuneFeed(f) } }
        }
        // restart the 🔴 loop whenever a fresh guide lands (its `at` stamp moves) so the loop
        // never maps games onto a stale channel list
        .task(id: "\(guide.at)|\(guide.channels.count)") {
            await refreshTop()
            await rem.load(session)   // bells set on other devices show here too
            while !Task.isCancelled {
                // every 30 seconds while a game is live (the score rides its cell), else a minute
                try? await Task.sleep(for: .seconds(topRows.isEmpty ? 60 : 30))
                guard !Task.isCancelled else { return }
                await refreshTop()
            }
        }
        .task(id: descKey) { await loadDesc() }
        .task(id: buildKey) { await rebuild() }
    }

    /// FIXED height so cursor moves never shift the grid (Android dcCard, 92dp).
    /// gk: phone-scale × 2 on the 10-foot screen (the TV.dp convention, Nov 15).
    private var gk: CGFloat { Platform.isTV ? 2 : 1 }
    private var detailCard: some View {
        // a game that hasn't started (Android): its own time and teams, not that channel's current show
        let wait = selProg?.t.hasPrefix("📅") ?? false
        let allDay = selProg.map { $0.e - $0.s >= 20 * 3_600_000 } ?? false    // 24/7 rows: no times, no bar
        let live = !wait && !allDay && (selProg.map { $0.s <= now && now < $0.e } ?? false)
        let barW: CGFloat = Platform.isPhone ? 70 : 120 * gk                   // Android: 70dp on a phone
        let frac: Double = {
            guard let p = selProg, live, p.e > p.s else { return 0 }
            return min(1, max(0, Double(now - p.s) / Double(p.e - p.s)))
        }()
        return VStack(alignment: .leading, spacing: 2 * gk) {
            HStack(spacing: 7 * gk) {
                if let lg = selCh?.logo, !lg.isEmpty {
                    AsyncImage(url: URL(string: lg)) { img in img.resizable().aspectRatio(contentMode: .fit) }
                        placeholder: { Color.clear }
                        .frame(width: 22 * gk, height: 22 * gk)
                }
                Text(chanLine).font(.system(size: 12 * gk)).foregroundStyle(Theme.dim).lineLimit(1)
                if live {   // accent progress through the airing programme
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.card2)
                        Capsule().fill(Theme.accent).frame(width: barW * frac)
                    }
                    .frame(width: barW, height: 3 * gk)
                }
                Spacer(minLength: 0)
            }
            Text(wait ? (selCh.map { ckCleanChannelName($0.name) } ?? " ") : (selProg?.t ?? (selCh == nil ? " " : "Live programming")))
                .font(.system(size: 16.5 * gk, weight: .bold)).foregroundStyle(.white).lineLimit(1)
            Text(wait ? "Not started yet. It's on this channel when it does." : selDesc).font(.system(size: 11.5 * gk)).foregroundStyle(Theme.dim).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12 * gk).padding(.vertical, 8 * gk)
        .frame(maxWidth: .infinity, minHeight: 92 * gk, maxHeight: 92 * gk, alignment: .topLeading)
        .background(Color(red: 0x17 / 255.0, green: 0x13 / 255.0, blue: 0x2B / 255.0),
                    in: RoundedRectangle(cornerRadius: 10 * gk))
    }

    private var chanLine: String {
        let name = selCh.map { ckCleanChannelName($0.name) } ?? ""
        guard let p = selProg else { return name }
        if p.t.hasPrefix("📅") { return String(p.t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if p.e - p.s >= 20 * 3_600_000 { return name }
        return name + "   \(LiveTV.clock(p.s)) – \(LiveTV.clock(p.e))"
    }

    /// Hold on a programme that hasn't started (or an Upcoming game row): flip its reminder and
    /// say what happened. Same record as the game reminders, so every device shows the bell.
    private func holdProg(_ c: LiveChannel, _ p: LiveProg) {
        let ttl = p.t.replacingOccurrences(of: "^[^A-Za-z0-9]+", with: "", options: .regularExpression)
        let game = c.section == "Upcoming"
        Task { @MainActor in
            guard let msg = await rem.toggle(session, id: LiveTV.progRemID(c, p), title: ttl, startMs: p.s,
                                             kind: game ? "game" : "show", ch: ckCleanChannelName(c.name)) else { return }
            await say(msg)
        }
    }
    @MainActor private func say(_ msg: String) async {
        flashGen += 1
        let gen = flashGen
        flash = msg
        try? await Task.sleep(for: .seconds(3.5))
        if gen == flashGen { flash = "" }
    }

    /// Hold on what is playing: never a favorite. A game that other channels carry too (home,
    /// away, backups) lists them; anything else says where the favorite hold is.
    private func holdPlaying(_ c: LiveChannel) {
        let cid = (c.real.isEmpty ? c.id : c.real).replacingOccurrences(of: "cklive:", with: "")
        Task { @MainActor in
            let sports = await LiveTV.games(session)
            if let g = LiveTV.alsoOn(sports, channel: cid) { feedGame = g }
            else { await say(Self.favHint) }
        }
    }
    /// Where the favorite hold is, in the words of each device.
    private static var favHint: String {
        #if os(tvOS)
        return "Go left to the channel name and hold OK to add it to Favorites"
        #elseif os(macOS)
        return "Right-click the channel name to add it to Favorites"
        #else
        return "Hold the channel name to add it to Favorites"
        #endif
    }
    /// A channel picked from that list: the guide's own row when it has one, so it tunes like a tap on it.
    private func tuneFeed(_ f: LiveFeed) {
        let id = f.chid.replacingOccurrences(of: "cklive:", with: "")
        onTune((guide.channels + guide.favChannels + extras).first { $0.id == id }
               ?? LiveChannel(id: id, name: f.name.isEmpty ? f.text : f.name, logo: "", section: "", progs: []))
    }

    /// Android refreshTopSections: only games CURRENTLY live, one row per channel, under a red
    /// "🔴 <emoji> <SPORT> — LIVE" header; sig-gated so the grid only resubmits on change.
    /// (NO upcoming games inside the guide — AJ Nov 7 "no no no"; the 📅 chip owns those.)
    private func refreshTop() async {
        // 🔴 sections are per-profile optional (AJ Nov 15 "incase people dont want all those
        // at the top all the time") — Settings ▸ "Live sports in Guide"
        guard session.pref("guideSports", true) else {
            if !topRows.isEmpty || !topSig.isEmpty { topRows = []; topSig = "" }
            if !upRows.isEmpty || !upSig.isEmpty { upRows = []; upSig = "" }
            if !liveCells.isEmpty { liveCells = [:] }
            return
        }
        let sports = await LiveTV.games(session)
        // the live score (and both logos) for each game's channel — only with scores switched on
        var cells: [String: CKLiveCell] = [:]
        if session.pref("liveScores", true) {
            for g in sports.flatMap(\.live) where !g.score.isEmpty {
                let cid = g.chid.replacingOccurrences(of: "cklive:", with: "")
                guard cells[cid] == nil else { continue }
                let la = g.teams.first?.logoURL?.absoluteString ?? "", lb = g.teams.last?.logoURL?.absoluteString ?? ""
                let both = g.teams.count == 2 && !la.isEmpty && !lb.isEmpty
                cells[cid] = CKLiveCell(title: g.score + (g.clock.isEmpty ? "" : " \u{00B7} " + g.clock),
                                        logoA: both ? la : "", logoB: both ? lb : "")
            }
        }
        if cells != liveCells { liveCells = cells }
        if full {
            // UPCOMING as a real guide section (Android refreshTopSections): US games starting
            // within 36h, soonest first, max 40. Each row is the game's real channel; its block up to
            // kickoff says when + the two teams by full name ("📅 Tomorrow 12:00 PM · A vs B"), then
            // the game itself; tapping it tunes the game's channel.
            let nowMs = LiveTV.nowMs()
            let soon = sports.filter { $0.sport != "Fútbol" }.flatMap(\.soon)
                .filter { $0.rg == "US" && $0.s > nowMs && $0.s - nowMs < 36 * 3_600_000 }
                .sorted { $0.s < $1.s }.prefix(40)
            var ids = Set<String>()
            let ups: [LiveChannel] = soon.compactMap { g in
                let id = "up|" + g.chid + "|" + String(g.s)
                guard ids.insert(id).inserted else { return nil }
                let chName = ckCleanChannelName(g.ch)
                let two = g.teams.count == 2 && !g.teams[0].full.isEmpty && !g.teams[1].full.isEmpty
                let who = two ? g.teams[0].full + " vs " + g.teams[1].full : (g.t.isEmpty ? chName : g.t)
                let lg = two ? g.teams.map { $0.logoURL?.absoluteString ?? "" } : []
                return LiveChannel(id: id, name: chName.isEmpty ? g.t : g.ch, logo: g.logo, section: "Upcoming",
                                   progs: [LiveProg(s: min(dayStart, g.s - 60_000), e: g.s,
                                                    t: "📅 \(LiveTV.whenTag(g.s, now: nowMs)) \u{00B7} \(who)", lg: lg),
                                           LiveProg(s: g.s, e: max(g.e, g.s + 1_800_000), t: who)],
                                   real: g.chid)
            }
            // the titles are part of the signature: a row whose teams or day wording changed is rebuilt
            let us = ups.map { $0.id + "~" + ($0.progs.first?.t ?? "") }.joined(separator: "|")
            if us != upSig { upSig = us; upRows = ups }
        }
        var byId: [String: LiveChannel] = [:]
        for c in guide.channels where byId[c.id] == nil { byId[c.id] = c }
        var rows: [CKGuideRow] = []
        var seen = Set<String>()
        for sp in sports where !sp.live.isEmpty {
            var sec: [CKGuideRow] = []
            for g in sp.live {
                let cid = g.chid.replacingOccurrences(of: "cklive:", with: "")
                guard let ch = byId[cid], seen.insert(cid).inserted else { continue }
                sec.append(CKGuideRow(channel: ch))
            }
            if !sec.isEmpty {
                rows.append(CKGuideRow(header: "🔴 \(sp.emoji) \(sp.sport.uppercased()) — LIVE"))
                rows += sec
            }
        }
        let sig = rows.map { $0.header ?? ($0.channel?.id ?? "") }.joined(separator: "|")
        if sig != topSig { topSig = sig; topRows = rows }
    }

    /// 250ms debounce (task(id:) cancellation is the debounce), per-channel cache in LiveTV.
    private func loadDesc() async {
        guard let ch = selCh, let p = selProg, !p.t.hasPrefix("📅") else { return }   // a game that hasn't started has its own line
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let progs = await LiveTV.epgDesc(session, ch: ch.id)
        guard !Task.isCancelled, selCh?.id == ch.id, selProg?.s == p.s else { return }
        if let q = progs.first(where: { StateMerge.stamp($0["s"]) == p.s }) {
            selDesc = q["d"] as? String ?? ""
        }
    }
}

// MARK: - the Live TV page panel (day tabs + ↻ recent + the canvas)

/// The page viewport height — the canvas sizes itself to the real remaining screen (Android
/// sizeToViewport) instead of a guessed constant.
struct CKGuideHeightKey: EnvironmentKey { static let defaultValue: CGFloat = 700 }
extension EnvironmentValues {
    var ckGuideHeight: CGFloat {
        get { self[CKGuideHeightKey.self] }
        set { self[CKGuideHeightKey.self] = newValue }
    }
}

/// Drop-in replacement for GuideGrid on the phone Live TV page: day tabs + ↻ Continue watching
/// strip (both kept from the classic guide), then the detail card + canvas.
struct GuideV3Panel: View {
    @EnvironmentObject var session: Session
    let guide: LiveGuide
    @Binding var day: Int
    let now: Int
    let onTune: (LiveChannel) -> Void
    let onFav: (LiveChannel) -> Void
    // Dec 26: the guide carries every section (Upcoming, Local, 24/7 …) and a Jump To list —
    // a menu on iPhone, a side list on iPad (no Search in it: the page's search box is at the top).
    var full = false
    var extras: [LiveChannel] = []
    /// iPhone / iPad Live TV page (Android sizeToViewport): the panel is handed the rest of the screen and the
    /// drawn guide takes all of it, to the last point. Off = the canvas height worked out from the page height.
    var fill = false
    @Environment(\.ckGuideHeight) private var pageH
    @State private var proxy = GuideCanvasProxy()
    @State private var headers: [String] = []
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    private var wide: Bool { hSize == .regular }
    #elseif os(macOS)
    private var wide: Bool { true }    // the desktop always has room for the Jump To list
    #else
    private var wide: Bool { false }
    #endif
    private func jumpLabel(_ h: String) -> String { h.hasPrefix("★ ") ? String(h.dropFirst(2)) : h }

    private var dayStart: Int { LiveTV.dayStart(day, now: now) }
    private var winEnd: Int { dayStart + (day == 0 ? 72 : 24) * 3_600_000 }
    private var recent: [LiveChannel] {
        guide.recent.compactMap { id in (guide.channels + guide.favChannels).first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if full && !wide { topBar }
            if !fill && !recent.isEmpty && day == 0 { recentStrip }   // fill: it is a section of the guide instead
            if guide.channels.isEmpty {
                Text("No guide right now — pull to refresh.").foregroundStyle(.secondary).padding(24)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    if full && wide { jumpSide }
                    GuideCanvasView(guide: guide, dayStart: dayStart, winEnd: winEnd, now: now,
                                    proxy: full ? proxy : nil,
                                    // an Upcoming row stands in for a channel: never ★ it
                                    onTune: onTune, onFav: { ch in if ch.real.isEmpty { onFav(ch) } },
                                    full: full, extras: extras,
                                    onHeaders: { headers = $0 },
                                    recentSection: fill,
                                    // a phone on its side is short: the card gives its height to the channels (Android, under 420)
                                    card: !fill || pageH >= 420)
                        .overlay(alignment: .topTrailing) { if Platform.isMac { timeButtons } }
                }
                // the canvas owns vertical scrolling inside this slot; day tabs + detail
                // card + banner chrome above eat the rest of the page
                .frame(height: fill ? nil : max(380, pageH - 230))
                .frame(maxHeight: fill ? .infinity : nil)
            }
        }
        .padding(.horizontal, Platform.gutter)
    }

    /// iPhone: Jump To as a menu (there is no room for the side list). No day buttons any more: the guide runs three
    /// days straight through, like the TV app; "Now" brings you back.
    private var topBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(headers, id: \.self) { h in
                    Button(jumpLabel(h)) { proxy.view?.jump(toHeader: h) }
                }
            } label: { barPill("Jump to ▾") }
            Spacer(minLength: 0)
            Button { proxy.view?.goNow() } label: { barPill("Now") }
        }
    }
    private func barPill(_ t: String) -> some View {
        Text(t).font(.caption.bold())
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Theme.card, in: Capsule())
            .foregroundStyle(.primary)
    }
    /// Earlier / now / later with a plain mouse, on the time strip's right end (Mac; same buttons as the website).
    private var timeButtons: some View {
        HStack(spacing: 4) {
            ForEach([("‹", -1), ("Now", 0), ("›", 1)], id: \.0) { t, d in
                Button { if d == 0 { proxy.view?.goNow() } else { proxy.view?.slide(d) } } label: {
                    Text(t).font(.system(size: d == 0 ? 11 : 15, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(Color(red: 0.11, green: 0.125, blue: 0.17), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 3).padding(.trailing, 4)
    }

    /// iPad: the Jump To list down the left of the grid (TV / web layout).
    private var jumpSide: some View {
        CKMoreList {
            VStack(alignment: .leading, spacing: 2) {
                Text("JUMP TO").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                ForEach(headers, id: \.self) { h in
                    Button { proxy.view?.jump(toHeader: h) } label: { jumpRow(jumpLabel(h), red: h.hasPrefix("🔴")) }
                }
            }
        }
        .frame(width: 190)
    }
    private func jumpRow(_ t: String, red: Bool) -> some View {
        Text(t).font(.system(size: 14)).lineLimit(1)
            .foregroundStyle(red ? Color.red : Color.white.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("↻ Continue watching").font(.caption.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(recent) { ch in
                        Button { onTune(ch) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ckCleanChannelName(ch.name)).font(.caption.bold()).lineLimit(1)
                                Text(ch.now(now)?.t ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(8).frame(width: 150, alignment: .leading)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
    }
}

/// 97%-opaque scrim with an even-odd PUNCHED HOLE where the corner video sits (the IPVIO
/// pattern Android's showFullGuide uses) — the shrunk AVPlayerLayer shows through untouched.
struct PunchedScrim: View {
    let hole: CGRect
    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.addRect(CGRect(origin: .zero, size: geo.size))
                p.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10))
            }
            .fill(Color(red: 0x09 / 255.0, green: 0x0B / 255.0, blue: 0x12 / 255.0).opacity(0.97),
                  style: FillStyle(eoFill: true))
        }
        .contentShape(Rectangle())
        .onTapGesture {}   // swallow taps so the player's show/hide-controls catcher can't fire
    }
}

/// A list that goes on past the edge says so: it fades out there with a small arrow, and the arrow is gone at the end
/// (AJ Dec 29: "will people know there are more options under Entertainment").
struct CKMoreList<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var below = false
    @State private var above = false
    private struct Ends: PreferenceKey {
        static var defaultValue: [CGFloat] { [] }
        static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) { value += nextValue() }
    }
    var body: some View {
        GeometryReader { box in
            ScrollView(.vertical, showsIndicators: false) {
                content().background(GeometryReader { g in
                    let f = g.frame(in: .named("ckmore"))
                    Color.clear.preference(key: Ends.self, value: [f.minY, f.maxY])
                })
            }
            .coordinateSpace(name: "ckmore")
            .onPreferenceChange(Ends.self) { e in
                guard e.count >= 2 else { return }
                let b = e[1] > box.size.height + 8, a = e[0] < -8
                if b != below { below = b }
                if a != above { above = a }
            }
            .mask(LinearGradient(stops: [.init(color: .black.opacity(above ? 0.15 : 1), location: 0), .init(color: .black, location: 0.08),
                                         .init(color: .black, location: 0.92), .init(color: .black.opacity(below ? 0.15 : 1), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) { if above { arrow("chevron.compact.up") } }
            .overlay(alignment: .bottom) { if below { arrow("chevron.compact.down") } }
        }
    }
    private func arrow(_ n: String) -> some View {
        Image(systemName: n).font(.system(size: Platform.isTV ? 34 : 22, weight: .bold))
            .foregroundStyle(.white).shadow(color: .black, radius: 4).allowsHitTesting(false)
    }
}
