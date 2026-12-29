import SwiftUI

/// Keep interactive offset local so scrolling never rebuilds the entire
/// timeline as a finger moves across a bubble.
struct SpyderTimelineReplyGesture: ViewModifier {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var travel: CGFloat = 0

    let enabled: Bool
    let action: () -> Void

    private func distance(_ drag: DragGesture.Value, in frame: CGRect) -> CGFloat {
        let rtl = direction == .rightToLeft
        let inset = rtl ? frame.maxX - drag.startLocation.x : drag.startLocation.x - frame.minX
        return SpyderTimelineSwipe.travel(horizontal: drag.translation.width, vertical: drag.translation.height,
                                          fromLeading: inset, rtl: rtl)
    }

    let viewport: () -> CGRect

    func body(content: Content) -> some View {
        content
            .offset(x: reduced ? 0 : direction == .rightToLeft ? -travel : travel)
            .background(alignment: .leading) {
                if travel > 0 && !reduced {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.body.weight(.medium))
                        .foregroundStyle(WalletTheme.secondary)
                        .frame(width: 44, height: 44)
                        .opacity(Double(min(1, travel / SpyderTimelineSwipe.distance)))
                        .accessibilityHidden(true)
                }
            }
            .animation(travel == 0 ? WalletTheme.Conversation.interaction(reduced: reduced) : nil, value: travel)
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .global)
                    .updating($travel) { drag, offset, transaction in
                        guard enabled else { return }
                        transaction.disablesAnimations = true
                        offset = distance(drag, in: viewport())
                    }
                    .onEnded { drag in
                        guard enabled, distance(drag, in: viewport()) >= SpyderTimelineSwipe.distance else { return }
                        action()
                    }, including: enabled ? .all : .subviews
            )
    }
}
