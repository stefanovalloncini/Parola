import AppKit
import SwiftUI

/// "Zoom call started — Record it with Parola?", or a calendar meeting starting, as a bar at the top of the page: the page starts under it and scrolls beneath it, and the window keeps its focus.
struct MeetingPromptBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var snapshot = Prompt(title: "", app: nil)

    /// What the bar says and whose icon it shows.
    struct Prompt: Equatable {
        var title: String
        var app: String?
    }

    nonisolated static let maxWidth: CGFloat = 520
    nonisolated static let iconSide: CGFloat = 20

    /// Under Reduce Motion the page doesn't slide down to make room; the bar is simply there.
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.3)
    }

    static func isUp(_ model: AppModel) -> Bool {
        prompt(model) != nil
    }

    /// A call's prompt and a calendar meeting's are never up together.
    static func prompt(_ model: AppModel) -> Prompt? {
        if let app = model.meetingDetectedApp { return Prompt(title: AppModel.callStartedTitle(for: app), app: app) }
        guard let starting = model.calendarMeetings.starting else { return nil }
        return Prompt(title: CalendarMeetings.startingTitle(starting.meeting.title), app: starting.callApp)
    }

    var body: some View {
        let live = Self.prompt(model)
        ZStack {
            if live != nil {
                card
                    .padding(.top, DS.Spacing.regular)
                    .padding(.bottom, DS.Spacing.snug)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: live, initial: true) { old, prompt in
            guard let prompt else { return }
            snapshot = prompt
            if old?.title != prompt.title || old == prompt { announce(prompt.title + ". " + AppModel.callStartedQuestion()) }
        }
    }

    private var card: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: shown.title)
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
                Button("Record Meeting") { record() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("Meeting.Button.Record")
                Button("Not Now") { notNow() }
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
            if let image = shown.app.flatMap(Self.appIcon(named:)) {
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

    private var shown: Prompt {
        Self.promptName(detected: Self.prompt(model), snapshot: snapshot)
    }

    private func record() {
        if model.meetingDetectedApp == nil, model.calendarMeetings.starting != nil {
            model.calendarMeetings.recordStarting()
        } else {
            model.startMeetingRecording()
        }
    }

    private func notNow() {
        if model.meetingDetectedApp == nil, model.calendarMeetings.starting != nil {
            model.calendarMeetings.dismissStarting()
        } else {
            model.dismissMeetingPrompt()
        }
    }

    /// The live prompt wins; the snapshot keeps it on screen while the card fades out.
    static func promptName<Shown>(detected: Shown?, snapshot: Shown) -> Shown {
        detected ?? snapshot
    }

    static func appIcon(named name: String) -> NSImage? {
        SourceAppIcon.installedBundleID(among: MeetingDetector.bundleIDs(forAppName: name)).flatMap(SourceAppIcon.workspaceIcon(forBundleID:))
    }
}
