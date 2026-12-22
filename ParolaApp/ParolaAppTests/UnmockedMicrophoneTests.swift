import Foundation
import Testing
@testable import Parola
import ParolaCore

extension TranscriberMockSuites {
    @MainActor
    @Suite("The test host never opens the real microphone", .serialized)
    struct UnmockedMicrophoneTests {
        @Test("a take with no mock microphone fails at once and names what is missing")
        func takeWithoutMockFails() async throws {
            try await withMocksCleared([.audioSource, .streaming]) {
                await MockAudioSourceRegistry.shared.clear()
                let model = makeRecordingModel("unmocked-microphone")
                model.settings.useStreaming = false

                model.startRecording(source: .microphone)

                let failed = await waitUntil(timeoutMs: 5_000) {
                    if case .failed = model.recording?.state { return true }
                    return false
                }
                #expect(failed)
                guard case .failed(let message) = model.recording?.state else { return }
                #expect(message.contains("no mock microphone"), "\(message)")
            }
        }

        @Test("with no mock system audio, one app and the whole Mac each fail at once, by tap or by screen capture")
        func systemAudioIsRefused() async throws {
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.clear()
                let sources: [any LiveAudioSource] = [await LiveAudioSourceFactory.makeSystem(), ProcessTapAudioSource(processObjects: [1])]
                for source in sources {
                    var failure = ""
                    do { try await source.start() } catch { failure = "\(error)" }
                    await source.cancel()
                    #expect(failure.contains("no mock system audio"), "\(type(of: source)): \(failure)")
                }
            }
        }

        @Test("a whole-Mac take asks System Audio Recording only with the tap switched on; off, it goes straight to screen capture")
        func wholeMacTakeFollowsTheSwitch() async throws {
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.clear()
                for on in [false, true] {
                    let model = makeRecordingModel("whole-mac-switch")
                    model.settings.useStreaming = false
                    if on { model.defaults.set(true, forKey: WholeMacTap.enabledKey) }
                    var asked = 0
                    model.takeTapConsentOverride = {
                        asked += 1
                        return false
                    }

                    model.startRecording(source: .systemAudio)

                    await waitUntil {
                        if case .failed = model.recording?.state { return true }
                        return false
                    }
                    #expect(asked == (on ? 1 : 0), "\(on)")
                    if on { #expect(model.recording?.missingPermission == .systemAudioRecording) }
                }
            }
        }

        @Test("with a fixture installed the microphone is the fixture, not the refusal")
        func fixtureWins() async throws {
            let fixture = try makeTakeWAV("unmocked-fixture", seconds: 1)
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)

                let source = await LiveAudioSourceFactory.makeMicrophone()

                #expect(source is FixtureAudioSource)
            }
        }
    }
}

@Suite("Trash in a test host and a sandbox")
struct SandboxTrashTests {
    @Test("a move to the Trash in the test host lands in the host's own folder, not the real Trash")
    func hostTrashIsItsOwn() throws {
        let item = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trash-probe-\(UUID().uuidString).txt")
        try Data("probe".utf8).write(to: item)

        let landed = try #require(try Trash.move(item))
        defer { try? FileManager.default.removeItem(at: landed) }

        #expect(landed.path.contains(TestHostSandbox.namePrefix))
        #expect(!landed.path.contains("/.Trash/"))
    }

    @Test("a --test-mode launch keeps its Trash under --cache-dir, and a normal launch has none")
    func cacheDirHoldsTheTrash() throws {
        let bootstrap = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--cache-dir=/tmp/parola-cache"], environment: [:]))

        #expect(bootstrap.trashFolder?.path == "/tmp/parola-cache/Trash")
        #expect(AppBootstrap.normal.trashFolder == nil)
    }
}
