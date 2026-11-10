import AppKit
import SwiftUI

/// "Zoom call started — Record it with Parola?" as a card over the top of the page, so the window stays usable and keeps its focus.
struct MeetingPromptBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var snapshot = ""

    nonisolated static let maxWidth: CGFloat = 520
    nonisolated static let iconSide: CGFloat = 20

    var body: some View {
        ZStack {
            if model.meetingDetectedApp != nil {
                card
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
            }
        }
        .animation(.easeOut(duration: reduceMotion ? 0.2 : 0.3), value: model.meetingDetectedApp != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, DS.Spacing.regular)
        .onChange(of: model.meetingDetectedApp, initial: true) { _, name in
            guard let name else { return }
            snapshot = name
            announce(AppModel.callStartedTitle(for: name) + ". " + AppModel.callStartedQuestion())
        }
    }

    private var card: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: AppModel.callStartedTitle(for: name))
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                Text(verbatim: AppModel.callStartedQuestion())
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Spacing.medium)
            HStack(spacing: DS.Spacing.snug) {
                Button("Record Meeting") { model.startMeetingRecording() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("Meeting.Button.Record")
                Button("Not Now") { model.dismissMeetingPrompt() }
                    .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
                    .axLeaf("Meeting.Button.NotNow")
            }
        }
        .toastSurface()
        .frame(maxWidth: Self.maxWidth)
        .padding(.horizontal, DS.Spacing.medium)
        .axBranch("MeetingPrompt")
    }

    @ViewBuilder
    private var icon: some View {
        Group {
            if let image = Self.appIcon(named: name) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: DS.categorySymbol(for: .meeting))
                    .symbolVariant(.fill)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
        .frame(width: Self.iconSide, height: Self.iconSide)
        .accessibilityHidden(true)
    }

    private var name: String {
        Self.promptName(detected: model.meetingDetectedApp, snapshot: snapshot)
    }

    /// The live detected name wins; the snapshot keeps the name on screen while the card fades out.
    static func promptName(detected: String?, snapshot: String) -> String {
        detected ?? snapshot
    }

    static func appIcon(named name: String) -> NSImage? {
        SourceAppIcon.installedBundleID(among: MeetingDetector.bundleIDs(forAppName: name)).flatMap(SourceAppIcon.workspaceIcon(forBundleID:))
    }
}
