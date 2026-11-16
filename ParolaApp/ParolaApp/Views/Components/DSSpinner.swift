import SwiftUI

/// A circular ProgressView at one fixed side, so a morphing or resizing parent can't hand AppKit a max below its min.
struct DSSpinner: View {
    var fraction: Double? = nil
    var size: ControlSize = .small

    nonisolated static func side(for size: ControlSize) -> CGFloat {
        switch size {
        case .mini: 12
        case .small: 16
        case .regular: 20
        default: 32
        }
    }

    var body: some View {
        let side = Self.side(for: size)
        Group {
            if let fraction {
                ProgressView(value: fraction).progressViewStyle(.circular)
            } else {
                ProgressView()
            }
        }
        .controlSize(size)
        .frame(width: side, height: side)
    }
}
