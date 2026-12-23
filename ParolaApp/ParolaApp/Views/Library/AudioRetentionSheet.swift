import SwiftUI
import ParolaCore

/// The recordings whose audio would go, listed before any of it does. Return and ⎋ are Not Now: only a deliberate click deletes.
struct AudioRetentionSheet: View {
    let audioRemoval: AudioRemovalController
    let presented: AudioRetentionAsk

    /// Keep Audio on a row takes it off the list while the sheet is up.
    private var ask: AudioRetentionAsk { audioRemoval.retentionAsk ?? presented }

    var body: some View {
        SheetFrame(
            titleVerbatim: String(localized: "Delete audio after \(ask.days) days?"),
            onClose: { audioRemoval.declineAudioRetention() },
            content: { list },
            footer: { footer }
        )
        .sheetDescription(Text(verbatim: Self.summary(of: ask)), leaf: "Text.Summary")
        .sheetSize(width: 520, minHeight: 240, maxHeight: 560)
        .axBranch("AudioRetention")
    }

    nonisolated static func summary(of ask: AudioRetentionAsk, bundle: Bundle = .main) -> String {
        guard !ask.recordings.isEmpty else {
            return String(localized: "Nothing goes now. Once a recording was added \(ask.days) days ago, its audio is deleted and can't be brought back. Its transcript stays.", bundle: bundle)
        }
        return String(localized: "The audio files are deleted from your library, with their videos if they have any, and can't be brought back. The transcripts stay, but they can't be played or transcribed again.", bundle: bundle)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            if ask.origin == .look {
                note(Text("Parola wasn't expecting this much audio to go, so it asks first. If this Mac's date is wrong, choose Not Now. That sets Delete audio after back to Never."), leaf: "Text.WhyItAsks")
            }
            if !ask.recordings.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.small) {
                        ForEach(ask.recordings) { recording in
                            row(recording)
                            Divider()
                        }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                    Text("\(ask.recordings.count) recordings")
                    Spacer(minLength: DS.Spacing.small)
                    Text(verbatim: AppFormat.byteSize(ask.bytes))
                        .font(DS.Font.bodyDigits)
                }
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
                .accessibilityElement(children: .combine)
                .axLeaf("Text.Total")
            }
            note(Text("From now on, a recording's audio goes \(ask.days) days after it was added. Pinned recordings, ones with favorites and ones you choose Keep Audio for stay as they are."), leaf: "Text.Rule")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.regular)
    }

    private func row(_ recording: AudioRetentionAsk.Recording) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: recording.title)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                Text(verbatim: "\(AppFormat.day(recording.date)) · \(AppFormat.byteSize(recording.bytes))")
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: DS.Spacing.small)
            Button("Keep Audio") { audioRemoval.setKeepsAudio(true, for: [recording.id]) }
                .sheetButton()
                .controlSize(.small)
                .help("Keeps this transcript's audio, so it can still be played and transcribed again")
                .accessibilityLabel(Text(verbatim: "\(String(localized: "Keep Audio")), \(recording.title)"))
                .axLeaf("Button.KeepAudio")
        }
    }

    private func note(_ text: Text, leaf: String) -> some View {
        text
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .axLeaf(leaf)
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.small) {
            Button(role: .destructive) { audioRemoval.confirmAudioRetention() } label: {
                Text("Delete Audio")
                    .foregroundStyle(DS.Color.dangerText)
            }
            .sheetSecondaryAction()
            .help("Deletes the audio of the recordings listed here, and of others as they get this old")
            .axLeaf("Button.DeleteAudio")
            Spacer(minLength: DS.Spacing.small)
            Button("Not Now") { audioRemoval.declineAudioRetention() }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .help("Keeps the audio")
                .axLeaf("Button.NotNow")
        }
    }
}

extension View {
    /// The sheet over the window its question belongs to: Settings for a choice made there, the main window for a look's.
    func audioRetentionSheet(_ audioRemoval: AudioRemovalController, from origin: AudioRetentionAsk.Origin, isHeldBack: Bool = false) -> some View {
        sheet(item: Binding(
            get: { audioRemoval.retentionAsk.flatMap { $0.origin == origin && !isHeldBack ? $0 : nil } },
            set: { if $0 == nil { audioRemoval.declineAudioRetention() } }
        )) { ask in
            AudioRetentionSheet(audioRemoval: audioRemoval, presented: ask)
        }
    }
}
