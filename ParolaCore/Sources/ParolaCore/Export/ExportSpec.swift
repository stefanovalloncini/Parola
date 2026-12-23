import Foundation

/// The three shapes an export can take. A style owns the formats that can render it.
public enum ExportStyle: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case transcript
    case subtitles
    case segments

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .transcript: return "Transcript"
        case .subtitles: return "Subtitles"
        case .segments: return "Segments"
        }
    }

    public var formats: [ExportFormat] {
        switch self {
        case .transcript: return [.txt, .md, .html, .docx, .pdf, .fcpxml, .dote]
        case .subtitles: return [.srt, .vtt, .lrc, .avid]
        case .segments: return [.json, .jsonl, .csv, .tsv]
        }
    }

    public static func style(for format: ExportFormat) -> ExportStyle {
        allCases.first { $0.formats.contains(format) } ?? .transcript
    }
}

/// How segments are batched before a format renders them.
public enum ExportGrouping: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case none
    case speakerParagraphs
    case sentences
    case words

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Segment per line"
        case .speakerParagraphs: return "Paragraph per speaker"
        case .sentences: return "Sentence per line"
        case .words: return "Word per line"
        }
    }

    /// Cuts segments apart rather than joining them.
    var splits: Bool { self == .sentences || self == .words }

    /// The segments in the order they would merge, one array per resulting segment.
    func runs(of segments: [TranscriptSegment]) -> [[TranscriptSegment]] {
        guard self == .speakerParagraphs else { return segments.map { [$0] } }
        var runs: [[TranscriptSegment]] = []
        for segment in segments {
            if let last = runs.last?.last,
               Format.presentationSpeakerLabel(last.speaker) == Format.presentationSpeakerLabel(segment.speaker) {
                runs[runs.count - 1].append(segment)
            } else {
                runs.append([segment])
            }
        }
        return runs
    }

    /// Merges runs of segments that share a speaker into one segment, keeping the first start and the last end.
    public func apply(to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        apply(to: segments, translation: [:]).segments
    }

    /// The same merge, carrying a translation along: a merged run's translations join with a space,
    /// exactly as its texts do.
    public func apply(
        to segments: [TranscriptSegment], translation: [Int: String], paragraphBreaks: Bool = true
    ) -> (segments: [TranscriptSegment], translation: [Int: String]) {
        if splits {
            return ExportPieces.split(segments, translation: translation, byWord: self == .words, paragraphBreaks: paragraphBreaks)
        }
        guard self == .speakerParagraphs, let first = segments.first else { return (segments, translation) }
        var merged: [TranscriptSegment] = []
        var mergedTranslation = translation
        var run = SpeakerRun(head: first, label: Format.presentationSpeakerLabel(first.speaker), translation: translation)
        for segment in segments.dropFirst() {
            let label = Format.presentationSpeakerLabel(segment.speaker)
            if label == run.label {
                run.absorb(segment, translation: &mergedTranslation)
                continue
            }
            merged.append(run.merged(into: &mergedTranslation))
            run = SpeakerRun(head: segment, label: label, translation: mergedTranslation)
        }
        merged.append(run.merged(into: &mergedTranslation))
        return (merged, mergedTranslation)
    }
}

/// One speaker's consecutive segments, gathered in order and written out once when the speaker changes.
private struct SpeakerRun {
    let label: String?
    private var head: TranscriptSegment
    private var texts: [String]
    private var translations: [String]
    private var end: Double
    private var words: [WordTiming]?
    private var isMerged = false

    init(head: TranscriptSegment, label: String?, translation: [Int: String]) {
        self.head = head
        self.label = label
        texts = Self.trimmed(head.text).map { [$0] } ?? []
        translations = translation[head.id].flatMap(Self.trimmed).map { [$0] } ?? []
        end = head.end
        words = head.words
    }

    mutating func absorb(_ segment: TranscriptSegment, translation: inout [Int: String]) {
        isMerged = true
        if let text = Self.trimmed(segment.text) { texts.append(text) }
        if let text = translation.removeValue(forKey: segment.id).flatMap(Self.trimmed) { translations.append(text) }
        end = max(end, segment.end)
        // Half a run's word timings would read as the whole merged segment's; keep them only when every member has them.
        if words != nil, let tail = segment.words {
            words?.append(contentsOf: tail)
        } else {
            words = nil
        }
    }

    /// A lone segment goes out untouched; a merged one joins its members' texts and translations as their script spaces them.
    func merged(into translation: inout [Int: String]) -> TranscriptSegment {
        guard isMerged else { return head }
        var out = head
        out.text = ScriptSpacing.joined(texts)
        out.end = end
        out.words = words
        if translations.isEmpty {
            translation.removeValue(forKey: head.id)
        } else {
            translation[head.id] = ScriptSpacing.joined(translations)
        }
        return out
    }

    private static func trimmed(_ text: String) -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }
}

/// Which language of a translated transcript an export writes.
public enum ExportContent: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case original
    case translation
    case both

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Original"
        case .translation: return "Translation"
        case .both: return "Original and translation"
        }
    }
}

/// One field of ``ExportOptions``. A format lists the ones it reads so the Export sheet
/// only offers what changes the output.
public enum ExportOptionField: String, Sendable, Hashable, CaseIterable, Identifiable {
    case timestamps
    case endTimestamps
    case milliseconds
    case speakers
    case captionLength
    case htmlTheme
    case grouping
    case frameRate
    case mediaTimecode
    case startOffset

    public var id: String { rawValue }
}

public extension ExportFormat {
    /// The languages this format can write: a Final Cut caption and a DOTE line carry one text, so they have no "both".
    var contentChoices: [ExportContent] {
        self == .fcpxml || self == .dote ? [.original, .translation] : ExportContent.allCases
    }

    var optionFields: [ExportOptionField] {
        switch self {
        case .txt, .md:
            return [.timestamps, .endTimestamps, .milliseconds, .speakers, .grouping, .mediaTimecode, .startOffset]
        case .html:
            return [.timestamps, .endTimestamps, .milliseconds, .speakers, .htmlTheme, .grouping, .mediaTimecode, .startOffset]
        case .docx, .pdf:
            return [.speakers, .grouping]
        case .srt, .vtt:
            return [.speakers, .captionLength, .grouping, .mediaTimecode, .startOffset]
        case .avid:
            return [.speakers, .captionLength, .grouping, .frameRate, .mediaTimecode, .startOffset]
        case .json, .jsonl, .csv, .tsv, .lrc, .dote:
            return [.grouping, .mediaTimecode, .startOffset]
        case .fcpxml:
            return [.grouping]
        }
    }
}

/// Everything the formats can be told about an export. Each format reads the fields that apply to it.
public struct ExportOptions: Sendable, Codable, Hashable {
    public var timestamps: Bool
    public var endTimestamps: Bool
    public var milliseconds: Bool
    public var speakers: Bool
    public var captionLength: CaptionLength
    public var htmlTheme: HtmlExportTheme
    public var grouping: ExportGrouping
    public var content: ExportContent
    public var favoritesOnly: Bool
    /// The frames per second a timecode with frames counts at.
    public var frameRate: Double
    /// The frame rates a timecode can count at, as video is shot and edited.
    public static let frameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
    /// Seconds added to every time the export writes.
    public var startOffset: Double
    /// Times count from the timecode the source video starts at, when the transcript has one.
    public var startsAtMediaTimecode: Bool
    /// The heading of a Markdown, HTML, PDF or Final Cut export; without one it comes from the transcript's source. Never saved.
    public var documentTitle: String?
    /// The lines written about the recording, which a Markdown export lists after the transcript. Never saved.
    public var takeNotes: [TakeNote] = []
    /// The findings the person looked at and left as they are, for an export with personal data hidden. Never saved.
    public var leavesFindings: Set<PersonalDataFinding.ID> = []

    private enum CodingKeys: String, CodingKey {
        case timestamps, endTimestamps, milliseconds, speakers, captionLength, htmlTheme, grouping, content, favoritesOnly
        case frameRate, startOffset, startsAtMediaTimecode
    }

    public init(
        timestamps: Bool = false,
        endTimestamps: Bool = false,
        milliseconds: Bool = false,
        speakers: Bool = true,
        captionLength: CaptionLength = .none,
        htmlTheme: HtmlExportTheme = .light,
        grouping: ExportGrouping = .none,
        content: ExportContent = .original,
        favoritesOnly: Bool = false,
        frameRate: Double = 30,
        startOffset: Double = 0,
        startsAtMediaTimecode: Bool = false
    ) {
        self.timestamps = timestamps
        self.endTimestamps = endTimestamps
        self.milliseconds = milliseconds
        self.speakers = speakers
        self.captionLength = captionLength
        self.htmlTheme = htmlTheme
        self.grouping = grouping
        self.content = content
        self.favoritesOnly = favoritesOnly
        self.frameRate = frameRate
        self.startOffset = startOffset
        self.startsAtMediaTimecode = startsAtMediaTimecode
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamps = try c.decodeIfPresent(Bool.self, forKey: .timestamps) ?? false
        endTimestamps = try c.decodeIfPresent(Bool.self, forKey: .endTimestamps) ?? false
        milliseconds = try c.decodeIfPresent(Bool.self, forKey: .milliseconds) ?? false
        speakers = try c.decodeIfPresent(Bool.self, forKey: .speakers) ?? true
        captionLength = try c.decodeIfPresent(CaptionLength.self, forKey: .captionLength) ?? .none
        htmlTheme = try c.decodeIfPresent(HtmlExportTheme.self, forKey: .htmlTheme) ?? .light
        grouping = try c.decodeIfPresent(ExportGrouping.self, forKey: .grouping) ?? .none
        content = try c.decodeIfPresent(ExportContent.self, forKey: .content) ?? .original
        favoritesOnly = try c.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? false
        frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate) ?? 30
        startOffset = try c.decodeIfPresent(Double.self, forKey: .startOffset) ?? 0
        startsAtMediaTimecode = try c.decodeIfPresent(Bool.self, forKey: .startsAtMediaTimecode) ?? false
    }

    /// The same options with everything this format ignores reset to that format's standard, so a
    /// spec never carries a field the export cannot honour.
    func masked(to format: ExportFormat) -> ExportOptions {
        var out = ExportSpec.standard(for: format).options
        out.content = format.contentChoices.contains(content) ? content : .translation
        out.favoritesOnly = favoritesOnly
        out.documentTitle = documentTitle
        out.takeNotes = takeNotes
        for field in format.optionFields {
            switch field {
            case .timestamps: out.timestamps = timestamps
            case .endTimestamps: out.endTimestamps = endTimestamps
            case .milliseconds: out.milliseconds = milliseconds
            case .speakers: out.speakers = speakers
            case .captionLength: out.captionLength = captionLength
            case .htmlTheme: out.htmlTheme = htmlTheme
            case .grouping: out.grouping = grouping
            case .frameRate: out.frameRate = frameRate
            case .mediaTimecode: out.startsAtMediaTimecode = startsAtMediaTimecode
            case .startOffset: out.startOffset = startOffset
            }
        }
        return out
    }

    /// The stamp a text format puts in front of a segment, or nil when timestamps are off.
    public func timestampLabel(start: Double, end: Double) -> String? {
        guard timestamps else { return nil }
        guard endTimestamps else { return clock(start) }
        return "\(clock(start)) → \(clock(end))"
    }

    private func clock(_ seconds: Double) -> String {
        milliseconds
            ? Format.subtitleTimestamp(seconds, msSeparator: ".")
            : Format.timestampHHMMSS(seconds)
    }
}

/// One export, fully described: what to render, in which format, with which options.
public struct ExportSpec: Sendable, Codable, Hashable {
    public var style: ExportStyle
    public var format: ExportFormat
    public var options: ExportOptions

    public init(style: ExportStyle, format: ExportFormat, options: ExportOptions = ExportOptions()) {
        self.style = style
        self.format = format
        self.options = options
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(ExportFormat.self, forKey: .format)
        style = try c.decodeIfPresent(ExportStyle.self, forKey: .style) ?? ExportStyle.style(for: format)
        options = try c.decodeIfPresent(ExportOptions.self, forKey: .options) ?? ExportSpec.standard(for: format).options
    }

    /// What a format exports as when nothing has been configured.
    public static func standard(for format: ExportFormat) -> ExportSpec {
        var options = ExportOptions()
        // HTML has always carried timestamps, and a subtitle cue has always left the speaker out.
        options.timestamps = format == .html
        options.speakers = !(format == .srt || format == .vtt || format == .avid)
        return ExportSpec(style: ExportStyle.style(for: format), format: format, options: options)
    }

    /// The same export in another format: it moves to that format's style and drops the options that format ignores.
    public func changing(format newFormat: ExportFormat) -> ExportSpec {
        ExportSpec(
            style: ExportStyle.style(for: newFormat),
            format: newFormat,
            options: options.masked(to: newFormat)
        )
    }

    /// The same options rendered by the first format of another style.
    public func changing(style newStyle: ExportStyle) -> ExportSpec {
        guard !newStyle.formats.contains(format), let first = newStyle.formats.first else {
            return changing(format: format)
        }
        return changing(format: first)
    }

    /// The transcript this export covers: all of it, or only the favorite segments with their own times.
    public func covering(_ transcript: Transcript, favorites: Set<Int>) -> Transcript {
        guard options.favoritesOnly else { return transcript }
        var out = transcript
        out.segments = transcript.segments.filter { favorites.contains($0.id) }
        if var translation = out.translation {
            translation.segments = translation.segments.filter { favorites.contains($0.key) }
            out.translation = translation
        }
        return out
    }

    /// The hidden copy of what this export writes, with its own title and notes, and what was found in it. `whole` is what a search of the
    /// whole transcript found, for an export of part of it.
    public func hidingPersonalData(
        in transcript: Transcript, with finder: PersonalDataFinder, after whole: PersonalDataMask? = nil
    ) async -> (spec: ExportSpec, transcript: Transcript, search: PersonalDataSearch) {
        let written = carried(transcript)
        let search = await finder.search(PersonalDataContent(
            transcript: written, title: options.documentTitle, takeNotes: format == .md && !options.favoritesOnly ? options.takeNotes : []
        ), after: whole)
        let (spec, hidden) = hiding(written, with: search.mask(leaving: options.leavesFindings))
        return (spec, hidden, search)
    }

    /// The same copy from a search made before, so a preview needn't look again when a finding is left or hidden.
    public func hiding(_ transcript: Transcript, with mask: PersonalDataMask) -> (spec: ExportSpec, transcript: Transcript) {
        var spec = self
        spec.options.documentTitle = options.documentTitle.map(mask.hiding(name:))
        spec.options.takeNotes = mask.hiding(options.takeNotes)
        return (spec, mask.hiding(carried(transcript)))
    }

    /// The transcript without what this format leaves out, so a review lists only what goes out.
    private func carried(_ transcript: Transcript) -> Transcript {
        var out = transcript
        out.chatHistory = nil
        out.actionItems = nil
        out.otherTranslations = nil
        if resolvedContent == .original { out.translation = nil }
        guard format != .json else { return out }
        out.chapters = format == .md || format == .fcpxml ? transcript.chapterList : []
        out.summary = nil
        return out
    }

    /// The transcript as this spec's format sees it: segments grouped, and the text swapped for the
    /// translation when that is what the export writes.
    func prepared(_ transcript: Transcript) -> Transcript {
        var out = transcript
        let content = resolvedContent
        var segments = transcript.segments
        var translation = content == .original ? [:] : (transcript.translation?.segments ?? [:])
        // A translation alone is cut into its own sentences and words, so it takes the place of the text first.
        if content == .translation, options.grouping.splits {
            segments = segments.map { Self.translated($0, translation) }
            translation = [:]
        }
        let grouped = options.grouping.apply(
            to: segments, translation: translation, paragraphBreaks: ExportStyle.style(for: format) != .subtitles
        )
        out.segments = grouped.segments
        switch content {
        case .original:
            out.translation = nil
        case .translation:
            out.segments = out.segments.map { Self.translated($0, grouped.translation) }
            out.translation = nil
        case .both:
            out.translation = transcript.translation.map {
                var translation = $0
                translation.segments = grouped.translation
                return translation
            }
        }
        return shifted(out)
    }

    private static func translated(_ segment: TranscriptSegment, _ translation: [Int: String]) -> TranscriptSegment {
        guard let translated = translation[segment.id] else { return segment }
        var segment = segment
        segment.text = translated
        // The word timings belong to the original wording; they would mislabel the translation.
        segment.words = nil
        return segment
    }

    /// The transcript with every time moved to where this export starts its clock; the media's length stays as it is.
    private func shifted(_ transcript: Transcript) -> Transcript {
        let shift = clockShift(for: transcript)
        guard shift != 0 else { return transcript }
        var out = transcript
        out.segments = transcript.segments.map { segment in
            var segment = segment
            segment.start += shift
            segment.end += shift
            segment.words = segment.words?.map { word in
                var word = word
                word.start += shift
                word.end += shift
                return word
            }
            return segment
        }
        let chapters = transcript.chapterList
        if !chapters.isEmpty {
            out.chapters = chapters.map { Chapter(id: $0.id, title: $0.title, start: $0.start + shift) }
        }
        return out
    }

    /// Seconds this export adds to every time it writes.
    func clockShift(for transcript: Transcript) -> Double {
        let shift = options.startOffset + (options.startsAtMediaTimecode ? transcript.mediaTimecode ?? 0 : 0)
        return shift.isFinite ? shift : 0
    }

    /// A Final Cut caption and a DOTE line carry one text, so they read "both" as the translation.
    var resolvedContent: ExportContent {
        options.content == .both && !format.contentChoices.contains(.both) ? .translation : options.content
    }

    /// The spec to render when this one produces bytes no reader can show: docx and pdf preview as text.
    public var textRendering: ExportSpec {
        guard format == .docx || format == .pdf else { return self }
        return changing(format: .txt)
    }
}

/// A named export the user can repeat: from the Export As menu, an auto-export rule or a batch run.
public struct ExportPreset: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var spec: ExportSpec
    public var isBuiltIn: Bool

    public init(id: UUID = UUID(), name: String, spec: ExportSpec, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.spec = spec
        self.isBuiltIn = isBuiltIn
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        spec = try c.decode(ExportSpec.self, forKey: .spec)
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }
}

public extension ExportPreset {
    static let builtIns: [ExportPreset] = [
        ExportPreset(
            id: defaultID(for: .txt),
            name: "Transcript (.txt)",
            spec: .standard(for: .txt),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .md),
            name: "Transcript (.md)",
            spec: .standard(for: .md),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .srt),
            name: "Subtitles (.srt)",
            spec: .standard(for: .srt),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .vtt),
            name: "Subtitles (.vtt)",
            spec: .standard(for: .vtt),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .json),
            name: "Segments (.json)",
            spec: .standard(for: .json),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .docx),
            name: "Word (.docx)",
            spec: .standard(for: .docx),
            isBuiltIn: true
        ),
        ExportPreset(
            id: defaultID(for: .pdf),
            name: "PDF",
            spec: .standard(for: .pdf),
            isBuiltIn: true
        ),
    ]

    /// The built-in preset that renders this format, if one does.
    static func builtIn(for format: ExportFormat) -> ExportPreset? {
        builtIns.first { $0.spec.format == format }
    }

    /// The fixed id every format's preset keeps across versions, so a saved rule survives an upgrade.
    static func defaultID(for format: ExportFormat) -> UUID {
        switch format {
        case .txt:    return uuid(1)
        case .md:     return uuid(2)
        case .srt:    return uuid(3)
        case .vtt:    return uuid(4)
        case .json:   return uuid(5)
        case .docx:   return uuid(6)
        case .pdf:    return uuid(7)
        case .html:   return uuid(8)
        case .csv:    return uuid(9)
        case .tsv:    return uuid(10)
        case .jsonl:  return uuid(11)
        case .fcpxml: return uuid(12)
        case .lrc:    return uuid(13)
        case .dote:   return uuid(14)
        case .avid:   return uuid(15)
        }
    }

    /// The preset a format exports with: the built-in where there is one, else a plain preset the user can delete.
    static func formatPreset(for format: ExportFormat) -> ExportPreset {
        if let builtIn = builtIn(for: format) { return builtIn }
        return ExportPreset(
            id: defaultID(for: format),
            name: format.displayName,
            spec: .standard(for: format),
            isBuiltIn: false
        )
    }

    /// The format preset with this id, for putting back a preset a saved rule still points at.
    static func formatPreset(id: UUID) -> ExportPreset? {
        guard let format = ExportFormat.allCases.first(where: { defaultID(for: $0) == id }) else { return nil }
        return formatPreset(for: format)
    }

    /// One preset per export format, the seven built-ins included.
    static var formatPresets: [ExportPreset] { ExportFormat.allCases.map { formatPreset(for: $0) } }

    private static func uuid(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "E0000000-0000-0000-0000-%012d", index))!
    }
}
