import SwiftUI

struct FilterChip: View {
    let title: String
    let isSelected: Bool
    var tint: Color?
    var showsClear = false
    var clearHint: LocalizedStringKey?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.snug) {
                if let tint {
                    Circle().fill(tint).frame(width: 8, height: 8)
                }
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.6 : 1)
                if isSelected, showsClear {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .opacity(0.85)
                }
            }
            .padding(.horizontal, tint == nil ? DS.Spacing.regular : 14)
            .padding(.vertical, DS.Spacing.hair)
            .frame(minHeight: DS.Layout.chipHeight)
            .foregroundStyle(isSelected ? DS.Color.onAccent : Color.primary)
            .background(Capsule(style: .continuous).fill(isSelected ? DS.Color.accentFill : Color(.secondarySystemFill)))
            .frame(minHeight: DS.Layout.chipTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChipPressStyle())
        .hoverEffect(.highlight)
        .opacity(isEnabled ? 1 : DS.Opacity.disabled)
        .animation(DS.Motion.chipSelect, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(hint)
    }
}

private extension FilterChip {
    var hint: Text {
        if isSelected, showsClear, let clearHint { return Text(clearHint) }
        return Text(verbatim: "")
    }
}

private struct ChipPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct FilterChipRow<Value: Hashable>: View {
    struct Item: Identifiable {
        let value: Value
        let title: String
        var tint: Color?
        var id: Value { value }
    }

    let items: [Item]
    let allTitle: String?
    let menuTitle: LocalizedStringKey
    var clearHint: LocalizedStringKey?
    var margin: CGFloat = DS.Layout.screenMargin
    @Binding var selection: Value?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            menu
        } else {
            chips
        }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Spacing.small) {
                    if let allTitle {
                        FilterChip(title: allTitle, isSelected: selection == nil) { selection = nil }
                    }
                    ForEach(items) { item in
                        FilterChip(
                            title: item.title,
                            isSelected: selection == item.value,
                            tint: item.tint,
                            showsClear: allTitle == nil,
                            clearHint: clearHint
                        ) {
                            selection = selection == item.value ? nil : item.value
                        }
                        .id(item.value)
                    }
                }
                .padding(.vertical, DS.Spacing.hair)
            }
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .sensoryFeedback(.selection, trigger: selection)
            .onChange(of: selection) { _, value in
                guard let value else { return }
                withAnimation(DS.Motion.chipSelect) { proxy.scrollTo(value, anchor: .center) }
            }
        }
    }

    private var menu: some View {
        Menu {
            Picker(menuTitle, selection: $selection) {
                Text(menuAllTitle).tag(Value?.none)
                ForEach(items) { item in
                    Text(item.title).tag(Value?.some(item.value))
                }
            }
        } label: {
            Label(selectedTitle, systemImage: "line.3.horizontal.decrease")
        }
        .padding(.horizontal, margin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selectedTitle: String {
        items.first { $0.value == selection }?.title ?? menuAllTitle
    }

    /// The menu has no second tap to clear a choice, so it always lists this one.
    private var menuAllTitle: String { allTitle ?? String(localized: "All") }
}
