import XCTest
import ObjectiveC

// Remote-hands test: runs the commands in /tmp/ckqa/cmd/<n>.txt one file at a time, writes what
// happened to <out>/<n>/log.txt with screenshots, then <out>/<n>/done. Nothing here ever fails the run.
@MainActor final class Walk: XCTestCase {
    struct El { let label, value, ident, type: String; let f: CGRect; let focus, on, enabled: Bool }
    let bundle = "app.couchking.ios"
    var app: XCUIApplication!
    var out = "/tmp/ckqa/out"
    var dir = ""
    var logText = ""
    var shotN = 0
    let t0 = Date()

    nonisolated static func noIdleWait() {
        guard let c = objc_getClass("XCUIApplicationProcess") as? AnyClass else { return }
        let a: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let b: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        for (s, imp) in [("waitForQuiescenceIncludingAnimationsIdle:", imp_implementationWithBlock(a)),
                         ("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:", imp_implementationWithBlock(b))] {
            if let m = class_getInstanceMethod(c, NSSelectorFromString(s)) { method_setImplementation(m, imp) }
        }
    }

    func say(_ s: String) {
        let l = String(format: "[%7.1f] ", Date().timeIntervalSince(t0)) + s
        print("CKQA " + l); logText += l + "\n"
        try? logText.write(toFile: dir + "/log.txt", atomically: true, encoding: .utf8)
    }
    func shot(_ name: String) {
        shotN += 1
        let d = XCUIScreen.main.screenshot().pngRepresentation
        let p = dir + String(format: "/%02d-%@.png", shotN, name)
        do { try d.write(to: URL(fileURLWithPath: p)) } catch { say("shot not written: \(error)") }
    }

    func els(_ a: XCUIApplication? = nil) -> [El] {
        let a = a ?? app!
        guard a.state != .notRunning, let s = try? a.snapshot() else { return [] }
        var r: [El] = []
        func walk(_ e: XCUIElementSnapshot) {
            let v = (e.value as? String) ?? (e.value.map { "\($0)" } ?? "")
            let lab = e.label.isEmpty ? (e.title.isEmpty ? (e.placeholderValue ?? "") : e.title) : e.label
            #if os(macOS)
            let foc = false
            #else
            let foc = e.hasFocus
            #endif
            r.append(El(label: lab, value: v, ident: e.identifier, type: "\(e.elementType.rawValue)", f: e.frame,
                        focus: foc, on: e.isSelected, enabled: e.isEnabled))
            e.children.forEach(walk)
        }
        walk(s)
        return r
    }
    var screen: CGRect {
        #if os(macOS)
        return app.windows.firstMatch.frame
        #else
        return app.frame
        #endif
    }
    func find(_ q: String, _ n: Int = 0, _ list: [El]? = nil, visible: Bool = true) -> El? {
        let fuzzy = q.hasPrefix("~"); let k = (fuzzy ? String(q.dropFirst()) : q).lowercased()
        let scr = screen
        let m = (list ?? els()).filter { e in
            guard e.f.width > 1, e.f.height > 1 else { return false }
            if visible && !scr.contains(CGPoint(x: e.f.midX, y: e.f.midY)) { return false }
            return [e.label, e.value, e.ident].contains { let s = $0.lowercased(); return fuzzy ? s.contains(k) : s == k }
        }
        // buttons / cells / switches / fields first, containers last
        let pri: [String: Int] = ["9": 0, "40": 0, "49": 0, "50": 0, "45": 0, "39": 0, "75": 0, "48": 1, "43": 1, "54": 0]
        let s = m.enumerated().sorted { (pri[$0.element.type] ?? 1, $0.offset) < (pri[$1.element.type] ?? 1, $1.offset) }.map(\.element)
        return n < s.count ? s[n] : nil
    }
    #if !os(tvOS)
    func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {   // screen points
        #if os(macOS)
        let w = app.windows.firstMatch
        let o = w.frame.origin
        return w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - o.x, dy: y - o.y))
        #else
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        #endif
    }
    func press(_ c: XCUICoordinate, _ hold: Double = 0, _ n: Int = 1) {
        #if os(macOS)
        if hold > 0 { c.rightClick() } else if n == 2 { c.doubleClick() } else { c.click() }
        #else
        if hold > 0 { c.press(forDuration: hold) } else if n == 2 { c.doubleTap() } else { c.tap() }
        #endif
    }
    #endif

    func split(_ l: String) -> [String] {
        var r: [String] = [], cur = "", q = false, had = false
        for ch in l {
            if ch == "\"" { q.toggle(); had = true; continue }
            if ch == " " && !q { if !cur.isEmpty || had { r.append(cur) }; cur = ""; had = false; continue }
            cur.append(ch)
        }
        if !cur.isEmpty || had { r.append(cur) }
        return r
    }
    func d(_ a: [String], _ i: Int, _ def: Double) -> Double { i < a.count ? (Double(a[i]) ?? def) : def }

    func waitFor(_ q: String, _ secs: Double) -> Double? {
        let s = Date()
        repeat {
            if find(q) != nil { return Date().timeIntervalSince(s) }
            usleep(200_000)
        } while Date().timeIntervalSince(s) < secs
        return nil
    }
    func dump(_ all: Bool) {
        let scr = screen
        var t = "state=\(app.state.rawValue) screen=\(scr)\n"
        for e in els() where !(e.label.isEmpty && e.value.isEmpty && e.ident.isEmpty) || e.focus {
            let vis = scr.intersects(e.f)
            if !all && !vis { continue }
            t += "\(vis ? " " : "-")\(e.focus ? "*" : " ")t\(e.type) (\(Int(e.f.minX)),\(Int(e.f.minY)) \(Int(e.f.width))x\(Int(e.f.height)))\(e.enabled ? "" : " OFF")\(e.on ? " SEL" : "") \"\(e.label.prefix(90))\" v=\"\(e.value.prefix(60))\" id=\"\(e.ident.prefix(40))\"\n"
        }
        shotN += 1
        try? t.write(toFile: dir + String(format: "/%02d-tree.txt", shotN), atomically: true, encoding: .utf8)
    }

    func run(_ line: String) {
        let a = split(line); guard let c = a.first else { return }
        let s1 = a.count > 1 ? a[1] : ""
        var res = "ok"
        let st = Date()
        switch c {
        case "wait": Thread.sleep(forTimeInterval: d(a, 1, 1))
        case "shot": shot(s1.isEmpty ? "s" : s1)
        case "tree": dump(false)
        case "treeall": dump(true)
        case "launch": app.launch()
        case "relaunch": app.terminate(); app.launch()
        case "activate": app.activate()
        case "waitfor":
            if let t = waitFor(s1, d(a, 2, 15)) { res = String(format: "seen after %.1fs", t) } else { res = "NOT SEEN" }
        case "gone":
            let s = Date(); while find(s1) != nil && Date().timeIntervalSince(s) < d(a, 2, 15) { usleep(200_000) }
            res = String(format: find(s1) == nil ? "gone after %.1fs" : "STILL THERE", Date().timeIntervalSince(s))
        case "is":
            if let e = find(s1, Int(d(a, 2, 0))) { res = "\"\(e.label)\" value=\"\(e.value)\" sel=\(e.on) enabled=\(e.enabled) \(e.f)" } else { res = "NOT THERE" }
        case "type": app.typeText(s1)
        case "typekeys":
            for ch in s1 { app.typeText(String(ch)); usleep(60_000) }
        case "burst":   // burst name count gap
            for i in 0..<Int(d(a, 2, 5)) { shot("\(s1)\(i)"); Thread.sleep(forTimeInterval: d(a, 3, 0.3)) }
        #if !os(tvOS)
        case "tap", "hold", "dtap":
            _ = waitFor(s1, 6)
            if let e = find(s1, Int(d(a, 2, 0))) {
                press(at(e.f.midX, e.f.midY), c == "hold" ? 1.2 : 0, c == "dtap" ? 2 : 1); res = "\"\(e.label.prefix(60))\" \(e.f)"
            } else { res = "NOT FOUND" }
        case "xy", "holdxy", "dxy":   // points (or fractions when both <= 1)
            var x = d(a, 1, 0), y = d(a, 2, 0); let f = screen
            if x <= 1 && y <= 1 { x = f.minX + x * f.width; y = f.minY + y * f.height }
            press(at(x, y), c == "holdxy" ? 1.2 : 0, c == "dxy" ? 2 : 1)
        case "swipe":   // swipe up|down|left|right [y fraction]
            #if os(iOS)
            let f = screen, y = d(a, 2, 0.5)
            func p(_ x: Double, _ y: Double) -> XCUICoordinate { at(f.minX + x * f.width, f.minY + y * f.height) }
            switch s1 {
            case "up": p(0.5, 0.75).press(forDuration: 0.02, thenDragTo: p(0.5, 0.25), withVelocity: .fast, thenHoldForDuration: 0)
            case "down": p(0.5, 0.3).press(forDuration: 0.02, thenDragTo: p(0.5, 0.8), withVelocity: .fast, thenHoldForDuration: 0)
            case "left": p(0.85, y).press(forDuration: 0.02, thenDragTo: p(0.15, y), withVelocity: .fast, thenHoldForDuration: 0)
            default: p(0.15, y).press(forDuration: 0.02, thenDragTo: p(0.85, y), withVelocity: .fast, thenHoldForDuration: 0)
            }
            #else
            let f = screen
            let cc = at(f.midX, f.minY + d(a, 2, 0.5) * f.height)
            cc.scroll(byDeltaX: s1 == "left" ? -500 : (s1 == "right" ? 500 : 0), deltaY: s1 == "up" ? -500 : (s1 == "down" ? 500 : 0))
            #endif
        case "drag":
            let f = screen
            at(f.minX + d(a, 1, 0) * f.width, f.minY + d(a, 2, 0) * f.height).press(forDuration: 0.1,
                thenDragTo: at(f.minX + d(a, 3, 0) * f.width, f.minY + d(a, 4, 0) * f.height))
        case "scrollto":
            var n = 0; let mx = Int(d(a, 2, 12))
            while find(s1) == nil && n < mx { run("swipe up"); usleep(700_000); n += 1 }
            res = find(s1) == nil ? "NOT FOUND after \(n)" : "found after \(n) swipes"
        #endif
        #if os(iOS)
        case "sys":
            let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let b = sb.buttons[s1]
            if b.waitForExistence(timeout: d(a, 2, 4)) { b.tap() } else { res = "no such system button" }
        case "rotate": XCUIDevice.shared.orientation = s1 == "left" ? .landscapeLeft : .portrait
        case "home": XCUIDevice.shared.press(.home)
        #endif
        #if os(macOS)
        case "hoverxy": let f = screen; at(f.minX + d(a, 1, 0) * f.width, f.minY + d(a, 2, 0) * f.height).hover()
        case "hover": if let e = find(s1, Int(d(a, 2, 0))) { at(e.f.midX, e.f.midY).hover() } else { res = "NOT FOUND" }
        case "key":
            let k: [String: XCUIKeyboardKey] = ["left": .leftArrow, "right": .rightArrow, "up": .upArrow, "down": .downArrow,
                "esc": .escape, "enter": .return, "space": .space, "tab": .tab, "delete": .delete]
            for _ in 0..<Int(d(a, 2, 1)) { if let kk = k[s1] { app.typeKey(kk, modifierFlags: []) } else { app.typeKey(s1, modifierFlags: a.contains("cmd") ? .command : []) }; usleep(150_000) }
        #endif
        #if os(tvOS)
        case "press", "holdpress":
            let k: [String: XCUIRemote.Button] = ["up": .up, "down": .down, "left": .left, "right": .right, "select": .select, "menu": .menu, "play": .playPause, "home": .home]
            for _ in 0..<Int(d(a, 2, 1)) {
                if c == "holdpress" { XCUIRemote.shared.press(k[s1] ?? .select, forDuration: d(a, 3, 1.5)) } else { XCUIRemote.shared.press(k[s1] ?? .select) }
                usleep(350_000)
            }
            res = "focus: " + focusName()
        case "focus", "tap":
            _ = waitFor(s1, 6)
            res = goFocus(s1, Int(d(a, 2, 0)))
            if c == "tap" && res.hasPrefix("on") { XCUIRemote.shared.press(.select) }
        #endif
        default: res = "unknown command"
        }
        say("\(line) -> \(res)" + String(format: " (%.1fs)", Date().timeIntervalSince(st)) + (app.state == .notRunning ? "  !! APP NOT RUNNING" : ""))
    }

    #if os(tvOS)
    func focused(_ l: [El]) -> El? { l.last { $0.focus && $0.f.width > 0 && $0.f.width < 1900 } ?? l.last { $0.focus } }
    func focusName() -> String { focused(els()).map { "\"\($0.label.prefix(60))\" \($0.f)" } ?? "none" }
    func goFocus(_ q: String, _ n: Int) -> String {
        var last = CGRect.null, stuck = 0
        for step in 0..<30 {
            let l = els()
            guard let t = find(q, n, l) else { return "NOT FOUND" }
            guard let f = focused(l) else { XCUIRemote.shared.press(.down); usleep(400_000); continue }
            if f.f.contains(CGPoint(x: t.f.midX, y: t.f.midY)) && f.f.width < 1900 { return "on \"\(f.label.prefix(50))\" after \(step)" }
            stuck = f.f == last ? stuck + 1 : 0; last = f.f
            if stuck > 3 { return "STUCK at \"\(f.label.prefix(50))\" \(f.f) target \(t.f)" }
            let dx = t.f.midX - f.f.midX, dy = t.f.midY - f.f.midY
            var vert = abs(dy) > max(f.f.height, t.f.height) / 2
            if stuck % 2 == 1 { vert.toggle() }
            XCUIRemote.shared.press(vert ? (dy > 0 ? .down : .up) : (dx > 0 ? .right : .left)); usleep(400_000)
        }
        return "GAVE UP, focus " + focusName()
    }
    #endif

    func testWalk() throws {
        continueAfterFailure = true
        Self.noIdleWait()
        #if os(macOS)
        app = XCUIApplication()
        app.launchEnvironment["MVK_CONFIG_USE_MTLHEAP"] = "0"   // the runner's virtual graphics card
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        // the test runner may only write in its own container
        if !FileManager.default.isWritableFile(atPath: out) { out = NSTemporaryDirectory() + "ckqa-out" }
        #else
        app = XCUIApplication(bundleIdentifier: bundle)
        #endif
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        print("CKQA OUT=\(out)")
        var idle = Date()
        while Date().timeIntervalSince(idle) < 1500 {
            for n in 0..<60 {
                let f = "/tmp/ckqa/cmd/\(n).txt"
                guard let txt = try? String(contentsOfFile: f, encoding: .utf8), !FileManager.default.fileExists(atPath: "\(out)/\(n)/done") else { continue }
                dir = "\(out)/\(n)"; logText = ""; shotN = 0
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                for l in txt.split(separator: "\n") where !l.hasPrefix("//") { autoreleasepool { run(String(l)) } }
                try? "x".write(toFile: dir + "/done", atomically: true, encoding: .utf8)
                idle = Date()
            }
            if FileManager.default.fileExists(atPath: "/tmp/ckqa/cmd/end") { return }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
