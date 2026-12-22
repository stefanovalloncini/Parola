import SwiftUI

extension DS {
    enum Intro {
        static let buttonInset: CGFloat = 48
        static let buttonMinWidth: CGFloat = 108
        static let controlSide: CGFloat = 24
    }
}

extension DS.Font {
    /// The sentence the introduction's voice reads, two lines wide on the smallest window.
    static let introductionSentence = SwiftUI.Font.system(size: 30, weight: .semibold)
}
