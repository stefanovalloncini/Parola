import SwiftUI
import ParolaCore

/// The recordings whose audio would go now, listed before any of it does. Return and ⎋ are then Not Now: only a deliberate click deletes.
/// With none to delete it only turns the setting on, as any sheet's default button does its work.
struct AudioRetentionSheet: View {
    let audioRemoval: AudioRemovalController
    let presented: AudioRetentionAsk

    /// Keep Audio on a row takes it off the list while the sheet is up.
    private var ask: AudioRetentionAsk { audioRemoval.retention.ask ?? presented }

    var body: some View {
        SheetFrame(
            titleVerbatim: Self.title(of: ask),
            onClose: { audioRemoval.retention.decline() },
            content: { list },
            footer: { footer }
        )
        .sheetSize(width: 520, minHeight: 240, maxHeight: 560)
        .axBranch("AudioRetention")
    }

    nonisolated static func title(of ask: AudioRetentionAsk, bundle: Bundle = .main) -> String {
        ask.recordings.isEmpty
            ? String(localized: "Delete audio after \(ask.days) days?", bundle: bundle)
            : String(localized: "Delete the audio of \(ask.recordings.count) recordings now?", bundle: bundle)
    }

    nonisolated static func summary(of ask: AudioRetentionAsk, bundle: Bundle = .main) -> String {
        guard !ask.recordings.isEmpty else {
            return String(localized: "Nothing goes now. Audio deleted later can't be brought back. The transcripts stay.", bundle: bundle)
        }
        return String(localized: "This frees \(AppFormat.byteSize(ask.bytes)) of disk space.", bundle: bundle) + " "
            + String(localized: "The audio files are deleted from your library, with their videos if they have any, and can't be brought back. The transcripts stay, but they can't be played or transcribed again.", bundle: bundle)
    }

    /// Why Parola asks without being asked to; nil for a choice made in Settings.
    nonisolated static func reason(of ask: AudioRetentionAsk, bundle: Bundle = .main) -> String? {
        switch ask.reason {
        case .chosen: nil
        case .unforeseen:
            String(localized: "Parola wasn't expecting to delete all of this now, so it asks first. If this Mac's date is wrong, choose Not Now. That sets Delete audio after back to Never.", bundle: bundle)
        case .notAgreed:
            String(localized: "Delete audio after is on, but you haven't agreed to it for this library as it is now, so Parola asks first. That happens after a library comes back from a backup. Choose Keep Audio again where you need it. Not Now sets it back to Never.", bundle: bundle)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                Text(verbatim: Self.summary(of: ask))
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.Summary")
                if let reason = Self.reason(of: ask) { note(Text(verbatim: reason), leaf: "Text.WhyItAsks") }
            }
            .padding([.horizontal, .top], DS.Spacing.regular)
            if !ask.recordings.isEmpty {
                SettingsForm {
                    SettingsSection {
                        ForEach(ask.recordings) { row($0) }
                    }
                }
                .sheetForm()
            }
            note(Text("From now on, audio goes \(ask.days) days after a recording or file was added. Pinned ones, ones with favorites, ones you choose Keep Audio for and ones Parola can't be sure it transcribed in full keep theirs."), leaf: "Text.Rule")
                .padding([.horizontal, .bottom], DS.Spacing.regular)
                .padding(.top, ask.recordings.isEmpty ? DS.Spacing.regular : DS.Spacing.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ recording: AudioRetentionAsk.Recording) -> some View {
        LabeledContent {
            Button("Keep Audio") { audioRemoval.setKeepsAudio(true, for: [recording.id]) }
                .sheetButton()
                .controlSize(.small)
                .help("Keeps this transcript's audio, so it can still be played and transcribed again")
                .accessibilityLabel(Text(verbatim: "\(String(localized: "Keep Audio")), \(recording.title)"))
                .axLeaf("Button.KeepAudio")
        } label: {
            Text(verbatim: recording.title)
                .lineLimit(1)
            Text(verbatim: "\(AppFormat.day(recording.date)) · \(AppFormat.byteSize(recording.bytes))")
                .lineLimit(1)
        }
    }

    private func note(_ text: Text, leaf: String) -> some View {
        text
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf(leaf)
    }

    @ViewBuilder
    private var footer: some View {
        if ask.recordings.isEmpty { turningOn } else { deleting }
    }

    private var turningOn: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: DS.Spacing.small)
            Button("Not Now") { audioRemoval.retention.decline() }
                .sheetSecondaryAction()
                .help("Keeps the audio")
                .axLeaf("Button.NotNow")
            Button("Turn On") { audioRemoval.retention.agree() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .help("Deletes audio as it gets this old")
                .axLeaf("Button.TurnOn")
        }
    }

    private var deleting: some View {
        HStack(spacing: DS.Spacing.small) {
            Button(role: .destructive) { audioRemoval.retention.agree() } label: {
                Text("Delete Audio")
                    .foregroundStyle(DS.Color.dangerText)
            }
            .sheetSecondaryAction()
            .help("Deletes the audio listed here now, and other audio as it gets this old")
            .axLeaf("Button.DeleteAudio")
            Spacer(minLength: DS.Spacing.small)
            Button("Not Now") { audioRemoval.retention.decline() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .help("Keeps the audio")
                .axLeaf("Button.NotNow")
        }
    }
}

extension View {
    /// The sheet over the window its question belongs to: Settings for a choice made there, the main window for a look's.
    func audioRetentionSheet(_ audioRemoval: AudioRemovalController, inSettings: Bool, isHeldBack: Bool = false) -> some View {
        sheet(item: Binding(
            get: { audioRemoval.retention.ask.flatMap { ($0.reason == .chosen) == inSettings && !isHeldBack ? $0 : nil } },
            set: { if $0 == nil { audioRemoval.retention.decline() } }
        )) { ask in
            AudioRetentionSheet(audioRemoval: audioRemoval, presented: ask)
        }
    }
}
