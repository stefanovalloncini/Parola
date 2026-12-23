import SwiftUI

extension View {
    @ViewBuilder
    func searchable(when condition: Bool, text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey) -> some View {
        if condition {
            searchable(text: text, placement: placement, prompt: prompt)
        } else {
            self
        }
    }
}
