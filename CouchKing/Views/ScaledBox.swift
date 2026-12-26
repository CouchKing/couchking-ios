import SwiftUI

/// Shows its content `k` times larger and takes `k` times the room — so a card designed at
/// phone size (the On Now game and channel cards) can be reused as-is on the 10-foot screen
/// instead of keeping a second, hand-scaled copy of it.
struct CKScaled<Content: View>: View {
    let k: CGFloat
    @ViewBuilder let content: Content
    var body: some View {
        CKScaleLayout(k: k) { content.scaleEffect(k, anchor: .topLeading) }
    }
}

private struct CKScaleLayout: Layout {
    let k: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let s = v.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 / k },
                                                height: proposal.height.map { $0 / k }))
        return CGSize(width: s.width * k, height: s.height * k)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width / k, height: bounds.height / k))
    }
}
