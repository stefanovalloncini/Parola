import AppKit
import Testing
@testable import Parola

@MainActor
private final class MainQueueMark {
    var reached = false
    var waiting = true
}

/// Stands in for terminate:'s wait for the quit's answer: a loop nested in the mode AppKit waits in, which a main-queue block ends.
@MainActor
private final class NestedWaitProbe {
    private(set) var drainedTheMainQueue: Bool?

    /// The limit only ends a loop that never drains the main queue; one that does returns as soon as the block runs.
    func wait(failingAfter limit: TimeInterval = 5) {
        let mark = MainQueueMark()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                mark.reached = true
                if mark.waiting { CFRunLoopStop(CFRunLoopGetMain()) }
            }
        }
        _ = CFRunLoopRunInMode(AppQuitTests.modalPanel, limit, false)
        mark.waiting = false
        drainedTheMainQueue = mark.reached
    }
}

@MainActor
private final class TurnProbe {
    var insideTask: Bool?
}

@MainActor
private final class FireCount {
    var count = 0
}

@MainActor
@Suite("App quit")
struct AppQuitTests {
    static let modalPanel = CFRunLoopMode(rawValue: RunLoop.Mode.modalPanel.rawValue as CFString)

    @Test("a quit the app asks for reaches terminate on a later run-loop turn, where a loop nested in it still drains the main queue")
    func requestedQuitRunsOutsideTheMainQueue() async {
        let probe = NestedWaitProbe()

        AppQuit.request { probe.wait() }

        #expect(probe.drainedTheMainQueue == nil, "asked for from a main-actor job, the terminate waits for the run loop")
        let ran = await waitUntil { probe.drainedTheMainQueue != nil }
        #expect(ran)
        #expect(probe.drainedTheMainQueue == true)
    }

    @Test("work put on a later run-loop turn runs outside any Swift task, so a modal it starts isn't nested in one")
    func runLoopTurnRunsOutsideATask() async {
        let probe = TurnProbe()

        MainRunLoopTurn.perform { probe.insideTask = withUnsafeCurrentTask { $0 != nil } }

        #expect(probe.insideTask == nil, "asked for from a main-actor job, the work waits for the run loop")
        let ran = await waitUntil { probe.insideTask != nil }
        #expect(ran)
        #expect(probe.insideTask == false)
    }

    @Test("a quit's backstop is a main run-loop timer in the modal-panel mode AppKit waits in, set for its delay, and fires once")
    func backstopIsAModalPanelTimer() {
        let fired = FireCount()
        let armed = Date()

        let timer = QuitBackstop.timer(after: .seconds(3)) { fired.count += 1 }
        defer { timer.invalidate() }

        #expect(CFRunLoopContainsTimer(CFRunLoopGetMain(), unsafeBitCast(timer, to: CFRunLoopTimer.self), Self.modalPanel))
        #expect(timer.fireDate.timeIntervalSince(armed) >= 3)
        #expect(timer.fireDate.timeIntervalSinceNow <= 3)
        #expect(fired.count == 0)
        timer.fire()
        #expect(fired.count == 1)
        #expect(!timer.isValid, "it never fires a second time")
    }

    @Test("no source but the quit helper calls terminate on the app")
    func onlyTheHelperTerminates() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let roots = [project.appendingPathComponent("ParolaApp"), project.deletingLastPathComponent().appendingPathComponent("Shared")]
        let markers = ["NSApp.terminate(", "NSApp?.terminate(", "NSApplication.shared.terminate("]

        var scanned = 0
        var offenders: [String] = []
        for root in roots {
            let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" && url.lastPathComponent != "AppQuit.swift" {
                scanned += 1
                let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
                for (index, line) in lines.enumerated() {
                    let code = line.range(of: "//").map { line[..<$0.lowerBound] } ?? line[...]
                    if markers.contains(where: { code.contains($0) }) { offenders.append("\(url.lastPathComponent):\(index + 1)") }
                }
            }
        }

        #expect(scanned > 0, "no sources found under \(roots.map(\.path))")
        #expect(offenders.isEmpty, "quit through AppQuit.request(): \(offenders.joined(separator: ", "))")
    }
}
