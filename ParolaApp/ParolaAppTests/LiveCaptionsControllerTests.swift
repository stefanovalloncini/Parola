import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Live captions controller", .serialized)
    struct LiveCaptionsControllerTests {

        @Test("a line confirmed while the translate flip stops the session stays in the history", .timeLimit(.minutes(1)))
        func flipKeepsTheLinesTheStopDrains() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "the last line before the flip")],
                    partials: ["the last", "the last line"],
                    delayMs: 300
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { !controller.state.partial.isEmpty }
                #expect(controller.state.history.isEmpty, "the line should still be in flight when the flip starts")

                await controller.setTarget(.whisperEnglish)

                #expect(controller.state.history.first == "the last line before the flip")
                #expect(controller.state.isActive)
                await controller.stop()
            }
        }

        @Test("a target language translates each confirmed line on device; the saved history keeps both texts", .timeLimit(.minutes(1)))
        func confirmedLinesAreTranslated() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [
                        TranscriptSegmentSeed(start: 0, end: 1, text: "uno due tre"),
                        TranscriptSegmentSeed(start: 1, end: 2, text: "quattro cinque"),
                    ],
                    delayMs: 50
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                controller.translatorProvider = { _, _ in MockTranslator(mode: .reverseWords) }
                await controller.setTarget(.language("en"))
                await controller.start(options: TranscriptionOptions(language: "it"))
                await waitUntil { controller.state.translations.count == 2 }

                #expect(controller.state.confirmedLines == ["tre due uno", "cinque quattro"])
                #expect(controller.state.history == ["uno due tre", "quattro cinque"])
                #expect(controller.state.historyText == "uno due tre\n  tre due uno\nquattro cinque\n  cinque quattro")
                #expect(controller.translationNote == nil)
                await controller.stop()
            }
        }

        @Test("a built-in phrase and a user rule never reach the captions, and the other lines do", .timeLimit(.minutes(1)))
        func droppedLinesStayOffTheCaptions() async throws {
            try await withMocksCleared(.streaming) {
                let lines = ["[Music]", "Hello there", "See you at the stand!", "Subtitles by the Amara.org community", "Second line"]
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: lines.enumerated().map { TranscriptSegmentSeed(start: Double($0), end: Double($0) + 1, text: $1) },
                    partials: ["[Music]"],
                    delayMs: 50
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                controller.postProcessorProvider = {
                    TranscriptPostProcessor(ignoredRules: [IgnoredSegmentRule(pattern: "see you at the stand"), IgnoredSegmentRule(pattern: "[Music]")])
                }
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.history.count >= 2 }
                #expect(controller.state.history == ["Hello there", "Second line"])
                await controller.stop()
            }
        }

        @Test("a partial the rules would drop whole stays off the captions, and the line after it still shows", .timeLimit(.minutes(1)))
        func droppedPartialStaysOffTheCaptions() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "Hello there")],
                    partials: ["[Music]"],
                    delayMs: 50
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                controller.postProcessorProvider = { TranscriptPostProcessor(ignoredRules: [IgnoredSegmentRule(pattern: "[Music]")]) }
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.history.count == 1 }
                #expect(controller.state.history == ["Hello there"])
                #expect(controller.state.partial.isEmpty)
                await controller.stop()
            }
        }

        @Test("a failure keeps the panel up with its reason, and Try Again starts over", .timeLimit(.minutes(1)))
        func failureStaysOnThePanel() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "The microphone stopped.")
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.error != nil }

                #expect(controller.state.error == "The microphone stopped.")
                #expect(controller.isPanelShown, "the panel went away without a word")
                #expect(!controller.state.isActive)

                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300))
                await controller.tryAgain()
                #expect(controller.state.isActive)
                #expect(controller.state.error == nil)
                await controller.stop()
                #expect(!controller.isPanelShown)
            }
        }

        @Test("Retry after a failure in the middle of a session keeps the earlier lines", .timeLimit(.minutes(1)))
        func retryKeepsEarlierLines() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "line before the end")],
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: FixedFailureText.systemAudioStopped)
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.error != nil }
                #expect(controller.state.history == ["line before the end"])

                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "line after retry")], delayMs: 300
                ))
                await controller.tryAgain()
                await waitUntil { controller.state.history.count == 2 }
                #expect(controller.state.history == ["line before the end", "line after retry"])
                #expect(controller.state.error == nil)
                await controller.stop()
            }
        }

        @Test("Retry after an engine failure keeps the words it was holding, and not the waiting placeholder", .timeLimit(.minutes(1)))
        func retryKeepsHeldWords() async throws {
            try await withMocksCleared(.streaming) {
                for (held, expected) in [
                    ("words still held", ["line one", "words still held"]),
                    (LiveCaptionsState.waitingPlaceholder, ["line one"]),
                ] {
                    MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                        segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "line one")],
                        partials: [held],
                        failure: MockTranscriberFailure(code: .transcriptionFailed, message: "engine died")
                    ))
                    let controller = LiveCaptionsController(showsPanel: false)
                    await controller.start(options: TranscriptionOptions())
                    await waitUntil { controller.state.error != nil }
                    MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300))
                    await controller.tryAgain()
                    #expect(controller.state.history == expected, "\(held)")
                    await controller.stop()
                }
            }
        }

        @Test("a capture that ended clears the unconfirmed words, and an engine failure keeps them", .timeLimit(.minutes(1)))
        func partialOnFailure() async throws {
            try await withMocksCleared(.streaming) {
                for (message, kept) in [(FixedFailureText.systemAudioStopped, ""), ("engine died", "words still held")] {
                    MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                        segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "line one")],
                        partials: ["words still held"],
                        failure: MockTranscriberFailure(code: .transcriptionFailed, message: message)
                    ))
                    let controller = LiveCaptionsController(showsPanel: false)
                    await controller.start(options: TranscriptionOptions())
                    await waitUntil { controller.state.error != nil }
                    #expect(controller.state.partial == kept, "\(message)")
                }
            }
        }

        @Test("Parakeet v2 captions in a language it doesn't speak fail at start, and Try Again fails the same way", .timeLimit(.minutes(1)))
        func parakeetRefusesAnotherLanguage() async throws {
            try await withMocksCleared(.streaming) {
                let controller = LiveCaptionsController(showsPanel: false)
                let options = TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v2", language: "it")
                await controller.start(options: options)
                await waitUntil { controller.state.error != nil }

                let reason = try #require(controller.state.error)
                #expect(reason.hasSuffix("does not support \"it\""), "\(reason)")
                #expect(controller.isPanelShown)
                #expect(!controller.state.isActive)

                await controller.tryAgain()
                await waitUntil { !controller.state.isActive && controller.state.error != nil }
                #expect(controller.state.error == reason)
            }
        }

        @Test("Translate to English on a running Parakeet session fails in the panel with the translation sentence", .timeLimit(.minutes(1)))
        func parakeetRefusesTranslateOnTheFlip() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["hello"], delayMs: 300))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3"))
                await waitUntil { !controller.state.partial.isEmpty }
                MockStreamingTranscriberRegistry.shared.clear()

                await controller.setTarget(.whisperEnglish)
                await waitUntil { controller.state.error != nil }

                let expected = FailureText.message(
                    for: ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate("Parakeet"))
                )
                #expect(controller.state.error == expected)
                #expect(!controller.state.isActive)
                #expect(controller.isPanelShown, "the panel stays so Retry is there")
            }
        }

        @Test("Apple Speech captions refuse Translate at start and on the flip, with Retry on the panel", .timeLimit(.minutes(1)))
        func appleSpeechRefusesTranslate() async throws {
            StreamingTranscriberFactory.useOfflineAppleSpeechCaptions(true)
            defer { StreamingTranscriberFactory.useOfflineAppleSpeechCaptions(false) }
            try await withMocksCleared(.streaming) {
                let expected = FailureText.message(
                    for: ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate("Apple Speech"))
                )
                let apple = TranscriptionOptions(model: "apple-speech-analyzer")

                let flipped = LiveCaptionsController(showsPanel: false)
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["hello"], delayMs: 300))
                await flipped.start(options: apple)
                await waitUntil { !flipped.state.partial.isEmpty }
                MockStreamingTranscriberRegistry.shared.clear()
                await flipped.setTarget(.whisperEnglish)
                await waitUntil { flipped.state.error != nil }
                #expect(flipped.state.error == expected)
                #expect(!flipped.state.isActive)
                #expect(flipped.isPanelShown, "the panel stays so Retry is there")

                await flipped.tryAgain()
                await waitUntil { !flipped.state.isActive && flipped.state.error != nil }
                #expect(flipped.state.error == expected)

                let atStart = LiveCaptionsController(showsPanel: false)
                await atStart.start(options: TranscriptionOptions(model: "apple-speech-analyzer", task: .translate))
                await waitUntil { atStart.state.error != nil }
                #expect(atStart.state.error == expected)
            }
        }

        @Test("Retry uses the current translate setting, not the one the failed start had", .timeLimit(.minutes(1)))
        func retryAfterTranslateIsTurnedOff() async throws {
            try await withMocksCleared(.streaming) {
                let controller = LiveCaptionsController(showsPanel: false)
                controller.optionsProvider = { TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3") }
                await controller.setTarget(.whisperEnglish)
                await controller.toggle(options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3"))
                await waitUntil { controller.state.error != nil }
                #expect(controller.lastOptions?.task == .translate)

                await controller.setTarget(.off)
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300))
                await controller.tryAgain()

                #expect(controller.state.isActive)
                #expect(controller.state.error == nil)
                #expect(controller.lastOptions?.task == .transcribe)
                await controller.stop()
            }
        }

        @Test("Retry starts on the model picked since the failure", .timeLimit(.minutes(1)))
        func retryAfterPickingWhisper() async throws {
            try await withMocksCleared(.streaming) {
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.setTarget(.whisperEnglish)
                await controller.toggle(options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3"))
                await waitUntil { controller.state.error != nil }

                await controller.setTarget(.off)
                controller.optionsProvider = { TranscriptionOptions(model: "openai_whisper-tiny") }
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300))
                await controller.tryAgain()

                #expect(controller.state.isActive)
                #expect(controller.lastOptions?.model == "openai_whisper-tiny")
                await controller.stop()
            }
        }

        @Test("Retry with a model captions can't use shows the reason again instead of starting", .timeLimit(.minutes(1)))
        func retryWithAnUnavailableModel() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "The capture stopped.")
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.error != nil }

                controller.unavailableReason = { "Parakeet TDT 0.6B v2 is English-only. Pick a multilingual model (like Whisper) to transcribe other languages." }
                await controller.tryAgain()

                #expect(controller.state.error == "Parakeet TDT 0.6B v2 is English-only. Pick a multilingual model (like Whisper) to transcribe other languages.")
                #expect(!controller.state.isActive)
                #expect(controller.isPanelShown)
            }
        }

        @Test("a model that downloads shows its fraction until it has loaded", .timeLimit(.minutes(1)))
        func downloadFractionShows() async throws {
            try await withMocksCleared(.streaming) {
                let gate = MockTranscriberGate()
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    partials: ["hello"], downloadFractions: [0.42], delayMs: 300, gate: gate
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.downloadFraction == 0.42 }
                #expect(controller.state.isLoading)

                await gate.open()
                await waitUntil { !controller.state.isLoading }

                #expect(controller.state.downloadFraction == nil)
                await controller.stop()
            }
        }

        @Test("flipping Translate in the app reaches the controller for Parakeet and for Apple Speech", .timeLimit(.minutes(1)))
        func appModelFlipReachesTheController() async throws {
            let model = AppModel(bootstrap: AppBootstrap(
                mode: .test, library: makeTempLibraryURL("captions-flip"), defaultsOverride: temporaryDefaults(),
                sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
            ))
            let controller = LiveCaptionsController(showsPanel: false)
            model.liveCaptions = controller
            await model.awaitModelListRefresh()

            model.settings.selectedModel = "nvidia_parakeet-tdt-0.6b-v3"
            model.settings.liveCaptionsTranslateTarget = CaptionTranslateTarget.whisperEnglishSetting
            await waitUntil { controller.translateTarget.isWhisperTranslate }
            #expect(controller.translateTarget.isWhisperTranslate)

            model.settings.liveCaptionsTranslateTarget = ""
            await waitUntil { !controller.translateTarget.isWhisperTranslate }
            model.settings.selectedModel = "apple-speech-analyzer"
            model.settings.liveCaptionsTranslateTarget = CaptionTranslateTarget.whisperEnglishSetting
            await waitUntil { controller.translateTarget.isWhisperTranslate }
            #expect(controller.translateTarget.isWhisperTranslate)
        }

        @Test("Stop leaves no partial behind, so Save Captions holds no duplicate of the last line", .timeLimit(.minutes(1)))
        func stopClearsThePartial() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["hello"], delayMs: 300))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.isActive }
                controller.state.apply(.confirmed(TranscriptSegment(id: 0, start: 0, end: 1, text: "Last line.")))
                controller.state.apply(.partial(text: "Last line"))

                await controller.stop()

                #expect(controller.state.partial.isEmpty)
                #expect(controller.state.historyText == "Last line.")
            }
        }

        @Test("closing a failed panel hides it", .timeLimit(.minutes(1)))
        func closingAFailedPanel() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "The microphone stopped.")
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.error != nil }

                controller.closeFailure()

                #expect(!controller.isPanelShown)
            }
        }

        @Test("a start passes its source to the transcriber, and Try Again keeps it", .timeLimit(.minutes(1)))
        func sourceSurvivesTryAgain() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "The capture stopped.")
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions(), source: .app(bundleID: "us.zoom.xos"))
                await waitUntil { controller.state.error != nil }
                #expect(controller.source == .app(bundleID: "us.zoom.xos"))

                await controller.tryAgain()
                await waitUntil { MockStreamingTranscriberRegistry.shared.madeSources().count == 2 }

                #expect(MockStreamingTranscriberRegistry.shared.madeSources() == Array(repeating: .app(bundleID: "us.zoom.xos"), count: 2))
                await controller.stop()
            }
        }

        @Test("a source change while captions run restarts on it and keeps the lines", .timeLimit(.minutes(1)))
        func sourceChangeRestartsAndKeepsHistory() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "said before the switch")],
                    partials: ["said", "said before"],
                    delayMs: 300
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { !controller.state.partial.isEmpty }

                await controller.setSource(.systemAudio)

                #expect(controller.source == .systemAudio)
                #expect(controller.state.isActive)
                #expect(controller.state.history.first == "said before the switch")
                #expect(MockStreamingTranscriberRegistry.shared.madeSources() == [.microphone(deviceUID: nil), .systemAudio])
                await controller.stop()
            }
        }

        @Test("two quick source changes during a slow stop end on the last one", .timeLimit(.minutes(1)))
        func twoQuickChangesEndOnTheLast() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "a line")],
                    partials: ["a", "a line"],
                    delayMs: 300
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { !controller.state.partial.isEmpty }

                let first = Task { await controller.setSource(.systemAudio) }
                await waitUntil { !controller.state.isActive }
                await controller.setSource(.app(bundleID: "us.zoom.xos"))
                await first.value

                #expect(controller.source == .app(bundleID: "us.zoom.xos"))
                #expect(MockStreamingTranscriberRegistry.shared.madeSources().last == .app(bundleID: "us.zoom.xos"))
                await controller.stop()
            }
        }

        @Test("a Start while the last session is still stopping keeps its session and panel, and the next Stop ends it", .timeLimit(.minutes(1)))
        func startDuringAStopKeepsItsSession() async throws {
            try await withMocksCleared(.streaming) {
                let gate = MockTranscriberGate()
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    downloadFractions: [0.5], gate: gate, waitsForModelOnStop: true
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                await waitUntil { controller.state.downloadFraction == 0.5 }

                let stopping = Task { await controller.stop() }
                await waitUntil { !controller.state.isActive }
                let log = MockTranscriberLog()
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300, log: log))
                await controller.start(options: TranscriptionOptions())
                await gate.open()
                await stopping.value

                #expect(controller.state.isActive)
                #expect(controller.isPanelShown, "the stop that was finishing hid the new session's panel")
                await controller.stop()
                #expect(await log.endings == ["stop"], "the new session was left running with nothing holding it")
            }
        }

        @Test("a spoken-language change while captions run restarts them in that language and keeps the lines", .timeLimit(.minutes(1)))
        func languageChangeRestartsAndKeepsHistory() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "said before the switch")],
                    partials: ["said", "said before"],
                    delayMs: 300
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions(language: "en"))
                await waitUntil { !controller.state.partial.isEmpty }

                await controller.setLanguage("de")

                #expect(controller.lastOptions?.language == "de")
                #expect(controller.state.isActive)
                #expect(controller.state.history.first == "said before the switch")
                #expect(MockStreamingTranscriberRegistry.shared.madeSources().count == 2)
                await controller.setLanguage("de")
                #expect(MockStreamingTranscriberRegistry.shared.madeSources().count == 2, "the same language keeps the session")
                await controller.stop()
            }
        }

        @Test("the panel's spoken language is the app's: picking one there restarts the running captions in it", .timeLimit(.minutes(1)))
        func panelLanguageIsTheAppLanguage() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["hallo"], delayMs: 300))
                let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("captions-language"))
                let controller = LiveCaptionsController(showsPanel: false)
                model.liveCaptions = controller
                await controller.start(options: TranscriptionOptions(language: nil))
                await waitUntil { !controller.state.partial.isEmpty }

                await model.chooseLiveCaptionsLanguage("de")

                #expect(model.settings.selectedLanguage == "de")
                #expect(controller.lastOptions?.language == "de")
                #expect(controller.state.isActive)
                #expect(MockStreamingTranscriberRegistry.shared.madeSources().count == 2)
                await model.chooseLiveCaptionsLanguage(nil)
                #expect(model.settings.selectedLanguage == nil)
                #expect(controller.lastOptions?.language == nil)
                await controller.stop()
            }
        }

        @Test("a source picked while captions are off is the one the next start uses", .timeLimit(.minutes(1)))
        func sourcePickedWhileOff() async {
            let controller = LiveCaptionsController(showsPanel: false)
            await controller.setSource(.systemAudio)
            #expect(controller.source == .systemAudio)
            #expect(!controller.state.isActive)
        }

        @Test("a permission failure reads in the user's words and offers its pane", .timeLimit(.minutes(1)))
        func permissionFailureOffersSettings() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: FixedFailureText.systemAudioNotAllowed)
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions(), source: .systemAudio)
                await waitUntil { controller.state.error != nil }

                #expect(controller.failurePermission == .screenRecording)
                #expect(controller.state.error?.hasPrefix("Allow Parola in Screen & System Audio Recording") == true)

                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(partials: ["again"], delayMs: 300))
                await controller.tryAgain()
                #expect(controller.failurePermission == nil)
                await controller.stop()
            }
        }

        @Test("the bridge sets the source and reports it with the state", .timeLimit(.minutes(1)))
        func bridgeSetsTheSource() async throws {
            let model = makeRecordingModel("captions-source-bridge")
            model.captionApps = CaptionAppList(
                observesChanges: false, ownBundleID: nil,
                runningApps: { [.init(bundleID: "com.apple.Music", name: "Music")] },
                audioBundleIDs: { ["com.apple.Music"] }
            )
            let server = try ParolaAutomationServer(model: model)
            let commands = Dictionary(uniqueKeysWithValues: server.recordingCommands().map { ($0.name, $0) })
            let context = AutomationContext(model: model, server: server)
            func call(_ name: String, _ args: [String: AutomationValue] = [:]) async throws -> [String: AutomationValue] {
                let command = try #require(commands[name])
                let reply = try await command.handler(try command.validate(AutomationArgs(args)), context)
                guard case .object(let fields) = reply else { throw AutomationError.precondition("\(name) did not reply with an object") }
                return fields
            }

            #expect(try await call("getLiveCaptionsState")["source"] == .string("microphone"))
            let set = try await call("setLiveCaptionsSource", ["source": .string("app:us.zoom.xos")])
            #expect(set["source"] == .string("app:us.zoom.xos"))
            #expect(model.liveCaptionsSource == .app(bundleID: "us.zoom.xos"))
            #expect(try await call("getLiveCaptionsState")["source"] == .string("app:us.zoom.xos"))
            await #expect(throws: AutomationError.self) {
                _ = try await call("setLiveCaptionsSource", ["source": .string("speakers")])
            }
            let apps = try await call("listCaptionApps")
            let expected = AutomationValue.array([.object([
                "bundleID": .string("com.apple.Music"), "name": .string("Music"), "isMeetingApp": .bool(false),
            ])])
            #expect(apps["apps"] == expected)
            withExtendedLifetime(server) {}
        }

        @Test("closing the panel stops the microphone", .timeLimit(.minutes(1)))
        func closingThePanelStops() async throws {
            try await withMocksCleared(.streaming) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "a line")],
                    partials: ["a", "a line"],
                    delayMs: 300
                ))
                let controller = LiveCaptionsController(showsPanel: false)
                await controller.start(options: TranscriptionOptions())
                let panel = try #require(controller.panel)
                #expect(controller.state.isActive)

                panel.close()

                await waitUntil { !controller.state.isActive }
                await controller.stop()
            }
        }
    }
}
