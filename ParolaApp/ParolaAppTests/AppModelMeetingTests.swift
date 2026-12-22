import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("AppModel meeting detection")
    struct AppModelMeetingTests {
        private func makeModel() -> AppModel {
            AppModel(
                skipBootstrap: true,
                defaults: temporaryDefaults(),
                libraryURL: makeTempLibraryURL("meeting")
            )
        }

        @Test("a fired detection surfaces the app name on the model")
        func fireSetsDetectedApp() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetectedApp = nil

            model.meetingDetector.fire(appName: "Acme Conference")

            #expect(model.meetingDetectedApp == "Acme Conference")
            #expect(model.detectedMeetingAppName == "Acme Conference", "what the Record menu and the menu bar offer")
        }

        @Test("a meeting app that quits takes its Record Meeting item off the Record menu and the menu bar")
        func quitClearsTheDetectedApp() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.showMenuBarExtra = true
            model.meetingDetector.fire(appName: "Acme Conference")
            #expect(RecordControl.detectedMeetingApp(for: model) == "Acme Conference")
            #expect(MenuBarController.snapshot(for: model).detectedMeetingApp == "Acme Conference")

            model.meetingDetector.quit(appName: "Other Conference")
            #expect(model.detectedMeetingAppName == "Acme Conference", "another app quitting leaves it")

            model.meetingDetector.quit(appName: "Acme Conference")
            #expect(model.detectedMeetingAppName == nil)
            #expect(RecordControl.detectedMeetingApp(for: model) == nil)
            #expect(MenuBarController.snapshot(for: model).detectedMeetingApp == nil)
        }

        @Test("a meeting app that quits while its prompt is up takes the prompt with it, and comes back prompting when it launches again")
        func quitDismissesThePrompt() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetectedApp = nil
            model.meetingDetector.fire(appName: "Acme Conference")
            #expect(model.meetingDetectedApp == "Acme Conference")

            model.meetingDetector.quit(appName: "Other Conference")
            #expect(model.meetingDetectedApp == "Acme Conference", "another app quitting leaves the prompt up")

            model.meetingDetector.quit(appName: "Acme Conference")
            #expect(model.meetingDetectedApp == nil)

            model.meetingDetector.fire(appName: "Acme Conference")
            #expect(model.meetingDetectedApp == "Acme Conference", "a prompt taken down by a quit isn't a Not Now: the app isn't snoozed")
        }

        @Test("a second detection while the prompt is up keeps the first app")
        func secondDetectionKeepsFirstPrompt() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetectedApp = nil

            model.meetingDetector.fire(appName: "Zoom")
            model.meetingDetector.fire(appName: "Microsoft Teams")

            #expect(model.meetingDetectedApp == "Zoom")
        }

        @Test("turning meeting detection off takes a waiting prompt down, and no detection raises one while it's off")
        func turningDetectionOffTakesThePromptDown() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetector.fire(appName: "Acme Conference")
            #expect(model.meetingDetectedApp == "Acme Conference")

            model.meetingDetector.isEnabled = false
            #expect(model.meetingDetectedApp == nil)
            model.meetingDetector.fire(appName: "Other Conference")
            #expect(model.meetingDetectedApp == nil)

            model.meetingDetector.isEnabled = true
            model.meetingDetector.fire(appName: "Other Conference")
            #expect(model.meetingDetectedApp == "Other Conference")
        }

        @Test("dismissing the prompt clears the detected app")
        func dismissClearsDetectedApp() {
            let model = makeModel()
            model.meetingDetectedApp = "Zoom"

            model.dismissMeetingPrompt()

            #expect(model.meetingDetectedApp == nil)
        }

        @Test("starting a meeting recording tags it as a Meeting and clears the prompt")
        func startMeetingRecordingSelectsMeetingCategory() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.meetingDetectedApp = "Zoom"

                model.startMeetingRecording()

                #expect(model.activeTake?.category == .meeting)
                #expect(model.pendingRecordingCategory == nil, "the take carries its category; the request slot is spent")
                #expect(model.meetingDetectedApp == nil)

                model.cancelCurrentWork()
                await waitUntil { model.activeTake == nil }
                #expect(model.pendingRecordingCategory == nil)
            }
        }

        @Test("app-only capture stashes the detected vendor's bundle IDs")
        func appOnlyCaptureStashesBundleIDs() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.settings.meetingCaptureAppOnly = true
                model.meetingDetectedApp = "Microsoft Teams"

                model.startMeetingRecording()

                #expect(model.activeTake?.captureTargets == ["com.microsoft.teams", "com.microsoft.teams2"])
                #expect(model.pendingCaptureBundleIDs == nil)
                model.cancelCurrentWork()
            }
        }

        @Test("full-mix capture leaves no bundle ID stash")
        func fullMixCaptureLeavesNoStash() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.settings.meetingCaptureAppOnly = false
                model.meetingDetectedApp = "Zoom"

                model.startMeetingRecording()

                #expect(model.activeTake?.captureTargets.isEmpty == true)
                #expect(model.pendingCaptureBundleIDs == nil)
                model.cancelCurrentWork()
            }
        }

        @Test("the app-name overload tags the category and clears the prompt for a different app")
        func startMeetingRecordingWithAppNameSelectsCategoryAndBundleIDs() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.settings.meetingCaptureAppOnly = true
                model.meetingDetectedApp = "Zoom"

                model.startMeetingRecording(appName: "Microsoft Teams")

                #expect(model.activeTake?.category == .meeting)
                #expect(model.meetingDetectedApp == nil)
                #expect(model.activeTake?.captureTargets == ["com.microsoft.teams", "com.microsoft.teams2"])
                model.cancelCurrentWork()
            }
        }

        @Test("a call that ends takes its prompt and its Record item away, and the next call is offered again")
        func endedCallTakesItsOfferAway() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            #expect(model.meetingDetectedApp == "Zoom")
            #expect(model.detectedMeetingAppName == "Zoom")

            model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
            #expect(model.meetingDetectedApp == nil)
            #expect(model.detectedMeetingAppName == nil, "the Record menu and the menu bar follow the call")

            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            #expect(model.meetingDetectedApp == "Zoom", "an end is no Not Now")
        }

        @Test("a Not Now holds one call back, and the Record items follow the newest call that is left")
        func notNowLastsTheCall() {
            let model = makeModel()
            model.meetingDetector.isEnabled = true
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            model.dismissMeetingPrompt()
            model.meetingDetector.simulateStart(bundleID: "com.google.Chrome", host: "meet.google.com")
            #expect(model.detectedMeetingAppName == "Google Meet")
            #expect(model.meetingDetectedApp == "Google Meet")

            model.meetingDetector.simulateEnd(bundleID: "com.google.Chrome", playing: true)
            #expect(model.meetingDetectedApp == nil)
            #expect(model.detectedMeetingAppName == "Zoom")

            model.meetingDetector.fire(appName: "Zoom")
            #expect(model.meetingDetectedApp == nil, "Zoom's call is still the one that was declined")
            model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            #expect(model.meetingDetectedApp == "Zoom")
        }

        @Test("a call in a meeting app records that app alone with app-only on, and the take is bound to it")
        func callRecordsItsApp() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.meetingDetector.isEnabled = true
                model.settings.meetingCaptureAppOnly = true
                model.installedBundleID = { $0.sorted().first }
                model.meetingDetector.simulateStart(bundleID: "com.microsoft.teams2", host: nil)

                model.startMeetingRecording()

                #expect(model.activeTake?.captureTargets == ["com.microsoft.teams2"])
                #expect(model.activeTake?.callApp == "com.microsoft.teams2")
                #expect(model.activeTake?.sourceAppBundleID == "com.microsoft.teams2")
                #expect(model.pendingCallApp == nil, "the take carries it; the request slot is spent")
                model.cancelCurrentWork()
                await waitUntil { model.activeTake == nil }
                #expect(model.pendingCallApp == nil)
            }
        }

        @Test("a browser call records the whole mix even with app-only on, and wears the browser's icon")
        func browserCallRecordsTheWholeMix() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.meetingDetector.isEnabled = true
                model.settings.meetingCaptureAppOnly = true
                model.installedBundleID = { $0.sorted().first }
                model.meetingDetector.simulateStart(bundleID: "com.google.Chrome", host: "meet.google.com")
                #expect(model.meetingDetectedApp == "Google Meet")

                model.startMeetingRecording()

                #expect(model.activeTake?.captureTargets.isEmpty == true)
                #expect(model.activeTake?.callApp == "com.google.Chrome")
                #expect(model.activeTake?.sourceAppBundleID == "com.google.Chrome")
                model.cancelCurrentWork()
            }
        }

        @Test("with the whole-Mac tap on, a browser call records the browser only with app-only on and once it has played")
        func browserCallWithTheTapOn() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let rows: [(tapOn: Bool, appOnly: Bool, objects: [UInt32], targets: Set<String>)] = [
                    (true, true, [41], ["com.google.Chrome"]),
                    (true, true, [], []),
                    (true, false, [41], []),
                    (false, true, [41], []),
                ]
                for row in rows {
                    let model = makeModel()
                    model.meetingDetector.isEnabled = true
                    model.settings.meetingCaptureAppOnly = row.appOnly
                    model.installedBundleID = { $0.sorted().first }
                    model.takeAppProcessObjects = { _ in row.objects }
                    if row.tapOn { model.defaults.set(true, forKey: WholeMacTap.enabledKey) }
                    model.meetingDetector.simulateStart(bundleID: "com.google.Chrome", host: "meet.google.com")

                    model.startMeetingRecording()

                    #expect(model.activeTake?.captureTargets == row.targets, "\(row)")
                    #expect(model.activeTake?.sourceAppBundleID == "com.google.Chrome")
                    model.cancelCurrentWork()
                    await waitUntil { model.activeTake == nil }
                }
            }
        }

        @Test("Record <app> binds the take to a meeting app and to no browser, and a plain system audio take to nothing")
        func shortcutBindsOnlyMeetingApps() async throws {
            let fixture = try? makeSilentMeetingWAV()
            guard let fixture else { Issue.record("could not write fixture"); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            try await withMocksCleared(.audioSource) {
                await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)

                let model = makeModel()
                model.appIsRunning = { _ in true }
                model.startAppRecording(bundleID: "us.zoom.xos", name: "Zoom")
                #expect(model.activeTake?.callApp == "us.zoom.xos")
                model.cancelCurrentWork()
                await waitUntil { !model.recordingActive }

                model.startAppRecording(bundleID: "com.google.Chrome", name: "Chrome")
                #expect(model.activeTake != nil)
                #expect(model.activeTake?.callApp == nil)
                model.cancelCurrentWork()
                await waitUntil { !model.recordingActive }

                model.startRecording(source: .systemAudio)
                #expect(model.activeTake?.callApp == nil)
                model.cancelCurrentWork()
            }
        }

        @Test("vendor display names map back to every known bundle ID")
        func bundleIDsForAppName() {
            #expect(MeetingDetector.bundleIDs(forAppName: "Zoom") == ["us.zoom.xos"])
            #expect(MeetingDetector.bundleIDs(forAppName: "Webex").count == 3)
            #expect(MeetingDetector.bundleIDs(forAppName: "Nonexistent").isEmpty)
        }

        @Test("live takes get a category-and-date title instead of the temp filename")
        func liveRecordingTitleUsesCategoryAndDate() {
            let date = Date(timeIntervalSince1970: 1_784_452_000)
            let meeting = AppModel.liveRecordingTitle(category: .meeting, endedAt: date)
            let plain = AppModel.liveRecordingTitle(category: .transcription, endedAt: date)

            #expect(meeting.hasPrefix("Meeting "))
            #expect(plain.hasPrefix("Recording "))
            #expect(!meeting.contains("parola-"))
            #expect(meeting.contains(date.formatted(date: .abbreviated, time: .shortened)))
        }

        private func makeSilentMeetingWAV() throws -> URL {
            let sampleRate = 16_000, channels = 1, bytesPerSample = 2
            let frames = Int(Double(sampleRate) * 0.3)
            let dataBytes = frames * channels * bytesPerSample
            var data = Data()
            func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
            func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            ascii("RIFF"); le32(UInt32(36 + dataBytes)); ascii("WAVE")
            ascii("fmt "); le32(16); le16(1); le16(UInt16(channels))
            le32(UInt32(sampleRate)); le32(UInt32(sampleRate * channels * bytesPerSample))
            le16(UInt16(channels * bytesPerSample)); le16(UInt16(bytesPerSample * 8))
            ascii("data"); le32(UInt32(dataBytes))
            data.append(Data(count: dataBytes))
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-meeting-\(UUID().uuidString).wav")
            try data.write(to: url)
            return url
        }
    }
}
