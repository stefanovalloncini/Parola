import AppKit
import ParolaCore
import ParolaDictation
import SwiftUI

struct DictationHistoryRowActions {
    var copy: () -> Void
    var copyOriginal: () -> Void
    var insertAgain: () -> Void
    var transcribeAgain: () -> Void
    var transcribeWith: (ModelVariant.ID) -> Void = { _ in }
    var cleanUpAgain: () -> Void
    var saveToLibrary: () -> Void
    var showInLibrary: () -> Void
    var playAudio: () -> Void
    var exportAudio: () -> Void
    var delete: () -> Void
}

/// One kept dictation on the Library's row grid: the app it went to, when, and what was said.
struct DictationHistoryRow: View {
    let record: DictationRecord
    let isSelected: Bool
    let isExpanded: Bool
    /// The last row of its day, with no row under it to be parted from.
    var endsGroup = false
    let hasAudio: Bool
    let isTranscribing: Bool
    var notice: String?
    /// The style that wrote the text, by name; nil on Voice.
    var styleName: String?
    var isPlayingAudio = false
    let canInsert: Bool
    let now: Date
    /// The installed models Transcribe With offers, the one dictation uses now first.
    var transcribeModels: [ModelVariant] = []
    let actions: DictationHistoryRowActions

    @State private var hovered = false
    @State private var copied = false
    @Environment(\.backgroundProminence) private var backgroundProminence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private static let actionSpacing = DS.Spacing.tight

    private var onAccent: Bool { DS.onAccent(isSelected: isSelected, prominence: backgroundProminence) }
    private var primaryInk: Color { onAccent ? DS.Color.onAccent : DS.Color.primaryText }
    private var secondaryInk: Color { onAccent ? DS.Color.onAccentSecondary : DS.Color.secondaryText }
    private var revealed: Bool { hovered || isSelected }

    private var appName: String { record.appName ?? String(localized: "Dictation") }

    private var time: String {
        record.date.formatted(.dateTime.hour().minute().locale(AppFormat.locale))
    }

    private var subline: String? {
        var parts: [String] = []
        if let host = record.host { parts.append(host) }
        if let styleName { parts.append(styleName) }
        if let language = record.translatedInto { parts.append("→ " + SupportedLanguages.displayName(for: language)) }
        if record.libraryEntryID != nil { parts.append(String(localized: "In Library")) }
        return parts.isEmpty ? nil : "· " + parts.joined(separator: " · ")
    }

    /// Its transcription failed, so running the audio again is a retry.
    private var failedTake: Bool {
        if case .notInserted = record.outcome { !record.hasText } else { false }
    }

    private var lineTwo: (text: String, isNote: Bool) {
        if record.hasText { return (record.finalText, false) }
        if record.isInterrupted { return (String(localized: "Cut short when Parola quit. Transcribe it to get the text."), true) }
        if record.outcome == .empty { return (String(localized: "Nothing heard"), true) }
        return (record.outcome.reason.map { FailureText.reason($0) } ?? String(localized: "Nothing heard"), true)
    }

    var body: some View {
        HStack(alignment: isExpanded ? .top : .center, spacing: DS.Spacing.regular) {
            EntryTile(kind: .dictation, sourceAppBundleID: record.bundleID, onAccent: onAccent)
            VStack(alignment: .leading, spacing: 3) {
                titleLine
                textLines
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, isExpanded ? DS.Spacing.regular : 0)
        .frame(minHeight: EntryRowMetrics.height)
        .padding(.horizontal, DS.Spacing.small)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DS.Palette.divider.opacity(isSelected || hovered || endsGroup ? 0 : 1))
                .frame(height: 1 / displayScale)
                .padding(.leading, DS.Spacing.small + EntryRowMetrics.rowTextInset)
                .padding(.trailing, DS.Spacing.small)
        }
        .rowChrome(selected: isSelected, hovered: hovered, selection: .native)
        .onHover { hovered = $0 }
        .contextMenu { MenuActionGroups(groups: menuGroups(includingCopy: true)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .menuAccessibility(menuGroups(includingCopy: true))
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.snug) {
            Text(verbatim: appName)
                .font(DS.Font.heading)
                .foregroundStyle(primaryInk)
                .lineLimit(1)
            if let subline {
                Text(verbatim: subline)
                    .font(DS.Font.secondary)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if record.isInterrupted {
                chip(String(localized: "Interrupted"), tokens: DS.Color.warningChip)
            } else if let edit = record.edit, record.outcome == .inserted {
                chip(String(localized: "Edited"), tokens: DS.Color.neutralChip)
                    .help(edit.instruction)
            } else if let title = record.outcome.chipTitle, let tokens = record.outcome.chipTokens {
                chip(title, tokens: tokens)
                    .help(record.outcome.reason.map { FailureText.reason($0) } ?? "")
            }
            Spacer(minLength: DS.Spacing.regular)
            Color.clear
                .frame(width: Self.actionsWidth, height: 1)
                .overlay(alignment: .trailing) { actionButtons }
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capMiddle }
            Text(verbatim: time)
                .font(DS.Font.secondary)
                .monospacedDigit()
                .foregroundStyle(secondaryInk)
                .lineLimit(1)
                .frame(width: EntryRowMetrics.durationWidth, alignment: .trailing)
        }
    }

    private func chip(_ title: String, tokens: (fill: Color, text: Color)) -> some View {
        Text(verbatim: title)
            .font(DS.Font.caption)
            .foregroundStyle(onAccent ? DS.Color.onAccent : tokens.text)
            .lineLimit(1)
            .padding(.horizontal, DS.Spacing.snug)
            .padding(.vertical, 1)
            .background(Capsule(style: .continuous).fill(onAccent ? DS.Color.onAccentWash : tokens.fill))
            .fixedSize()
    }

    private var textLines: some View {
        VStack(alignment: .leading, spacing: 3) {
            let line = lineTwo
            Text(verbatim: line.text)
                .font(DS.Font.excerpt)
                .foregroundStyle(line.isNote ? secondaryInk : primaryInk.opacity(onAccent ? 1 : 0.72))
                .lineLimit(isExpanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: isExpanded)
                .help(record.finalText)
            if let note = record.cleanupFailure?.note() {
                Text(verbatim: note)
                    .font(DS.Font.caption)
                    .foregroundStyle(onAccent ? DS.Color.onAccentSecondary : DS.Color.warningText)
                    .lineLimit(1)
            }
            if let notice {
                Text(verbatim: notice)
                    .font(DS.Font.caption)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
            }
            if isExpanded, let edit = record.edit {
                Text(verbatim: edit.instruction)
                    .font(DS.Font.caption)
                    .foregroundStyle(secondaryInk)
                    .padding(.top, 2)
            }
            if isExpanded, let original = record.originalText {
                Text("Original")
                    .font(DS.Font.caption)
                    .foregroundStyle(secondaryInk)
                    .padding(.top, 2)
                Text(verbatim: original)
                    .font(DS.Font.excerpt)
                    .foregroundStyle(secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static let actionsWidth = RowActionSlot.width * 4 + actionSpacing * 3
    /// How far the middle of the title's capitals stands above its baseline.
    private nonisolated static let capMiddle: CGFloat = 5

    /// Before the time, in room kept for them, so nothing moves when they appear.
    @ViewBuilder
    private var actionButtons: some View {
        if isTranscribing {
            ProgressView()
                .controlSize(.small)
        } else {
            HStack(spacing: Self.actionSpacing) {
                if hasAudio {
                    playButton
                        .opacity(revealed || isPlayingAudio ? 1 : 0)
                        .allowsHitTesting(revealed || isPlayingAudio)
                }
                Group {
                    copyButton
                    if record.isInterrupted && hasAudio { transcribeButton } else { insertButton }
                    RowMenuButton(isSelected: isSelected) { MenuActionGroups(groups: menuGroups(includingCopy: false)) }
                        .frame(width: RowActionSlot.width, height: RowActionSlot.height)
                }
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)
            }
            .fixedSize()
        }
    }

    private var playTitle: String {
        isPlayingAudio ? String(localized: "Stop Audio") : String(localized: "Play Audio")
    }

    private var playButton: some View {
        Button(action: actions.playAudio) {
            RowActionGlyph(systemImage: isPlayingAudio ? "stop.fill" : "play.fill", onAccent: onAccent)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(playTitle)
        .accessibilityLabel(playTitle)
        .axLeaf("Row.Button.PlayDictationAudio")
    }

    private var copyButton: some View {
        Button {
            actions.copy()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                copied = false
            }
        } label: {
            RowActionGlyph(systemImage: copied ? "checkmark" : "doc.on.doc", onAccent: onAccent)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help("Copy")
        .accessibilityLabel("Copy")
        .axLeaf("Row.Button.CopyDictation")
    }

    private var insertButton: some View {
        Button(action: actions.insertAgain) {
            RowActionGlyph(systemImage: "text.insert", onAccent: onAccent)
        }
        .buttonStyle(.plain)
        .disabled(!canInsert)
        .opacity(canInsert ? 1 : 0.4)
        .help(insertHelp)
        .accessibilityLabel("Insert Again")
        .axLeaf("Row.Button.InsertDictationAgain")
    }

    private var transcribeButton: some View {
        Button(action: actions.transcribeAgain) {
            RowActionGlyph(systemImage: "text.bubble", onAccent: onAccent)
        }
        .buttonStyle(.plain)
        .help("Transcribe")
        .accessibilityLabel("Transcribe")
        .axLeaf("Row.Button.TranscribeDictation")
    }

    private var insertHelp: String {
        let name = record.appName ?? String(localized: "the app")
        return canInsert
            ? String(localized: "Brings \(name) forward and inserts the text again.")
            : String(localized: "Open \(name) to insert the text again.")
    }

    /// The right-click menu and VoiceOver's actions; the hover … leaves out Copy, Insert Again and Play, which sit beside it.
    private func menuGroups(includingCopy: Bool) -> [[MenuActionItem]] {
        var items: [MenuActionItem] = []
        if includingCopy {
            let canInsert = canInsert
            items.append(MenuActionItem(id: "copy", title: Text("Copy"), perform: actions.copy))
            items.append(MenuActionItem(id: "insert", title: Text("Insert Again"), isEnabled: { canInsert }, perform: actions.insertAgain))
            if hasAudio {
                items.append(MenuActionItem(id: "playAudio", title: Text(verbatim: playTitle), perform: actions.playAudio))
            }
        }
        if record.originalText != nil {
            items.append(MenuActionItem(id: "copyOriginal", title: Text("Copy Original"), perform: actions.copyOriginal))
        }
        if record.cleanupFailure != nil, !record.rawText.isEmpty {
            let idle = !isTranscribing
            let title = if case .notTranslated? = record.cleanupFailure { Text("Translate Again") } else { Text("Clean Up Again") }
            items.append(MenuActionItem(id: "cleanUpAgain", title: title, isEnabled: { idle }, perform: actions.cleanUpAgain))
        }
        if hasAudio {
            let idle = !isTranscribing
            let title = record.isInterrupted ? Text("Transcribe") : failedTake ? Text("Try Again") : Text("Transcribe Again")
            items.append(MenuActionItem(id: "transcribeAgain", title: title, isEnabled: { idle }, perform: actions.transcribeAgain))
            if transcribeModels.count > 1 {
                items.append(MenuActionItem(
                    id: "transcribeWith", title: Text("Transcribe With"), isEnabled: { idle }, submenu: AnyView(transcribeWithMenu)
                ))
            }
            items.append(MenuActionItem(id: "exportAudio", title: Text("Export Audio…"), perform: actions.exportAudio))
        }
        if record.libraryEntryID != nil {
            items.append(MenuActionItem(id: "showInLibrary", title: Text("Show in Library"), perform: actions.showInLibrary))
        } else if record.hasText {
            items.append(MenuActionItem(id: "saveToLibrary", title: Text("Save to Library"), perform: actions.saveToLibrary))
        }
        return [items, [MenuActionItem(id: "delete", title: Text("Delete"), isDestructive: true, perform: actions.delete)]]
    }

    @ViewBuilder
    private var transcribeWithMenu: some View {
        ForEach(transcribeModels) { variant in
            Button { actions.transcribeWith(variant.id) } label: { Text(verbatim: variant.displayName) }
            if variant.id == transcribeModels.first?.id { Divider() }
        }
    }

    private var accessibilityLabel: String {
        var parts = [appName, time, lineTwo.text]
        if let styleName { parts.append(styleName) }
        if let note = record.cleanupFailure?.note() { parts.append(note) }
        if let language = record.translatedInto {
            parts.append(String(localized: "Translates into \(SupportedLanguages.displayName(for: language))"))
        }
        if let notice { parts.append(notice) }
        if let edit = record.edit {
            parts.append(String(localized: "Edited"))
            parts.append(edit.instruction)
        }
        if record.isInterrupted {
            parts.append(String(localized: "Interrupted"))
        } else if let chip = record.outcome.chipTitle {
            parts.append(chip)
        }
        return parts.joined(separator: ", ")
    }
}
