import SwiftUI
import AppKit
import ParolaCore
import ParolaSpeech

/// Version and channel strings shared by every About surface so they can't drift apart.
enum AboutInfo {
    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    static var channelLabel: String? {
        #if DEBUG
        return "DEBUG"
        #else
        return nil
        #endif
    }

    static var copyright: String? {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
    }
}

/// Icon, name, version, what Parola does, its links and credits: the About window's body.
struct AboutInfoView: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 96

    var body: some View {
        VStack(spacing: DS.Spacing.medium) {
            VStack(spacing: DS.Spacing.tight) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                Text(verbatim: AppVariant.current.name)
                    .font(DS.Font.display)
                    .tracking(DS.Tracking.display)
                    .accessibilityAddTraits(.isHeader)
                    .axLeaf("Text.Name")
                versionLine
                Text("Speech to text on your Mac.")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, DS.Spacing.tight)
                    .axLeaf("Text.Tagline")
            }

            AboutLinks()

            AboutCredits(rows: credits)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.regular)
                .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous))
        }
        .task {
            model.refreshModelList()
            model.refreshVoicesOnDisk()
        }
    }

    private var versionLine: some View {
        HStack(spacing: DS.Spacing.snug) {
            Text("Version \(AboutInfo.versionString)")
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .textSelection(.enabled)
                .axLeaf("Text.Version")
            if let channel = AboutInfo.channelLabel {
                Text(verbatim: channel)
                    .font(DS.Font.caption)
                    .padding(.horizontal, DS.Spacing.snug)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(DS.Color.accentWash))
                    .foregroundStyle(DS.Color.accentInk)
            }
        }
    }

    private var credits: [AboutCredit] {
        var rows = [
            AboutCredit(title: "Transcription", value: "WhisperKit · FluidAudio Parakeet · Apple Speech"),
            AboutCredit(title: "Local LLM", value: "Apple Foundation Models"),
            AboutCredit(title: "Reading aloud", value: Self.readAloudCredit),
            AboutCredit(title: "Auto-update", value: "Sparkle"),
        ]
        if model.features.isEnabled(.youtube) {
            rows.append(AboutCredit(title: "Links", value: "yt-dlp · Deno"))
        }
        if let modelsOnDiskLabel {
            rows.append(AboutCredit(title: "Models on disk", value: modelsOnDiskLabel))
        }
        if let voices = model.voiceDownloads.summary {
            rows.append(AboutCredit(title: "Voices on disk", value: voices.usageText))
        }
        return rows
    }

    private var modelsOnDiskLabel: String? {
        Self.modelsLine(model.modelsOnDiskSummary)
    }

    static var readAloudCredit: String {
        ([String(localized: "Apple voices")] + ReadAloudVoices.engineCredits).joined(separator: " · ")
    }

    static func modelsLine(_ summary: ModelsDiskSummary) -> String? {
        summary.bytes > 0 ? summary.usageText : nil
    }
}

/// The site, its privacy page, the repository and the feedback address, as a row of links.
private struct AboutLinks: View {
    var body: some View {
        HStack(spacing: DS.Spacing.medium) {
            link("Website", to: SupportLinks.website, leaf: "Button.Website")
            link("Privacy", to: SupportLinks.privacy, leaf: "Button.Privacy")
            link("GitHub", to: SupportLinks.repository, leaf: "Button.OpenRepository")
            if let mail = SupportLinks.feedbackMailto {
                link("Contact", to: mail, leaf: "Button.Contact", help: SupportLinks.feedbackEmail)
            }
        }
        .buttonStyle(.link)
        .font(DS.Font.body)
    }

    private func link(_ title: LocalizedStringKey, to url: URL, leaf: String, help: String? = nil) -> some View {
        Button(title) { NSWorkspace.shared.open(url) }
            .help(help ?? url.absoluteString)
            .axLeaf(leaf)
    }
}

struct AboutCredit: Identifiable {
    let title: LocalizedStringKey
    let value: String
    var id: String { value }
}

struct AboutCredits: View {
    let rows: [AboutCredit]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DS.Spacing.small, verticalSpacing: DS.Spacing.small) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.title)
                        .font(DS.Font.bodyStrong)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize()
                    Text(verbatim: row.value)
                        .font(DS.Font.body)
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

enum AboutWindowScene {
    static let id = "about"
}

struct AboutWindow: View {
    @Environment(\.openWindow) private var openWindow
    @State private var copiedVersion = false

    var body: some View {
        VStack(spacing: DS.Spacing.medium) {
            AboutInfoView()
            HStack(spacing: DS.Spacing.small) {
                Button("Acknowledgements…") { openWindow(id: AcknowledgementsWindowScene.id) }
                    .axLeaf("Button.Acknowledgements")
                Button(copiedVersion ? "Copied" : "Copy Version") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("Parola \(AboutInfo.versionString)", forType: .string)
                    copiedVersion = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedVersion = false
                    }
                }
                .axLeaf("Button.CopyVersion")
            }
            VStack(spacing: DS.Spacing.hair) {
                if let copyright = AboutInfo.copyright {
                    Text(verbatim: copyright)
                }
                Text("Free software under the GPL-3.0 license.")
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .axLeaf("Text.Copyright")
            if ManagedConfiguration.shared.isActive {
                Text("Some features are managed by your deployment.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Text.ManagedNote")
            }
        }
        .padding(.horizontal, DS.Spacing.large)
        .padding(.bottom, DS.Spacing.large)
        .padding(.top, DS.Spacing.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 440)
        .axBranch("About")
    }
}
