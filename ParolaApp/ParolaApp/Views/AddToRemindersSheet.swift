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
            SettingsForm {
                SettingsSection {
                    ForEach(ask.tasks) { row($0, reminders) }
                }
            }
            .sheetForm()
            destination(ask, reminders)
        }
        .disabled(ask.work == .adding)
    }

    private func row(_ task: ReminderTask, _ reminders: TaskReminders) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
            Toggle(isOn: Binding(get: { task.isTicked }, set: { reminders.tick(task.id, $0) })) {
                Text(OverviewActionItems.line(assignee: task.owner, task: task.title))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .disabled(task.isAdded)
            .axLeaf("Toggle.Task.\(task.id)")
            Spacer(minLength: 0)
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
            .fixedSize()
        }
    }

    /// Where the tasks go and what the first Add does, or what went wrong. In view under the tasks, however many there are.
    @ViewBuilder
    private func destination(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        let note = note(of: ask)
        let showsList = ask.work == .reading || !ask.lists.isEmpty
        if showsList || note != nil {
            SettingsForm {
                Section {
                    if showsList {
                        SettingRow("List") { listPicker(ask, reminders) }
                    }
                } footer: {
                    if let note {
                        Text(verbatim: note)
                            .foregroundStyle(ask.failure == nil ? DS.Color.secondaryText : DS.Color.dangerText)
                            .fixedSize(horizontal: false, vertical: true)
                            .axLeaf("Text.Note")
                    }
                }
            }
            .sheetFormUnderList()
        }
    }

    private func note(of ask: TaskReminders.Ask) -> String? {
        if let failure = ask.failure { return Self.message(for: failure) }
        let access: String? = switch ask.access {
        case .granted: nil
        case .notDetermined: String(localized: "The first time, macOS asks if Parola may use Reminders, and the tasks go to your default list.")
        case .refused: TaskReminders.accessOffMessage()
        }
        let hides = ask.hides ? String(localized: "Personal data is hidden in the reminders, as set in Settings › Export › Export Presets. Names, addresses and numbers can be missed.") : nil
        let notes = [access, hides].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    @ViewBuilder
    private func listPicker(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        if ask.work == .reading {
            ProgressView().controlSize(.small)
        } else {
            Picker("List", selection: Binding(get: { ask.listID }, set: { reminders.ask?.listID = $0 })) {
                ForEach(ask.lists) { list in
                    Text(verbatim: list.name).tag(ReminderList.ID?.some(list.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(nil)
            .help("The list in Reminders these tasks go to")
            .axLeaf("Picker.List")
        }
    }

    private func footer(_ ask: TaskReminders.Ask, _ reminders: TaskReminders) -> some View {
        HStack(spacing: DS.Spacing.small) {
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
