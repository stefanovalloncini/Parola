import SwiftUI

extension View {
    @ViewBuilder
    func searchable(when condition: Bool, text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        if condition {
            searchable(text: text, prompt: prompt)
        } else {
            self
        }
    }
}
