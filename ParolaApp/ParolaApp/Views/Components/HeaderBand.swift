import SwiftUI

struct HeaderBandPageKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct HeaderBandUnderKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// Marks a page's root as drawing its own top: the toolbar's background steps aside for the header band.
    func headerBandPage() -> some View {
        preference(key: HeaderBandPageKey.self, value: true)
    }

    /// Marks a vertical scroll view the header band follows, which reports one `Bool` as its content crosses; one mounted under another page passes `isActive: false`.
    func headerBandSource(isActive: Bool = true) -> some View {
        modifier(HeaderBandSource(isActive: isActive))
    }

    /// Mounted once over the detail column: an opaque band and hairline that show while a source has content under the toolbar.
    func headerBand() -> some View {
        modifier(HeaderBandMount())
    }
}

private struct HeaderBandSource: ViewModifier {
    let isActive: Bool
    @State private var isUnder = false

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 0.5
            } action: { _, under in
                isUnder = under
            }
            .preference(key: HeaderBandUnderKey.self, value: isActive && isUnder)
    }
}

private struct HeaderBandMount: ViewModifier {
    @State private var isShown = false
    @State private var height: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Only mounted while shown, so a page that hasn't opted in draws nothing under its toolbar.
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { height = $0 }
            .onPreferenceChange(HeaderBandUnderKey.self) { isShown = $0 }
            .overlay(alignment: .top) {
                if isShown {
                    HeaderBand(height: height)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: isShown)
    }
}

struct HeaderBand: View {
    let height: CGFloat

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        DS.Palette.band
            .frame(height: height)
            .overlay(alignment: .bottom) {
                DS.Palette.divider.frame(height: 1 / displayScale)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
