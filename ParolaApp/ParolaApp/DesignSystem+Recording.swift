import SwiftUI

extension DS.Color {
    /// A take's Stop fill; white on it clears 4.5:1 in both appearances.
    static let recordingFillTheme = ThemeColor.brand(BrandPalette.recordingFill)
    static let recordingFill = recordingFillTheme.color

    /// Text on the amber warning fill: over 9:1 in both appearances.
    static let warningBannerInkRGBA = RGBA(0.08, 0.08, 0.08)
    static let warningBannerInk = ThemeColor.uniform(warningBannerInkRGBA).color
}
