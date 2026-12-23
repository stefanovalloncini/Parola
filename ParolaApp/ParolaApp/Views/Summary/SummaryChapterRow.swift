import SwiftUI
import ParolaCore

struct SummaryChapterRow: View {
    let chapter: Chapter
    let style: MarkdownStyle
    var isCurrent = false
    var showsHairline = true
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var hovering = false

    private var timeColumn: CGFloat { style.scaled(56) }

    var body: some View {
        Button {
            model.seekTo(chapter: chapter)
        } label: {
            HStack(spacing: 0) {
                Text(Timecode.format(chapter.start))
                    .font(.system(size: style.scaled(13)).monospacedDigit())
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: timeColumn, alignment: .leading)
                Text(chapter.title)
                    .font(style.text)
                    .foregroundStyle(DS.Color.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "play.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.accentInk)
                    .opacity(hovering ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, DS.Spacing.small)
            .frame(minHeight: 36)
            .padding(.horizontal, DS.Spacing.small)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(wash)
            )
            .overlay(alignment: .leading) {
                if isCurrent {
                    Capsule()
                        .fill(DS.Color.highlightInk)
                        .frame(width: 3)
                        .padding(.vertical, DS.Spacing.small)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -DS.Spacing.small)
        .overlay(alignment: .bottom) {
            if showsHairline {
                Rectangle()
                    .fill(DS.Palette.divider)
                    .frame(height: 1 / displayScale)
                    .padding(.leading, timeColumn)
            }
        }
        .onHover { hovering = $0 }
        .rowStateAnimation(hovering)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var wash: Color {
        if isCurrent { return DS.Color.nowWash }
        return hovering ? DS.Palette.surfaceHover : .clear
    }
}
