import Testing
@testable import ParolaCore

@Suite("System audio recording permission")
struct SystemAudioRecordingPermissionTests {
    @Test("preflight raw values map to statuses")
    func preflightMapping() {
        #expect(SystemAudioRecordingPermission.status(fromPreflight: 0) == .granted)
        #expect(SystemAudioRecordingPermission.status(fromPreflight: 1) == .denied)
        #expect(SystemAudioRecordingPermission.status(fromPreflight: 2) == .undetermined)
    }

    @Test("unrecognized raw values fall back to undetermined")
    func unknownRawValue() {
        #expect(SystemAudioRecordingPermission.status(fromPreflight: -1) == .undetermined)
        #expect(SystemAudioRecordingPermission.status(fromPreflight: 99) == .undetermined)
    }

    @Test("a Screen & System Audio Recording grant lets the tap run whatever System Audio Recording Only says")
    func screenGrantCounts() {
        typealias Reading = SystemAudioRecordingPermission.Reading
        #expect(Reading(audioCapture: 2, screenCapture: 0).status == .granted)
        #expect(Reading(audioCapture: 1, screenCapture: 0).status == .granted)
        #expect(Reading(audioCapture: 0, screenCapture: 2).status == .granted)
        #expect(Reading(audioCapture: 2, screenCapture: 1).status == .undetermined)
        #expect(Reading(audioCapture: 1, screenCapture: 2).status == .denied)
        #expect(Reading(audioCapture: nil, screenCapture: nil).status == .undetermined)
        #expect(Reading(audioCapture: 2, screenCapture: 0).logToken == "granted (audio 2, screen 0)")
    }

    @Test("current returns a status without prompting", .timeLimit(.minutes(1)))
    func currentReadsQuietly() {
        #expect(SystemAudioRecordingPermission.current() == SystemAudioRecordingPermission.read().status)
    }
}
