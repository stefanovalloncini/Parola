import SwiftUI

extension View {
    /// The accent made for a fill under white is too dark as text on a gray button at night.
    func quietButton() -> some View {
        buttonStyle(.bordered).tint(DS.Color.accentInk)
    }
}
