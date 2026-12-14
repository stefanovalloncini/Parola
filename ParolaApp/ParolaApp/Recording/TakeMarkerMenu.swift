import AppKit
import SwiftUI

/// The marker button's menu: a plain marker first, then one item per quick label; no labels, no menu.
@MainActor
enum TakeMarkerMenu {
    static func groups(labels: [String], canMark: Bool, add: @escaping (String?) -> Void) -> [[MenuActionItem]] {
        guard !labels.isEmpty else { return [] }
        let plain = MenuActionItem(id: "marker", title: Text("Add Marker"), isEnabled: { canMark }, leaf: "Menu.Marker.Plain") { add(nil) }
        let labelled = labels.enumerated().map { index, label in
            MenuActionItem(id: "marker-\(index)", title: Text(verbatim: label), isEnabled: { canMark }, leaf: "Menu.Marker.Label.\(index)") {
                add(label)
            }
        }
        return [[plain], labelled]
    }
}

/// A marker button's press: a click adds a plain marker; a press held for `holdDuration` opens the labels when it lets go.
@MainActor
final class MarkerPress {
    nonisolated static let holdDuration = 0.5
    fileprivate var held = false
    let anchor: MenuAnchor
    private let openMenu: @MainActor (NSMenu) -> Void

    /// `openMenu` takes the place of the menu under the button, for a test.
    init(openMenu: (@MainActor (NSMenu) -> Void)? = nil) {
        let anchor = MenuAnchor()
        self.anchor = anchor
        self.openMenu = openMenu ?? { anchor.popUp($0) }
    }

    func release(groups: [[MenuActionItem]], plain: () -> Void) {
        let wasHeld = held
        held = false
        guard wasHeld, !groups.isEmpty else { return plain() }
        openMenu(NSHostingMenu(rootView: MenuActionGroups(groups: groups)))
    }
}

private struct MarkerLabelsAccess: ViewModifier {
    let groups: [[MenuActionItem]]
    let press: MarkerPress
    @GestureState private var pressing = false

    func body(content: Content) -> some View {
        if groups.isEmpty {
            content
        } else {
            content
                .background(MenuAnchorView(anchor: press.anchor))
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: MarkerPress.holdDuration)
                        .updating($pressing) { value, state, _ in state = value }
                        .onEnded { _ in press.held = true }
                )
                .onChange(of: pressing) { _, now in
                    if now { press.held = false }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0).onEnded { _ in
                        // The button's own action runs on this same release and reads `held`; clear it after.
                        Task { @MainActor in press.held = false }
                    }
                )
                .contextMenu { MenuActionGroups(groups: groups) }
                .menuAccessibility(groups)
        }
    }
}

extension View {
    /// The quick labels on a marker button: holding it or Control-clicking it opens them as a menu, and VoiceOver lists them as actions.
    func markerLabels(_ groups: [[MenuActionItem]], press: MarkerPress) -> some View {
        modifier(MarkerLabelsAccess(groups: groups, press: press))
    }
}
