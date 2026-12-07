import SwiftUI
import ParolaCore

/// Transcript ▸ Transcribe Again. Its own view, so the transcript and library reads behind it don't rebuild the rest of the menu.
struct TranscribeAgainMenu: View {
    let model: AppModel

    var body: some View {
        let variants = model.transcribeAgainModels
        Menu("Transcribe Again") {
            Button(model.transcribeAgainSameTitle) { model.askToTranscribeAgain() }
                .axLeaf("Menu.Transcript.TranscribeAgainSame")
            Divider()
            TranscribeAgainModelChoices(model: model, variants: variants)
            Divider()
            Menu("Language") {
                TranscribeAgainLanguageChoices(model: model, variants: variants)
            }
        }
        .disabled(!model.mainTranscriptCommandsEnabled || !model.canTranscribeAgain)
        .axLeaf("Menu.Transcript.TranscribeAgain")
    }
}

/// The installed models, the transcript's own one checked; picking another asks to run it. On a take saved without words, a pick is what its first Transcribe runs.
/// A file's or a link's transcript also lists the online services, each saying the audio leaves this Mac.
struct TranscribeAgainModelChoices: View {
    let model: AppModel
    let variants: [ModelVariant]
    var firstRun = false

    var body: some View {
        let current = firstRun ? model.firstTranscribeModel : model.transcript?.modelName
        ForEach(variants, id: \.id) { variant in
            TranscribeAgainChoice(
                title: "\(variant.displayName) — \(variant.engineID.displayName)",
                isCurrent: variant.id == current,
                isAllowed: true
            ) {
                if firstRun {
                    model.pickFirstTranscribeModel(variant.id)
                } else {
                    model.askToTranscribeAgain(model: variant.id, label: variant.displayName)
                }
            }
        }
        let services = firstRun ? [] : model.transcribeAgainServices
        if !services.isEmpty {
            Section("Online services") {
                ForEach(services) { service in
                    TranscribeAgainChoice(
                        title: String(localized: "\(service.name) · sends the audio off this Mac"),
                        isCurrent: service.transcriptionService?.transcriptModelName == current,
                        isAllowed: true
                    ) {
                        model.askToTranscribeAgain(service: service.id)
                    }
                }
            }
        }
    }
}

/// Auto, the languages the transcript, this Mac and the library lead with, then Other Language… for the rest; the transcript's own one checked and the ones the run's model refuses shut.
struct TranscribeAgainLanguageChoices: View {
    let model: AppModel
    let variants: [ModelVariant]
    var firstRun = false

    var body: some View {
        let scope = model.transcribeAgainLanguages(among: variants, firstRun: firstRun)
        let current = firstRun ? model.firstTranscribeLanguage : model.transcriptLanguageCode
        TranscribeAgainChoice(title: LanguagePickerPopover.autoLabel, isCurrent: current == nil, isAllowed: true) {
            choose(nil, label: LanguagePickerPopover.autoLabel)
        }
        Divider()
        ForEach(LanguageChoices.unique(LanguageChoices.leading(first: current, recent: model.recentLanguages)), id: \.self) { code in
            let name = SupportedLanguages.displayName(for: code)
            TranscribeAgainChoice(title: name, isCurrent: code == current, isAllowed: scope.allows(code)) {
                choose(code, label: name)
            }
        }
        Divider()
        Button("Other Language…") {
            model.languageSheetIsForFirstRun = firstRun
            model.showingTranscribeAgainLanguages = true
        }
        .axLeaf("TranscribeAgain.Button.OtherLanguage")
    }

    private func choose(_ code: String?, label: String) {
        if firstRun {
            model.pickFirstTranscribeLanguage(code)
        } else {
            model.askToTranscribeAgain(language: code, label: label)
        }
    }
}

/// Auto, then the file's audio tracks; the one the transcript read checked, and picking another asks to run it.
struct TranscribeAgainAudioTrackChoices: View {
    let model: AppModel
    let tracks: [AudioTrackInfo]

    var body: some View {
        let current = model.transcript?.audioTrack
        let auto = String(localized: "Auto")
        TranscribeAgainChoice(title: auto, isCurrent: current == nil, isAllowed: true) {
            model.askToTranscribeAgain(audioTrack: nil, label: auto)
        }
        Divider()
        ForEach(tracks) { track in
            let label = AppModel.audioTrackLabel(track)
            TranscribeAgainChoice(title: label, isCurrent: track.id == current, isAllowed: true) {
                model.askToTranscribeAgain(audioTrack: track.id, label: label)
            }
        }
    }
}

private struct TranscribeAgainChoice: View {
    let title: String
    let isCurrent: Bool
    let isAllowed: Bool
    let action: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isCurrent }, set: { _ in action() })) {
            Text(verbatim: title)
        }
        .disabled(!isAllowed)
    }
}
