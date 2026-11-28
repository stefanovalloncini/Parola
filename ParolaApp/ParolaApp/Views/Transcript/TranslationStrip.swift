import SwiftUI
import ParolaCore

/// A translation on its way, or one that failed, above the text it is for. Transcript ▸ Translate To starts and removes one.
struct TranslationStrip: View {
    var hasTranslation = false

    @Environment(AppModel.self) private var model

    static func shows(_ state: TranslationState) -> Bool {
        if case .idle = state { return false }
        return true
    }

    static func shows(_ model: AppModel) -> Bool {
        shows(model.translationState) || model.autoTranslationNotice != nil
    }

    var body: some View {
        TranscriptBand(height: nil, minHeight: DS.Layout.transcriptBand, hasTranslation: hasTranslation) {
            HStack(spacing: DS.Spacing.small) {
                switch model.translationState {
                case .preparing:
                    progressRow(completed: nil, total: nil)
                case .translating(let completed, let total):
                    progressRow(completed: completed, total: total)
                case .cancelling:
                    progressRow(completed: nil, total: nil, cancelling: true)
                case .failed(let message):
                    failureRow(message)
                case .idle:
                    if let notice = model.autoTranslationNotice { autoRow(notice) }
                }
            }
            .controlSize(.small)
            .padding(.vertical, DS.Spacing.small)
        }
        .axLeaf("Strip.Translation")
    }

    @ViewBuilder
    private func progressRow(completed: Int?, total: Int?, cancelling: Bool = false) -> some View {
        Image(systemName: DS.Symbol.translation)
            .font(.system(size: 13))
            .foregroundStyle(DS.Color.secondaryText)
            .accessibilityHidden(true)
        Text(cancelling ? String(localized: "Cancelling…") : progressLabel(completed: completed, total: total))
            .font(DS.Font.secondary)
            .monospacedDigit()
            .foregroundStyle(DS.Color.secondaryText)
        DSProgressBar(value: fraction(completed: completed, total: total), height: 4)
            .frame(width: 120)
        Spacer()
        Button("Cancel") { model.cancelTranslation() }
            .disabled(cancelling)
            .axLeaf("Translation.Button.Cancel")
    }

    /// One row when it fits; otherwise the actions wrap under the note instead of squeezing it.
    private func failureRow(_ message: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.small) {
                AIStatusNote(message: message, kind: .failure)
                Spacer()
                failureActions
                dismissButton
            }
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                HStack(alignment: .top, spacing: DS.Spacing.small) {
                    AIStatusNote(message: message, kind: .failure)
                    Spacer(minLength: 0)
                    dismissButton
                }
                HStack(spacing: DS.Spacing.small) {
                    failureActions
                }
            }
        }
    }

    @ViewBuilder
    private var failureActions: some View {
        Button("Retry") { retry() }
            .disabled(model.translationCoordinator.activeTarget == nil)
            .axLeaf("Translation.Button.Retry")
        // A run that failed part way still wrote what it got; it has to be removable from here.
        if model.transcript?.translation != nil {
            Button("Remove Translation") { Task { await model.removeTranslation() } }
                .axLeaf("Translation.Button.Remove")
        }
        let targets = TranslationTargets.offered(by: model)
        Menu("Translate To") {
            ForEach(targets, id: \.code) { target in
                Button(target.name) { translate(to: target.code) }
                    .axLeaf("Translation.MenuItem.Target.\(target.code)")
            }
        }
        .fixedSize()
        .disabled(!model.canTranslateTranscript || targets.isEmpty)
        .axLeaf("Translation.Menu.TranslateTo")
    }

    private var dismissButton: some View {
        Button { model.dismissTranslationFailure() } label: {
            Image(systemName: "xmark")
                .font(DS.Font.caption)
        }
        .buttonStyle(GlyphButtonStyle(side: 20))
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
        .axLeaf("Translation.Button.Dismiss")
    }

    @ViewBuilder
    private func autoRow(_ notice: AutoTranslationNotice) -> some View {
        Image(systemName: DS.Symbol.translation)
            .font(.system(size: 13))
            .foregroundStyle(DS.Color.secondaryText)
            .accessibilityHidden(true)
        switch notice {
        case .translating(let target):
            Text("Translating into \(SupportedLanguages.displayName(for: target))…")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
            DSProgressBar(value: nil, height: 4)
                .frame(width: 120)
            Spacer()
        case .waiting:
            Text("Waiting to translate…")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
            Spacer()
        case .failed:
            Text("Couldn't translate automatically")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Translation.Label.AutoFailed")
            Spacer()
            dismissNoticeButton
        case .needsDownload(let pair):
            Text("Download \(AppModel.pairName(pair)) to translate automatically")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Translation.Label.NeedsDownload")
            Spacer()
            Button("Download") { Task { await model.downloadAutoTranslationPair() } }
                .axLeaf("Translation.Button.DownloadPair")
            dismissNoticeButton
        case .downloading(let pair):
            Text("Downloading \(AppModel.pairName(pair))…")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
            Spacer()
        }
    }

    private var dismissNoticeButton: some View {
        Button { model.dismissAutoTranslationNotice() } label: {
            Image(systemName: "xmark")
                .font(DS.Font.caption)
        }
        .buttonStyle(GlyphButtonStyle(side: 20))
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
        .axLeaf("Translation.Button.DismissDownload")
    }

    private func progressLabel(completed: Int?, total: Int?) -> String {
        guard let completed, let total else { return String(localized: "Preparing the translation…") }
        guard let target = model.translationCoordinator.activeTarget else {
            return String(localized: "Translating \(completed) of \(total)…")
        }
        return String(localized: "Translating into \(SupportedLanguages.displayName(for: target)) · \(completed) of \(total)")
    }

    private func fraction(completed: Int?, total: Int?) -> Double? {
        guard let completed, let total, total > 0 else { return nil }
        return Double(completed) / Double(total)
    }

    private func translate(to code: String) {
        Task { await model.translateTranscript(to: code) }
    }

    private func retry() {
        guard let target = model.translationCoordinator.activeTarget else { return }
        translate(to: target)
    }
}

@MainActor
enum TranslationTargets {
    /// What every Translate To menu offers: the system's languages once the transcript pane has asked for them, the app's own table until then.
    static func offered(by model: AppModel) -> [(code: String, name: String)] {
        named(from: model.translationCoordinator.knownTargets ?? SupportedLanguages.codes, excluding: model.transcript?.language)
    }

    /// Every target but the transcript's own language, by name; the strip, the Details row and Transcript ▸ Translate To share it.
    static func named(from codes: [String], excluding language: String?) -> [(code: String, name: String)] {
        let source = language.flatMap { TranslationCoordinator.sourceLanguage(for: $0) }
        return codes
            .filter { $0 != source }
            .map { (code: $0, name: SupportedLanguages.displayName(for: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
