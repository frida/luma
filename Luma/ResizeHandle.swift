import SwiftUI

struct ResizeHandle: View {
    let axis: Axis
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    var body: some View {
        Divider()
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(width: axis == .horizontal ? Self.reach : nil, height: axis == .vertical ? Self.reach : nil)
                    .contentShape(Rectangle())
                    .platformPointer(axis == .horizontal ? .columnResize : .rowResize)
                    .gesture(
                        DragGesture(coordinateSpace: .global)
                            .onChanged { onDrag(axis == .horizontal ? $0.translation.width : $0.translation.height) }
                            .onEnded { _ in onEnd() }
                    )
            }
            .zIndex(1)
    }

    private static let reach: CGFloat = 11
}
