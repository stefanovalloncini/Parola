import SwiftUI
import ParolaCore

/// ⌘K's panel over one window: a scrim and the panel, shown while the palette's host is this window.
struct QuickSearchOverlay: View {
    let host: PaletteModel.Host

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = model.quickSearch
        let shown = palette.host == host
        ZStack(alignment: .top) {
            if shown {
                Color.black.opacity(scheme == .dark ? 0.5 : 0.16)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { palette.dismiss() }
                    .accessibilityHidden(true)
                QuickSearchPanel(palette: palette)
                    .padding(.top, 72)
                    .padding(.horizontal, DS.Spacing.medium)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: shown)
    }
}

struct QuickSearchPanel: View {
    let palette: PaletteModel

    @Environment(AppModel.self) private var model
    @State private var listHeight: CGFloat = 0

    private static let maxListHeight: CGFloat = 400

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous) }

    private var chips: Binding<[LibrarySearchQuery.Token]> {
        Binding(
            get: { palette.chips },
            set: { kept in for token in palette.chips where !kept.contains(token) { palette.removeChip(token) } }
        )
    }

    private var draft: Binding<String> {
        Binding(get: { palette.draft }, set: { palette.setDraft($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchTokenField(
                chips: chips, text: draft, prompt: String(localized: "Search recordings, people, commands"),
                onKey: { palette.handle($0) }
            )
            .padding(.horizontal, DS.Spacing.medium)
            .padding(.vertical, DS.Spacing.small)
            .frame(minHeight: 52)
            .axLeaf("TextField.Query")
            Divider()
            if !palette.layout.strip.isEmpty {
                strip
                Divider()
            }
            results
            Divider()
            keys
        }
        .frame(width: 600)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(DS.Color.separator, lineWidth: 1))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .axBranch("Palette")
    }

    private var strip: some View {
        HStack(spacing: DS.Spacing.snug) {
            ForEach(palette.layout.strip) { item in
                let on = item.group == palette.narrowed
                Button {
                    palette.narrow(to: item.group)
                } label: {
                    Text(verbatim: "\(item.title) \(item.count)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(on ? DS.Color.accentInk : DS.Color.secondaryText)
                        .padding(.horizontal, DS.Spacing.small + 2)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(on ? DS.Color.accentWash : DS.Palette.subtleFill))
                }
                .buttonStyle(WashOverButtonStyle(tinted: false, isChosen: on))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.medium)
        .padding(.vertical, DS.Spacing.small)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(palette.layout.sections) { section in
                        QuickSearchSection(section: section, palette: palette)
                    }
                    if palette.isEmptyResult {
                        Text("No matches")
                            .font(.system(size: 13))
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, DS.Spacing.large)
                            .onAppear { announce(String(localized: "No matches")) }
                    }
                }
                .padding(6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight, Self.maxListHeight))
            .onChange(of: palette.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
                // The field keeps the keyboard, so the row the arrows land on is never focused.
                if let row = palette.selectedRow { announce(row.spokenLabel) }
            }
        }
    }

    private var keys: some View {
        HStack(spacing: 14) {
            hint(["↑", "↓"], "move")
            hint(["↩"], "open")
            hint(["⌘↩"], "new window")
            hint(["⌥↩"], "reveal")
            if palette.narrowed == nil {
                hint(["⇥"], "narrow")
            } else {
                hint(["⇧⇥"], "widen")
            }
            hint(["esc"], "close")
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(DS.Color.secondaryText)
        .padding(.horizontal, DS.Spacing.medium)
        .padding(.vertical, 9)
        .accessibilityHidden(true)
    }

    private func hint(_ caps: [String], _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            ForEach(caps, id: \.self) { KeyCap(glyph: $0, selected: false) }
            Text(label)
        }
    }
}

private struct QuickSearchSection: View {
    let section: PaletteSection
    let palette: PaletteModel

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if section.group != .results { header }
            ForEach(section.rows) { row in
                PaletteRowView(row: row, selected: row.id == palette.selectedID, serif: model.settings.serifTranscript)
                    .id(row.id)
                    .onTapGesture {
                        palette.select(row.id)
                        palette.activate(.here)
                    }
                    .accessibilityAction {
                        palette.select(row.id)
                        palette.activate(.here)
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: section.group.title))
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.small) {
            Text(verbatim: section.group.title).fontWeight(.semibold)
            if let count = section.countLabel {
                Text(verbatim: count).foregroundStyle(DS.Color.secondaryText.opacity(0.7))
            }
            Spacer(minLength: 0)
            if section.hasMore {
                Button {
                    palette.narrow(to: section.group)
                } label: {
                    HStack(spacing: 4) {
                        Text("show all")
                        KeyCap(glyph: "⇥", selected: false)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(DS.Color.secondaryText)
                }
                .buttonStyle(.quiet)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(DS.Color.secondaryText)
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct PaletteRowView: View {
    let row: PaletteRow
    let selected: Bool
    let serif: Bool

    @Environment(AppModel.self) private var model
    @State private var hovering = false

    private var isHit: Bool { row.kind == .hit }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let label = row.label {
                    LabelDot(tint: model.labels.tint(of: label), side: 11, onAccent: selected)
                } else {
                    Image(systemName: row.symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? DS.Color.onAccent.opacity(0.8) : DS.Color.secondaryText)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.marked(row.title, row.highlights, selected: selected))
                    .font(isHit ? .system(size: 14, design: serif ? .serif : .default) : .system(size: 14.5))
                    .lineLimit(isHit ? 2 : 1)
                    .truncationMode(.tail)
                if let subtitle = row.subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? DS.Color.onAccent.opacity(0.8) : DS.Color.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing = row.trailing {
                Text(verbatim: trailing)
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? DS.Color.onAccent.opacity(0.8) : DS.Color.secondaryText)
                    .lineLimit(1)
            }
            if !row.shortcut.isEmpty {
                HStack(spacing: 3) {
                    ForEach(row.shortcut, id: \.self) { KeyCap(glyph: $0, selected: selected) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 36)
        .foregroundStyle(selected ? DS.Color.onAccent : DS.Color.primaryText)
        .background(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).fill(fill))
        .opacity(row.isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: row.spokenLabel))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .axLeaf("Row.\(row.id)")
    }

    private var fill: Color {
        if selected { return DS.Color.accentFill }
        return hovering && row.isEnabled ? DS.Palette.subtleFill : .clear
    }

    static func marked(_ text: String, _ highlights: [Range<Int>], selected: Bool) -> AttributedString {
        let characters = Array(text)
        let tints = !selected && SearchSnippetText.accentReadsAsTint
        var result = AttributedString()
        var cursor = 0
        for range in highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= cursor && range.upperBound <= characters.count {
            result.append(AttributedString(String(characters[cursor..<range.lowerBound])))
            var hit = AttributedString(String(characters[range]))
            hit.inlinePresentationIntent = .stronglyEmphasized
            if tints { hit.foregroundColor = DS.Color.accentInk }
            if selected { hit.underlineStyle = .single }
            result.append(hit)
            cursor = range.upperBound
        }
        if cursor < characters.count { result.append(AttributedString(String(characters[cursor...]))) }
        return result
    }
}

struct KeyCap: View {
    let glyph: String
    let selected: Bool

    var body: some View {
        Text(verbatim: glyph)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(selected ? DS.Color.onAccent : DS.Color.secondaryText)
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(selected ? DS.Color.onAccentWash : DS.Palette.subtleFill))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DS.Color.separator, lineWidth: 1))
            .accessibilityHidden(true)
    }
}
