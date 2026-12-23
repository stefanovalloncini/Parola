import SwiftUI
import ParolaCore

struct GeneralPane: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @AppStorage(SettingKey.showTips.rawValue, store: DefaultsStore.current) private var showsTips = SettingKey.showTips.defaultBool
    @AppStorage(SettingKey.showTitlesInWidgets.rawValue, store: DefaultsStore.current)
    private var showsTitlesInWidgets = SettingKey.showTitlesInWidgets.defaultBool

    static func showsStreamMicrophoneRow(features: FeatureSet) -> Bool {
        features.isEnabled(.micRecording) || features.isEnabled(.dictation) || features.isEnabled(.liveCaptions)
    }

    static func streamDescription(recordingStopAction: RecordingStopAction, bundle: Bundle = .main) -> String {
        let base = String(
            localized: "On Whisper models the transcript appears as you speak. On Parakeet the words show as you speak and the full transcript comes when you stop. With other engines the transcript comes when you stop. Off always records first, then transcribes.",
            bundle: bundle
        )
        guard recordingStopAction == .saveAudioOnly else { return base }
        return base + " " + String(localized: "Recordings ignore this while they save the audio only.", bundle: bundle)
    }

    /// What happens to the audio already in the library depends on the time picked under it.
    static func keepOnlyTranscriptDescription(retentionDays: Int, bundle: Bundle = .main) -> String {
        guard retentionDays > 0 else {
            return String(localized: "Deletes from your library the audio of each new recording or file a day after it's transcribed. Deleted audio can't be brought back, so the recording can't be played or transcribed again. Transcripts already in your library keep their audio.", bundle: bundle)
        }
        return String(localized: "Deletes from your library the audio of each new recording or file a day after it's transcribed. Deleted audio can't be brought back, so the recording can't be played or transcribed again. For transcripts already in your library, the time below counts.", bundle: bundle)
    }

    static func title(ofRetentionDays days: Int, bundle: Bundle = .main) -> String {
        switch days {
        case 30: String(localized: "30 days", bundle: bundle)
        case 90: String(localized: "90 days", bundle: bundle)
        case 365: String(localized: "365 days", bundle: bundle)
        default: String(localized: "Never", bundle: bundle)
        }
    }

    var body: some View {
        @Bindable var audioRemoval = model.audioRemoval
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection("Startup") {
                SettingRow("Open at login",
                           descriptionVerbatim: launchAtLoginError ?? String(localized: "Opens Parola automatically when you sign in.")) {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: { newValue in
                        let result = model.launchAtLogin.set(newValue)
                        launchAtLogin = result.isOn
                        launchAtLoginError = result.error
                    }))
                        .labelsHidden()
                        // SMAppService can change in System Settings while this pane is open;
                        // re-read on appearance.
                        .onAppear { launchAtLogin = model.launchAtLogin.isEnabled }
                        .axLeaf("General.Toggle.LaunchAtLogin")
                }
                SettingRow("Show Parola in",
                           description: "The menu bar item carries quick actions and recent transcripts. Without the Dock icon Parola stays out of ⌘-Tab.") {
                    Picker("", selection: $settings.appVisibilityMode) {
                        ForEach(AppVisibilityMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("General.Picker.AppVisibility")
                }
            }

            SettingsSection("Files you add") {
                SettingRow("When a file was already transcribed",
                           description: "Parola recognizes a file by its contents, so a renamed copy counts as the same recording. In a batch, “Ask me” skips the file.") {
                    Picker("", selection: $settings.duplicateImportPolicy) {
                        ForEach(DuplicateImportPolicy.allCases) { policy in
                            Text(policy.label).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("General.Picker.DuplicateImportPolicy")
                }
                if model.features.isEnabled(.batch) {
                    SettingRow("When you open several files",
                               description: "For files opened from Finder, the Dock or File ▸ Open. On the window, the card you drop them on decides.") {
                        Picker("", selection: $settings.severalFilesPolicy) {
                            ForEach(SeveralFilesPolicy.allCases) { policy in
                                Text(policy.label).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 180, alignment: .trailing)
                        .axLeaf("General.Picker.SeveralFilesPolicy")
                    }
                }
            }

            SettingsSection("Library") {
                SettingRow("Keep only the transcript",
                           descriptionVerbatim: Self.keepOnlyTranscriptDescription(retentionDays: model.audioRemoval.retention.days)) {
                    Toggle("", isOn: Binding(get: { model.settings.removesTranscribedAudio }, set: { model.audioRemoval.setRemovesTranscribedAudio($0) }))
                        .labelsHidden()
                        .axLeaf("General.Toggle.RemovesTranscribedAudio")
                        .alert("Keep only the transcript?", isPresented: $audioRemoval.askingToRemoveTranscribedAudio) {
                            // Return leaves the audio alone: only a deliberate click turns this on.
                            Button("Cancel", role: .cancel) {}
                                .keyboardShortcut(.defaultAction)
                                .axLeaf("Alert.Button.KeepOnlyTranscriptCancel")
                            Button("Delete Audio After a Day", role: .destructive) { model.audioRemoval.confirmRemovingTranscribedAudio() }
                                .axLeaf("Alert.Button.KeepOnlyTranscriptConfirm")
                        } message: {
                            Text(model.audioRemoval.removingAudioQuestion)
                        }
                }
                SettingRow("Delete audio after",
                           description: "Deletes the audio of recordings and added files from your library this long after they were added, and keeps the transcripts. Pinned ones, ones with favorites and ones you choose Keep Audio for stay as they are. So does any whose transcript Parola can't be sure is complete. Parola lists what would go and asks before it starts.") {
                    VStack(alignment: .trailing, spacing: DS.Spacing.tight) {
                        Picker("", selection: Binding(
                            get: { model.audioRemoval.retention.days }, set: { model.audioRemoval.retention.choose(days: $0) }
                        )) {
                            ForEach(AudioRetention.dayChoices, id: \.self) { days in
                                Text(verbatim: Self.title(ofRetentionDays: days)).tag(days)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 180, alignment: .trailing)
                        .axLeaf("General.Picker.AudioRetention")
                        if let progress = model.audioRemoval.retention.progress { retentionProgress(progress) }
                    }
                }
            }

            SettingsSection("Every transcript") {
                SettingRow("Highlight the word being spoken",
                           description: "Bolds and tints the current word as audio plays.") {
                    Toggle("", isOn: $settings.karaokeHighlight)
                        .labelsHidden()
                        .axLeaf("General.Toggle.KaraokeHighlight")
                }
                SettingRow("Double-click a word to play from it",
                           description: "A single click then selects text without moving the playhead.") {
                    Toggle("", isOn: $settings.seeksOnDoubleClick)
                        .labelsHidden()
                        .axLeaf("General.Toggle.SeekOnDoubleClick")
                }
                if Self.showsStreamMicrophoneRow(features: model.features) {
                    SettingRow("Stream microphone in real time",
                               descriptionVerbatim: Self.streamDescription(recordingStopAction: model.settings.recordingStopAction)) {
                        Toggle("", isOn: $settings.useStreaming).labelsHidden()
                            .axLeaf("General.Toggle.UseStreaming")
                    }
                }
                SettingRow("Always open transcripts in a new window",
                           description: "Double-clicking a library row opens its own window instead of taking over the main one. Hold Option to open a window either way.") {
                    Toggle("", isOn: $settings.openEntriesInNewWindow).labelsHidden()
                        .axLeaf("General.Toggle.OpenEntriesInNewWindow")
                }
                SettingRow("Play a sound when a transcription finishes",
                           description: "Plays the system Glass sound as the transcript lands in your library. A batch plays it once, at the end.") {
                    Toggle("", isOn: $settings.playSoundWhenFinished).labelsHidden()
                        .axLeaf("General.Toggle.PlaySoundWhenFinished")
                }
                SettingRow("Notify when a transcription finishes",
                           description: "Only while Parola is in the background, for audio longer than the length you pick. A batch always notifies, once, when it ends.") {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $settings.notifyWhenFinished).labelsHidden()
                            .axLeaf("General.Toggle.NotifyWhenFinished")
                        Picker("", selection: $settings.notifyWhenFinishedMinutes) {
                            Text("Any length").tag(0)
                            Text("Longer than 1 minute").tag(1)
                            Text("Longer than 5 minutes").tag(5)
                            Text("Longer than 15 minutes").tag(15)
                            Text("Longer than 30 minutes").tag(30)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 180, alignment: .trailing)
                        .disabled(!model.settings.notifyWhenFinished)
                        .axLeaf("General.Picker.NotifyWhenFinishedMinutes")
                    }
                }
            }

            SettingsSection("Library cards") {
                SettingRow("Generate an AI title and summary",
                           description: "Writes a short title and a one-line summary from the transcript, on device, when a transcription finishes.") {
                    Toggle("", isOn: $settings.generatesCardMetadata).labelsHidden()
                        .axLeaf("General.Toggle.GenerateCardMetadata")
                }
                SettingRow("Show the AI title instead of the file name",
                           description: "Card and row titles use the generated title when one exists.") {
                    Toggle("", isOn: $settings.showAITitles).labelsHidden()
                        .axLeaf("General.Toggle.ShowAITitles")
                }
                SettingRow("Show the AI summary instead of the first lines",
                           description: "Row previews use the generated summary when one exists.") {
                    Toggle("", isOn: $settings.showAISummaries).labelsHidden()
                        .axLeaf("General.Toggle.ShowAISummaries")
                }
                InstructionsField(
                    title: "Title instructions",
                    description: "Replaces the built-in title instructions when set.",
                    prompt: "For example, mention the client's name.",
                    text: $settings.customTitlePrompt,
                    leaf: "General.TextField.CustomTitlePrompt"
                )
                InstructionsField(
                    title: "Summary instructions",
                    description: "Replaces the built-in summary instructions when set.",
                    prompt: "For example, keep numbers and dates.",
                    text: $settings.customSummaryPrompt,
                    leaf: "General.TextField.CustomSummaryPrompt"
                )
            }
            SettingsSection("Widgets") {
                SettingRow("Show titles in widgets",
                           description: "Desktop widgets show the title and first line of your newest transcript. Off, they show only its date and length.") {
                    Toggle("", isOn: $showsTitlesInWidgets).labelsHidden()
                        .axLeaf("General.Toggle.ShowTitlesInWidgets")
                }
            }
            SettingsSection("Tips") {
                SettingRow("Show tips",
                           description: "A short note points out a new feature the first time you come across it, at most one a day.") {
                    Toggle("", isOn: $showsTips).labelsHidden()
                        .axLeaf("General.Toggle.ShowTips")
                }
                SettingRow("Tips you've seen",
                           description: "Each comes back once more, as you come across its feature.") {
                    Button("Show Tips Again") { model.showTipsAgain() }
                        .axLeaf("General.Button.ShowTipsAgain")
                }
            }
            ResetPaneButton(scope: .general)
        }
        .audioRetentionSheet(model.audioRemoval, inSettings: true)
    }

    private func retentionProgress(_ progress: AudioRetentionProgress) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Text(verbatim: Self.text(for: progress))
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("General.Text.AudioRetentionProgress")
            Button("Stop") { model.audioRemoval.retention.stop() }
                .controlSize(.small)
                .help(
                    progress.step == .reading
                        ? Text("Stops reading. Nothing is deleted.")
                        : Text("Stops here and sets Delete audio after back to Never. What is already deleted stays deleted.")
                )
                .axLeaf("General.Button.StopAudioRetention")
        }
    }

    static func text(for progress: AudioRetentionProgress, bundle: Bundle = .main) -> String {
        switch progress.step {
        case .reading: String(localized: "Reading \(progress.done) of \(progress.total)…", bundle: bundle)
        case .deleting: String(localized: "Deleting audio, \(progress.done) of \(progress.total)…", bundle: bundle)
        }
    }
}

/// A few lines of free text: the label and its note on top, the field across the whole row under them.
private struct InstructionsField: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let prompt: LocalizedStringKey
    @Binding var text: String
    let leaf: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(title)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(2...4)
                .multilineTextAlignment(.leading)
                .textFieldStyle(.roundedBorder)
                .axLeaf(leaf)
        }
    }
}
