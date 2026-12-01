import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Video caption options")
struct VideoCaptionOptionsTests {
    private let segments = [
        TranscriptSegment(id: 0, start: 0, end: 2, text: "Good morning", speaker: "Anna"),
        TranscriptSegment(id: 1, start: 2, end: 4, text: "Shall we start", speaker: "Anna"),
        TranscriptSegment(id: 2, start: 4, end: 6, text: "Yes please", speaker: "Ben"),
    ]

    @Test("a caption names its speaker only when the speaker changed, and only when asked")
    func speakerNames() {
        #expect(CaptionCues.cue(at: 1, in: segments)?.text == "Good morning")
        #expect(CaptionCues.cue(at: 1, in: segments, speakerNames: true)?.text == "Anna: Good morning")
        #expect(CaptionCues.cue(at: 3, in: segments, speakerNames: true)?.text == "Shall we start")
        #expect(CaptionCues.cue(at: 5, in: segments, speakerNames: true)?.text == "Ben: Yes please")
        #expect(CaptionCues.cue(at: 5, in: segments)?.text == "Yes please")
    }

    @Test("a named caption still keeps to two lines")
    func namedCaptionWraps() {
        let long = TranscriptSegment(
            id: 0, start: 0, end: 4, text: "We should look again at the numbers from the second quarter", speaker: "Anna"
        )
        let cues = CaptionCues.cues(for: long, speakerName: "Anna")
        #expect(cues.first?.text.hasPrefix("Anna: ") == true)
        #expect(cues.allSatisfy { $0.text.split(separator: "\n").count <= 2 })
        #expect(cues.allSatisfy { $0.text.split(separator: "\n").allSatisfy { $0.count <= CaptionCues.lineLength } })
    }

    @Test("Medium is today's size, Small and Large scale it")
    func sizes() {
        for width: CGFloat in [200, 640, 1000, 2400] {
            let today: CGFloat = min(44, max(11, (width * 0.03).rounded()))
            #expect(VideoCaptionsSetting.fontSize(forVideoWidth: width, size: .medium) == today)
        }
        #expect(VideoCaptionsSetting.fontSize(forVideoWidth: 1000, size: .small) == 24)
        #expect(VideoCaptionsSetting.fontSize(forVideoWidth: 1000, size: .medium) == 30)
        #expect(VideoCaptionsSetting.fontSize(forVideoWidth: 1000, size: .large) == 39)
        #expect(VideoCaptionSize.allCases == [.small, .medium, .large])
    }

    @Test("names go on captions only with two speakers or more")
    func namesNeedTwoSpeakers() {
        #expect(CaptionCues.hasSeveralSpeakers(segments))
        let one = [segments[0], segments[1], TranscriptSegment(id: 3, start: 6, end: 7, text: "Unlabelled")]
        #expect(!CaptionCues.hasSeveralSpeakers(one))
    }

    @Test("size and speaker names are kept under their settings keys, with Medium and off as the defaults, in Customization")
    func remembered() {
        #expect(VideoCaptionsSetting.sizeKey == "videoCaptionSize")
        #expect(VideoCaptionsSetting.speakerNamesKey == "videoCaptionSpeakerNames")
        #expect(SettingKey.videoCaptionSize.defaultString == VideoCaptionSize.medium.rawValue)
        #expect(SettingKey.videoCaptionSpeakerNames.defaultBool == false)
        #expect(SettingsPaneScope.customization.defaultsKeys.contains("videoCaptionSize"))
        #expect(SettingsPaneScope.customization.defaultsKeys.contains("videoCaptionSpeakerNames"))
    }

    @Test("the bridge writes size and speaker names where the caption controls read them, and refuses a size it does not know")
    func bridgeWrites() throws {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("caption-bridge"))
        let size = try #require(SettingKey.videoCaptionSize.descriptor.bridge)
        let names = try #require(SettingKey.videoCaptionSpeakerNames.descriptor.bridge)
        try size(model, .string("large"))
        try names(model, .bool(true))
        #expect(defaults.string(forKey: VideoCaptionsSetting.sizeKey) == "large")
        #expect(defaults.bool(forKey: VideoCaptionsSetting.speakerNamesKey))
        #expect(throws: AutomationError.self) { try size(model, .string("huge")) }
        #expect(defaults.string(forKey: VideoCaptionsSetting.sizeKey) == "large")
    }
}
