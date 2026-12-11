import AppKit
import Foundation
import QuartzCore
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

/// Times scroll steps through a hosted transcript, off screen and without input; set PAROLA_SCROLL_BENCH to run it.
@MainActor
@Suite("Transcript scroll bench", .serialized, .enabled(if: ScrollBench.isOn))
struct TranscriptScrollBenchTests {
    @Test("scroll steps through Segments, Paragraphs and playback")
    func scrollSteps() async throws {
        let out = ScrollBench.output()
        for run in ScrollBench.runs {
            let model = ScrollBench.makeModel()
            let transcript = ScrollBench.transcript(segments: run.segments)
            _ = try await ScrollBench.open(transcript, in: model)
            if run.playing {
                model.settings.karaokeHighlight = true
                model.installPlayer(for: URL(fileURLWithPath: "/tmp/TranscriptScrollBench.m4a"))
            }
            let view: AnyView = run.paragraphs
                ? AnyView(ContinuousTranscriptView(host: .main(model)).environment(model))
                : AnyView(SegmentsScroll(host: .main(model)).environment(model))
            let hosted = HostedWindow(view, width: ScrollBench.paneWidth, height: ScrollBench.paneHeight)
            defer { hosted.close() }
            let drawn = await waitUntil {
                !ScrollBench.textViews(in: hosted.host).filter { $0.window != nil }.isEmpty
            }
            try #require(drawn)
            await settle(for: .milliseconds(400))
            let scroll = try #require(ScrollBench.transcriptScroll(in: hosted.host), "\(ScrollBench.classes(in: hosted.host))")
            let bench = ScrollBench.Stepper(hosted: hosted, scroll: scroll, model: model, label: run.name)
            defer { bench.meter.stop() }
            await bench.settleAt(fraction: run.segments > 100 ? 0.3 : 0)
            out.mark("\(run.name) document \(scroll.documentView?.frame.height ?? 0) clip \(scroll.contentView.bounds) flipped \(scroll.documentView?.isFlipped ?? false) \(type(of: scroll))")
            for scenario in run.scenarios { await bench.run(scenario) }
            out.write(bench.rows)
            print(ScrollBench.summary(bench.rows))
        }
        if let seconds = ScrollBench.soakSeconds {
            try await soak(seconds: seconds, out: out)
        }
        ScrollBench.removeLibraries()
    }

    /// A long back-and-forth wheel spin through Segments for a profiler to sample.
    private func soak(seconds: Double, out: ScrollBench.Output) async throws {
        let model = ScrollBench.makeModel()
        _ = try await ScrollBench.open(ScrollBench.transcript(segments: 2_500), in: model)
        let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: ScrollBench.paneWidth, height: ScrollBench.paneHeight)
        defer { hosted.close() }
        await waitUntil { !ScrollBench.textViews(in: hosted.host).isEmpty }
        await settle(for: .milliseconds(400))
        let scroll = try #require(ScrollBench.transcriptScroll(in: hosted.host))
        let bench = ScrollBench.Stepper(hosted: hosted, scroll: scroll, model: model, label: "soak")
        defer { bench.meter.stop() }
        await bench.settleAt(fraction: 0.3)
        out.mark("soak-start \(getpid())")
        let end = ScrollBench.now() + UInt64(seconds * 1e9)
        var down = true
        while ScrollBench.now() < end {
            await bench.run(.wheel(name: down ? "soak-down" : "soak-up", ticks: 60, everyFrames: 3, delta: { 30 + CGFloat($0) * 1.5 }, down: down))
            down.toggle()
            bench.rows.removeAll()
        }
        out.mark("soak-end")
    }
}

@MainActor
enum ScrollBench {
    nonisolated static var isOn: Bool { ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH"] != nil }
    static var soakSeconds: Double? { ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH_SOAK"].flatMap(Double.init) }
    /// Busy-waits out each frame instead of sleeping, so the next frame finds the core as a running scroll keeps it.
    static var keepsWarm: Bool { ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH_WARM"] != nil }
    static var label: String { ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH_LABEL"] ?? "bench" }
    static var only: Set<String>? {
        ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    }

    /// The transcript column of a 1180 × 820 window with the sidebar and the inspector open.
    static let paneWidth: CGFloat = 660
    static let paneHeight: CGFloat = 700
    static let frameNs: UInt64 = 6_944_444

    struct Run {
        let name: String
        let segments: Int
        var paragraphs = false
        var playing = false
        let scenarios: [Scenario]
    }

    enum Scenario {
        /// Line ticks AppKit animates: each tick moves the target, and every frame closes 30 % of the gap.
        case wheel(name: String, ticks: Int, everyFrames: Int, delta: (Int) -> CGFloat, down: Bool)
        case fling(name: String, pointsPerSecond: CGFloat, frames: Int, down: Bool)
        /// Two screens at a time, so every card on screen is new.
        case jump(name: String, count: Int)
        /// Frames with the clock moving and no scroll of ours.
        case play(name: String, frames: Int)
        /// A wheel spin while the clock moves.
        case playWheel(name: String, ticks: Int, everyFrames: Int)
    }

    static var runs: [Run] {
        let long: [Scenario] = [
            .wheel(name: "wheel", ticks: 60, everyFrames: 6, delta: { _ in 30 }, down: true),
            .wheel(name: "wheel-up", ticks: 60, everyFrames: 6, delta: { _ in 30 }, down: false),
            .wheel(name: "wheel-fast", ticks: 60, everyFrames: 3, delta: { 30 + CGFloat($0) * 1.5 }, down: true),
            .wheel(name: "wheel-fast-up", ticks: 60, everyFrames: 3, delta: { 30 + CGFloat($0) * 1.5 }, down: false),
            .fling(name: "fling-3k", pointsPerSecond: 3_000, frames: 288, down: true),
            .fling(name: "fling-9k", pointsPerSecond: 9_000, frames: 288, down: true),
            .jump(name: "jump", count: 30),
        ]
        let short: [Scenario] = [
            .wheel(name: "wheel", ticks: 40, everyFrames: 6, delta: { _ in 30 }, down: true),
            .wheel(name: "wheel-up", ticks: 40, everyFrames: 6, delta: { _ in 30 }, down: false),
            .fling(name: "fling-3k", pointsPerSecond: 3_000, frames: 144, down: true),
            .fling(name: "fling-3k-up", pointsPerSecond: 3_000, frames: 144, down: false),
        ]
        let all = [
            Run(name: "segments-2500", segments: 2_500, scenarios: long),
            Run(name: "segments-60", segments: 60, scenarios: short),
            Run(name: "paragraphs-2500", segments: 2_500, paragraphs: true, scenarios: long),
            Run(name: "playing-2500", segments: 2_500, playing: true, scenarios: [
                .play(name: "play", frames: 1_152),
                .playWheel(name: "play-wheel", ticks: 60, everyFrames: 3),
            ]),
        ]
        guard let only else { return all }
        return all.filter { only.contains($0.name) }
    }

    nonisolated static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static var libraries: [URL] = []

    static func removeLibraries() {
        for library in libraries { try? FileManager.default.removeItem(at: library) }
        libraries.removeAll()
    }

    static func makeModel() -> AppModel {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("parola-scroll-bench-\(UUID().uuidString)", isDirectory: true)
        libraries.append(library)
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
        model.libraryLoaded = true
        model.settings.transcriptDisplayMode = .segments
        return model
    }

    static let vocabulary = [
        "the", "river", "moves", "every", "year", "and", "we", "talk", "about", "delta", "water", "town",
        "budget", "council", "bridge", "summer", "people", "think", "really", "maybe", "because", "north", "plan", "school",
    ]

    /// Two speakers in turns of one to five segments, 6 to 28 words each with timings, 2.88 s apart: 2,500 make two hours.
    static func transcript(segments count: Int) -> Transcript {
        let segments = (0..<count).map { id in
            let start = Double(id) * 2.88
            let length = 6 + (id * 7_919) % 23
            var tokens = (0..<length).map { vocabulary[(id * 7 + $0 * 5) % vocabulary.count] }
            tokens.insert(String(id), at: 2)
            tokens[0] = tokens[0].capitalized
            let text = tokens.joined(separator: " ") + "."
            let speaker = ((id / 3) + (id / 7)).isMultiple(of: 2) ? "SPEAKER_00" : "SPEAKER_01"
            let words = text.split(separator: " ").enumerated().map { index, token in
                let at = start + Double(index) * 2.7 / Double(tokens.count)
                return WordTiming(id: "\(id)-\(index)", word: String(token), start: at, end: at + 0.1, probability: 0.9, speaker: speaker)
            }
            return TranscriptSegment(id: id, start: start, end: start + 2.8, text: text, speaker: speaker, words: words)
        }
        return Transcript(segments: segments, language: "en", modelName: "stub", durationSeconds: Double(count) * 2.88)
    }

    static func open(_ transcript: Transcript, in model: AppModel) async throws -> LibraryEntry {
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: transcript, audioSource: nil, category: .transcription)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        _ = try await model.openEntry(entry.id)
        await model.libraryRefreshTask?.value
        model.phase = .ready
        let ids = transcript.segments.map(\.id)
        model.patchLibraryEntry(id: entry.id) {
            $0.favoriteSegments = ids.filter { $0 % 23 == 5 }
            $0.segmentNotes = Dictionary(uniqueKeysWithValues: ids.filter { $0 % 37 == 11 }.map { ("\($0)", "Check this figure against the minutes.") })
        }
        return entry
    }

    static func textViews(in view: NSView) -> [TranscriptNSTextView] {
        (view as? TranscriptNSTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    static func transcriptScroll(in view: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    static func classes(in view: NSView, depth: Int = 0) -> String {
        guard depth < 8 else { return "" }
        return String(repeating: " ", count: depth) + String(describing: type(of: view)) + "\n"
            + view.subviews.map { classes(in: $0, depth: depth + 1) }.joined()
    }

    struct Row: Codable {
        let run: String
        let scenario: String
        let index: Int
        let y: Double
        let syncMs: Double
        let deferredMs: Double
        let cardBodies: Int
        let slotBodies: Int
        let scrollBodies: Int
        let realized: Int
        let entered: Int
        var qos = 0
        var totalMs: Double { syncMs + deferredMs }
    }

    @MainActor
    final class Output {
        private let handle: FileHandle?

        init(url: URL?) {
            guard let url else {
                handle = nil
                return
            }
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try? FileHandle(forWritingTo: url)
        }

        func write(_ rows: [Row]) {
            let encoder = JSONEncoder()
            for row in rows {
                guard let data = try? encoder.encode(row) else { continue }
                try? handle?.write(contentsOf: data + Data("\n".utf8))
            }
        }

        func mark(_ text: String) {
            try? handle?.write(contentsOf: Data("# \(text)\n".utf8))
        }
    }

    static func output() -> Output {
        let folder = ProcessInfo.processInfo.environment["PAROLA_SCROLL_BENCH_OUT"]
        return Output(url: folder.map { URL(fileURLWithPath: $0).appendingPathComponent("\(label).jsonl") })
    }

    /// Main-thread time from each wake of the run loop to its next sleep.
    @MainActor
    final class BusyMeter {
        private var began: UInt64 = 0
        private var inside = false
        private(set) var busyNs: UInt64 = 0
        private var observers: [CFRunLoopObserver] = []

        init() {
            let start = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min
            ) { [weak self] _, _ in
                self?.began = ScrollBench.now()
                self?.inside = true
            }
            let end = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, CFIndex.max
            ) { [weak self] _, _ in
                guard let self, self.inside else { return }
                self.busyNs += ScrollBench.now() - self.began
                self.inside = false
            }
            for observer in [start, end].compactMap({ $0 }) {
                CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
                observers.append(observer)
            }
        }

        func reset() {
            busyNs = 0
            inside = false
        }

        func stop() {
            for observer in observers { CFRunLoopObserverInvalidate(observer) }
            observers.removeAll()
        }
    }

    @MainActor
    final class Stepper {
        let hosted: HostedWindow
        let scroll: NSScrollView
        let model: AppModel
        let label: String
        let meter = BusyMeter()
        var rows: [Row] = []
        private var y: CGFloat
        private var mediaTime: Double = 0
        private var nextClockTick: UInt64 = 0

        init(hosted: HostedWindow, scroll: NSScrollView, model: AppModel, label: String) {
            self.hosted = hosted
            self.scroll = scroll
            self.model = model
            self.label = label
            y = scroll.contentView.bounds.minY
        }

        private var maxY: CGFloat {
            max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        }

        func settleAt(fraction: CGFloat) async {
            y = (maxY * fraction).rounded()
            move(to: y)
            hosted.host.layoutSubtreeIfNeeded()
            await settle(for: .milliseconds(500))
            y = scroll.contentView.bounds.minY
            let count = model.transcript?.segments.count ?? 0
            mediaTime = Double(Int(Double(count) * Double(fraction))) * 2.88
        }

        private func move(to target: CGFloat) {
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
            scroll.reflectScrolledClipView(clip)
        }

        private func realizedTexts() -> Set<String> {
            Set(ScrollBench.textViews(in: hosted.host).filter { $0.window != nil && !$0.string.isEmpty }.map(\.string))
        }

        /// One display frame: move the clip view, lay out and draw as the display cycle would, then let the run loop do what the frame left it until the frame's end.
        private func frame(scenario: String, index: Int, to target: CGFloat?, clock: Bool) {
            // AppKit scrolls on a user-interactive main thread; a test job runs at its task's lower class, on a slower core.
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            let qos = Int(qos_class_self().rawValue)
            let before = realizedTexts()
            BodyProbe.reset(for: model)
            let start = ScrollBench.now()
            if clock { tickClockIfDue(at: start) }
            if let target {
                y = min(max(0, target), maxY)
                move(to: y)
            }
            hosted.host.layoutSubtreeIfNeeded()
            hosted.window.displayIfNeeded()
            CATransaction.flush()
            let sync = ScrollBench.now() - start
            meter.reset()
            let remaining = max(Double(start + ScrollBench.frameNs) - Double(ScrollBench.now()), 500_000) / 1e9
            RunLoop.current.run(until: Date(timeIntervalSinceNow: ScrollBench.keepsWarm ? 0.0005 : remaining))
            let deferred = meter.busyNs
            if ScrollBench.keepsWarm { while ScrollBench.now() < start + ScrollBench.frameNs {} }
            let counts = BodyProbe.counts(for: model)
            let after = realizedTexts()
            rows.append(Row(
                run: label, scenario: scenario, index: index, y: Double(scroll.contentView.bounds.minY),
                syncMs: Double(sync) / 1e6, deferredMs: Double(deferred) / 1e6,
                cardBodies: counts["SegmentCard", default: 0], slotBodies: counts["SegmentCardSlot", default: 0],
                scrollBodies: counts["SegmentsScroll", default: 0], realized: after.count, entered: after.subtracting(before).count,
                qos: qos
            ))
        }

        /// The player's periodic observer, 0.2 s of media at 1.5×, which moves the segment and the spoken word.
        private func tickClockIfDue(at time: UInt64) {
            guard time >= nextClockTick else { return }
            nextClockTick = time + 133_333_333
            mediaTime += 0.2
            model.playback.tick(to: mediaTime)
        }

        func run(_ scenario: Scenario) async {
            switch scenario {
            case let .wheel(name, ticks, everyFrames, delta, down):
                wheel(name: name, ticks: ticks, everyFrames: everyFrames, delta: delta, down: down, clock: false)
            case let .fling(name, pointsPerSecond, frames, down):
                let step = pointsPerSecond / 144 * (down ? 1 : -1)
                for index in 0..<frames { frame(scenario: name, index: index, to: y + step, clock: false) }
            case let .jump(name, count):
                for index in 0..<count {
                    frame(scenario: name, index: index, to: y + 2 * scroll.contentView.bounds.height, clock: false)
                    pump(seconds: 6.0 / 144)
                }
            case let .play(name, frames):
                model.playback.isPlaying = true
                model.playback.resumeFollowing()
                for index in 0..<frames { frame(scenario: name, index: index, to: nil, clock: true) }
            case let .playWheel(name, ticks, everyFrames):
                model.playback.isPlaying = true
                model.playback.suspendFollowing()
                wheel(name: name, ticks: ticks, everyFrames: everyFrames, delta: { 30 + CGFloat($0) * 1.5 }, down: true, clock: true)
            }
            await settle(for: .milliseconds(300))
            y = scroll.contentView.bounds.minY
        }

        private func pump(seconds: Double) {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
        }

        private func wheel(name: String, ticks: Int, everyFrames: Int, delta: (Int) -> CGFloat, down: Bool, clock: Bool) {
            var target = y
            var tick = 0
            var index = 0
            while tick < ticks || abs(target - y) > 0.5 {
                if tick < ticks, index.isMultiple(of: everyFrames) {
                    target = min(max(0, target + delta(tick) * (down ? 1 : -1)), maxY)
                    tick += 1
                }
                var next = y + (target - y) * 0.3
                if abs(target - next) < 0.5 { next = target }
                frame(scenario: name, index: index, to: next, clock: clock)
                index += 1
                if index > 5_000 { break }
            }
        }
    }

    static func summary(_ rows: [Row]) -> String {
        let groups = Dictionary(grouping: rows) { "\($0.run) \($0.scenario)" }
        return groups.keys.sorted().map { key in
            let group = groups[key] ?? []
            let totals = group.map(\.totalMs).sorted()
            func pct(_ p: Double) -> Double { totals[min(totals.count - 1, Int(Double(totals.count - 1) * p))] }
            let over69 = totals.filter { $0 > 6.94 }.count
            let over83 = totals.filter { $0 > 8.33 }.count
            let bodies = group.map(\.cardBodies).reduce(0, +)
            let entered = group.map(\.entered).reduce(0, +)
            return String(
                format: "%@: n %d median %.2f p95 %.2f worst %.2f >6.9 %d >8.3 %d card bodies %d entered %d",
                key, totals.count, pct(0.5), pct(0.95), totals.last ?? 0, over69, over83, bodies, entered
            )
        }.joined(separator: "\n")
    }
}
