import SwiftUI
import ParolaCore

struct DetectSpeakersAgainSheet: View {
    @Environment(AppModel.self) private var model
    @State private var count = 0
    /// Held from the opening: the labels land a moment before the sheet goes.
    @State private var isAgain: Bool?

    var body: some View {
        let isAgain = isAgain ?? model.hasDetectedSpeakers
        SheetFrame(
            title: isAgain ? "Detect Speakers Again" : "Detect Speakers",
            onClose: { model.closeDetectSpeakersAgain() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(isAgain
            ? Text("Labels who is talking again from the stored audio. Your text and timings stay.")
            : Text("Finds out from the stored audio who is talking. Your text and timings stay."))
        .sheetSize(width: 420, minHeight: 200, maxHeight: 420)
        .footerHasCancel()
        .onAppear {
            count = model.detectSpeakersPrefilledCount ?? 0
            self.isAgain = model.hasDetectedSpeakers
        }
        .axBranch("DetectSpeakersAgain")
    }

    private var contentBody: some View {
        SettingsForm {
            Section {
                SettingRow("Number of speakers") {
                    Picker("Number of speakers", selection: $count) {
                        Text("Auto").tag(0)
                        ForEach(2...8, id: \.self) { number in
                            Text(verbatim: "\(number)").tag(number)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(nil)
                    .fixedSize()
                    .disabled(model.isDetectingSpeakers)
                    .axLeaf("Menu.Count")
                }
            } footer: {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    if model.detectSpeakersClearsNames {
                        Text("Names you assigned to speakers are cleared. You can undo this.")
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .axLeaf("Text.ClearsNames")
                    }
                    status
                }
            }
        }
        .sheetForm()
    }

    @ViewBuilder
    private var status: some View {
        switch model.relabelState {
        case .idle:
            EmptyView()
        case .running where model.modelDownload.speakers.forFiles != nil:
            if let download = model.modelDownload.speakers.forFiles {
                VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                    Text("Downloading the models for speaker detection")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                    DownloadProgress(download: download, lane: model.modelDownload.lane, leaf: "Speakers")
                }
            }
        case .running:
            HStack(spacing: DS.Spacing.small) {
                ProgressView().controlSize(.small)
                Text("Detecting speakers…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .axLeaf("Text.Running")
        case .failed(let message):
            Text(verbatim: message)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.dangerText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("Text.Failure")
        }
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer()
            Button("Cancel") { model.closeDetectSpeakersAgain() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Button.Cancel")
            Button("Detect") { model.detectSpeakersAgain(count: count > 0 ? count : nil) }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(model.isDetectingSpeakers)
                .axLeaf("Button.Detect")
        }
    }
}
