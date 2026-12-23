import SwiftUI
import ParolaCore

/// The column beside a text still coming in: what is known so far, where things are, and what happens at the end.
struct RunInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let outline = RunOutline.entries(of: model.liveRun.transcript.segments, seconds: model.playback.durationSeconds)
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                section("So Far") {
                    fact("Length", AppFormat.elapsed(model.playback.durationSeconds), known: model.playback.durationSeconds > 0)
                    fact("Words", AppFormat.integer(model.liveRun.wordCount), known: model.liveRun.wordCount > 0)
                    fact("Language", language, known: true)
                }
                if !outline.isEmpty {
                    section("Outline") {
                        ForEach(outline) { entry in outlineRow(entry) }
                    }
                }
                if model.features.isEnabled(.ai), model.retranscribeRequest == nil {
                    section("When It's Done") { summarize }
                }
            }
            .padding(.horizontal, DS.Spacing.regular)
            .padding(.top, DS.Spacing.medium)
            .padding(.bottom, DS.Spacing.large)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(DS.Palette.page)
        .axBranch("Run.Inspector")
    }

    private var language: String {
        let picked = model.retranscribeRequest.map(\.language) ?? model.settings.selectedLanguage
        return picked.flatMap { LanguageDisplay.name(for: $0) } ?? String(localized: "Auto")
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            SectionCaption(title, tint: DS.Color.primaryText)
            InspectorWell { rows() }
        }
    }

    private func fact(_ name: LocalizedStringKey, _ value: String, known: Bool) -> some View {
        HStack {
            Text(name).foregroundStyle(DS.Color.secondaryText)
            Spacer(minLength: DS.Spacing.small)
            Text(verbatim: known ? value : "–")
                .monospacedDigit()
                .foregroundStyle(DS.Color.primaryText)
                .contentTransition(.numericText())
        }
        .font(DS.Font.body)
        .inspectorRow()
    }

    private func outlineRow(_ entry: RunOutline.Entry) -> some View {
        Button { model.seekTo(seconds: entry.start) } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                Text(verbatim: entry.title)
                    .lineLimit(1)
                    .foregroundStyle(DS.Color.primaryText)
                Spacer(minLength: 0)
                Text(verbatim: AppFormat.elapsed(entry.start))
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(InspectorRowButtonStyle())
        .font(DS.Font.body)
    }

    private var summarize: some View {
        @Bindable var settings = model.settings
        return Toggle(isOn: $settings.autostartSummary) {
            Text("Summarize automatically")
                .foregroundStyle(DS.Color.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .font(DS.Font.body)
        .inspectorRow()
        .axLeaf("Run.Toggle.Summarize")
    }
}

/// The lines that open a new stretch of the recording, about eight over its whole length.
enum RunOutline {
    struct Entry: Identifiable, Equatable {
        let id: Int
        let title: String
        let start: Double
    }

    static let limit = 8

    static func entries(of segments: [TranscriptSegment], seconds: Double) -> [Entry] {
        let stretch = max(20, seconds / Double(limit))
        var entries: [Entry] = []
        for segment in segments where entries.count < limit {
            guard entries.isEmpty || segment.start >= Double(entries.count) * stretch,
                  let title = TranscriptOutline.title(from: segment.text)
            else { continue }
            entries.append(Entry(id: segment.id, title: title, start: segment.start))
        }
        return entries
    }
}
