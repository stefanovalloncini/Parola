import AppKit
import SwiftUI
import ParolaCore

/// Add to Reminders… under a list of action items and, once some were added from there, how many went where.
struct AddToRemindersButton: View {
    @Environment(AppModel.self) private var model
    let entryID: LibraryEntry.ID
    let place: TaskReminders.Place
    let items: () -> [ActionItem]

    var body: some View {
        let reminders = model.delivery.reminders
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            Button("Add to Reminders…") { reminders.open(items(), of: entryID, from: place) }
                .sheetButton()
                .controlSize(.small)
                .help("Choose which of these tasks go to a list in Reminders")
                .axLeaf("ActionItems.Button.AddToReminders")
            if let line = reminders.outcomeLine(for: entryID, at: place) {
                Text(verbatim: line)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("ActionItems.Text.AddedToReminders")
            }
        }
    }
}

/// The action items with a checkbox each, and the list the ticked ones go to.
struct AddToRemindersSheet: View {
    @Environment(AppModel.self) private var model
    /// What the sheet shows as it closes, when the live one is gone.
    let opened: TaskReminders.Ask

    var body: some View {
        let reminders = model.delivery.reminders
        let ask = reminders.ask ?? opened
        SheetFrame(
            title: "Add to Reminders",
            onClose: { reminders.ask = nil },
            content: { content(ask, reminders) },
            footer: { footer(ask, reminders) }
        )
        .sheetDescription(Text("Each selected task becomes a reminder with a link to this transcript."))
        .sheetSize(width: 480, minHeight: 200, maxHeight: 560)
        .footerHasCancel()
        .axBranch("AddToReminders")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reminders.checkAccessAgain()
        }
    }

    private func content(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                    ForEach(ask.tasks) { row($0, reminders) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.regular)
            }
            if let text = note(of: ask) {
                Divider()
                    .padding(.horizontal, DS.Spacing.regular)
                Text(verbatim: text)
                    .font(DS.Font.secondary)
                    .foregroundStyle(ask.failure == nil ? DS.Color.secondaryText : DS.Color.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(DS.Spacing.regular)
                    .axLeaf("Text.Note")
            }
        }
        .disabled(ask.work == .adding)
    }

    private func row(_ task: ReminderTask, _ reminders: TaskReminders) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            Toggle(isOn: Binding(get: { task.isTicked }, set: { reminders.tick(task.id, $0) })) {
                Text(OverviewActionItems.line(assignee: task.owner, task: task.title))
                    .font(DS.Font.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .disabled(task.isAdded)
            .axLeaf("Toggle.Task.\(task.id)")
            Group {
                if task.isAdded {
                    Text("Added")
                        .axLeaf("Text.Added.\(task.id)")
                } else if let day = task.day {
                    HStack(spacing: DS.Spacing.snug) {
                        Text("Due \(Self.text(of: day))")
                        Button { reminders.removeDay(of: task.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.rowAction)
                            .help("Remove Date")
                            .accessibilityLabel("Remove Date")
                            .axLeaf("Button.RemoveDate.\(task.id)")
                    }
                }
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .padding(.leading, Self.checkboxColumn)
        }
    }

    /// What went wrong, or what the first Add does. It stays in view above the footer, however many tasks there are.
    private func note(of ask: TaskReminders.Ask) -> String? {
        if let failure = ask.failure { return Self.message(for: failure) }
        let access: String? = switch ask.access {
        case .granted: nil
        case .notDetermined: String(localized: "The first time, macOS asks if Parola may use Reminders, and the tasks go to your default list.")
        case .refused: TaskReminders.accessOffMessage()
        }
        let hides = ask.hides ? String(localized: "Personal data is hidden in the reminders, as set in Settings › Export Presets. Names, addresses and numbers can be missed.") : nil
        let notes = [access, hides].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Nothing until Parola may read the lists.
    @ViewBuilder
    private func listPicker(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        if ask.work == .reading {
            ProgressView().controlSize(.small)
        } else if !ask.lists.isEmpty {
            Picker("List", selection: Binding(get: { ask.listID }, set: { reminders.ask?.listID = $0 })) {
                ForEach(ask.lists) { list in
                    Text(verbatim: list.name).tag(ReminderList.ID?.some(list.id))
                }
            }
            .pickerStyle(.menu)
            .tint(nil)
            .frame(maxWidth: 220, alignment: .leading)
            .disabled(ask.work == .adding)
            .help("The list in Reminders these tasks go to")
            .axLeaf("Picker.List")
        }
    }

    private func footer(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        HStack(spacing: DS.Spacing.small) {
            listPicker(ask, reminders)
            Spacer(minLength: DS.Spacing.small)
            Button("Cancel") { reminders.ask = nil }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Button.Cancel")
            Button("Add") { reminders.add() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(!ask.canAdd)
                .axLeaf("Button.Add")
        }
    }

    /// The width of a checkbox and its gap, so the line under a task starts where its words do.
    private static let checkboxColumn: CGFloat = 21

    static func text(of day: Date, locale: Locale = AppFormat.locale) -> String {
        day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().locale(locale))
    }

    nonisolated static func message(for failure: TaskReminders.Failure, bundle: Bundle = .main) -> String {
        switch failure {
        case .notAdded: String(localized: "Couldn't add to Reminders. Nothing was added, so you can try again.", bundle: bundle)
        case .noList: String(localized: "Reminders has no list Parola can add to.", bundle: bundle)
        }
    }
}
