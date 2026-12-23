import SwiftUI
import ParolaCore

/// What was found in an export: each finding with its place and a checkbox to leave it as it is, and the words always hidden.
struct PersonalDataReviewSheet: View {
    let review: PersonalDataReview
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(
            title: "Personal Data",
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetSize(width: 560, minHeight: 420, maxHeight: 620)
        .sheetDescription(Text(verbatim: PersonalDataText.caution(review.count ?? PersonalDataCount())))
    }

    private var contentBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsForm {
                SettingsSection {
                    if review.findings.isEmpty { InlineEmptyText("Nothing found to hide") }
                    ForEach(findings) { row($0) }
                }
            }
            .sheetForm()
            wordsField
        }
    }

    /// One kind after the other; what stands in for each at the row's end tells the kind.
    private var findings: [PersonalDataFinding] {
        PersonalDataKind.allCases.flatMap { kind in review.findings.filter { $0.kind == kind } }
    }

    private func row(_ finding: PersonalDataFinding) -> some View {
        let isLeft = review.left.contains(finding.id)
        return Toggle(isOn: Binding(
            get: { !isLeft },
            set: { review.setHidden($0, finding.id) }
        )) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    Text(verbatim: finding.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: PersonalDataText.places(finding))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                Spacer(minLength: DS.Spacing.small)
                Text(verbatim: isLeft ? String(localized: "Not hidden") : finding.placeholder)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .help("Untick it to leave it as it is in this export")
        .axLeaf("PersonalData.Toggle.Finding")
    }

    /// Under the list it changes, in view however long that is.
    private var wordsField: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection("Words to always hide") {
                PersonalDataWordsField(words: $settings.personalDataWords, leaf: "PersonalData.TextField.Words")
            }
        }
        .sheetFormUnderList()
    }

    private var footerBody: some View {
        HStack {
            Spacer()
            Button("Done") { dismiss() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .axLeaf("PersonalData.Button.Done")
        }
    }
}

/// The person's own words, with commas between them. The review and Settings share it.
struct PersonalDataWordsField: View {
    @Binding var words: String
    let leaf: String

    var body: some View {
        TextField("Words to always hide", text: $words, prompt: Text("A project, a client, a nickname"), axis: .vertical)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...4)
            .help("Put a comma between two words. They are hidden as [HIDDEN], in capitals or not.")
            .axLeaf(leaf)
    }
}

/// The switch, the kinds and the words in Settings › Export › Export Presets.
struct PersonalDataSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let hider = PersonalDataHider(model)
        SettingsSection("Personal data") {
            SettingToggle(
                "Hide personal data",
                description: hider.isManaged
                    ? "Your organization hides personal data."
                    : "Replaces names, phone numbers and the like in exports, Copy, Share, Print, Reminders and Send To. Your library keeps every word.",
                isOn: hider.isManaged ? .constant(true) : $settings.hidesPersonalData
            )
            .disabled(hider.isManaged)
            .axLeaf("ExportFormats.Toggle.HidePersonalData")
            if hider.isOn || hider.hidesOnline {
                if !hider.isManaged {
                    SettingRow("What to hide") {
                        Menu {
                            ForEach(PersonalDataKind.choices) { kind in
                                Toggle(isOn: hides(kind)) { Text(verbatim: PersonalDataText.title(kind)) }
                            }
                        } label: {
                            Text(verbatim: chosen)
                        }
                        .fixedSize()
                        .axLeaf("ExportFormats.Menu.PersonalDataKinds")
                    }
                }
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    Text("Words to always hide")
                    PersonalDataWordsField(words: $settings.personalDataWords, leaf: "ExportFormats.TextField.PersonalDataWords")
                }
            }
        }
        SettingHelper(text: "Parola looks on this Mac only. Names, addresses and numbers can be missed. Look it over before you send it. Audio, videos, Parola documents and the command line tool keep every word, and a program you connect to Parola reads your transcripts as they are. While personal data is hidden, words you select can be copied but not dragged out.")
    }

    private func hides(_ kind: PersonalDataKind) -> Binding<Bool> {
        Binding(
            get: { !model.settings.personalDataLeftKinds.contains(kind) },
            set: { hidden in
                if hidden { model.settings.personalDataLeftKinds.remove(kind) } else { model.settings.personalDataLeftKinds.insert(kind) }
            }
        )
    }

    private var chosen: String {
        let left = model.settings.personalDataLeftKinds.count
        return left == 0
            ? String(localized: "Everything Parola finds")
            : String(localized: "\(PersonalDataKind.choices.count - left) of \(PersonalDataKind.choices.count) kinds")
    }
}

/// The switch for online AI services, in AI Services and in the notice shown before the first one is used.
struct OnlinePersonalDataToggle: View {
    let leaf: String
    let settings: UserSettings
    let isManaged: Bool
    var description: LocalizedStringKey?

    var body: some View {
        @Bindable var settings = settings
        SettingToggle(
            "Hide personal data from online services", description: description,
            isOn: isManaged ? .constant(true) : $settings.hidesPersonalDataOnline
        )
        .disabled(isManaged)
        .axLeaf(leaf)
    }
}
