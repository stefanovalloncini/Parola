import SwiftUI
import ParolaCore

/// What the search field shows once it holds a link: one card to transcribe it, and the entries already made from it.
struct LinkSearchPage: View {
    let link: URL

    @Environment(AppModel.self) private var model

    private var matches: [LibraryEntry] { model.searchLinkMatches }

    /// A link straight to an audio or video file downloads without yt-dlp.
    private var needsTools: Bool { !model.ytDlpAvailable && !link.isDirectMediaLink }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(
                    title: "Transcribe Link",
                    subtitle: link.host().map { String(localized: "From \(Self.shortHost($0))") }
                ) {
                    IntakeSettingsButton(leaf: "LinkCard.Intake")
                }
                .padding(.top, DS.Spacing.small)
                card
                    .padding(.horizontal, DS.Spacing.large)
                    .padding(.top, DS.Spacing.small)
                if !matches.isEmpty {
                    inLibrary
                        .padding(.top, DS.Spacing.large)
                }
            }
            .readingColumnMargins()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DS.Color.surface.opacity(0.001))
        .onAppear { announce() }
        .axBranch("LinkCard")
    }

    nonisolated static func shortHost(_ host: String) -> String {
        host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func announce() {
        guard matches.isEmpty else { return }
        AccessibilityNotification.Announcement(String(localized: "Link. Return transcribes it.")).post()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            Text(verbatim: link.absoluteString)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .axLeaf("Address")
            if let newest = matches.first {
                Text("You transcribed this link on \(Self.dateText(newest.createdAt)).")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Duplicate")
            } else {
                Text("Parola downloads the audio on this Mac, then transcribes it.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            if needsTools {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                    Text("Install yt-dlp to transcribe a link.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("DownloaderMissing")
                }
                YtDlpBanner()
            }
            actions
        }
        .padding(DS.Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous).strokeBorder(DS.Color.separator, lineWidth: 1))
        .onAppear { model.refreshYtDlpAvailability() }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer(minLength: 0)
            if matches.isEmpty {
                captionsButton
                transcribeButton("Transcribe", primary: true)
            } else {
                captionsButton
                transcribeButton("Transcribe Again", primary: false)
                Button("Open") { model.openSearchLinkMatch() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary))
                    .axLeaf("Open")
            }
        }
    }

    private var captionsButton: some View {
        Button("Use Captions") { model.fetchSearchLinkCaptions() }
            .buttonStyle(DSPillButtonStyle(kind: .secondary))
            .disabled(!model.ytDlpAvailable || link.isDirectMediaLink)
            .axLeaf("UseCaptions")
    }

    private func transcribeButton(_ title: LocalizedStringKey, primary: Bool) -> some View {
        Button(title) { model.transcribeSearchLink() }
            .buttonStyle(DSPillButtonStyle(kind: primary ? .primary : .secondary))
            .disabled(needsTools)
            .axLeaf("Transcribe")
    }

    private var inLibrary: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text("In Your Library")
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
                .padding(.horizontal, DS.Spacing.large)
                .accessibilityAddTraits(.isHeader)
            ForEach(matches) { entry in
                Button {
                    model.search("")
                    _ = model.loadEntry(entry.id)
                } label: {
                    LinkMatchRow(entry: entry)
                }
                .buttonStyle(.plain)
                .axLeaf("Match.\(entry.id)")
            }
        }
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppFormat.locale))
    }
}

private struct LinkMatchRow: View {
    let entry: LibraryEntry
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            EntryTile(kind: EntrySourceKind(entry: entry), sourceAppBundleID: entry.sourceAppBundleID)
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.showAITitles))
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                Text(verbatim: LinkSearchPage.dateText(entry.createdAt))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.large)
        .frame(height: EntryRowMetrics.height)
        .background(hovering ? DS.Palette.surfaceHover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
