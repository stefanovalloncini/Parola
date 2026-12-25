import SwiftUI

extension View {
    /// Opens at half the screen. Opaque, because on the system's glass the page behind shows through the text.
    func halfHeightSheet(on ground: Color = Color(.systemBackground), detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        presentationDetents(detents).presentationBackground(ground)
    }

    func halfHeightForm() -> some View {
        halfHeightSheet(on: Color(.systemGroupedBackground))
    }
}
