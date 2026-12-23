import SwiftUI
import ParolaCore

/// What to do next: the items Find Action Items extracted, else the ones the summary listed.
struct OverviewActionItems: View {
    @Environment(AppModel.self) private var model

    /// Whether an AI run has left anything on this transcript; until one has, Summarize is the only ask.
    static func hasAIResults(_ model: AppModel) -> Bool {
        let summary = model.transcript?.summary
        let summaryText = summary?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !summaryText.isEmpty || !model.smartChapters.isEmpty || !model.actionItems.isEmpty
            || !(summary?.actionItems.isEmpty ?? true)
    }

    static func shows(_ model: AppModel) -> Bool {
        if !model.actionItems.isEmpty || model.isExtractingActionItems || model.actionItemsError != nil { return true }
        if !summaryItems(model).isEmpty { return true }
        return model.features.isEnabled(.ai) && hasAIResults(model)
    }

    static func summaryItems(_ model: AppModel) -> [String] {
        (model.transcript?.summary?.actionItems ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// "Sam: render the first screen" names who does it; a time, a link or a longer lead-in is part of the task.
    static func split(_ line: String) -> (assignee: String?, task: String) {
        guard let colon = line.firstIndex(of: ":") else { return (nil, line) }
        let lead = line[..<colon].trimmingCharacters(in: .whitespaces)
        let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty, !rest.hasPrefix("//"), looksLikeAName(lead) else { return (nil, line) }
        return (lead, rest)
    }

    /// Up to three words of letters, in either case: "Sam", "maria", "Ana María", "Jean-Luc", but not "10" or "Q3". A voice without a name is "Speaker 2".
    private static func looksLikeAName(_ lead: String) -> Bool {
        if lead.wholeMatch(of: /Speaker \d+/) != nil { return true }
        guard let first = lead.first, first.isLetter else { return false }
        let nameMarks: Set<Character> = [" ", "-", "'", "’", "."]
        return lead.split(separator: " ").count <= 3 && lead.allSatisfy { $0.isLetter || nameMarks.contains($0) }
    }

    /// The list on screen as items: the extracted ones, else the summary's lines.
    static func items(_ model: AppModel) -> [ActionItem] {
        model.actionItems.isEmpty ? summaryItems(model).map(item(from:)) : model.actionItems
    }

    static func item(from line: String) -> ActionItem {
        let parts = split(line)
        return ActionItem(assignee: parts.assignee, task: parts.task)
    }

    /// Who does it in strong type, then the task.
    static func line(assignee: String?, task: String) -> AttributedString {
        guard let assignee else { return AttributedString(task) }
        var name = AttributedString(assignee + ": ")
        name.font = DS.Font.bodyStrong
        return name + AttributedString(task)
    }

    /// The list Copy puts on the pasteboard, one "- " line per item, whichever list shows.
    static func copyText(_ model: AppModel) -> String {
        let lines: [String]
        if model.actionItems.isEmpty {
            lines = summaryItems(model).map { "- " + $0 }
        } else {
            lines = model.actionItems.map { item in
                var parts: [String] = []
                if let assignee = item.assignee { parts.append("[\(assignee)]") }
                parts.append(item.task)
                if let due = item.dueDate { parts.append("[by \(due)]") }
                return "- " + parts.joined(separator: " ")
            }
        }
        return lines.joined(separator: "\n")
    }

    private var summaryItems: [String] { Self.summaryItems(model) }
    private var count: Int { model.actionItems.isEmpty ? summaryItems.count : model.actionItems.count }

    var body: some View {
        OverviewSection(title: count == 0 ? Text("Action Items") : Text("Action Items · \(count)"), menu: menu) {
            if model.isExtractingActionItems {
                OverviewProgressRow(text: "Finding action items…", leaf: "ActionItems.Button.Stop") {
                    model.stopAIRun(.actionItems)
                }
            } else if !model.actionItems.isEmpty {
                ForEach(model.actionItems) { item in
                    ActionItemRow(assignee: item.assignee, task: item.task, due: item.dueDate)
                }
                failureNote
                staleNote
                remindersRow
            } else if !summaryItems.isEmpty {
                ForEach(Array(summaryItems.enumerated()), id: \.offset) { _, line in
                    let parts = Self.split(line)
                    ActionItemRow(assignee: parts.assignee, task: parts.task, due: nil)
                }
                failureNote
                staleNote
                remindersRow
            } else {
                emptyRows
            }
        } actions: {
            ActionItemActions()
        }
    }

    private var menu: SectionMenu? {
        count == 0 || model.isExtractingActionItems
            ? nil
            : SectionMenu(label: "Action Item Options", leaf: "Inspector.Menu.ActionItems")
    }

    @ViewBuilder
    private var failureNote: some View {
        if let error = model.actionItemsError {
            AIStatusNote(message: error, kind: .failure)
                .inspectorRow()
        }
    }

    /// Asked here rather than left to the note, so a list that is still current gets no empty row.
    @ViewBuilder
    private var staleNote: some View {
        if model.transcript?.isStaleAfterTrim(.actionItems) == true {
            TrimStaleNote(part: .actionItems)
                .inspectorRow()
        }
    }

    @ViewBuilder
    private var remindersRow: some View {
        if let entryID = model.selectedEntryID {
            AddToRemindersButton(entryID: entryID, place: .inspector) { Self.items(model) }
                .inspectorRow()
        }
    }

    @ViewBuilder
    private var emptyRows: some View {
        if model.features.isEnabled(.ai) {
            Button("Find Action Items") { model.extractActionItems() }
                .sheetButton()
                .controlSize(.small)
                .disabled(!model.isAIAvailable(for: .prompts))
                .axLeaf("ActionItems.Button.Find")
                .inspectorRow()
        }
        if !model.isAIAvailable(for: .prompts), let reason = model.aiUnavailableReason {
            AIStatusNote(message: reason)
                .inspectorRow()
        } else if let error = model.actionItemsError {
            AIStatusNote(message: error, kind: .failure)
                .inspectorRow()
        }
    }
}

/// The Action Items ⋯ menu, which shows only over a list (extracted, or the summary's): find again, copy, or drop the extracted ones.
struct ActionItemActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.features.isEnabled(.ai) {
            Button { model.extractActionItems() } label: {
                Label("Find Again", systemImage: "arrow.clockwise")
            }
            .disabled(!model.isAIAvailable(for: .prompts))
                .axLeaf("ActionItems.Button.Reextract")
        }
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(OverviewActionItems.copyText(model), forType: .string)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        .axLeaf("ActionItems.Button.Copy")
        if !model.actionItems.isEmpty {
            Button { model.clearActionItems() } label: { Label("Clear", systemImage: "xmark.circle") }
                .axLeaf("ActionItems.Button.Clear")
        }
    }
}

private struct ActionItemRow: View {
    let assignee: String?
    let task: String
    let due: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(OverviewActionItems.line(assignee: assignee, task: task))
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let due {
                Text("by \(due)")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
        .inspectorRow()
        .accessibilityElement(children: .combine)
    }
}
