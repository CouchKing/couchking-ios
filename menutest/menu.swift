import SwiftUI
import AppKit
/// A held / right-clicked item's menu. The Mac gets our own look instead of the system's grey one (AJ Dec 29).
extension View {
    @ViewBuilder func ckMenu<M: View>(@ViewBuilder _ items: @escaping () -> M) -> some View {
        #if os(macOS)
        modifier(DeskMenu(items: items))
        #else
        contextMenu(menuItems: items)
        #endif
    }
}
#if os(macOS)
struct DeskMenu<M: View>: ViewModifier {
    let items: () -> M
    @State private var open = false
    func body(content: Content) -> some View {
        content
            .overlay(RightClick { open = true })
            .popover(isPresented: $open, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 2) { items() }
                    .buttonStyle(DeskMenuRow(close: { open = false }))
                    .padding(8).frame(minWidth: 220, alignment: .leading)
                    .background(Desk.card)
                    .preferredColorScheme(.dark)
            }
    }
}
struct DeskMenuRow: ButtonStyle {
    let close: () -> Void
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, close: close) }
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let close: () -> Void
        @State private var over = false
        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(configuration.role == .destructive ? Color.red : Color.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(over ? Desk.menuHover : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .onChange(of: configuration.isPressed) { down in if !down { DispatchQueue.main.async(execute: close) } }
        }
    }
}
/// Sees right-clicks (and control-clicks) only; every other click goes to what's underneath.
struct RightClick: NSViewRepresentable {
    let action: () -> Void
    final class V: NSView {
        var action: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent else { return nil }
            let right = e.type == .rightMouseDown || e.type == .rightMouseUp || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
            return right ? super.hitTest(point) : nil
        }
        override func rightMouseDown(with event: NSEvent) { action() }
        override func mouseDown(with event: NSEvent) { action() }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.action = action; return v }
    func updateNSView(_ v: V, context: Context) { v.action = action }
}
#endif
