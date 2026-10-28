import SwiftUI

extension View {
    /// Action rows in a toolbar menu carry their symbol, in the menu's own grey rather than the window's accent.
    func menuIcons() -> some View {
        labelStyle(.titleAndIcon).tint(.primary)
    }
}
