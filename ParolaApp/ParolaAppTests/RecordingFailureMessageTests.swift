import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

@Suite("Recording failure message")
struct RecordingFailureMessageTests {
    private func italianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("a denied system-audio capture shows the localized Screen & System Audio Recording guidance")
    func deniedSystemAudioShowsGuidance() throws {
        let message = AppModel.recordingFailureMessage(
            for: ParolaError.captureUnavailable("ScreenCaptureKit unavailable: declined"),
            source: .systemAudio,
            screenRecordingGranted: false,
            bundle: try italianBundle()
        )
        #expect(message == "Parola ha bisogno del permesso Registrazione schermo e audio di sistema per registrare l'audio di sistema. Apri Impostazioni di Sistema → Privacy e sicurezza → Registrazione schermo e audio di sistema e consenti l'accesso a Parola, poi avvia di nuovo la registrazione.")
    }

    @Test("a whole-system capture refused for Screen Recording offers that pane, not the app-only one")
    func wholeSystemRefusalOffersScreenRecording() {
        let message = AppModel.recordingFailureMessage(
            for: ParolaError.captureUnavailable("ScreenCaptureKit unavailable: declined"),
            source: .systemAudio,
            screenRecordingGranted: false,
            hasCaptureTargets: false
        )
        #expect(message == "Parola needs Screen & System Audio Recording permission to capture system audio. Open System Settings → Privacy & Security → Screen & System Audio Recording and allow Parola, then start recording again.")
        #expect(AppModel.missingPermission(
            for: ParolaError.captureUnavailable("declined"), source: .systemAudio, screenRecordingGranted: false, hasCaptureTargets: false
        ) == .screenRecording)
    }

    @Test("an app-only capture refused System Audio Recording asks for it, not Screen Recording; one macOS hasn't been asked for asks for nothing")
    func appOnlyRefusalAsksForSystemAudioRecording() {
        let failed = ParolaError.captureUnavailable("could not create the audio process tap")
        let message = AppModel.recordingFailureMessage(
            for: failed, source: .systemAudio, screenRecordingGranted: false, hasCaptureTargets: true, systemAudioDenied: true
        )
        #expect(message == SystemAudioDidNotStart.message())
        #expect(AppModel.missingPermission(
            for: failed, source: .systemAudio, screenRecordingGranted: false, hasCaptureTargets: true, systemAudioDenied: true
        ) == .systemAudioRecording)
        #expect(AppModel.missingPermission(
            for: failed, source: .systemAudio, screenRecordingGranted: false, hasCaptureTargets: true, systemAudioDenied: false
        ) == nil)
    }

    @Test("a whole-Mac capture refused System Audio Recording asks for it, never for Screen Recording")
    func wholeMacRefusalAsksForSystemAudioRecording() {
        let refused = ParolaError.captureUnavailable(FixedFailureText.systemAudioRecordingNotAllowed)
        for granted in [false, true] {
            #expect(AppModel.recordingFailureMessage(
                for: refused, source: .systemAudio, screenRecordingGranted: granted, hasCaptureTargets: true
            ) == SystemAudioDidNotStart.message())
            #expect(AppModel.missingPermission(
                for: refused, source: .systemAudio, screenRecordingGranted: granted, hasCaptureTargets: true
            ) == .systemAudioRecording)
        }
    }

    @Test("a declined ScreenCaptureKit start offers the pane even with Screen Recording reading as granted; a tap that failed with System Audio Recording granted asks for no pane")
    func staleGrantAndHardwareFailures() {
        let declined = ParolaError.captureUnavailable(FixedFailureText.systemAudioNotAllowed)
        #expect(AppModel.missingPermission(for: declined, source: .systemAudio, screenRecordingGranted: true) == .screenRecording)
        let tap = ParolaError.captureUnavailable(FixedFailureText.appAudioDidNotStart)
        #expect(AppModel.missingPermission(
            for: tap, source: .systemAudio, screenRecordingGranted: true, hasCaptureTargets: true, systemAudioDenied: false
        ) == nil)
        #expect(AppModel.recordingFailureMessage(
            for: tap, source: .systemAudio, screenRecordingGranted: true, hasCaptureTargets: true, systemAudioDenied: false
        ) == "Parola couldn't start recording that app's audio. Try again.")
    }

    @Test("a model download that failed offline or on a full disk names the model and says so, with no error dump")
    func downloadFailuresNameTheModel() {
        let offline = ModelDownloadFailure.wrapping(URLError(.notConnectedToInternet), model: "openai_whisper-large-v3-v20240930")
        let message = AppModel.transcriptionFailureMessage(for: offline)
        #expect(message.hasPrefix("Parola couldn't download Whisper Large v3 Turbo because the network isn't reachable."))
        #expect(AppModel.offlineMessage(for: offline) == message)
        #expect(AppModel.offlineMessage(for: URLError(.networkConnectionLost)) != nil)
        let full = FailureText.message(for: ModelDownloadFailure.wrapping(CocoaError(.fileWriteOutOfSpace), model: "nvidia_parakeet-tdt-0.6b-v2"))
        #expect(full.hasPrefix("Parola couldn't download Parakeet TDT 0.6B v2 because the disk is full."))
        #expect(FailureText.reason(ParolaError.modelDownloadFailed("openai_whisper-tiny", underlying: FixedFailureText.downloadOffline).description)
            == AppModel.offlineMessage(for: ParolaError.modelDownloadFailed("openai_whisper-tiny", underlying: FixedFailureText.downloadOffline)))
    }

    @Test("the 20s system-audio consent timeout asks for System Audio Recording")
    func consentTimeoutAsksForSystemAudioRecording() {
        let message = AppModel.recordingFailureMessage(for: SystemAudioDidNotStart(), source: .systemAudio, screenRecordingGranted: false)
        #expect(message == SystemAudioDidNotStart.message())
        #expect(AppModel.missingPermission(for: SystemAudioDidNotStart(), source: .systemAudio, screenRecordingGranted: true) == .systemAudioRecording)
    }

    @Test("a whole-system capture failure with Screen Recording already granted keeps the raw reason, asking for no pane")
    func wholeSystemFailureWithScreenRecordingGrantedFallsThrough() {
        let error = ParolaError.captureUnavailable("no display available for system audio capture")
        let message = AppModel.recordingFailureMessage(
            for: error, source: .systemAudio, screenRecordingGranted: true, hasCaptureTargets: false
        )
        #expect(message == error.localizedDescription)
        #expect(AppModel.missingPermission(
            for: error, source: .systemAudio, screenRecordingGranted: true, hasCaptureTargets: false
        ) == nil)
    }

    @Test("a system-audio capture failure with permission granted keeps the raw reason")
    func grantedSystemAudioFallsThrough() {
        let error = ParolaError.captureUnavailable("no display available for system audio capture")
        let message = AppModel.recordingFailureMessage(
            for: error,
            source: .systemAudio,
            screenRecordingGranted: true
        )
        #expect(message == error.localizedDescription)
    }

    @Test("a microphone capture failure is not mapped to the Screen Recording guidance")
    func microphoneFailureFallsThrough() {
        let error = ParolaError.captureUnavailable("boom")
        let message = AppModel.recordingFailureMessage(
            for: error,
            source: .microphone,
            screenRecordingGranted: false
        )
        #expect(message == error.localizedDescription)
    }

    @Test("a non-capture error still localizes through the transcription mapper")
    func nonCaptureErrorDelegates() throws {
        let message = AppModel.recordingFailureMessage(
            for: ParolaError.transcriptionFailed("formato non valido"),
            source: .systemAudio,
            screenRecordingGranted: false,
            bundle: try italianBundle()
        )
        #expect(message == "Trascrizione non riuscita: formato non valido")
    }
}

/// A capture that refuses to start, the way ScreenCaptureKit does without Screen Recording permission.
private struct RefusedCapture: LiveAudioSource {
    func start() async throws { throw ParolaError.captureUnavailable("ScreenCaptureKit unavailable: declined") }
    func prepare() async throws -> URL { URL(fileURLWithPath: "/dev/null") }
    func cancel() async {}
}

@MainActor
@Suite("Refused recording permission")
struct RefusedPermissionTests {
    @Test("a system-audio take refused for Screen Recording offers that pane, and only then")
    func screenRecordingRefusalOffersItsPane() {
        let refused = ParolaError.captureUnavailable("ScreenCaptureKit unavailable: declined")
        #expect(AppModel.missingPermission(for: refused, source: .systemAudio, screenRecordingGranted: false) == .screenRecording)
        #expect(AppModel.missingPermission(for: refused, source: .systemAudio, screenRecordingGranted: true) == nil)
        #expect(AppModel.missingPermission(for: refused, source: .microphone, screenRecordingGranted: false) == nil)
    }

    @Test("a take that couldn't start for want of Screen Recording leaves its Stage a way to the pane")
    func refusedTakeKeepsThePermission() async {
        let model = makeRecordingModel("refused-screen-recording")
        model.settings.useStreaming = false
        model.screenRecordingCheck = { false }
        model.takeCaptureOverride = { _ in RefusedCapture() }

        model.startRecording(source: .systemAudio)

        await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(model.recording?.missingPermission == .screenRecording)
    }

    @Test("a refused non-tap capture keeps the Screen Recording permission even with capture targets")
    func refusedNonTapCaptureKeepsScreenRecordingPermission() async {
        let model = makeRecordingModel("refused-non-tap-with-targets")
        model.settings.useStreaming = false
        model.pendingCaptureBundleIDs = ["us.zoom.xos"]
        model.screenRecordingCheck = { false }
        model.takeCaptureOverride = { _ in RefusedCapture() }

        model.startRecording(source: .systemAudio)

        await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(model.recording?.missingPermission == .screenRecording)
    }
}

/// Holds a step until the test lets it go.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var reached = false

    func wait() async {
        reached = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// A tap on one app that only counts how often a take starts or cancels it.
private final class CountingTap: TargetsGoneReporting {
    private struct Counts {
        var starts = 0
        var cancels = 0
    }

    private let counts = OSAllocatedUnfairLock(initialState: Counts())
    var starts: Int { counts.withLock { $0.starts } }
    var cancels: Int { counts.withLock { $0.cancels } }

    func start() async throws { counts.withLock { $0.starts += 1 } }
    func prepare() async throws -> URL { URL(fileURLWithPath: "/dev/null") }
    func cancel() async { counts.withLock { $0.cancels += 1 } }
    func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async {}
}

@MainActor
@Suite("App-only take consent")
struct AppTapConsentTests {
    @Test("a tap take whose consent answers no fails at start with the System Audio Recording banner, and never starts the tap")
    func deniedConsentNeverStartsTheTap() async {
        let model = makeRecordingModel("tap-consent-denied")
        model.settings.useStreaming = false
        let tap = CountingTap()
        model.takeCaptureOverride = { _ in tap }
        model.takeTapConsentOverride = { false }

        model.startRecording(source: .systemAudio)

        await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(model.recording?.missingPermission == .systemAudioRecording)
        #expect(tap.starts == 0)
    }

    @Test("a whole-Mac take on the tap asks System Audio Recording before its capture reads anything, as a tap on one app does; screen capture doesn't")
    func wholeMacTakeAsksFirst() async {
        let model = makeRecordingModel("whole-mac-consent-denied")
        model.settings.useStreaming = false
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let check = CapturePermissionCheck(
            screenRecordingGranted: { true },
            tapStatus: {
                reads.withLock { $0 += 1 }
                return .denied
            },
            probeTapConsent: {}
        )
        #expect(AppModel.asksTapConsent(before: SystemMixAudioSource(permissions: check)))
        #expect(AppModel.asksTapConsent(before: CountingTap()))
        #expect(!AppModel.asksTapConsent(before: SystemAudioSource()))
        model.takeCaptureOverride = { _ in SystemMixAudioSource(permissions: check) }
        model.takeTapConsentOverride = { false }

        model.startRecording(source: .systemAudio)

        await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(model.recording?.missingPermission == .systemAudioRecording)
        let readsMade = reads.withLock { $0 }
        #expect(readsMade == 0)
    }

    @Test("Stop while the consent dialog is up ends the take at once, and a yes afterwards cancels the tap without starting it")
    func stopDuringConsentStartsNothing() async {
        let model = makeRecordingModel("tap-consent-stop")
        model.settings.useStreaming = false
        let tap = CountingTap()
        let gate = Gate()
        model.takeCaptureOverride = { _ in tap }
        model.takeTapConsentOverride = {
            await gate.wait()
            return true
        }

        model.startRecording(source: .systemAudio)
        await waitUntil { await gate.reached }

        model.stopRecordingAndTranscribe()
        #expect(!model.recordingActive)

        await gate.open()
        await waitUntil { tap.cancels == 1 }
        #expect(tap.starts == 0)
    }
}

@Suite("Microphone access message")
struct MicrophoneAccessMessageTests {
    private func italianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("the microphone-off guidance is localized to Italian")
    func localizedToItalian() throws {
        let message = AppModel.microphoneAccessOffMessage(bundle: try italianBundle())
        #expect(message == "L'accesso al microfono è disattivato. Attivalo in Impostazioni di Sistema → Privacy e sicurezza → Microfono, poi avvia di nuovo la registrazione.")
    }

    @Test("the English guidance uses arrow separators, not chevrons")
    func englishUsesArrowSeparators() {
        let message = AppModel.microphoneAccessOffMessage()
        #expect(message == "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone, then start recording again.")
        #expect(!message.contains("›"))
    }
}
