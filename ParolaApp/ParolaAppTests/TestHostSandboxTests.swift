import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
@Suite("The unit-test host runs in a sandbox")
struct TestHostSandboxTests {

    @Test("the host's defaults, library, models and keys are its own, never the user's")
    func hostIsSandboxed() throws {
        let host = try #require(AppDelegate.launchModel)
        let settingsStore = try #require(ManagedConfiguration.userSettingsStore)

        #expect(host.mode == .test)
        #expect(host.activeSideEffects.isEmpty)
        #expect(!AppDelegate.prunesStaleWindowKeys(host.activeSideEffects))
        #expect(host.defaults !== UserDefaults.standard)
        #expect(DefaultsStore.current !== UserDefaults.standard)
        #expect(settingsStore !== UserDefaults.standard)
        let library = host.library.libraryURL.standardizedFileURL.path
        #expect(library != LibraryStore.defaultLibraryURL.standardizedFileURL.path)
        #expect(library == TestHostSandbox.current.library.standardizedFileURL.path)
        let models = ModelStore.shared.directory.standardizedFileURL.path
        #expect(models != ModelStore.defaultDirectory.standardizedFileURL.path)
        #expect(models == TestHostSandbox.current.models.standardizedFileURL.path)
        #expect(host.apiKeyStore is InMemoryAPIKeyStore)
    }

    @Test("the host never downloads a model: one that isn't installed fails at once and says why",
          arguments: ["openai_whisper-tiny", "nvidia_parakeet-tdt-0.6b-v3"])
    func downloadsAreRefused(model: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "parola-refused-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ModelStore(modelsDirectory: folder)

        let error = await #expect(throws: ParolaError.self) { _ = try await store.download(variant: model) }

        #expect("\(try #require(error))".contains("tests never download"))
        #expect(!store.isInstalled(model))
    }

    @Test("a setting the host writes lands in its own suite, never in the app's own defaults domain")
    func hostSettingsStayOutOfTheAppDomain() throws {
        let hostSuite = try #require(ManagedConfiguration.userSettingsStore)
        let key = "parola-test-host-probe-\(UUID().uuidString)"
        hostSuite.set(true, forKey: key)
        defer { hostSuite.removeObject(forKey: key) }

        let stored = hostSuite.persistentDomain(forName: TestHostSandbox.current.defaultsSuite)?[key]
        let leaked = UserDefaults.standard.object(forKey: key)
        #expect(stored != nil)
        #expect(leaked == nil)
        #expect(DefaultsStore.current !== UserDefaults.standard)
    }

    @Test("the host's floating windows leave no saved frame in the app's own defaults domain")
    func windowsKeepNoFrameInTheAppDomain() {
        let defaults = UserDefaults.standard
        for name in ["LiveCaptions", "Scratchpad"] {
            let key = "NSWindow Frame \(name)"
            let before = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
            defer { if let before { defaults.set(before, forKey: key) } else { defaults.removeObject(forKey: key) } }

            let panel: FloatingPanel
            if name == "LiveCaptions" {
                panel = LiveCaptionsController().makePanel()
            } else {
                panel = FloatingPanel(kind: .utility, contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), autosaveName: name)
            }
            panel.setFrame(NSRect(x: 40, y: 40, width: 333, height: 222), display: false)

            #expect(panel.frameAutosaveName.isEmpty, "\(name)")
            #expect(defaults.object(forKey: key) == nil, "\(name)")
            panel.orderOut(nil)
        }
    }

    @Test("a --test-mode sandbox and a test host remember no window frames; a normal launch does")
    func framesAreRememberedOnlyInANormalLaunch() {
        #expect(WindowFrameMemory.isOff(environment: ["XCTestConfigurationFilePath": ""], arguments: ["Parola"]))
        #expect(WindowFrameMemory.isOff(environment: [:], arguments: ["Parola", "--test-mode"]))
        #expect(!WindowFrameMemory.isOff(environment: [:], arguments: ["Parola"]))
    }

    @Test("a finished host's suite and folder are swept, a running host's and anything else stay")
    func sweepsOnlyFinishedHosts() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "parola-test-host-sweep-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let preferences = root.appending(path: "Preferences", directoryHint: .isDirectory)
        let temporary = root.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)

        let finished = TestHostSandbox.namePrefix + "999999"
        let running = TestHostSandbox.namePrefix + String(getpid())
        let finishedIsRunning = TestHostSandbox.isRunning(999_999)
        #expect(!finishedIsRunning)
        for name in [finished, running, "parola-test-D1A3", "app.parola.ParolaApp"] {
            try Data().write(to: preferences.appending(path: "\(name).plist"))
            try FileManager.default.createDirectory(
                at: temporary.appending(path: name, directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }

        TestHostSandbox.sweepLeftovers(preferences: preferences, temporary: temporary)

        let preferencesLeft = Set(try FileManager.default.contentsOfDirectory(atPath: preferences.path))
        let temporaryLeft = Set(try FileManager.default.contentsOfDirectory(atPath: temporary.path))
        #expect(preferencesLeft == ["\(running).plist", "parola-test-D1A3.plist", "app.parola.ParolaApp.plist"])
        #expect(temporaryLeft == [running, "parola-test-D1A3", "app.parola.ParolaApp"])
    }
}
