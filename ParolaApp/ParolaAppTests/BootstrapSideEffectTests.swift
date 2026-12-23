import Foundation
import ServiceManagement
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@Suite("Bootstrap side-effect sets + launch flag parsing")
struct BootstrapSideEffectTests {

    @Test(".all contains all 30 cases")
    func allHasThirtyCases() {
        #expect(BootstrapSideEffect.all.count == 30)
        let expected: Set<BootstrapSideEffect> = [
            .sparkle, .launchAtLogin, .menuBarExtra, .dockIconRegistration, .appIntentsDonation,
            .meetingDetector, .watchedFolders, .dictationHotkey, .micHotkey, .captionsHotkey, .scratchpadHotkey, .takeHotkeys,
            .notifications, .systemSleep,
            .libraryPurgeOnLaunch, .dictationHistorySweep, .refreshYtDlp, .liveCaptionsTranslateRestore,
            .automationBridge, .modelsPathSync, .diagnosticsLog, .staleWindowKeyPrune,
            .capturePermissionChecks, .readAloudSystem, .spotlight, .callYield, .microphonePreview, .desktopWidgets,
            .engineHelper, .reminders,
        ]
        #expect(BootstrapSideEffect.all == expected)
    }

    @Test("only a normal launch of the app runs engines in the helper; a sandbox, the test host, the CLI and MCP run them in-process")
    func onlyANormalLaunchStartsTheHelper() throws {
        let suite = temporarySuiteName("parola-helper-choice-")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let normal = AppBootstrap(mode: .normal, defaultsOverride: defaults, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())
        let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        let testModeWithEverything = AppBootstrap(mode: .test, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())

        #expect(EngineHelperLink.usesHelper(normal, environment: [:]))
        #expect(!EngineHelperLink.usesHelper(normal))
        for bootstrap in [sandbox, host, testModeWithEverything] {
            #expect(!EngineHelperLink.usesHelper(bootstrap, environment: [:]))
        }
        defaults.set(true, forKey: EngineHelperLink.inAppDefaultsKey)
        #expect(!EngineHelperLink.usesHelper(normal, environment: [:]))
        #expect(EngineRegistry.shared.host == nil)
        #expect(EngineRegistry().host == nil)
    }

    @Test(".testing is exactly {.automationBridge}")
    func testingIsBridgeOnly() {
        #expect(BootstrapSideEffect.testing == [.automationBridge])
    }

    @Test("test mode never opts into the real Read Aloud output")
    func testingExcludesReadAloudSystem() {
        #expect(!BootstrapSideEffect.testing.contains(.readAloudSystem))
        #expect(BootstrapSideEffect.all.contains(.readAloudSystem))
    }

    /// A sandbox instance writing diagnostics would put a second process into the shared cache
    /// directory the real app owns.
    @Test("test mode installs no diagnostics sink")
    func testingExcludesDiagnosticsLog() {
        #expect(!BootstrapSideEffect.testing.contains(.diagnosticsLog))
    }

    @Test("only a launch that owns the dictation hotkey answers the system-wide dictation signal")
    func dictationSignalNeedsTheHotkeySideEffect() {
        #expect(AppDelegate.hearsDictationSignal(BootstrapSideEffect.all))
        #expect(!AppDelegate.hearsDictationSignal(BootstrapSideEffect.testing))
        #expect(!AppDelegate.hearsDictationSignal([]))
    }

    @Test(".testing is a subset of .all")
    func testingIsSubsetOfAll() {
        #expect(BootstrapSideEffect.testing.isSubset(of: BootstrapSideEffect.all))
    }

    @Test("AppBootstrap.test returns nil without --test-mode outside a test host")
    func testReturnsNilWithoutFlag() {
        let bootstrap = AppBootstrap.test(from: ["Parola", "--library=/tmp/x"], environment: [:])
        #expect(bootstrap == nil)
    }

    @Test("the unit-test host boots in test mode on its own suite, library, models and key store, with no side effects")
    func testHostGetsItsOwnSandbox() throws {
        let environment = ["XCTestConfigurationFilePath": ""]
        let bootstrap = try #require(AppBootstrap.test(from: ["Parola"], environment: environment))
        let sandbox = TestHostSandbox.current
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path

        #expect(bootstrap.mode == .test)
        #expect(bootstrap.sideEffects.isEmpty)
        #expect(bootstrap.defaultsSuite == sandbox.defaultsSuite)
        #expect(sandbox.defaultsSuite.hasPrefix(TestHostSandbox.namePrefix))
        #expect(bootstrap.library == sandbox.library)
        #expect(bootstrap.models == sandbox.models)
        #expect(sandbox.library.standardizedFileURL.path.hasPrefix(temporary))
        #expect(sandbox.models.standardizedFileURL.path.hasPrefix(temporary))
        #expect(bootstrap.apiKeyStore is InMemoryAPIKeyStore)
    }

    @Test("only a normal launch prunes the stale window frames")
    func onlyANormalLaunchPrunes() throws {
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        #expect(AppDelegate.prunesStaleWindowKeys(BootstrapSideEffect.all))
        #expect(!AppDelegate.prunesStaleWindowKeys(BootstrapSideEffect.testing))
        #expect(!AppDelegate.prunesStaleWindowKeys([]))
        #expect(!AppDelegate.prunesStaleWindowKeys(host.sideEffects))
    }

    @Test("AppBootstrap.test parses every test-mode flag correctly")
    func testParsesAllFlags() throws {
        let args = [
            "Parola",
            "--test-mode",
            "--library=/tmp/foo",
            "--models=/tmp/bar",
            "--defaults-suite=t",
            "--enabled-features=batch",
        ]
        let bootstrap = try #require(AppBootstrap.test(from: args))

        if case .test = bootstrap.mode {} else {
            Issue.record("expected bootstrap.mode == .test, got \(bootstrap.mode)")
        }
        #expect(bootstrap.library?.path == "/tmp/foo")
        #expect(bootstrap.models?.path == "/tmp/bar")
        #expect(bootstrap.defaultsSuite == "t")
        #expect(bootstrap.enabledFeaturesOverride == [.batch])
        #expect(bootstrap.sideEffects == BootstrapSideEffect.testing)
    }

    /// Every flag the parser accepts must reach something; unread ones read as working and don't.
    @Test("--models is the only path flag beyond --library, and it lands on the model store")
    func modelsFlagIsWired() throws {
        let bootstrap = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--models=/tmp/bar"]))
        #expect(bootstrap.models?.path == "/tmp/bar")
        #expect(ModelStore(modelsDirectory: bootstrap.models).directory.path == "/tmp/bar")
    }

    @Test("--watch-calls adds the call watcher to a sandbox, and nothing else")
    func watchCallsFlag() throws {
        let watching = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--watch-calls"]))
        #expect(watching.sideEffects == BootstrapSideEffect.testing.union([.callYield]))
        let plain = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        #expect(plain.sideEffects == BootstrapSideEffect.testing)
    }

    @Test("--watch-meetings adds the meeting detector to a sandbox, and nothing else, so no notification is asked for")
    func watchMeetingsFlag() throws {
        let watching = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--watch-meetings"]))
        #expect(watching.sideEffects == BootstrapSideEffect.testing.union([.meetingDetector]))
        #expect(!AppDelegate.postsMeetingNotifications(watching.sideEffects))
        let both = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--watch-calls", "--watch-meetings"]))
        #expect(both.sideEffects == BootstrapSideEffect.testing.union([.callYield, .meetingDetector]))
    }

    @Test("--show-introduction is a bare flag the sandbox can pass")
    func showIntroductionFlag() throws {
        let asked = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--show-introduction"]))
        #expect(asked.showsIntroduction)

        let silent = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        #expect(silent.showsIntroduction == false)
        #expect(AppBootstrap.normal.showsIntroduction == false)
    }

    @Test("only a normal launch that owns the side effect mirrors the library to Spotlight")
    func spotlightMirrorFollowsTheBootstrap() throws {
        let normal = AppBootstrap(mode: .normal, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())
        let skipped = AppBootstrap(mode: .normal, sideEffects: [], filePicker: TestFilePicker())
        let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        let testModeWithEverything = AppBootstrap(mode: .test, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())

        #expect(AppModel.mirrorsToSpotlight(normal))
        for bootstrap in [skipped, sandbox, host, testModeWithEverything] {
            #expect(!AppModel.mirrorsToSpotlight(bootstrap))
        }
        #expect(!BootstrapSideEffect.testing.contains(.spotlight))
    }

    @MainActor
    @Test("a test-mode model and a skipBootstrap model build their library without a Spotlight mirror")
    func testModelsHaveNoSpotlightMirror() {
        let testMode = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("spotlight-test-mode"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker()
        ))
        let skipped = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("spotlight-skipped"))

        #expect(!testMode.library.hasExtraIndexer)
        #expect(!skipped.library.hasExtraIndexer)
    }

    @Test("AppBootstrap.test ignores unknown flags")
    func testIgnoresUnknownFlags() throws {
        let args = [
            "Parola",
            "--test-mode",
            "--library=/tmp/foo",
            "--mystery-flag=whatever",
            "--another-unknown=42",
        ]
        let bootstrap = try #require(AppBootstrap.test(from: args))

        #expect(bootstrap.library?.path == "/tmp/foo")
        #expect(bootstrap.models == nil)
        #expect(bootstrap.defaultsSuite == nil)
    }

    @MainActor
    @Test("a launch without the login side effect, a sandbox among them, keeps Open at login in memory")
    func testModeLoginItemStaysInMemory() {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("login-item"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker()
        ))
        let before = SMAppService.mainApp.status

        #expect(!BootstrapSideEffect.testing.contains(.launchAtLogin))

        #expect(model.launchAtLogin.set(true) == (true, nil))
        #expect(model.launchAtLogin.isEnabled)
        #expect(SMAppService.mainApp.status == before)
        #expect(model.launchAtLogin.set(false) == (false, nil))
    }

    @MainActor
    @Test("a refused login item turns the switch back and says why")
    func refusedLoginItemRevertsTheSwitch() {
        struct Refused: LocalizedError { var errorDescription: String? { "Not allowed" } }
        let service = LaunchAtLogin(status: { false }, write: { _ in throw Refused() })

        let answer = service.set(true)
        #expect(!answer.isOn)
        #expect(answer.error?.contains("Login Items") == true)
    }
}
