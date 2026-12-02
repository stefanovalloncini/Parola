import ArgumentParser
import ParolaCore

/// The Export sheet's choices as flags: each one left out keeps what the format writes as standard.
struct ExportFlags: ParsableArguments {
    @Option(help: "Export style. Writes the style's first format unless --format names another of its formats.")
    var style: ExportStyle?

    @Flag(inversion: .prefixedNo, help: "Put each line's start time in front of it (txt, md, html). An html page has them unless --no-timestamps.")
    var timestamps: Bool?

    @Flag(help: "Write each line's end time after its start time (txt, md, html).")
    var endTimestamps: Bool = false

    @Flag(help: "Write the times to the millisecond (txt, md, html).")
    var milliseconds: Bool = false

    @Flag(inversion: .prefixedNo, help: "Name the speaker on each line. On, except in srt and vtt.")
    var speakerNames: Bool?

    @Option(help: "Wrap long subtitle cues into shorter ones (srt, vtt).")
    var captionLength: CaptionLength?

    @Option(help: "The colors of an html page.")
    var htmlTheme: HtmlExportTheme?

    @Option(help: "Merge lines before they are written: speaker-paragraphs joins a speaker's consecutive lines.")
    var grouping: ExportGrouping?

    @Option(help: "With --translate-to, which text to write. Both, where the format can hold two.")
    var content: ExportContent?

    /// --format, or the first format of --style.
    func format(given: ExportFormat?) -> ExportFormat {
        given ?? style?.formats.first ?? .txt
    }

    /// Refuses a flag that would change nothing in the format being written, so a typo'd combination never passes silently.
    func validate(format given: ExportFormat?) throws {
        let format = format(given: given)
        if let style, !style.formats.contains(format) {
            throw ValidationError("--format \(format.rawValue) is a \(ExportStyle.style(for: format).rawValue) format: --style \(style.rawValue) writes \(Self.list(style.formats.map(\.rawValue))).")
        }
        if timestamps == false, endTimestamps || milliseconds {
            throw ValidationError("\(endTimestamps ? "--end-timestamps" : "--milliseconds") needs the timestamps --no-timestamps leaves out.")
        }
        for (flag, field) in givenFields where !format.optionFields.contains(field) {
            let readers = ExportFormat.allCases.filter { $0.optionFields.contains(field) }.map(\.rawValue)
            throw ValidationError("\(flag) changes nothing in \(format.rawValue): it applies to \(Self.list(readers)).")
        }
        if let content, !format.contentChoices.contains(content) {
            throw ValidationError("\(format.rawValue) writes one language: use --content \(Self.list(format.contentChoices.map(\.rawValue), joiner: "or")).")
        }
    }

    /// The export for `format`, with a translated transcript writing both texts wherever the format can hold two.
    func spec(for format: ExportFormat, translated: Bool) -> ExportSpec {
        var spec = ExportSpec.standard(for: format)
        if translated, format.contentChoices.contains(.both) { spec.options.content = .both }
        if let content { spec.options.content = content }
        if let timestamps { spec.options.timestamps = timestamps }
        if endTimestamps || milliseconds { spec.options.timestamps = true }
        if endTimestamps { spec.options.endTimestamps = true }
        if milliseconds { spec.options.milliseconds = true }
        if let speakerNames { spec.options.speakers = speakerNames }
        if let captionLength { spec.options.captionLength = captionLength }
        if let htmlTheme { spec.options.htmlTheme = htmlTheme }
        if let grouping { spec.options.grouping = grouping }
        return spec
    }

    /// The flags typed, as typed, each with the option it sets.
    private var givenFields: [(flag: String, field: ExportOptionField)] {
        var given: [(String, ExportOptionField)] = []
        if let timestamps { given.append((timestamps ? "--timestamps" : "--no-timestamps", .timestamps)) }
        if endTimestamps { given.append(("--end-timestamps", .endTimestamps)) }
        if milliseconds { given.append(("--milliseconds", .milliseconds)) }
        if let speakerNames { given.append((speakerNames ? "--speaker-names" : "--no-speaker-names", .speakers)) }
        if captionLength != nil { given.append(("--caption-length", .captionLength)) }
        if htmlTheme != nil { given.append(("--html-theme", .htmlTheme)) }
        if grouping != nil { given.append(("--grouping", .grouping)) }
        return given
    }

    private static func list(_ items: [String], joiner: String = "and") -> String {
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " \(joiner) " + last
    }
}

extension ExportStyle: ExpressibleByArgument {}
extension CaptionLength: ExpressibleByArgument {}
extension HtmlExportTheme: ExpressibleByArgument {}
extension ExportContent: ExpressibleByArgument {}

/// Typed as `speaker-paragraphs`; the stored spelling is accepted too.
extension ExportGrouping: ExpressibleByArgument {
    public init?(argument: String) {
        guard let match = Self.allCases.first(where: { $0.rawValue == argument || $0.defaultValueDescription == argument }) else {
            return nil
        }
        self = match
    }

    public var defaultValueDescription: String {
        rawValue.reduce(into: "") { out, character in
            if character.isUppercase { out += "-" + character.lowercased() } else { out.append(character) }
        }
    }

    public static var allValueStrings: [String] { allCases.map(\.defaultValueDescription) }

    public static var allValueDescriptions: [String: String] { [:] }
}
