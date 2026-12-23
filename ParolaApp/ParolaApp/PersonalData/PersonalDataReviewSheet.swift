import SwiftUI
import ParolaCore

/// What was found in an export, by kind: each finding with its place and a checkbox to leave it as it is, and the words always hidden.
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
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            if review.findings.isEmpty {
                InlineEmptyText("Nothing found to hide")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.regular) {
                        ForEach(kinds) { kind in section(kind) }
                    }
                    .padding(.trailing, DS.Spacing.small)
                }
            }
            wordsField
        }
        .padding(DS.Spacing.regular)
    }

    private var kinds: [PersonalDataKind] {
        let found = Set(review.findings.map(\.kind))
        return PersonalDataKind.allCases.filter(found.contains)
    }

    private func section(_ kind: PersonalDataKind) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text(verbatim: PersonalDataText.title(kind))
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
                .accessibilityAddTraits(.isHeader)
            ForEach(review.findings.filter { $0.kind == kind }) { finding in row(finding) }
        }
    }

    private func row(_ finding: PersonalDataFinding) -> some View {
        Toggle(isOn: Binding(
            get: { !review.left.contains(finding.id) },
            set: { review.setHidden($0, finding.id) }
        )) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: finding.text)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: PersonalDataText.places(finding))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                Spacer(minLength: DS.Spacing.small)
                Text(verbatim: finding.placeholder)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .opacity(review.left.contains(finding.id) ? 0 : 1)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .help("Untick it to leave it as it is in this export")
        .axLeaf("PersonalData.Toggle.Finding")
    }

    private var wordsField: some View {
        @Bindable var settings = model.settings
        return VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text("Words to always hide")
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
            PersonalDataWordsField(words: $settings.personalDataWords, leaf: "PersonalData.TextField.Words")
        }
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

/// The switch, the kinds and the words in Settings › Export Presets.
struct PersonalDataSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let hider = PersonalDataHider(model)
        SettingsSection("Personal data") {
            SettingRow(
                "Hide personal data",
                description: hider.isManaged
                    ? "Your organization hides personal data."
                    : "Replaces names, phone numbers and the like in exports, Copy, Share, Print, Reminders and Send To. Your library keeps every word."
            ) {
                Toggle("", isOn: hider.isManaged ? .constant(true) : $settings.hidesPersonalData)
                    .labelsHidden()
                    .disabled(hider.isManaged)
                    .axLeaf("ExportFormats.Toggle.HidePersonalData")
            }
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

    var body: some View {
        @Bindable var settings = settings
        Toggle("Hide personal data from online services", isOn: isManaged ? .constant(true) : $settings.hidesPersonalDataOnline)
            .disabled(isManaged)
            .axLeaf(leaf)
    }
}
