import AppKit
import SwiftUI

/// One item of a menu that VoiceOver also offers as a named action, so the two keep one order and one wording.
struct MenuActionItem: Identifiable {
    let id: String
    let title: Text
    var symbol: String?
    /// Read when the menu or the action list is built, not on every pass of the view that owns the item.
    var isEnabled: () -> Bool = { true }
    var isDestructive = false
    /// A submenu's content; VoiceOver's action opens it as a menu of its own.
    var submenu: AnyView?
    var leaf = ""
    var perform: () -> Void = {}

    @MainActor
    func performFromAccessibility() {
        if let submenu {
            AccessibilityMenu.popUp(NSHostingMenu(rootView: submenu.menuIcons()))
        } else {
            perform()
        }
    }
}

/// Groups made only when their menu opens, so a row at rest builds none of its items.
struct DeferredMenuActionGroups: View {
    let groups: () -> [[MenuActionItem]]

    var body: some View {
        MenuActionGroups(groups: groups())
    }
}

/// Groups of items with a divider between two, as a menu draws them.
struct MenuActionGroups: View {
    let groups: [[MenuActionItem]]

    var body: some View {
        ForEach(Array(groups.filter { !$0.isEmpty }.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group) { MenuActionItemView(item: $0) }
        }
    }
}

struct MenuActionItemView: View {
    let item: MenuActionItem

    var body: some View {
        if let submenu = item.submenu {
            Menu { submenu } label: { label }
                .disabled(!item.isEnabled())
                .modifier(MenuItemLeaf(leaf: item.leaf))
        } else {
            Button(role: item.isDestructive ? .destructive : nil, action: item.perform) { label }
                .disabled(!item.isEnabled())
                .modifier(MenuItemLeaf(leaf: item.leaf))
        }
    }

    @ViewBuilder
    private var label: some View {
        if let symbol = item.symbol {
            Label { item.title } icon: { Image(systemName: symbol) }
        } else {
            item.title
        }
    }
}

private struct MenuItemLeaf: ViewModifier {
    let leaf: String

    func body(content: Content) -> some View {
        if leaf.isEmpty { content } else { content.axLeaf(leaf) }
    }
}

/// The enabled items as VoiceOver's named actions, in the menu's order.
struct OrderedActionButtons: View {
    let items: [MenuActionItem]

    var body: some View {
        // SwiftUI hands accessibility actions to AppKit last first, so they go in backwards to reach VoiceOver in order.
        ForEach(items.filter { $0.isEnabled() }.reversed()) { item in
            Button { item.performFromAccessibility() } label: { item.title }
        }
    }
}

extension View {
    /// The menu's items as the Actions rotor lists them, and Show Menu opening the menu itself.
    func menuAccessibility(_ groups: [[MenuActionItem]], showsMenu: Bool = false) -> some View {
        accessibilityActions { OrderedActionButtons(items: Array(groups.joined())) }
            .modifier(ShowMenuAction(groups: showsMenu ? groups : nil))
    }

    /// The same, with the items made only when VoiceOver reads the actions.
    func menuAccessibility(deferred groups: @escaping () -> [[MenuActionItem]]) -> some View {
        accessibilityActions { DeferredActionButtons(groups: groups) }
    }
}

private struct DeferredActionButtons: View {
    let groups: () -> [[MenuActionItem]]

    var body: some View {
        OrderedActionButtons(items: Array(groups().joined()))
    }
}

private struct ShowMenuAction: ViewModifier {
    let groups: [[MenuActionItem]]?

    func body(content: Content) -> some View {
        if let groups {
            content.accessibilityAction(.showMenu) {
                AccessibilityMenu.popUp(NSHostingMenu(rootView: MenuActionGroups(groups: groups).menuIcons()))
            }
        } else {
            content
        }
    }
}

/// A menu opened for VoiceOver, where the pointer is; it opens on the next turn so the request that asked gets its answer first.
@MainActor
enum AccessibilityMenu {
    static func popUp(_ menu: NSMenu) {
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}
