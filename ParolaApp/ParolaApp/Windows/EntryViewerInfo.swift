import SwiftUI
import ParolaCore

struct EntryViewerInfo: View {
    let session: EntryWindowSession
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.large) {
                InspectorSection(title: "Properties") {
                    InspectorWell {
                        InfoRow(label: "Audio duration", value: durationLabel, numeric: true)
                        InfoRow(label: "Created", value: dateLabel(session.entry?.createdAt))
                        InfoRow(label: "Updated", value: dateLabel(session.entry?.updatedAt))
                        InfoRow(label: "AI title", value: session.entry?.aiTitle, wraps: true)
                        InfoRow(label: "AI summary", value: session.entry?.shortSummary, wraps: true)
                    }
                }

                InspectorSection(title: "Transcription Details") {
                    InspectorWell {
                        InfoRow(label: "Language", value: languageLabel)
                        InfoRow(label: "Model", value: modelLabel)
                        InfoRow(label: "Translated to", value: translationLabel)
                        InfoRow(label: "Words", value: AppFormat.integer(session.wordCount), numeric: true)
                        InfoRow(label: "Segments", value: AppFormat.integer(session.transcript?.segments.count ?? 0), numeric: true)
                        if !session.speakers.isEmpty {
                            InfoRow(label: "Speakers", value: AppFormat.integer(session.speakers.count), numeric: true)
                        }
                        if !session.favorites.isEmpty {
                            InfoRow(label: "Favorites", value: AppFormat.integer(session.favorites.count), numeric: true)
                        }
                    }
                }
            }
            .padding(DS.Spacing.regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(model.themeRevision)
        }
        .axLeaf("Panel.Info")
    }

    private var durationLabel: String? {
        session.durationSeconds > 0 ? Timecode.format(session.durationSeconds.rounded()) : nil
    }

    private var languageLabel: String {
        LanguageDisplay.name(for: session.transcript?.language) ?? String(localized: "Auto")
    }

    private var modelLabel: String? {
        session.transcript.map { AppModel.modelLabel($0.modelName) }
    }

    private var translationLabel: String? {
        LanguageDisplay.name(for: session.translationLanguage)
    }

    private func dateLabel(_ date: Date?) -> String? {
        date.map { AppFormat.dateAndTime($0) }
    }
}
