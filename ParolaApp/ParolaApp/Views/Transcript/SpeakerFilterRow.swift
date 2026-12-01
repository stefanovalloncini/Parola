import SwiftUI
import ParolaCore

/// What the chips above the segments narrow them to: one speaker, or every speaker nobody has named yet.
enum SpeakerFilter: Hashable, Sendable {
    case speaker(String)
    case unnamed

    /// The labels whose segments stay.
    func shownSpeakers(unnamed: [String]) -> Set<String> {
        switch self {
        case .speaker(let label): [label]
        case .unnamed: Set(unnamed)
        }
    }

    /// Nil once nobody the filter picks is left, so the list falls back to All.
    static func kept(_ filter: SpeakerFilter, speakers: [String], unnamed: [String]) -> SpeakerFilter? {
        switch filter {
        case .speaker(let label): speakers.contains(label) ? filter : nil
        case .unnamed: unnamed.isEmpty ? nil : filter
        }
    }
}

struct SpeakerFilterRow: View {
    let speakers: [String]
    /// Speakers with no person and a label the detection made; the Unnamed chip shows while there is one.
    let unnamed: [String]
    @Binding var selection: SpeakerFilter?
    let color: (String) -> Color
    /// Unread: the chips paint with DS colours, so a theme change reaches them as a changed input.
    let themeRevision: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Spacing.small) {
                Chip(
                    title: "All",
                    isSelected: selection == nil,
                    size: .regular,
                    help: "Show all speakers"
                ) {
                    selection = nil
                }
                if !unnamed.isEmpty {
                    Chip(
                        title: "Unnamed",
                        isSelected: selection == .unnamed,
                        size: .regular,
                        identifier: "Transcript.Chip.UnnamedSpeakers",
                        help: selection == .unnamed ? "Show all speakers" : "Show only speakers without a name"
                    ) {
                        selection = selection == .unnamed ? nil : .unnamed
                    }
                }
                ForEach(speakers, id: \.self) { speaker in
                    Chip(
                        verbatimTitle: speaker,
                        tint: color(speaker),
                        isSelected: selection == .speaker(speaker),
                        size: .regular,
                        help: selection == .speaker(speaker) ? "Show all speakers" : "Show only \(speaker)"
                    ) {
                        selection = selection == .speaker(speaker) ? nil : .speaker(speaker)
                    }
                }
            }
            .padding(.vertical, DS.Spacing.hair)
        }
    }
}
