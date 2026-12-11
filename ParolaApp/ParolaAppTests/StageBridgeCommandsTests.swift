import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

// Closures inside #expect/#require arguments can share a symbol with a later closure in the same test (Swift 6.4); bind waits first.
extension TranscriberMockSuites {
    @MainActor
    @Suite("Stage bridge commands", .serialized)
    struct StageBridgeCommandsTests {
        private func run(
            _ server: ParolaAutomationServer, _ model: AppModel, _ name: String, _ args: [String: AutomationValue] = [:]
        ) async throws -> [String: AutomationValue] {
            let commands = Dictionary(uniqueKeysWithValues: server.recordingCommands().map { ($0.name, $0) })
            let command = try #require(commands[name])
            let context = AutomationContext(model: model, server: server)
            let reply = try await command.handler(try command.validate(AutomationArgs(args)), context)
            guard case .object(let fields) = reply else { throw AutomationError.precondition("\(name) did not reply with an object") }
            return fields
        }

        @Test("the bridge pauses, marks, resumes and discards the take on the Stage")
        func takeControls() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("stage-bridge")
                let server = try ParolaAutomationServer(model: model)
                try await startFixtureTake(model)

                let paused = try await run(server, model, "pauseRecording")
                #expect(paused["paused"] == .bool(true))
                #expect(model.recording?.isPaused == true)

                let marked = try await run(server, model, "addRecordingMarker")
                let marker = model.recording?.markers.first
                let expected = marker.map { AutomationValue.double($0) }
                #expect(marker != nil)
                #expect(marked["marker"] == expected)

                let resumed = try await run(server, model, "resumeRecording")
                #expect(resumed["resumed"] == .bool(true))
                #expect(model.recording?.state == .recording)

                let discarded = try await run(server, model, "discardRecording")
                #expect(discarded["discarded"] == .bool(true))
                #expect(model.recording == nil)
                let saved = await model.library.list()
                #expect(saved.isEmpty)
                withExtendedLifetime(server) {}
            }
        }

        @Test("the bridge mutes the take's microphone and labels a marker, and the take's state says both")
        func muteAndLabel() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("stage-bridge-mute-label")
                let server = try ParolaAutomationServer(model: model)
                try await startFixtureTake(model)

                let muted = try await run(server, model, "setRecordingMicMuted", ["on": .bool(true)])
                #expect(muted["changed"] == .bool(true))
                #expect(model.takeMicMuted)
                guard case .object(let mutedTake)? = muted["recording"] else { Issue.record("no recording in the reply"); return }
                #expect(mutedTake["micMuted"] == .bool(true))

                let marked = try await run(server, model, "addRecordingMarker", ["label": .string("Decision")])
                guard case .object(let markedTake)? = marked["recording"] else { Issue.record("no recording in the reply"); return }
                #expect(markedTake["markerLabels"] == .array([.string("Decision")]))

                let unmuted = try await run(server, model, "setRecordingMicMuted", ["on": .bool(false)])
                #expect(unmuted["changed"] == .bool(true))
                #expect(!model.takeMicMuted)
                let again = try await run(server, model, "setRecordingMicMuted", ["on": .bool(false)])
                #expect(again["changed"] == .bool(false))

                let still = model.takeMicDeviceName
                let switched = try await run(server, model, "switchRecordingMicrophone", ["uid": .string("spare-mic"), "name": .string("Spare Mic")])
                #expect(switched["accepted"] == .bool(true))
                let settled = await waitUntil { model.takeMicSwitch == nil && model.takeMicSwitchNote != nil }
                #expect(settled)
                let line = AppModel.micSwitchFailedMessage(target: "Spare Mic", still: still)
                let after = try await run(server, model, "setRecordingMicMuted", ["on": .bool(false)])
                guard case .object(let take)? = after["recording"] else { Issue.record("no recording in the reply"); return }
                #expect(take["warning"] == .string(line), "a fixture can't switch, so the take keeps its input and says so")

                _ = try await run(server, model, "discardRecording")
                withExtendedLifetime(server) {}
            }
        }

        @Test("the bridge's Stop during a count-in cancels it, so no take starts after it")
        func stopDuringCountIn() async throws {
            let model = makeRecordingModel("stage-bridge-count-in-stop")
            let server = try ParolaAutomationServer(model: model)
            model.settings.recordingCountInSeconds = 1
            try armMeteredTake(model)
            let countingIn = model.recording?.isCountingIn == true
            #expect(countingIn)

            let stopped = try await run(server, model, "stopRecording")

            #expect(stopped["stopped"] == .bool(true))
            #expect(model.recording == nil)
            await settle(for: .milliseconds(1_500))
            #expect(model.recording == nil, "no take starts once the count-in would have ended")
            #expect(!model.recordingActive)
            withExtendedLifetime(server) {}
        }

        @Test("the bridge presses a notice's button by its id, the way a click does, and says so only when it found one")
        func pressNoticeButton() async throws {
            let model = makeRecordingModel("stage-bridge-notice-button")
            let server = try ParolaAutomationServer(model: model)
            let commands = Dictionary(uniqueKeysWithValues: server.coreCommands().map { ($0.name, $0) })
            let press = try #require(commands["pressNoticeAction"])
            let context = AutomationContext(model: model, server: server)
            func pressing(_ id: String) async throws -> [String: AutomationValue] {
                let reply = try await press.handler(try press.validate(AutomationArgs(["actionID": .string(id)])), context)
                guard case .object(let fields) = reply else { throw AutomationError.precondition("pressNoticeAction did not reply with an object") }
                return fields
            }

            let nothingUp = try await pressing(UUID().uuidString)
            #expect(nothingUp["pressed"] == .bool(false))
            #expect(nothingUp["notice"] == .null)

            model.installTestTake(source: .microphone)
            let take = try #require(model.recording?.takeID)
            model.goHome()
            let show = ExportNotice.Action(title: "Show", handler: .showTake(take))
            model.exportNotice = ExportNotice(message: "The take failed.", failures: [], folder: nil, tone: .failure, actions: [show])

            let noSuchButton = try await pressing(UUID().uuidString)
            #expect(noSuchButton["pressed"] == .bool(false))
            #expect(model.exportNotice != nil)
            #expect(model.route == .transcript)

            let pressed = try await pressing(show.id.uuidString)
            #expect(pressed["pressed"] == .bool(true))
            #expect(pressed["notice"] == .null)
            #expect(model.route == .recording)
            model.endTestTake()
            withExtendedLifetime(server) {}
        }

        @Test("the bridge presses the saved toast's Copy, Dismiss and Summarize and a landing toast's Open, by the ids getState lists")
        func pressToastButtons() async throws {
            let model = makeRecordingModel("stage-bridge-toasts")
            let server = try ParolaAutomationServer(model: model)
            let commands = Dictionary(uniqueKeysWithValues: server.coreCommands().map { ($0.name, $0) })
            let press = try #require(commands["pressNoticeAction"])
            let context = AutomationContext(model: model, server: server)
            func pressing(_ id: String) async throws -> [String: AutomationValue] {
                let reply = try await press.handler(try press.validate(AutomationArgs(["actionID": .string(id)])), context)
                guard case .object(let fields) = reply else { throw AutomationError.precondition("pressNoticeAction did not reply with an object") }
                return fields
            }
            /// The toast's buttons as getState lists them, by title.
            func buttons(_ toast: String) throws -> [String: String] {
                guard case .object(let state) = server.snapshotState(), case .object(let fields)? = state[toast],
                      case .array(let actions)? = fields["actions"] else { throw AutomationError.notFound(kind: "toast", id: toast) }
                var byTitle: [String: String] = [:]
                for case .object(let action) in actions {
                    if case .string(let title)? = action["title"], case .string(let id)? = action["id"] { byTitle[title] = id }
                }
                return byTitle
            }
            let words = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "a take worth a summary")], language: "en", modelName: "stub"
            )
            let entry = try await LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
                .add(transcript: words, audioSource: nil, category: .meeting)
            model.aiUnavailableReason = nil
            model.summariseOperation = { _, _ in Summary(text: "the gist") }

            let away = TakeSavedNotice(entryID: entry.id, title: "Weekly sync", category: .meeting)
            model.takeSavedNotice = away
            model.route = .statistics
            let notDrawn = try await pressing(ParolaAutomationServer.toastActionID(away.id, .copy))
            #expect(notDrawn["pressed"] == .bool(false), "the window draws the toast only under its take, so nothing elsewhere is pressed")
            #expect(notDrawn["takeSavedNotice"] == .null)
            #expect(model.takeSavedNotice == away)

            _ = try await model.openEntry(entry.id)
            model.route = .transcript
            #expect(model.takeSavedToastIsOnItsTake)
            let saved = try buttons("takeSavedNotice")
            #expect(Set(saved.keys) == ["Summarize", "Copy", "Dismiss"])
            let copied = try await pressing(try #require(saved["Copy"]))
            #expect(copied["pressed"] == .bool(true))
            #expect(copied["copied"] == .string("a take worth a summary"))
            #expect(copied["takeSavedNotice"] == .null)

            model.takeSavedNotice = TakeSavedNotice(entryID: entry.id, title: "Weekly sync", category: .meeting)
            let dismiss = try #require(try buttons("takeSavedNotice")["Dismiss"])
            let dismissed = try await pressing(dismiss)
            #expect(dismissed["pressed"] == .bool(true))
            #expect(model.takeSavedNotice == nil)
            let again = try await pressing(dismiss)
            #expect(again["pressed"] == .bool(false), "a toast that went takes its buttons with it")

            model.takeSavedNotice = TakeSavedNotice(entryID: entry.id, title: "Weekly sync", category: .meeting)
            _ = try await pressing(try #require(try buttons("takeSavedNotice")["Summarize"]))
            let summarized = await waitUntil { model.transcript?.summary?.text == "the gist" }
            #expect(summarized)
            #expect(model.route == .transcript)
            #expect(model.transcriptPaneMode == .summary)

            model.clearLoadedEntry()
            model.route = .statistics
            model.arrivalNotice = ArrivalNotice(landed: entry, origin: .take)
            let landed = try buttons("arrivalNotice")
            #expect(Set(landed.keys) == ["Open", "Dismiss"])
            let opened = try await pressing(try #require(landed["Open"]))
            #expect(opened["pressed"] == .bool(true))
            #expect(opened["arrivalNotice"] == .null)
            let open = await waitUntil { model.selectedEntryID == entry.id && model.route == .transcript }
            #expect(open)

            model.takeSavedNotice = TakeSavedNotice(entryID: entry.id, title: "Weekly sync", category: .meeting)
            let backOnItsTake = await waitUntil { model.takeSavedToastIsOnItsTake }
            #expect(backOnItsTake)
            let coveredDismiss = try #require(try buttons("takeSavedNotice")["Dismiss"])
            model.installTestTake(source: .microphone)
            #expect(model.noticesWaitForStage)
            let covered = try await pressing(coveredDismiss)
            #expect(covered["pressed"] == .bool(false), "nothing under the Stage is drawn, so nothing there is pressed")
            #expect(covered["takeSavedNotice"] == .null)
            #expect(model.takeSavedNotice != nil)
            model.endTestTake()
            withExtendedLifetime(server) {}
        }

        @Test("with nothing recording the bridge's take controls change nothing")
        func nothingToControl() async throws {
            let model = makeRecordingModel("stage-bridge-idle")
            let server = try ParolaAutomationServer(model: model)
            let paused = try await run(server, model, "pauseRecording")
            let marked = try await run(server, model, "addRecordingMarker")
            let discarded = try await run(server, model, "discardRecording")
            #expect(paused["paused"] == .bool(false))
            #expect(marked["marker"] == .null)
            #expect(discarded["discarded"] == .bool(false))
            withExtendedLifetime(server) {}
        }

        private func toneWAV() throws -> URL {
            let rate = 16_000
            var data = Data()
            func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            let samples = (0..<rate).map { Int16(16_000 * sin(2 * Double.pi * 220 * Double($0) / Double(rate))) }
            data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + samples.count * 2)); data.append(contentsOf: Array("WAVE".utf8))
            data.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1); le32(UInt32(rate)); le32(UInt32(rate * 2)); le16(2); le16(16)
            data.append(contentsOf: Array("data".utf8)); le32(UInt32(samples.count * 2))
            for sample in samples { le16(UInt16(bitPattern: sample)) }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-test-tone-\(UUID().uuidString).wav")
            try data.write(to: url)
            return url
        }

        @Test("a fixture's loudness reaches a streaming take that meters nothing of its own")
        func feedTakeLevels() async throws {
            let tone = try toneWAV()
            defer { try? FileManager.default.removeItem(at: tone) }
            try await withMocksCleared([.streaming, .audioSource]) {
                let model = makeRecordingModel("stage-bridge-feed")
                let server = try ParolaAutomationServer(model: model)
                let context = AutomationContext(model: model, server: server)
                let commands = Dictionary(uniqueKeysWithValues: server.mockCommands().map { ($0.name, $0) })
                let feed = try #require(commands["feedTakeLevels"])
                let args = try feed.validate(AutomationArgs(["fixturePath": .string(tone.path)]))

                var refused = false
                do {
                    _ = try await feed.handler(args, context)
                } catch is AutomationError {
                    refused = true
                }
                #expect(refused, "no take is metering yet")

                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["Quick note"], delayMs: 60_000))
                model.settings.useStreaming = true
                await model.pinModel("openai_whisper-tiny")
                model.startRecording(source: .microphone)
                let metering = await waitUntil { model.recordingLevelMeter != nil }
                #expect(metering)
                #expect(model.recordingLevelMeter?.lastSound == nil)

                _ = try await feed.handler(args, context)
                let heard = await waitUntil { model.recordingLevelMeter?.lastSound != nil }
                #expect(heard)
                await model.discardTake()
                withExtendedLifetime(server) {}
            }
        }

        @Test("a held mock live take stays loading its model until the bridge lets it go")
        func heldStreamingStart() async throws {
            try await withMocksCleared([.streaming, .audioSource]) {
                await MockAudioSourceRegistry.shared.clear()
                let model = makeRecordingModel("stage-bridge-hold")
                let server = try ParolaAutomationServer(model: model)
                let context = AutomationContext(model: model, server: server)
                let commands = Dictionary(uniqueKeysWithValues: server.mockCommands().map { ($0.name, $0) })
                let install = try #require(commands["installMockStreamingTranscriber"])
                let release = try #require(commands["releaseMockStreamingStart"])
                let response: AutomationValue = .object([
                    "partials": .array([.string("Quick note")]), "downloadFractions": .array([.double(0.42)]), "delayMs": .int(60_000),
                ])
                _ = try await install.handler(
                    try install.validate(AutomationArgs(["response": response, "holdStart": .bool(true)])), context
                )
                model.settings.useStreaming = true
                await model.pinModel("openai_whisper-tiny")

                model.startRecording(source: .microphone)

                let preparing = await waitUntil { model.recording?.mode == .preparing("openai_whisper-tiny", 0.42) }
                #expect(preparing)
                try await Task.sleep(for: .milliseconds(300))
                #expect(model.recording?.mode == .preparing("openai_whisper-tiny", 0.42), "the model load stays held")
                let reply = try await release.handler(try release.validate(AutomationArgs([:])), context)
                #expect(reply == .object(["released": .bool(true)]))
                let recording = await waitUntil { model.recording?.state == .recording }
                #expect(recording)
                await model.discardTake()
                withExtendedLifetime(server) {}
            }
        }

        @Test("resetTestState lets go of a held live take's model load and takes the saved toast down")
        func resetLeavesNothingHeld() async throws {
            try await withMocksCleared([.streaming, .audioSource]) {
                let model = makeRecordingModel("stage-bridge-reset")
                let server = try ParolaAutomationServer(model: model)
                let context = AutomationContext(model: model, server: server)
                let mocks = Dictionary(uniqueKeysWithValues: server.mockCommands().map { ($0.name, $0) })
                let lifecycle = Dictionary(uniqueKeysWithValues: server.lifecycleCommands().map { ($0.name, $0) })
                let install = try #require(mocks["installMockStreamingTranscriber"])
                let reset = try #require(lifecycle["resetTestState"])
                _ = try await install.handler(try install.validate(AutomationArgs(["holdStart": .bool(true)])), context)
                #expect(server.heldStreamingStart != nil)
                model.takeSavedNotice = TakeSavedNotice(entryID: "E", title: "Weekly sync", category: .transcription)

                _ = try await reset.handler(try reset.validate(AutomationArgs([:])), context)

                #expect(server.heldStreamingStart == nil)
                #expect(model.takeSavedNotice == nil)
                withExtendedLifetime(server) {}
            }
        }

        @Test("resetTestState leaves the language-model mocks to a suite holding them until it is done")
        func resetWaitsForTheModelLease() async throws {
            try await withMocksCleared(.streaming) {
                let model = makeRecordingModel("stage-bridge-reset-lease")
                let server = try ParolaAutomationServer(model: model)
                let context = AutomationContext(model: model, server: server)
                let lifecycle = Dictionary(uniqueKeysWithValues: server.lifecycleCommands().map { ($0.name, $0) })
                let reset = try #require(lifecycle["resetTestState"])
                let arguments = try reset.validate(AutomationArgs([:]))
                let installed = FetchGate()
                let done = FetchGate()
                let holder = Task {
                    await MockLanguageModelStore.shared.withLease {
                        await MockLanguageModelStore.shared.install(provider: .ollama, response: MockLanguageModelResponse(text: "held"))
                        await installed.open()
                        await done.wait()
                        return await MockLanguageModelStore.shared.resolve(for: .ollama) != nil
                    }
                }
                await installed.wait()
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["held"]))
                let resetting = Task { @MainActor in try await reset.handler(arguments, context) }
                let reached = await waitUntil { MockStreamingTranscriberRegistry.shared.resolve() == nil }
                #expect(reached)
                await settle(for: .milliseconds(200))
                await done.open()
                let kept = await holder.value
                #expect(kept, "the reset cleared the store while a suite held it")
                _ = try await resetting.value
                let left = await MockLanguageModelStore.shared.withLease { await MockLanguageModelStore.shared.list() }
                #expect(left.isEmpty)
                withExtendedLifetime(server) {}
            }
        }
    }
}
