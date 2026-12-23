import SwiftUI
import ParolaCore
import ParolaSpeech

/// The cards for one language, in the chooser and in Settings: Built-in first, then each neural pack.
struct ReadAloudVoiceCards: View {
    let language: String
    @Environment(AppModel.self) private var model

    private var inventory: AppleVoiceInventory { model.readAloud.appleInventory }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            if ReadAloudVoices.hasAppleVoice(for: language, in: inventory) {
                BuiltInVoiceCard(language: language)
            }
            ForEach(neuralPacks) { pack in
                NeuralVoiceCard(pack: pack, language: language)
            }
        }
    }

    private var neuralPacks: [VoicePack] {
        ReadAloudVoices.neuralPacks(
            for: language, installed: inventory.installedPacks, downloadsAllowed: model.voiceDownloadsAllowed
        )
    }
}

private struct VoiceCardFrame<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.medium)
        .wellBackground()
    }
}

/// The voice on the left, its menu on the right, between hairlines, as a row of a grouped form.
private struct VoiceRow<Control: View>: View {
    @ViewBuilder let control: Control

    var body: some View {
        Divider()
        HStack(spacing: DS.Spacing.small) {
            Text("Voice")
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .accessibilityHidden(true)
            Spacer(minLength: DS.Spacing.small)
            control
        }
        Divider()
    }
}

private struct PreviewButton: View {
    let name: String
    let isPreviewing: Bool
    let isEnabled: Bool
    let blockedMessage: String?
    let preview: () -> Void
    let stop: () -> Void
    let leaf: String

    var body: some View {
        if isPreviewing {
            Button("Stop", action: stop)
                .sheetSecondaryAction()
                .accessibilityLabel("Stop the preview of \(name)")
                .axLeaf("Button.StopPreview.\(leaf)")
        } else {
            Button("Preview", action: preview)
                .sheetSecondaryAction()
                .disabled(!isEnabled)
                .help(blockedMessage ?? "")
                .accessibilityLabel("Preview \(name)")
                .axLeaf("Button.Preview.\(leaf)")
        }
    }
}

private struct BuiltInVoiceCard: View {
    let language: String
    @Environment(AppModel.self) private var model
    @State private var selection: VoiceID = .appleAutomatic

    private var saved: VoiceID? { model.settings.readAloudVoices[ReadAloudVoices.key(for: language)] }

    private var entries: [VoiceMenuEntry] {
        ReadAloudVoices.menuEntries(for: language, in: model.readAloud.appleInventory)
    }

    private var selectionTitle: String {
        entries.first { $0.voice == selection }?.title ?? String(localized: "ReadAloud.Card.BuiltIn")
    }

    var body: some View {
        VoiceCardFrame {
            Text("ReadAloud.Card.BuiltIn")
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .accessibilityAddTraits(.isHeader)
            Text("ReadAloud.Card.BuiltIn.Detail")
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
            VoiceRow {
                Picker("Voice", selection: $selection) {
                    ForEach(entries) { entry in
                        Text(entry.title).tag(entry.voice).disabled(!entry.isUsable)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(nil)
                .fixedSize()
                .axLeaf("Picker.Voice")
            }
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: 0)
                PreviewButton(
                    name: selectionTitle,
                    isPreviewing: model.readAloud.previewing == selection,
                    isEnabled: model.readingBlockedReason == nil && (entries.first { $0.voice == selection }?.isUsable ?? true),
                    blockedMessage: model.readingBlockedReason?.message,
                    preview: { Task { await model.previewVoice(selection, language: language) } },
                    stop: { Task { await model.readAloud.stopPreview() } },
                    leaf: "BuiltIn"
                )
                UseButton(name: selectionTitle, isInUse: saved == selection, leaf: "BuiltIn") {
                    Task { await model.chooseVoice(selection, for: language) }
                }
            }
        }
        .onAppear { selection = initialSelection }
    }

    private var initialSelection: VoiceID {
        guard let saved, entries.contains(where: { $0.voice == saved && $0.isUsable }) else { return .appleAutomatic }
        return saved
    }
}

private struct UseButton: View {
    let name: String
    let isInUse: Bool
    let leaf: String
    let action: () -> Void

    var body: some View {
        if isInUse {
            Label("In use", systemImage: "checkmark.circle.fill")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.accent)
                .axLeaf("Label.InUse.\(leaf)")
        } else {
            Button("Use", action: action)
                .sheetPrimaryAction()
                .accessibilityLabel("Use \(name)")
                .axLeaf("Button.Use.\(leaf)")
        }
    }
}

private struct NeuralVoiceCard: View {
    let pack: VoicePack
    let language: String
    @Environment(AppModel.self) private var model
    @State private var selection: VoiceID?

    private var key: String { ReadAloudVoices.key(for: language) }
    private var options: [VoiceOption] { pack.voicesByLanguage[key] ?? [] }
    private var board: VoiceDownloadBoard { model.voiceDownloads }
    private var isInstalled: Bool { model.readAloud.appleInventory.installedPacks.contains(pack.id) }
    private var isDownloading: Bool { board.isDownloading(pack.id) }
    private var chosen: VoiceID? {
        if isDownloading, let job = board.job { return job.voice }
        return selection ?? options.first { $0.isDefault }?.id ?? options.first?.id
    }
    private var saved: VoiceID? { model.settings.readAloudVoices[key] }
    private var isTooSlow: Bool { isInstalled && board.isTooSlow(pack) }
    private var isTesting: Bool { board.testing.contains(pack.id) }

    var body: some View {
        VoiceCardFrame {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: DS.Spacing.small)
                if ReadAloudVoices.isRecommended(pack, for: language) {
                    Text("ReadAloud.Card.Recommended").accentPill(font: DS.Font.caption)
                }
            }
            Text(line)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if pack.maxRealTimeFactor != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The first load takes about two minutes.")
                    Text("Parola checks it runs fast enough on this Mac.")
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("Text.FirstLoad.\(pack.id)")
            }
            credit
            if options.count > 1 {
                VoiceRow {
                    Picker("Voice", selection: pickerSelection) {
                        ForEach(options) { option in
                            Text(verbatim: ReadAloudVoices.voiceTitle(option)).tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(nil)
                    .fixedSize()
                    .disabled(isDownloading)
                    .axLeaf("Picker.Voice.\(pack.id)")
                }
            } else if let only = options.first {
                VoiceRow {
                    Text(verbatim: ReadAloudVoices.voiceTitle(only))
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.primaryText)
                        .axLeaf("Text.Voice.\(pack.id)")
                }
            }
            if let note = sampleNote {
                Text(note)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Text.SampleNote.\(pack.id)")
            }
            if let failure = failureText {
                Text(failure)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.Failure.\(pack.id)")
            }
            if let unfinished, !isDownloading {
                Text(verbatim: unfinished.reason == .interrupted
                     ? DownloadText.stopped(at: unfinished.heldBytes, of: pack.sizeBytes) : DownloadText.repairNote(unfinished.reason))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.Unfinished.\(pack.id)")
            }
            actions
        }
    }

    /// What an earlier download left of this pack.
    private var unfinished: IncompleteModel? {
        board.stopped.contains(pack) ? board.incomplete[pack.id] : nil
    }

    private var title: String { ReadAloudVoices.engineTitle(pack) }
    private var voiceLabel: String { chosen.flatMap { id in options.first { $0.id == id } }.map(ReadAloudVoices.voiceName) ?? title }
    private var packTitle: String { ReadAloudVoices.packTitle(pack) }

    private var pickerSelection: Binding<VoiceID> {
        Binding(get: { chosen ?? options[0].id }, set: { selection = $0 })
    }

    private var languageName: String {
        LanguageDisplay.midSentenceName(for: language) ?? language
    }

    private var line: String {
        let size = AppFormat.byteSize(pack.sizeBytes)
        switch (pack.engine, isInstalled) {
        case (.pocket, false): return String(localized: "A native \(languageName) voice. Downloads \(size) once.")
        case (.pocket, true): return String(localized: "A native \(languageName) voice. Installed.")
        case (_, false): return String(localized: "Very fast. Reads \(VoiceCatalog.supertonicLanguages.count) languages. Downloads \(size) once.")
        case (_, true): return String(localized: "Very fast. Reads \(VoiceCatalog.supertonicLanguages.count) languages. Installed.")
        }
    }

    @ViewBuilder
    private var credit: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Computer-generated voice")
            if let attribution = pack.licence?.attribution {
                Text(verbatim: attribution)
            }
        }
        .font(DS.Font.caption)
        .foregroundStyle(DS.Color.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sampleNote: LocalizedStringKey? {
        guard options.contains(where: { $0.id == chosen }) else { return nil }
        return ReadAloudVoices.neuralPreview(language: language, installed: isInstalled).isEnglishFallback ? "Sample in English" : nil
    }

    private var failureText: String? {
        if isTooSlow, !isTesting { return String(localized: "Too slow on this Mac for reading aloud.") }
        guard !isDownloading, let failure = board.failures[pack.id] else { return nil }
        switch failure {
        case .cancelled:
            return String(localized: "The download was canceled.")
        case .failed:
            return String(localized: "The download didn't finish. Check the connection and try again.")
        case .notEnoughSpace(let needed):
            return String(localized: "Not enough free space. This voice needs about \(AppFormat.byteSize(needed)).")
        }
    }

    private var canPreview: Bool {
        guard model.readingBlockedReason == nil, let chosen else { return false }
        if isInstalled { return true }
        return VoicePreviews.clip(for: chosen, language: ReadAloudVoices.neuralPreview(language: language).language) != nil
    }

    @ViewBuilder
    private var actions: some View {
        if isDownloading {
            if let download = model.modelDownload.lane.download(pack.id) {
                DownloadProgress(download: download, lane: model.modelDownload.lane, leaf: "Voice.\(pack.id)")
            } else {
                Text("Getting the voice ready…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Text.GettingReady.\(pack.id)")
            }
        } else if isTesting {
            Text("Testing the speed…")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Text.TestingSpeed.\(pack.id)")
        } else {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: 0)
                PreviewButton(
                    name: voiceLabel,
                    isPreviewing: model.readAloud.previewing == chosen && chosen != nil,
                    isEnabled: canPreview,
                    blockedMessage: model.readingBlockedReason?.message,
                    preview: { if let chosen { Task { await model.previewVoice(chosen, language: language) } } },
                    stop: { Task { await model.readAloud.stopPreview() } },
                    leaf: pack.id
                )
                if isTooSlow {
                    Button("Test Again") {
                        Task { await model.testVoiceSpeedAgain(pack) }
                    }
                    .sheetPrimaryAction()
                    .accessibilityLabel("Test \(packTitle) again")
                    .axLeaf("Button.TestAgain.\(pack.id)")
                } else if isInstalled {
                    UseButton(name: voiceLabel, isInUse: saved == chosen && chosen != nil, leaf: pack.id) {
                        if let chosen { Task { await model.chooseVoice(chosen, for: language) } }
                    }
                } else {
                    if unfinished != nil {
                        Button("Delete") { Task { await model.deleteVoicePack(pack.id) } }
                            .sheetSecondaryAction()
                            .help("Delete what has come down so far")
                            .accessibilityLabel("Delete the unfinished download of \(packTitle)")
                            .axLeaf("Button.DeleteUnfinished.\(pack.id)")
                    }
                    Button {
                        if let chosen { model.downloadVoice(chosen, for: language) }
                    } label: {
                        switch unfinished?.reason {
                        case .interrupted: Text("Resume")
                        case .damaged: Text("Repair")
                        case .outdated: Text("Update")
                        case nil: Text("Download")
                        }
                    }
                    .sheetPrimaryAction()
                    .accessibilityLabel("Download \(packTitle)")
                    .disabled(board.isBusy)
                    .help(board.isBusy ? Text("Wait for the other voice to finish downloading.") : Text(""))
                    .axLeaf("Button.Download.\(pack.id)")
                }
            }
        }
    }
}
