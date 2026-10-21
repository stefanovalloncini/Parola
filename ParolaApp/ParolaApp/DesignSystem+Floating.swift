import SwiftUI

extension DS.Radius {
    /// Multi-row floating glass faces: the expanded HUD, the captions panel, the Mini Player, a two-line toast.
    static let floating: CGFloat = 22
}

extension DS {
    enum Floating {
        static let capsuleHeight: CGFloat = 36
        /// A round glyph button inside a 36 pt capsule: a 6 pt inset, so it sits concentric.
        static let control: CGFloat = 24
        /// The same inside the 56 pt overlay capsule.
        static let controlLarge: CGFloat = 28
        /// The top fade on live text in HUD-sized boxes; the Stage keeps its own 40.
        static let liveFade: CGFloat = 16
        static let hoverHide: TimeInterval = 1.2

        /// A take's Stop in a one-row face; dictation's Stop stays a neutral circle.
        @MainActor
        static var takeStop: some View {
            Image(systemName: "stop.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: control, height: control)
                .background(Circle().fill(DS.Color.recordingFill))
        }
    }
}

extension DS.Motion {
    static let floatIn = SwiftUI.Animation.spring(duration: 0.3, bounce: 0.12)
    static let floatOut = SwiftUI.Animation.easeIn(duration: 0.16)
    static let floatResize = SwiftUI.Animation.easeOut(duration: 0.22)
    static let floatResizeDuration: TimeInterval = 0.22
}
