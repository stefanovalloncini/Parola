import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Desktop widget publisher")
struct DesktopWidgetPublisherTests {
    private func snapshot(minutes: Int, take: DesktopWidgetSnapshot.Take? = nil) -> DesktopWidgetSnapshot {
        DesktopWidgetSnapshot(
            latest: nil,
            today: .init(wordsDictated: 10, minutesTranscribed: minutes, end: .distantFuture),
            take: take,
            canRecord: true
        )
    }

    @Test("a burst of changes is built and written once, after the last of them")
    func burstCoalesces() async {
        let builds = OSAllocatedUnfairLock(initialState: 0)
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        let built = snapshot(minutes: 3)
        let publisher = DesktopWidgetPublisher()
        publisher.delay = .milliseconds(50)
        publisher.isAvailable = { true }
        publisher.source = { { builds.withLock { $0 += 1 }; return built } }
        publisher.write = { _ in writes.withLock { $0 += 1 }; return true }
        publisher.reload = { reloads += 1 }

        for _ in 0..<10 { publisher.schedule() }
        let reloaded = await waitUntil(timeoutMs: 5_000) { reloads == 1 }
        await settle()

        #expect(reloaded)
        #expect(builds.withLock { $0 } == 1)
        #expect(writes.withLock { $0 } == 1)
        #expect(reloads == 1)
        #expect(publisher.lastWritten == built)
    }

    @Test("an unchanged snapshot is written and reloaded once; a take starting is written and reloaded at once")
    func unchangedSkipsTheWrite() async {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        var current = snapshot(minutes: 3)
        let publisher = DesktopWidgetPublisher()
        publisher.isAvailable = { true }
        publisher.source = { [current] in { current } }
        publisher.write = { _ in writes.withLock { $0 += 1 }; return true }
        publisher.reload = { reloads += 1 }

        await publisher.publish()
        await publisher.publish()
        current.take = .running(clockStart: Date(timeIntervalSince1970: 1_000))
        publisher.source = { [current] in { current } }
        await publisher.publish()

        #expect(writes.withLock { $0 } == 2)
        #expect(reloads == 2)
        #expect(publisher.lastWritten?.take == .running(clockStart: Date(timeIntervalSince1970: 1_000)))
    }

    @Test("a change to today's figures alone is written at once and reloaded at most once per interval")
    func todayAloneReloadsSeldom() async {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        let publisher = DesktopWidgetPublisher()
        publisher.quietReloadInterval = .milliseconds(400)
        publisher.isAvailable = { true }
        publisher.write = { _ in writes.withLock { $0 += 1 }; return true }
        publisher.reload = { reloads += 1 }

        for minutes in 3...5 {
            let current = snapshot(minutes: minutes)
            publisher.source = { { current } }
            await publisher.publish()
        }
        let heldBack = reloads
        let caughtUp = await waitUntil(timeoutMs: 5_000) { reloads == 2 }
        await settle(for: .milliseconds(600))

        #expect(writes.withLock { $0 } == 3)
        #expect(heldBack == 1)
        #expect(caughtUp)
        #expect(reloads == 2)
        #expect(publisher.lastWritten?.today.minutesTranscribed == 5)
    }

    @Test("without the container nothing is built or reloaded, and the publisher stops listening")
    func noContainerStops() async {
        let builds = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        let built = snapshot(minutes: 3)
        let publisher = DesktopWidgetPublisher()
        publisher.isAvailable = { false }
        publisher.source = { { builds.withLock { $0 += 1 }; return built } }
        publisher.write = { _ in true }
        publisher.reload = { reloads += 1 }

        await publisher.publish()
        publisher.schedule()
        await settle(for: .milliseconds(700))

        #expect(publisher.isStopped)
        #expect(builds.withLock { $0 } == 0)
        #expect(reloads == 0)
    }

    @Test("before the library has loaded nothing is written, so a slow start can't blank the widgets")
    func waitsForTheLibrary() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("widget-wait"))
        #expect(model.desktopWidgetSource() == nil)
        model.libraryLoaded = true
        #expect(model.desktopWidgetSource() != nil)
    }

    @Test("a quit that ends the take leaves the widgets saying nothing is recording")
    func quitClearsTheTake() async {
        let written = OSAllocatedUnfairLock<[DesktopWidgetSnapshot]>(initialState: [])
        var reloads = 0
        let running = snapshot(minutes: 3, take: .running(clockStart: Date(timeIntervalSince1970: 1_000)))
        let publisher = DesktopWidgetPublisher()
        publisher.isAvailable = { true }
        publisher.source = { { running } }
        publisher.write = { snapshot in written.withLock { $0.append(snapshot) }; return true }
        publisher.reload = { reloads += 1 }

        await publisher.publish()
        publisher.finishForQuit()

        let takes = written.withLock { $0.map(\.take) }
        #expect(takes == [.running(clockStart: Date(timeIntervalSince1970: 1_000)), nil])
        #expect(reloads == 2)
    }

    @Test("a change still waiting to be written when the app quits, as a deleted entry is, is written then, without the take")
    func quitWritesWhatWaits() async {
        let written = OSAllocatedUnfairLock<[DesktopWidgetSnapshot]>(initialState: [])
        var reloads = 0
        var current = snapshot(minutes: 3, take: .running(clockStart: Date(timeIntervalSince1970: 1_000)))
        current.latest = .init(id: "budget", title: "Budget review", firstLine: "We spent too much on chairs.", date: Date(), durationSeconds: 120)
        let publisher = DesktopWidgetPublisher()
        publisher.delay = .milliseconds(100)
        publisher.isAvailable = { true }
        publisher.source = { [current] in { current } }
        publisher.write = { snapshot in written.withLock { $0.append(snapshot) }; return true }
        publisher.reload = { reloads += 1 }
        await publisher.publish()

        current.latest = nil
        publisher.source = { [current] in { current } }
        publisher.schedule()
        publisher.finishForQuit()
        await settle(for: .milliseconds(300))

        let writes = written.withLock { $0 }
        #expect(writes.count == 2, "one write at the quit, and the one it was waiting for never comes")
        #expect(writes.last?.latest == nil, "the deleted entry's title and first line are gone")
        #expect(writes.last?.take == nil)
        #expect(reloads == 2)
    }

    @Test("a write still under way when the app quits doesn't bring the take back")
    func lateWriteAfterQuit() async {
        let written = OSAllocatedUnfairLock<[DesktopWidgetSnapshot]>(initialState: [])
        let building = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let taking = snapshot(minutes: 3, take: .running(clockStart: Date(timeIntervalSince1970: 1_000)))
        let publisher = DesktopWidgetPublisher()
        publisher.isAvailable = { true }
        publisher.write = { snapshot in written.withLock { $0.append(snapshot) }; return true }
        publisher.reload = {}
        publisher.source = { { building.withLock { $0 = true }; _ = release.wait(timeout: .now() + 10); return taking } }
        let publish = Task { await publisher.publish() }
        let started = await waitUntil { building.withLock { $0 } }
        #expect(started)
        publisher.source = { { taking } }

        publisher.finishForQuit()
        release.signal()
        await publish.value

        #expect(written.withLock { $0.map(\.take) } == [nil])
    }

    @Test("with titles off in Settings the model hands over no title or first line")
    func titlesSwitch() throws {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("widget-titles"))
        var manifest = ParolaDocument.Manifest(createdAt: Date(), originalAudioName: "budget.m4a", modelName: "tiny", language: "en")
        manifest.title = "Budget review"
        manifest.titleSource = .user
        manifest.durationSeconds = 120
        let entry = LibraryEntry(id: "budget", bundleURL: URL(fileURLWithPath: "/tmp/budget.parola"), manifest: manifest)
        model.libraryEntries = [entry]
        model.libraryExcerpts = ["budget": "We spent too much on chairs.\nSecond line."]
        model.libraryLoaded = true

        let buildShown = try #require(model.desktopWidgetSource())
        defaults.set(false, for: .showTitlesInWidgets)
        let buildHidden = try #require(model.desktopWidgetSource())
        let shown = buildShown()
        let hidden = buildHidden()

        #expect(shown.latest?.title == "Budget review")
        #expect(shown.latest?.firstLine == "We spent too much on chairs.")
        #expect(hidden.latest?.id == "budget")
        #expect(hidden.latest?.title == nil)
        #expect(hidden.latest?.firstLine == nil)
    }

    @Test("a take shows on the widget once it captures, its clock without the pauses")
    func takeState() {
        let start = Date(timeIntervalSince1970: 1_000)
        var take = RecordingSession(
            takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: false, arming: .startingCapture
        )
        #expect(AppModel.desktopWidgetTake(take) == nil)
        _ = take.markCapturing(at: start)
        #expect(AppModel.desktopWidgetTake(take) == .running(clockStart: start))
        _ = take.pause(at: start.addingTimeInterval(60))
        #expect(AppModel.desktopWidgetTake(take) == .paused(elapsed: 60))
        _ = take.resume(at: start.addingTimeInterval(90))
        #expect(AppModel.desktopWidgetTake(take) == .running(clockStart: start.addingTimeInterval(30)))
        #expect(AppModel.desktopWidgetTake(nil) == nil)
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Desktop widget Record link", .serialized)
    struct DesktopWidgetRecordLinkTests {
        @Test("the Record widget's link starts a microphone take, and while one runs it shows the take instead of starting another")
        func recordLinkStartsThenShows() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("widget-record")
                let folder = model.library.libraryURL.appendingPathComponent("fixtures", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let fixture = try makeTakeWAV("widget", in: folder, prefix: "parola-test")
                await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)
                model.settings.useStreaming = false
                let link = DesktopWidgetLink.record(scheme: AppVariant.current.urlScheme)

                handleParolaOpen(link, model: model)
                let capturing = await waitUntil { model.recording?.state == .recording }
                let first = model.recording?.takeID
                let source = model.recording?.source
                model.route = .transcript
                handleParolaOpen(link, model: model)
                await settle()
                let second = model.recording?.takeID
                let route = model.route

                #expect(parolaLinkHost(link) == "record")
                #expect(capturing)
                #expect(source == .microphone)
                #expect(second == first)
                #expect(route == .recording)
                await model.discardTake()
            }
        }

        @Test("a record link with a title ends with a take titled that, and the calendar title does not replace it")
        func recordLinkTitlesTheTake() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("link-record-title")
                let folder = model.library.libraryURL.appendingPathComponent("fixtures", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let fixture = try makeTakeWAV("titled", in: folder, prefix: "parola-test")
                await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)
                model.settings.useStreaming = false

                handleParolaOpen(try #require(URL(string: "parola://record?title=Standup%20notes")), model: model)
                let capturing = await waitUntil { model.recording?.state == .recording }

                #expect(capturing)
                #expect(model.recording?.title == "Standup notes")
                #expect(model.recording?.titleSource == .user)
                await model.discardTake()
            }
        }
    }
}
