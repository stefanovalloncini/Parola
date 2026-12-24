import SwiftUI
import AppKit
import ParolaCore

struct AutomationPane: View {
    private enum Copied { case path, snippet }
    private enum LoginPath { case unchecked, on, off, unknown }

    @Environment(AppModel.self) private var model
    @Environment(\.programConnections) private var programs
    @State private var copied: Copied?
    @State private var confirmationTask: Task<Void, Never>?
    @State private var wrapperState: CommandLineWrapper.State = .absent
    @State private var loginPath: LoginPath = .unchecked
    @State private var wrapperFailure: String?
    @State private var program = MCPProgram.claudeCode

    // Release builds carry the tool; a Debug build has none, so the pane never looks at the real bin folder there.
    private static let wrapper: CommandLineWrapper? = {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/parola")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        return CommandLineWrapper(folder: CommandLineWrapper.defaultFolder, helper: helper)
    }()

    // Probed once per launch; the fallback copy below tells you to relaunch after building parola-mcp.
    static let resolvedBinaryPath: String? = bundledBinaryPath() ?? developmentBinaryPath()
    private let binaryPath: String?

    init(binaryPath: String? = Self.resolvedBinaryPath) {
        self.binaryPath = binaryPath
    }

    private static func bundledBinaryPath() -> String? {
        let running = Bundle.main.bundleURL
        let helper = "Contents/Helpers/parola-mcp"
        guard FileManager.default.isExecutableFile(atPath: running.appending(path: helper).path) else { return nil }
        // macOS can run a downloaded app from a temporary path, which is no use to another program.
        return (Translocation.originalURL(of: running) ?? running).appending(path: helper).path
    }

    private static func developmentBinaryPath() -> String? {
        #if DEBUG
        let workspace = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ParolaCore/.build/debug/parola-mcp")
            .path
        return FileManager.default.isExecutableFile(atPath: workspace) ? workspace : nil
        #else
        return nil
        #endif
    }

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            if let path = binaryPath {
                Section {
                    SettingRow("Program") {
                        Picker("", selection: $program) {
                            ForEach(MCPProgram.allCases) { Text(verbatim: $0.name).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .axLeaf("Automation.Picker.Program")
                    }
                    if let programs {
                        ProgramConnectionRow(
                            programs: programs, program: program, bridgeIsOn: model.automationBridgeRunning,
                            hidesPersonalData: PersonalDataHider(model).isOn || PersonalDataHider(model).hidesOnline
                        )
                    }
                    SettingsFold("Set it up by hand", leaf: "Automation.Fold.ByHand") {
                        byHand(path: path)
                    }
                } header: {
                    Text("Connect a program")
                } footer: {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.tight) {
                        Text("Parola talks to it through MCP, a common way for AI programs to use other apps.")
                            .foregroundStyle(.secondary)
                        Link("Learn more", destination: SupportLinks.guide("mcp"))
                            .font(.subheadline)
                            .axLeaf("Automation.Link.LearnMore")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Section {
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Label("parola-mcp isn't bundled in this build.", systemImage: "exclamationmark.triangle.fill")
                        #if DEBUG
                        Text("Run `swift build --product parola-mcp` in ParolaCore and relaunch.")
                        #else
                        Text("This build doesn't include parola-mcp. Reinstall from the official DMG, or build it from the Parola source.")
                        #endif
                    }
                } header: {
                    Text("Connect a program")
                }
            }

            SettingsSection {
                SettingToggle(
                    "Keep transcripts in the Library",
                    description: "What a connected program or the parola command transcribes is saved here too, with a copy of its audio.",
                    isOn: $settings.keepsToolTranscripts
                )
                .axLeaf("Automation.Toggle.KeepTranscripts")
            }

            SettingsSection("Control of this app") {
                SettingToggle(
                    "MCP automation bridge",
                    description: "Lets connected programs also work this app: start a recording, choose a model, change a setting.",
                    isOn: $settings.automationBridgeEnabled
                )
                .onChange(of: model.settings.automationBridgeEnabled) {
                    model.applyAutomationBridgeSetting()
                }
                .axLeaf("Automation.Toggle.BridgeEnabled")
                LabeledContent("Status") {
                    statusRow
                }
                LabeledContent("Recording and files") {
                    consentRow(model.automationConsent, named: "Consent")
                }
                LabeledContent {
                    consentRow(model.automationConsent.outside, named: "OutsideConsent")
                } label: {
                    Text("New places online")
                    Text("When a program opens an unfamiliar link or changes where transcripts go.")
                }
                LabeledContent("Deleting for good") {
                    consentRow(model.automationConsent.deletions, named: "DeletionConsent")
                }
                LabeledContent {
                    consentRow(model.automationConsent.links, named: "LinkConsent")
                } label: {
                    Text("Links that start recording")
                    Text("When a web page or a script opens a parola:// link.")
                }
            }
            SettingHelper(text: "While the bridge is on, any program you run on this Mac can use it, so Parola asks before one records, opens or saves a file, reaches a new place online or deletes something for good. Nothing outside this Mac can use it.")

            let hider = PersonalDataHider(model)
            if hider.isOn || hider.hidesOnline {
                SettingHelper(text: "Personal data isn't hidden from connected programs or in the parola command: they read your transcripts as they are, and most pass what they read to an online service.")
            }

            Section {
                SettingRow("Terminal command", descriptionVerbatim: commandDescription) {
                    commandButton
                }
                .task { refreshWrapper() }
            } header: {
                Text("Command line")
            } footer: {
                if let wrapperFailure {
                    Text(verbatim: wrapperFailure)
                        .foregroundStyle(.secondary)
                }
            }

            ResetPaneButton(scope: .automation)
        }
    }

    /// The tool's place and the block for the program's own settings file, for a program Connect can't change.
    @ViewBuilder
    private func byHand(path: String) -> some View {
        let snippet = program.text(command: path)
        LabeledContent {
            HStack(spacing: 8) {
                Button("Reveal in Finder") { reveal(path: path) }
                    .axLeaf("Automation.Button.RevealMcpBinary")
                Button(copied == .path ? "Copied" : "Copy Path") { copy(path, as: .path) }
                    .axLeaf("Automation.Button.CopyMcpPath")
            }
        } label: {
            Text(verbatim: path)
                .font(DS.Font.mono)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        LabeledContent {
            Button(copied == .snippet ? "Copied" : "Copy Snippet") { copy(snippet, as: .snippet) }
                .axLeaf("Automation.Button.CopySnippet")
        } label: {
            Text(verbatim: program.note)
        }
        Text(verbatim: snippet)
            .font(DS.Font.mono)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var commandDescription: String {
        guard let wrapper = Self.wrapper else { return String(localized: "This build doesn't include the parola tool.") }
        let folder = CommandLineWrapper.displayPath(wrapper.folder)
        let script = CommandLineWrapper.displayPath(wrapper.script)
        switch wrapperState {
        case .absent:
            return String(localized: "Puts a parola command in \(folder) that runs the tool inside this app, so it updates with the app.")
        case .runsOtherCopy:
            return String(localized: "\(script) runs another copy of Parola. Install points it at this one.")
        case .foreign:
            return String(localized: "\(script) wasn't put there by Parola, so it is left alone.")
        case .installed:
            let installed = String(localized: "Installed at \(script).")
            return switch loginPath {
            case .unchecked: installed
            case .on: installed + " " + String(localized: "\(folder) is on your PATH, so Terminal finds parola.")
            case .off: installed + " " + String(localized: "\(folder) isn't on your PATH yet. Add it in your shell's startup file to type parola by name.")
            case .unknown: installed + " " + String(localized: "Parola couldn't read your shell's PATH.")
            }
        }
    }

    @ViewBuilder
    private var commandButton: some View {
        if wrapperState == .installed {
            Button("Remove") { changeWrapper { try $0.remove() } }
                .axLeaf("Automation.Button.RemoveCommand")
        } else {
            Button("Install") { changeWrapper { try $0.install() } }
                .disabled(Self.wrapper == nil || wrapperState == .foreign)
                .axLeaf("Automation.Button.InstallCommand")
        }
    }

    private func changeWrapper(_ change: (CommandLineWrapper) throws -> Void) {
        guard let wrapper = Self.wrapper else { return }
        do {
            try change(wrapper)
            wrapperFailure = nil
        } catch {
            wrapperFailure = String(localized: "Parola couldn't change the command. \(FailureText.message(for: error))")
        }
        refreshWrapper()
    }

    private func refreshWrapper() {
        guard let wrapper = Self.wrapper else { return }
        wrapperState = wrapper.state()
        loginPath = .unchecked
        guard wrapperState == .installed else { return }
        Task {
            let path = await LoginShellPath.read()
            loginPath = path.map { CommandLineWrapper.isOnPath(wrapper.folder, path: $0) ? .on : .off } ?? .unknown
        }
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.automationBridgeRunning ? DS.Palette.success : Color.secondary.opacity(0.5))
                .frame(width: 10, height: 10)
            if model.automationBridgeRunning, let port = model.automationBridgePort {
                Text("On, at 127.0.0.1:\(String(port))")
                    .font(DS.Font.secondary)
            } else if model.automationBridgeRunning {
                Text("Starting…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            } else {
                Text("Off")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
    }

    private func consentRow(_ consent: AutomationConsent, named name: String) -> some View {
        HStack(spacing: 10) {
            if !consent.isEnforced {
                consentText("Not asked in test mode")
                    .foregroundStyle(DS.Color.secondaryText)
            } else {
                switch consent.state {
                case .askFirst:
                    consentText("Parola asks first")
                case .allowed:
                    consentText("Allowed until Parola quits")
                    Button("Revoke") { consent.reset() }
                        .axLeaf("Automation.Button.Revoke\(name)")
                case .denied:
                    consentText("Not allowed until Parola quits")
                    Button("Ask Again") { consent.reset() }
                        .axLeaf("Automation.Button.Ask\(name)Again")
                }
            }
        }
    }

    private func consentText(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(DS.Font.secondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func copy(_ text: String, as target: Copied) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = target
        confirmationTask?.cancel()
        confirmationTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            copied = nil
        }
    }
}
