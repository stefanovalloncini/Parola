import AppKit
import ParolaCore
import ParolaDictation
import SwiftUI

/// Which of the person's own apps Fits the app knows and the style each gets, in one line; under it, what keeps it from telling sites apart.
struct FittedAppsRow: View {
    @Environment(AppModel.self) private var model
    @State private var installed: [DictationAppKind: [String]]?
    @State private var unreadBrowser: (bundleID: String, name: String, isDenied: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            if let installed {
                Text(verbatim: line(installed, limit: Self.shownPerKind))
                    .foregroundStyle(DS.Color.secondaryText)
                    .help(line(installed, limit: .max))
                    .axLeaf("Dictation.Label.FittedApps")
            }
            if let unreadBrowser { access(to: unreadBrowser.bundleID, name: unreadBrowser.name, isDenied: unreadBrowser.isDenied) }
        }
        .font(DS.Font.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: model.settings.dictationPerAppOverridesJSON) {
            let own = Set(model.dictationWorkflows().keys.filter { !model.dictationOverridePromptID(for: $0).isEmpty }.map { $0.lowercased() })
            installed = await Task.detached(priority: .utility) { Self.installed(leavingOut: own) }.value
        }
        .task { await checkBrowser() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkBrowser() }
        }
    }

    private static let shownPerKind = 4

    private func line(_ installed: [DictationAppKind: [String]], limit: Int) -> String {
        Self.line(installed, limit: limit) { model.dictationStyleName(id: $0.style.promptID?.uuidString ?? DictationModePreset.voiceID) }
    }

    /// "Message: Messages, Slack · Email: Mail. Voice everywhere else."
    static func line(
        _ installed: [DictationAppKind: [String]], limit: Int, bundle: Bundle = .main, styleName: (DictationAppKind) -> String
    ) -> String {
        let kinds = DictationAppKind.allCases.compactMap { kind -> String? in
            guard let names = installed[kind], !names.isEmpty else { return nil }
            let more = names.count > limit ? " +\(names.count - limit)" : ""
            let list = names.prefix(limit).joined(separator: ", ") + more
            return String(localized: "\(styleName(kind)): \(list)", bundle: bundle)
        }
        guard !kinds.isEmpty else { return String(localized: "Voice everywhere: none of your apps is one Parola knows.", bundle: bundle) }
        return String(localized: "\(kinds.joined(separator: " · ")). Voice everywhere else.", bundle: bundle)
    }

    /// The known apps on this Mac by name, without those whose style was set by hand.
    nonisolated static func installed(leavingOut own: Set<String>) -> [DictationAppKind: [String]] {
        Dictionary(uniqueKeysWithValues: DictationAppKind.allCases.map { kind in
            var names: [String] = []
            for id in kind.apps where !own.contains(id.lowercased()) {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
                let name = appName(at: url)
                if !names.contains(name) { names.append(name) }
            }
            return (kind, names)
        })
    }

    private nonisolated static func appName(at url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Sites

    private func access(to bundleID: String, name: String, isDenied: Bool) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Text("Parola can't read \(name)'s address yet, so its sites get Voice.")
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button(isDenied ? "Open System Settings…" : "Allow…") {
                if isDenied {
                    SystemCapturePermissions.openSystemSettings(pane: "Privacy_Automation")
                } else {
                    Task {
                        await BrowserURLResolver.requestAutomation(for: bundleID)
                        await checkBrowser()
                    }
                }
            }
            .buttonStyle(.link)
            .axLeaf("Dictation.Button.AllowAddress")
        }
    }

    /// Only the browser links open in, and only while it runs: macOS can't be asked about one that is closed.
    private func checkBrowser() async {
        guard let web = URL(string: "https://example.com"), let url = NSWorkspace.shared.urlForApplication(toOpen: web),
              let id = Bundle(url: url)?.bundleIdentifier, BrowserURLResolver.supportedBundleIDs.contains(id),
              !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            unreadBrowser = nil
            return
        }
        let answer = model.browserAutomationAnswer
        let reply = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: answer(id)) }
        }
        unreadBrowser = reply == .allowed ? nil : (id, Self.appName(at: url), reply == .denied)
    }
}
