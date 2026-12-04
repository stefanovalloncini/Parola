import Foundation
import Testing
@testable import Parola

private final class FakePath: DownloadPathMonitoring {
    let isExpensiveOrConstrained: Bool
    init(expensive: Bool) { isExpensiveOrConstrained = expensive }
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
}
