import Testing
@testable import Parola

@MainActor
@Suite("Meeting prompt name")
struct ContentSheetsMeetingPromptTests {
    @Test("the live detected name wins over a stale snapshot")
    func detectedNameWins() {
        #expect(MeetingPromptBanner.promptName(detected: "Zoom", snapshot: "") == "Zoom")
    }

    @Test("the snapshot keeps the banner's name while it fades out once detection clears")
    func snapshotFallsThroughOnceDetectionClears() {
        #expect(MeetingPromptBanner.promptName(detected: nil, snapshot: "Zoom") == "Zoom")
    }
}
