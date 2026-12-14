import Foundation
import Testing
@testable import Parola

@MainActor
private final class Hold {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private struct Offline: Error {}

@Suite("Introduction download card")
@MainActor
struct OnboardingDownloadTests {
    private let tiny = "openai_whisper-tiny"
    private let small = "openai_whisper-small"

    @Test("a download shows its progress, then ready")
    func progressThenReady() async throws {
        let hold = Hold()
        let download = FirstRunDownload(fetch: { _, progress in
            progress(0.42)
            await hold.wait()
        }, isInstalled: { _ in false })
        let running = Task { await download.run(tiny) }
        try await pollUntil { download.phase == .downloading(0.42) }
        #expect(download.card(for: tiny) == .downloading(0.42))
        hold.release()
        await running.value
        #expect(download.card(for: tiny) == .ready)
    }

    @Test("a second run or a decline for the model already downloading leaves its card to the first")
    func repeatKeepsTheRunningDownload() async throws {
        let hold = Hold()
        var fetches = 0
        let download = FirstRunDownload(fetch: { _, progress in
            fetches += 1
            progress(0.3)
            await hold.wait()
        }, isInstalled: { _ in false })
        let first = Task { await download.run(tiny) }
        try await pollUntil { download.phase == .downloading(0.3) }
        await download.run(tiny)
        download.decline(tiny)
        #expect(fetches == 1)
        #expect(download.card(for: tiny) == .downloading(0.3))
        hold.release()
        await first.value
        #expect(download.card(for: tiny) == .ready)
    }

    @Test("starting or declining another model cancels the download still running", arguments: [false, true])
    func anotherModelCancelsTheFirst(declined: Bool) async throws {
        var cancelled: [String] = []
        let download = FirstRunDownload(fetch: { id, progress in
            progress(0.1)
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelled.append(id)
                throw error
            }
        }, isInstalled: { $0 == "openai_whisper-small" })
        let first = Task { await download.run(tiny) }
        try await pollUntil { download.phase == .downloading(0.1) }
        if declined { download.decline(small) } else { await download.run(small) }
        await first.value
        #expect(cancelled == [tiny])
        #expect(download.modelID == small)
    }

    @Test("progress that lands after the download ended leaves it ready", .timeLimit(.minutes(1)))
    func lateProgressKeepsReady() async {
        let landed = Hold()
        let download = FirstRunDownload(fetch: { _, progress in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                progress(0.9)
                landed.release()
            }
        }, isInstalled: { _ in false })
        await download.run(tiny)
        await landed.wait()
        await Task.yield()
        #expect(download.phase == .finished)
    }

    @Test("a failed download says why")
    func failureSaysWhy() async {
        let download = FirstRunDownload(fetch: { _, _ in throw Offline() }, isInstalled: { _ in false })
        await download.run(tiny)
        let card = download.card(for: tiny)
        guard case .failed(let message) = card else {
            Issue.record("expected a failure, got \(String(describing: card))")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test("an installed model with no download here gets no card")
    func installedGetsNoCard() async {
        var fetched: [String] = []
        let download = FirstRunDownload(fetch: { id, _ in fetched.append(id) }, isInstalled: { _ in true })
        #expect(download.card(for: tiny) == nil)
        await download.run(tiny)
        #expect(fetched.isEmpty)
        #expect(download.card(for: tiny) == nil)
    }

    @Test("a model not downloaded, skipped or declined, says when it will be", arguments: [false, true])
    func notDownloadedSaysWhen(declined: Bool) {
        let download = FirstRunDownload(fetch: { _, _ in }, isInstalled: { _ in false })
        if declined { download.decline(tiny) }
        #expect(download.card(for: tiny) == .later)
    }

    @Test("a download of another model doesn't speak for the selected one")
    func otherModelIsIgnored() async {
        let download = FirstRunDownload(fetch: { _, _ in }, isInstalled: { $0 == "openai_whisper-tiny" })
        await download.run(small)
        #expect(download.card(for: small) == .ready)
        #expect(download.card(for: tiny) == nil)
    }

    @Test(
        "the card's state follows the download",
        arguments: [
            (FirstRunDownload.Phase.idle, false, DownloadCardState?.some(.later)),
            (.idle, true, nil),
            (.downloading(0.5), false, .downloading(0.5)),
            (.finished, true, .ready),
            (.failed("Offline."), false, .failed("Offline.")),
            (.declined, false, .later),
            (.declined, true, nil),
        ]
    )
    func cardState(phase: FirstRunDownload.Phase, installed: Bool, expected: DownloadCardState?) {
        #expect(DownloadCardState.make(selected: tiny, modelID: tiny, phase: phase, isInstalled: installed) == expected)
    }
}
