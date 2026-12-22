import SwiftUI
import ParolaCore

/// An entry's notes on its page, each time a tap from its moment.
struct NotesPane<Header: View>: View {
    let header: Header
    let draft: NotesDraft
    @FocusState.Binding var focused: TakeNote.ID?
    let writeRequest: Int
    let measure: CGFloat?
    @Binding var titleVisible: Bool
    @Environment(PlaybackController.self) private var playback

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                    header
                    NoteLines(
                        draft: draft, focused: $focused, writeRequest: writeRequest,
                        play: playback.hasAudio ? { play(from: $0) } : nil, showsDelete: true
                    )
                    .id(ObjectIdentifier(draft))
                }
                .padding(.horizontal, DS.Layout.screenMargin + DS.Spacing.small)
                .padding(.bottom, DS.Spacing.large)
                .frame(maxWidth: measure ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 56
            } action: { _, visible in
                titleVisible = visible
            }
            .onChange(of: focused) { _, line in
                if let line { proxy.scrollTo(line) }
            }
        }
    }

    private func play(from time: Double) {
        playback.seek(to: time)
        playback.play()
    }
}
