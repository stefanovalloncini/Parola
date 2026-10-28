import AppKit
import SwiftUI

extension AppModel.Route {
    /// The field's own prompt: the Library's also takes a link.
    func searchPrompt(acceptsLinks: Bool, bundle: Bundle = .main) -> String? {
        guard self == .transcript, acceptsLinks else { return searchTitle(bundle: bundle) }
        return String(localized: "Search or paste a link", bundle: bundle)
    }

    /// The page's search field and Edit ▸ Search both use this name; Statistics and the Stage have nothing to search.
    func searchTitle(bundle: Bundle = .main) -> String? {
        switch self {
        case .transcript: String(localized: "Search Library", bundle: bundle)
        case .queue: String(localized: "Search Queue", bundle: bundle)
        case .batch: String(localized: "Search Batch", bundle: bundle)
        case .recentlyDeleted: String(localized: "Search Recently Deleted", bundle: bundle)
        case .statistics, .recording: nil
        }
    }
}

/// A page's search field at the toolbar's end; Edit ▸ Search (⌥⌘F) puts the caret in whichever page shows one.
struct ToolbarSearch: ViewModifier {
    @Binding var text: String
    let route: AppModel.Route

    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    private var dictationHistory: Bool { route == .transcript && model.showsDictationHistory }

    private var prompt: String {
        if dictationHistory { return String(localized: "Search Dictations") }
        return route.searchPrompt(acceptsLinks: model.features.isEnabled(.youtube)) ?? ""
    }

    func body(content: Content) -> some View {
        content
            .searchable(
                text: $text, placement: .toolbar,
                prompt: Text(verbatim: prompt)
            )
            .onSubmit(of: .search) { if !dictationHistory { model.submitSearchLink(on: route) } }
            .searchFocused($focused)
            .background(SearchFieldWidthCap())
            .onChange(of: model.librarySearchFocusRequests) { _, _ in focused = true }
            .onChange(of: focused) { _, active in model.toolbarFit.setSearchActive(active) }
    }
}

extension View {
    func toolbarSearch(text: Binding<String>, for route: AppModel.Route) -> some View {
        modifier(ToolbarSearch(text: text, route: route))
    }
}

/// Keeps the open search field at a width the toolbar's flexible gap can live beside, so the pane picker and the document capsule keep their room.
private struct SearchFieldWidthCap: NSViewRepresentable {
    static let width: CGFloat = 200

    func makeNSView(context: Context) -> NSView {
        CapView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class CapView: NSView {
        private var toolbarObservation: NSKeyValueObservation?
        private var itemObserver: (any NSObjectProtocol)?

        isolated deinit {
            if let itemObserver { NotificationCenter.default.removeObserver(itemObserver) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            toolbarObservation = window?.observe(\.toolbar, options: [.initial, .new]) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.follow(window.toolbar) }
            }
        }

        private func follow(_ toolbar: NSToolbar?) {
            if let itemObserver { NotificationCenter.default.removeObserver(itemObserver) }
            itemObserver = nil
            guard let toolbar else { return }
            Self.cap(toolbar)
            itemObserver = NotificationCenter.default.addObserver(forName: NSToolbar.willAddItemNotification, object: toolbar, queue: .main) { [weak toolbar] _ in
                Task { @MainActor in
                    if let toolbar { Self.cap(toolbar) }
                }
            }
        }

        private static let identifier = "parola.searchFieldWidthCap"

        private static func cap(_ toolbar: NSToolbar) {
            for case let item as NSSearchToolbarItem in toolbar.items {
                let field = item.searchField
                guard !field.constraints.contains(where: { $0.identifier == identifier }) else { continue }
                let cap = field.widthAnchor.constraint(lessThanOrEqualToConstant: SearchFieldWidthCap.width)
                cap.identifier = identifier
                cap.isActive = true
            }
        }
    }
}
