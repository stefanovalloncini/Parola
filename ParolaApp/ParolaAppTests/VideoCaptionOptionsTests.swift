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

    @Test("size and speaker names default to Medium and off, are remembered, and live in Customization")
    func remembered() {
        let defaults = temporaryDefaults()
        #expect(VideoCaptionsSetting.size(in: defaults) == .medium)
        #expect(VideoCaptionsSetting.speakerNames(in: defaults) == false)
        defaults.set("large", forKey: SettingKey.videoCaptionSize.rawValue)
        defaults.set(true, forKey: SettingKey.videoCaptionSpeakerNames.rawValue)
        #expect(VideoCaptionsSetting.size(in: defaults) == .large)
        #expect(VideoCaptionsSetting.speakerNames(in: defaults))
        defaults.set("huge", forKey: SettingKey.videoCaptionSize.rawValue)
        #expect(VideoCaptionsSetting.size(in: defaults) == .medium)
        #expect(SettingsPaneScope.customization.defaultsKeys.contains("videoCaptionSize"))
        #expect(SettingsPaneScope.customization.defaultsKeys.contains("videoCaptionSpeakerNames"))
    }
}
