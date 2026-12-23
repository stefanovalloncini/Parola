import Foundation

public struct SummaryOptions: Codable, Sendable, Equatable {
    /// What a summary is laid out for.
    public enum Style: String, Codable, Sendable, CaseIterable {
        case standard
        /// What was decided, what stayed open, and who does what by when.
        case meeting
        /// Meeting for an entry recorded as a meeting where two or more people speak, Standard for any other.
        case automatic
    }

    public var style = Style.standard
    public var includeTimestamps = true
    public var includeSpeakers = false
    public var sections = true
    public var bulletPoints = false
    public var actionItems = true
    public var keyPointsOnly = false
    public var outputLanguage: String?
    public var customPrompt: String?

    public init(
        style: Style = .standard,
        includeTimestamps: Bool = true,
        includeSpeakers: Bool = false,
        sections: Bool = true,
        bulletPoints: Bool = false,
        actionItems: Bool = true,
        keyPointsOnly: Bool = false,
        outputLanguage: String? = nil,
        customPrompt: String? = nil
    ) {
        self.style = style
        self.includeTimestamps = includeTimestamps
        self.includeSpeakers = includeSpeakers
        self.sections = sections
        self.bulletPoints = bulletPoints
        self.actionItems = actionItems
        self.keyPointsOnly = keyPointsOnly
        self.outputLanguage = outputLanguage
        self.customPrompt = customPrompt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? .standard
        includeTimestamps = try c.decodeIfPresent(Bool.self, forKey: .includeTimestamps) ?? true
        includeSpeakers = try c.decodeIfPresent(Bool.self, forKey: .includeSpeakers) ?? false
        sections = try c.decodeIfPresent(Bool.self, forKey: .sections) ?? true
        bulletPoints = try c.decodeIfPresent(Bool.self, forKey: .bulletPoints) ?? false
        actionItems = try c.decodeIfPresent(Bool.self, forKey: .actionItems) ?? true
        keyPointsOnly = try c.decodeIfPresent(Bool.self, forKey: .keyPointsOnly) ?? false
        outputLanguage = try c.decodeIfPresent(String.self, forKey: .outputLanguage)
        customPrompt = try c.decodeIfPresent(String.self, forKey: .customPrompt)
    }

    public static let `default` = SummaryOptions()

    /// The same options with Automatic settled for one entry.
    public func settled(for transcript: Transcript, recordedAs category: EntryCategory?) -> SummaryOptions {
        guard style == .automatic else { return self }
        var settled = self
        settled.style = category == .meeting && ReadingScriptBuilder.hasSeveralSpeakers(transcript.segments) ? .meeting : .standard
        return settled
    }

    /// Meeting has a layout of its own and reads who speaks, whatever the switches made for Standard say.
    var laidOut: SummaryOptions {
        guard style == .meeting else { return self }
        var laidOut = withoutLayout
        laidOut.includeSpeakers = true
        return laidOut
    }

    var withoutLayout: SummaryOptions {
        var plain = self
        plain.sections = false
        plain.bulletPoints = false
        plain.keyPointsOnly = false
        return plain
    }
}
