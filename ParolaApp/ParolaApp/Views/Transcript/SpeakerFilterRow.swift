import SwiftUI
import ParolaCore

struct SpeakerFilterRow: View {
    let speakers: [String]
    @Binding var selection: String?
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
                ForEach(speakers, id: \.self) { speaker in
                    Chip(
                        verbatimTitle: speaker,
                        tint: color(speaker),
                        isSelected: selection == speaker,
                        size: .regular,
                        help: selection == speaker ? "Show all speakers" : "Show only \(speaker)"
                    ) {
                        selection = (selection == speaker) ? nil : speaker
                    }
                }
            }
            .padding(.vertical, DS.Spacing.hair)
        }
    }
}
