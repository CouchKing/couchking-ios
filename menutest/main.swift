import SwiftUI
import AppKit
enum Desk { static let card = Color(red:0.106,green:0.094,blue:0.188); static let menuHover = Color(red:0.2,green:0.176,blue:0.333) }
var clicks = 0, picked = ""
struct Root: View {
    var body: some View {
        ScrollView(.horizontal) { HStack(spacing: 20) {
            ForEach(0..<6) { i in
                Button { clicks += 1 } label: { RoundedRectangle(cornerRadius: 10).fill(.purple).frame(width: 130, height: 190).overlay(Text("Show \(i)")) }
                    .buttonStyle(.plain)
                    .ckMenu {
                        Button("Add to Library", systemImage: "plus.circle") { picked = "lib\(i)" }
                        Button("Mark watched", systemImage: "eye") { picked = "eye\(i)" }
                        Button("Clear progress", systemImage: "arrow.counterclockwise", role: .destructive) { picked = "clear\(i)" }
                    }
            }
        }.padding(40) }.frame(width: 800, height: 420).background(Color(red:0.05,green:0.04,blue:0.08))
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 800, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
w.contentView = NSHostingView(rootView: Root()); w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
func ev(_ t: NSEvent.EventType, _ p: NSPoint, _ win: NSWindow) { app.postEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false) }
func at(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
func shot(_ win: NSWindow, _ n: String) { guard let v = win.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }; v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "out/\(n).png")) }
let p = NSPoint(x: 105, y: 210)
at(2) { ev(.leftMouseDown, p, w); ev(.leftMouseUp, p, w) }
at(3) { print("left click reaches the tile:", clicks == 1, clicks); ev(.rightMouseDown, p, w); ev(.rightMouseUp, p, w) }
at(5) {
    let pops = app.windows.filter { $0 !== w && $0.isVisible }
    print("right click opens our menu:", pops.count, "clicks still", clicks, pops.map { "\($0.className) \($0.frame)" })
    for (i, x) in pops.enumerated() { shot(x, "menu\(i)") }; shot(w, "win")
    let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); t.arguments = ["-x", "out/screen.png"]; try? t.run()
    if let m = pops.first { let q = NSPoint(x: 90, y: m.frame.height / 2); at(1) { ev(.leftMouseDown, q, m); ev(.leftMouseUp, q, m) } }
}
at(8) { print("picked:", picked, "menu closed:", app.windows.filter { $0 !== w && $0.isVisible }.isEmpty); fflush(stdout); exit(0) }
app.run()
