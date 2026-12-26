#if os(macOS)
import SwiftUI
import AppKit

// The drawn guide (TV/GuideCanvas+TV.swift) is one CoreGraphics canvas shared by iPhone, iPad,
// Apple TV and Mac. It is written against the UIKit names; on the Mac those names map onto their
// AppKit twins here, so the canvas itself stays a single copy. Pointer handling (wheel, hover,
// click, right-click) lives in the canvas file next to the touch and remote code.
typealias UIView = NSView
typealias UIColor = NSColor
typealias UIFont = NSFont
typealias UIImage = NSImage
typealias UIBezierPath = NSBezierPath
typealias UIViewRepresentable = NSViewRepresentable

func UIGraphicsGetCurrentContext() -> CGContext? { NSGraphicsContext.current?.cgContext }

extension NSBezierPath {
    convenience init(roundedRect rect: CGRect, cornerRadius: CGFloat) {
        self.init(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
    }
}

extension GuideCanvasUIView {
    func setNeedsDisplay() { needsDisplay = true }
}

extension GuideCanvasRep {
    func makeNSView(context: Context) -> GuideCanvasUIView { makeUIView(context: context) }
    func updateNSView(_ v: GuideCanvasUIView, context: Context) { updateUIView(v, context: context) }
}
#endif
