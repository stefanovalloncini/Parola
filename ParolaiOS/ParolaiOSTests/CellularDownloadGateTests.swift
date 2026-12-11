import Foundation
import Testing
@testable import Parola

private final class FakePath: DownloadPathMonitoring {
    let isExpensiveOrConstrained: Bool
    init(expensive: Bool) { isExpensiveOrConstrained = expensive }
}

@MainActor
private final class ModelStepRecorder {
    var advanced = false
    var declined = false
    var downloads: [String] = []
}

@Suite("Cellular download gate")
@MainActor
struct CellularDownloadGateTests {
    private let model = "openai_whisper-small"

    @Test("Wi-Fi downloads without asking")
    func unmeteredPathSkipsThePrompt() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: false), isInstalled: { _ in false })
        #expect(await gate.allowsDownload(of: model))
        #expect(gate.pending == nil)
    }

    @Test("an installed model never asks")
    func installedModelSkipsThePrompt() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in true })
        #expect(await gate.allowsDownload(of: model))
        #expect(gate.pending == nil)
    }

    @Test("an expensive path waits for the answer")
    func expensivePathAsks() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in false })
        let declined = Task { await gate.allowsDownload(of: model) }
        while gate.pending == nil { await Task.yield() }
        #expect(gate.pending?.modelName == model)
        gate.answer(false)
        #expect(await declined.value == false)
        #expect(gate.pending == nil)

        let accepted = Task { await gate.allowsDownload(of: model) }
        while gate.pending == nil { await Task.yield() }
        gate.answer(true)
        #expect(await accepted.value)
    }

    @Test("a cancelled wait answers no and clears the prompt")
    func cancelledWaitClearsThePrompt() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in false })
        let waiting = Task { await gate.allowsDownload(of: model) }
        while gate.pending == nil { await Task.yield() }
        waiting.cancel()
        #expect(await waiting.value == false)
        #expect(gate.pending == nil)
    }

    @Test("after Download, the same model doesn't ask again, and another model still does")
    func agreedModelDoesNotAskTwice() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in false })
        let first = Task { await gate.allowsDownload(of: model) }
        while gate.pending == nil { await Task.yield() }
        gate.answer(true)
        #expect(await first.value)
        #expect(await gate.allowsDownload(of: model))
        #expect(gate.pending == nil)
        let other = Task { await gate.allowsDownload(of: "openai_whisper-base") }
        while gate.pending == nil { await Task.yield() }
        #expect(gate.pending?.modelName == "openai_whisper-base")
        gate.answer(false)
        #expect(await other.value == false)
    }

    @Test("on a limited connection the model page asks before it moves on, then downloads")
    func modelStepAsksBeforeAdvancing() async throws {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in false })
        let recorder = ModelStepRecorder()
        let confirming = Task {
            await FirstModelDownload.confirm(
                model, gate: gate,
                advance: { recorder.advanced = true },
                download: { recorder.downloads.append($0) }
            )
        }
        while gate.pending == nil { await Task.yield() }
        #expect(recorder.advanced == false)
        gate.answer(true)
        await confirming.value
        #expect(recorder.advanced)
        try await pollUntil { recorder.downloads == [model] }
    }

    @Test("Not Now on the model page moves on without a download, and says so")
    func modelStepDeclinedAdvancesWithoutDownload() async {
        let gate = CellularDownloadGate(path: FakePath(expensive: true), isInstalled: { _ in false })
        let recorder = ModelStepRecorder()
        let confirming = Task {
            await FirstModelDownload.confirm(
                model, gate: gate,
                advance: { recorder.advanced = true },
                decline: { recorder.declined = true },
                download: { recorder.downloads.append($0) }
            )
        }
        while gate.pending == nil { await Task.yield() }
        #expect(recorder.advanced == false)
        gate.answer(false)
        await confirming.value
        #expect(recorder.advanced)
        #expect(recorder.declined)
        await Task.yield()
        #expect(recorder.downloads.isEmpty)
    }

    @Test("on Wi-Fi the model page moves on and downloads without asking")
    func modelStepOnWiFiNeverAsks() async throws {
        let gate = CellularDownloadGate(path: FakePath(expensive: false), isInstalled: { _ in false })
        let recorder = ModelStepRecorder()
        await FirstModelDownload.confirm(
            model, gate: gate,
            advance: { recorder.advanced = true },
            download: { recorder.downloads.append($0) }
        )
        #expect(gate.pending == nil)
        #expect(recorder.advanced)
        try await pollUntil { recorder.downloads == [model] }
    }
}
