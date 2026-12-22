import SwiftUI

enum FailureAlertPage {
    /// The library, under every sheet.
    case root
    case sheet
    /// Closes as it fails or has an alert of its own: the error waits for the page under it.
    case quietSheet
}

/// Shows `AppModel.lastError` on the page in front: an alert doesn't come up from a page with a sheet over it.
private struct FailureAlert: ViewModifier {
    let page: FailureAlertPage
    @Environment(AppModel.self) private var model
    @State private var id = UUID()

    private var isShown: Bool { page != .quietSheet && model.failureAlertPages.last == id }

    func body(content: Content) -> some View {
        content
            .alert(
                "Something went wrong",
                isPresented: Binding(
                    get: { isShown && model.lastError != nil },
                    set: { if !$0, isShown { model.lastError = nil } }
                ),
                presenting: model.lastError
            ) { _ in
                Button("OK", role: .cancel) { model.lastError = nil }
            } message: { error in
                Text(error)
            }
            .onAppear(perform: open)
            .onDisappear { model.failureAlertPages.removeAll { $0 == id } }
    }

    private func open() {
        guard !model.failureAlertPages.contains(id) else { return }
        if page == .root { model.failureAlertPages = [] }
        model.failureAlertPages.append(id)
    }
}

extension View {
    func failureAlert(_ page: FailureAlertPage = .sheet) -> some View {
        modifier(FailureAlert(page: page))
    }
}
