import SwiftUI
import ParolaCore
import ParolaSpeech

struct ReadAloudPane: View {
    @Environment(AppModel.self) private var model
    @State private var personalStatus = PersonalVoiceStatus.unsupported
    @State private var pendingDeletion: VoiceDownloadBoard.Installed?

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            voicesSection
            personalVoiceSection
            SettingsSection("Playback") {
                SettingRow("Speed", description: "How fast Parola reads. The reading toolbar menu changes the same setting.") {
                    Picker("Speed", selection: $settings.readAloudRate) {
                        ForEach(ReadAloudController.speeds, id: \.self) { rate in
                            Text(Self.speedLabel(rate)).tag(rate)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .axLeaf("ReadAloud.Picker.Speed")
                }
            }
            downloadedVoicesSection
            creditsSection
            ResetPaneButton(scope: .readAloud)
        }
        .task {
            personalStatus = model.readAloud.personalVoiceStatus
            model.refreshVoicesOnDisk()
        }
        .onChange(of: model.readAloud.voicesRevision) { _, _ in
            personalStatus = model.readAloud.personalVoiceStatus
        }
        .voiceAcknowledgementSheet(yieldsToChooser: true)
        .confirmationDialog(
            pendingDeletion.map { String(localized: "Delete \(ReadAloudVoices.packTitle($0.pack))?") } ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { item in
            Button("Delete from Disk", role: .destructive) {
                Task { await model.deleteVoicePack(item.pack.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This will remove \(AppFormat.byteSize(item.bytes)) from disk. You can download the voice again later.")
        }
    }

    @ViewBuilder
    private var downloadedVoicesSection: some View {
        let board = model.voiceDownloads
        if !board.installed.isEmpty {
            SettingsSection("Downloaded voices") {
                ForEach(board.installed) { item in
                    LabeledContent {
                        HStack(spacing: DS.Spacing.small) {
                            if board.deleting.contains(item.id) {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Delete", role: .destructive) { pendingDeletion = item }
                                    .accessibilityLabel("Delete \(ReadAloudVoices.packTitle(item.pack))")
                                    .axLeaf("ReadAloud.Button.Delete.\(item.id)")
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: ReadAloudVoices.packTitle(item.pack))
                            Text(verbatim: AppFormat.byteSize(item.bytes))
                                .font(DS.Font.secondary)
                                .foregroundStyle(DS.Color.secondaryText)
                            if board.isTooSlow(item.pack) {
                                Text("Too slow on this Mac for reading aloud.")
                                    .font(DS.Font.secondary)
                                    .foregroundStyle(DS.Color.warningText)
                            }
                        }
                    }
                }
                if let summary = board.summary {
                    UsageRow(icon: DS.Symbol.voice, label: "Voices on disk", value: summary.usageText)
                        .axLeaf("ReadAloud.Text.VoicesOnDisk")
                }
                if let failure = board.deleteFailure {
                    Text(verbatim: failure)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.warningText)
                }
            }
        }
    }

    private var creditsSection: some View {
        SettingsSection("Credits") {
            Text(verbatim: ReadAloudVoices.creditLines.joined(separator: "\n"))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .textSelection(.enabled)
                .axLeaf("ReadAloud.Text.Credits")
        }
    }

    static func speedLabel(_ rate: Double) -> String {
        let text = rate.formatted(.number.precision(.fractionLength(0...2)))
        return "\(text)×"
    }

    private var languages: [String] {
        let translations = [model.transcript?.translation?.targetLanguage].compactMap { $0 } + (model.settings.translate ? ["en"] : [])
        return ReadAloudVoices.rows(
            known: model.knownLanguages(in: nil),
            saved: Array(model.settings.readAloudVoices.keys),
            interface: Bundle.main.preferredLocalizations.first ?? "en",
            translations: translations
        )
    }

    private var voicesSection: some View {
        Section {
            ForEach(languages, id: \.self) { language in
                ReadAloudVoiceRow(language: language)
            }
        } header: {
            Text("Voices")
        } footer: {
            HStack {
                Button("Get More Voices…") { model.openMoreVoices() }
                    .axLeaf("ReadAloud.Button.MoreVoices")
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var personalVoiceSection: some View {
        let personalVoices = model.readAloud.appleInventory.voices.filter(\.isPersonal).count
        switch ReadAloudVoices.personalVoice(status: personalStatus, personalVoices: personalVoices) {
        case .hidden:
            EmptyView()
        case .askButton:
            SettingsSection("Personal Voice") {
                SettingRow("Read in a voice you made", description: "macOS asks before Parola can use a Personal Voice from this Mac.") {
                    Button("Use Personal Voice…") {
                        Task {
                            await model.requestPersonalVoice()
                            personalStatus = model.readAloud.personalVoiceStatus
                        }
                    }
                    .axLeaf("ReadAloud.Button.PersonalVoice")
                }
            }
        case .deniedNote:
            SettingsSection("Personal Voice") {
                Text("Parola can't use your Personal Voice. Allow it in System Settings, under Privacy & Security.")
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("ReadAloud.Text.PersonalVoiceDenied")
            }
        case .granted(let count):
            SettingsSection("Personal Voice") {
                Text(count == 0
                    ? "Personal Voice is on. You have none on this Mac yet."
                    : "Personal Voice is on. Your voices are in each language's list.")
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("ReadAloud.Text.PersonalVoiceOn")
            }
        }
    }
}

private struct ReadAloudVoiceRow: View {
    let language: String
    @Environment(AppModel.self) private var model
    @State private var isExpanded = false

    private var name: String {
        LanguageDisplay.name(for: language) ?? language
    }

    private var hasVoices: Bool {
        let inventory = model.readAloud.appleInventory
        return ReadAloudVoices.hasAppleVoice(for: language, in: inventory)
            || !ReadAloudVoices.neuralPacks(
                for: language, installed: inventory.installedPacks, downloadsAllowed: model.voiceDownloadsAllowed
            ).isEmpty
    }

    private var summary: String {
        let inventory = model.readAloud.appleInventory
        let key = ReadAloudVoices.key(for: language)
        if let job = model.voiceDownloads.job, ReadAloudVoices.key(for: job.language) == key {
            guard let download = model.modelDownload.lane.download(job.pack) else { return String(localized: "Getting the voice ready…") }
            let name = ReadAloudVoices.displayName(of: job.voice, language: language, in: inventory)
            return String(localized: "Downloading \(name), \(AppFormat.percent(download.fraction))")
        }
        if let saved = model.settings.readAloudVoices[key] {
            guard ReadAloudVoices.isUsable(saved, for: language, in: inventory) else {
                return String(localized: "Voice not installed")
            }
            let name = ReadAloudVoices.displayName(of: saved, language: language, in: inventory)
            guard let pack = VoiceCatalog.pack(for: saved) else { return name }
            return "\(name) · \(ReadAloudVoices.engineTitle(pack))"
        }
        let offers = !ReadAloudVoices.neuralOffers(
            for: language, installed: inventory.installedPacks, downloadsAllowed: model.voiceDownloadsAllowed
        ).isEmpty
        return offers ? String(localized: "Not chosen yet") : String(localized: "Automatic (best installed)")
    }

    var body: some View {
        if hasVoices {
            DisclosureGroup(isExpanded: $isExpanded) {
                ReadAloudVoiceCards(language: language)
                    .padding(.vertical, DS.Spacing.small)
            } label: {
                LabeledContent {
                    Text(verbatim: summary)
                        .foregroundStyle(DS.Color.secondaryText)
                } label: {
                    Text(verbatim: name)
                }
                .axLeaf("ReadAloud.RowLabel.\(language)")
            }
            .onAppear {
                isExpanded = model.readAloud.pendingVoices[ReadAloudVoices.key(for: language)] != nil
            }
            .axBranch("ReadAloud.Row.\(language)")
        } else {
            LabeledContent {
                Text("No voice on this Mac reads \(LanguageDisplay.midSentenceName(for: language) ?? language).")
                    .foregroundStyle(DS.Color.secondaryText)
                    .multilineTextAlignment(.trailing)
                    .axLeaf("ReadAloud.Text.NoVoice.\(language)")
            } label: {
                Text(verbatim: name)
            }
        }
    }
}
