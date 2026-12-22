import AppKit
import SwiftUI

extension EntryRowMetrics {
    /// The side margin that centres a column of `columnWidth` in a pane `paneWidth` wide; none below it.
    static func columnMargin(paneWidth: CGFloat) -> CGFloat {
        max(0, (paneWidth - columnWidth) / 2)
    }
}

extension EntryRowMetrics {
    /// What a list row's content spans: the column, or the pane when it is narrower, less the list's own 24 pt inset each side.
    static func shelfWidth(paneWidth: CGFloat) -> CGFloat {
        min(paneWidth, columnWidth) - 2 * (DS.Spacing.medium + DS.Spacing.small)
    }
}

/// Keeps a list's rows to a centred reading column. The scroll view stays full width, so a pointer in the margins still scrolls.
private struct ReadingColumn: ViewModifier {
    let extraInset: CGFloat
    @State private var paneWidth: CGFloat = 0
    @State private var relayouts = 0
    @State private var relayoutAfterResize = false

    /// A List that loses its side margins keeps the width it had with them and overflows the pane; a new identity makes it lay out again once no window is resizing, since a List torn down mid-resize traps.
    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.horizontal, EntryRowMetrics.columnMargin(paneWidth: paneWidth) + extraInset)
            .background { ScrollerAtEdge(inset: EntryRowMetrics.columnMargin(paneWidth: paneWidth) + extraInset) }
            .transaction(value: paneWidth) { $0.animation = nil }
            .id(relayouts)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if EntryRowMetrics.columnMargin(paneWidth: paneWidth) > 0, EntryRowMetrics.columnMargin(paneWidth: width) == 0 {
                    if LiveResize.isActive { relayoutAfterResize = true } else { relayouts += 1 }
                }
                paneWidth = width
            }
            .onReceive(LiveResize.didEnd) { _ in
                guard relayoutAfterResize else { return }
                relayoutAfterResize = false
                if EntryRowMetrics.columnMargin(paneWidth: paneWidth) == 0 { relayouts += 1 }
            }
    }
}

/// The same margins for what sits above a list, so a page title lines up with its rows.
private struct ReadingColumnMargins: ViewModifier {
    @State private var paneWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, EntryRowMetrics.columnMargin(paneWidth: paneWidth))
            .transaction(value: paneWidth) { $0.animation = nil }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
    }
}

extension View {
    /// `extraInset` narrows the table itself, for a list whose rows reach back out by the same amount.
    func readingColumn(extraInset: CGFloat = 0) -> some View {
        modifier(ReadingColumn(extraInset: extraInset))
    }

    func readingColumnMargins() -> some View {
        modifier(ReadingColumnMargins())
    }
}

/// Side margins bring a list's scroll bar in with its rows, into the middle of a wide window; this puts it back at the pane's edge.
private struct ScrollerAtEdge: NSViewRepresentable {
    let inset: CGFloat

    func makeNSView(context: Context) -> EdgeView {
        EdgeView()
    }

    func updateNSView(_ view: EdgeView, context: Context) {
        view.inset = inset
        view.place()
    }

    final class EdgeView: NSView {
        var inset: CGFloat = 0
        private var waiting: Task<Void, Never>?
        private var resets: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place()
        }

        override func layout() {
            super.layout()
            place()
        }

        /// The list makes its scroll view after this view is there, so it is asked for again until it is.
        func place() {
            waiting?.cancel()
            guard window != nil else { return }
            waiting = Task { [weak self] in
                for _ in 0..<20 {
                    guard let self, !Task.isCancelled else { return }
                    if let scroll = self.listBehind() {
                        self.hold(scroll)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        /// The list sets its scroll bar's insets again once it has loaded, so they are put back whenever they change.
        private func hold(_ scroll: NSScrollView) {
            resets = scroll.observe(\.scrollerInsets, options: [.initial]) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    guard let self, scroll.scrollerInsets.right != -self.inset else { return }
                    scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: -self.inset)
                }
            }
        }

        /// The list this view lies behind: the sidebar is a table too, so it goes by the right edge, since a list reaches under an open sidebar on the left.
        private func listBehind() -> NSScrollView? {
            let frame = convert(bounds, to: nil)
            var parent = superview
            while let current = parent {
                if let found = Self.tables(in: current).first(where: {
                    let other = $0.convert($0.bounds, to: nil)
                    return abs(other.maxX - frame.maxX) < 1 && other.width > frame.width - 1
                }) { return found }
                parent = current.superview
            }
            return nil
        }

        private static func tables(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return scroll.documentView is NSTableView ? [scroll] : [] }
            return view.subviews.flatMap(tables(in:))
        }
    }
}
