import SwiftUI

@MainActor
enum OnboardingLayout {
    static let margin: CGFloat = 24
    static let padColumn: CGFloat = 720
    static let padMargin: CGFloat = 48

    static func isWide(width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= padColumn
    }

    static func columnWidth(for width: CGFloat) -> CGFloat {
        isWide(width: width) ? min(padColumn, width - padMargin * 2) : max(width - margin * 2, 0)
    }

    /// Where every headline after Welcome starts, from the top of the page: one row for all of them, so none moves between pages.
    static func anchor(width: CGFloat, height: CGFloat) -> CGFloat {
        let belowBar = OnboardingTopBar.clearance + 28
        return isWide(width: width) ? max(belowBar, (height * 0.26).rounded()) : belowBar
    }
}

extension EnvironmentValues {
    @Entry var onboardingIsWide = false
}

extension DynamicTypeSize {
    var oneStepLarger: DynamicTypeSize {
        let sizes = Self.allCases
        guard let index = sizes.firstIndex(of: self), index + 1 < sizes.count else { return self }
        return sizes[index + 1]
    }
}

struct OnboardingScreen<Content: View>: View {
    enum Placement {
        case anchored
        case centred
    }

    let primaryTitle: LocalizedStringKey
    let primaryAction: () -> Void
    var placement: Placement = .anchored
    @ViewBuilder let content: () -> Content
    @State private var overflows = false

    var body: some View {
        GeometryReader { page in
            let column = OnboardingLayout.columnWidth(for: page.size.width)
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    ScrollView(.vertical) {
                        VStack(alignment: placement == .anchored ? .leading : .center, spacing: 0) {
                            if placement == .anchored {
                                Color.clear.frame(height: OnboardingLayout.anchor(width: page.size.width, height: page.size.height))
                            }
                            content()
                            if placement == .anchored {
                                Spacer(minLength: 24)
                            }
                        }
                        .frame(width: column)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                        .environment(\.onboardingIsWide, OnboardingLayout.isWide(width: page.size.width))
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(OnboardingPreview.isOn(.scrolledToEnd) ? .bottom : nil)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentSize.height > geometry.containerSize.height
                    } action: { _, taller in
                        overflows = taller
                    }
                    .mask {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: overflows ? 24 : 0)
                        }
                        .padding(.top, overflows ? OnboardingTopBar.clearance : 0)
                    }
                }

                Button(action: primaryAction) {
                    Text(primaryTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .frame(width: column)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct OnboardingHeader: View {
    let headline: LocalizedStringKey
    let lines: [LocalizedStringKey]
    let isActive: Bool

    @Environment(\.onboardingIsWide) private var isWide
    @ScaledMetric(relativeTo: .largeTitle) private var wideHeadline: CGFloat = 46
    @AccessibilityFocusState private var headlineFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: isWide ? 12 : 10) {
            Text(headline)
                .font(isWide ? .system(size: wideHeadline, weight: .bold) : .largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headlineFocused)
                .onboardingEntrance(order: 0, isActive: isActive)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(lines[index])
                        .font(isWide ? .title2 : .title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onboardingEntrance(order: 1, isActive: isActive)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: isActive) { _, active in
            if active { headlineFocused = true }
        }
    }
}

extension View {
    /// Fades and lifts a block in when its page becomes the current one, later the lower it sits; nothing moves with Reduce Motion.
    func onboardingEntrance(order: Int, isActive: Bool) -> some View {
        modifier(OnboardingEntrance(order: order, isActive: isActive))
    }
}

private struct OnboardingEntrance: ViewModifier {
    let order: Int
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 10)
            .onChange(of: isActive, initial: true) { _, active in
                guard !reduceMotion else { return }
                if active {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(min(0.07 * Double(order), 0.21))) {
                        shown = true
                    }
                } else {
                    // The page is still sliding out: hide it once it is off screen, so it can come in again.
                    withAnimation(.linear(duration: 0.01).delay(0.6)) { shown = false }
                }
            }
    }
}
