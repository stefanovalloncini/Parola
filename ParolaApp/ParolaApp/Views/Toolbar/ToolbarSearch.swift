import AppKit
import SwiftUI

extension AppModel.Route {
    /// The field's own prompt: the Library's also takes a link, and a page whose full name runs past the field in some language has a shorter one there.
    func searchPrompt(acceptsLinks: Bool, bundle: Bundle = .main) -> String? {
        switch self {
        case .transcript where acceptsLinks: String(localized: "Search or paste a link", bundle: bundle)
        case .queue, .batch: String(localized: "Search.Prompt.Queue", bundle: bundle)
        case .recentlyDeleted: String(localized: "Search.Prompt.RecentlyDeleted", bundle: bundle)
        case .transcript, .statistics, .recording: searchTitle(bundle: bundle)
        }
    }

    /// What Edit ▸ Search is called on the page; Statistics and the Stage have nothing to search.
    func searchTitle(bundle: Bundle = .main) -> String? {
        switch self {
        case .transcript: String(localized: "Search Library", bundle: bundle)
        case .queue: String(localized: "Search Queue", bundle: bundle)
        case .batch: String(localized: "Search Queue", bundle: bundle)
        case .recentlyDeleted: String(localized: "Search Recently Deleted", bundle: bundle)
        case .statistics, .recording: nil
        }
    }
}

/// A page's search field at the toolbar's end; Edit ▸ Search (⌥⌘F) puts the caret in whichever page shows one. The Library's takes chips for its `key:value` words.
struct ToolbarSearch: ViewModifier {
    @Binding var text: String
    var chips: Binding<[SearchFieldChip]>?
    let route: AppModel.Route

    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    private var dictationHistory: Bool { route == .transcript && model.showsDictationHistory }

    private var prompt: String {
        if dictationHistory { return String(localized: "Search.Prompt.Dictations") }
        return route.searchPrompt(acceptsLinks: model.features.isEnabled(.youtube)) ?? ""
    }

    func body(content: Content) -> some View {
        field(content)
            .onSubmit(of: .search) { submit() }
            .searchFocused($focused)
            .background(SearchFieldWidthCap())
            .background(SearchFieldKeys(isEnabled: chips != nil && !dictationHistory, onEscape: escape, onDown: { model.focusFirstResult() }))
            .onChange(of: model.librarySearchFocusRequests) { _, _ in takeFocusRequest() }
            .task { takeFocusRequest() }
            .onChange(of: focused) { _, active in model.toolbarFit.setSearchActive(active) }
    }

    @ViewBuilder
    private func field(_ content: Content) -> some View {
        if let chips {
            content.searchable(text: $text, tokens: chips, placement: .toolbar, prompt: Text(verbatim: prompt)) { chip in
                Text(verbatim: chip.token.text)
            }
        } else {
            content.searchable(text: $text, placement: .toolbar, prompt: Text(verbatim: prompt))
        }
    }

    /// A search link can ask before the page with the field is up, as at launch: the count holds the request until a field takes it.
    private func takeFocusRequest() {
        guard model.librarySearchFocusRequests > 0 else { return }
        model.librarySearchFocusRequests = 0
        focused = true
    }

    private func submit() {
        guard !dictationHistory else { return }
        model.submitSearchLink(on: route)
        if route == .transcript, model.searchLink == nil { model.submitSearchField() }
    }

    private func escape() -> Bool {
        guard model.escapeSearchField() else { return false }
        focused = false
        return true
    }
}

extension View {
    func toolbarSearch(text: Binding<String>, chips: Binding<[SearchFieldChip]>? = nil, for route: AppModel.Route) -> some View {
        modifier(ToolbarSearch(text: text, chips: chips, route: route))
    }
}

/// Esc and the down arrow in the toolbar's search field, which the system field doesn't hand on: Esc clears the query and the arrow goes down to the results.
private struct SearchFieldKeys: NSViewRepresentable {
    let isEnabled: Bool
    let onEscape: () -> Bool
    let onDown: () -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onEscape = onEscape
        context.coordinator.onDown = onDown
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var isEnabled = false
        var onEscape: () -> Bool = { false }
        var onDown: () -> Bool = { false }
        private var monitor: Any?

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, MainActor.assumeIsolated({ self.consumes(event) }) else { return event }
                return nil
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func consumes(_ event: NSEvent) -> Bool {
            guard isEnabled, let window = view?.window, event.window === window, fieldHasKeyboard(in: window),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
            switch event.keyCode {
            case 53: return onEscape()
            case 125: return onDown()
            default: return false
            }
        }

        private func fieldHasKeyboard(in window: NSWindow) -> Bool {
            guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText() else { return false }
            return window.toolbar?.items.contains { ($0 as? NSSearchToolbarItem)?.searchField === editor.delegate } == true
        }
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
