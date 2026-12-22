import Foundation

/// What goes into Apple Notes for one transcript.
public struct AppleNotesNote: Sendable, Equatable {
    public var folder: String
    public var html: String

    /// The error number the script ends with when Notes didn't answer the request for the note itself; a timeout before that made no note.
    public static let unansweredErrorNumber = 9000

    /// The AppleScript that adds the note, making the folder first when it is missing.
    public var script: String {
        let folder = Self.literal(folder)
        return """
        tell application "Notes"
        \tset folderName to \(folder)
        \tif not (exists folder folderName) then make new folder with properties {name:folderName}
        \ttry
        \t\tmake new note at folder folderName with properties {body:\(Self.literal(html))}
        \ton error number -1712
        \t\terror "Notes didn't answer" number \(Self.unansweredErrorNumber)
        \tend try
        end tell
        """
    }

    static func literal(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

/// Adds a note to a folder of Apple Notes through Apple Events.
public struct AppleNotesDestination: DeliveryDestinationSettings, Codable, Sendable, Equatable {
    public static let kind = DestinationKind.appleNotes
    public static let defaultFolder = "Parola"
    static let appName = "Notes"

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var autoSend: Bool
    public var categories: Set<EntryCategory>
    public var titleFormat: TitleFormat
    public var folder: String
    public var body: ObsidianBodyOptions
    public var environment: DeliveryEnvironment = .live

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        autoSend: Bool = false,
        categories: Set<EntryCategory> = Set(EntryCategory.allCases),
        titleFormat: TitleFormat = .title,
        folder: String = AppleNotesDestination.defaultFolder,
        body: ObsidianBodyOptions = ObsidianBodyOptions(),
        environment: DeliveryEnvironment = .live
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.autoSend = autoSend
        self.categories = categories
        self.titleFormat = titleFormat
        self.folder = folder
        self.body = body
        self.environment = environment
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, autoSend, categories, titleFormat, folder, body
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        autoSend = try c.decodeIfPresent(Bool.self, forKey: .autoSend) ?? false
        let rawCategories = try c.decodeIfPresent([String].self, forKey: .categories)
        categories = rawCategories.map { Set($0.compactMap(EntryCategory.init(rawValue:))) }
            ?? Set(EntryCategory.allCases)
        titleFormat = try c.decodeIfPresent(TitleFormat.self, forKey: .titleFormat) ?? .title
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? Self.defaultFolder
        body = try c.decodeIfPresent(ObsidianBodyOptions.self, forKey: .body) ?? ObsidianBodyOptions()
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(autoSend, forKey: .autoSend)
        try c.encode(categories.map(\.rawValue).sorted(), forKey: .categories)
        try c.encode(titleFormat, forKey: .titleFormat)
        try c.encode(folder, forKey: .folder)
        try c.encode(body, forKey: .body)
    }

    // MARK: - Delivery

    public func deliver(_ payload: DeliveryPayload) async throws -> DeliveryReceipt {
        do {
            try await environment.localApps.runScript(note(for: payload).script, app: Self.appName)
        } catch let failure as LocalAppFailure {
            throw DeliveryError.localApp(failure)
        }
        return DeliveryReceipt(destinationID: id, destinationName: name, deliveredAt: Date(), location: nil)
    }

    public func note(for payload: DeliveryPayload) -> AppleNotesNote {
        let title = titleFormat.title(for: payload)
        let noFrontmatter = ObsidianFrontmatterOptions(
            title: false, date: false, duration: false, source: false, language: false,
            model: false, speakers: false, tags: false, summary: false
        )
        let markdown = ObsidianNoteRenderer.render(
            payload, options: ObsidianNoteOptions(frontmatter: noFrontmatter, body: body), title: title
        )
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppleNotesNote(folder: trimmed.isEmpty ? Self.defaultFolder : trimmed, html: NoteHTML.render(markdown))
    }
}

/// Turns the Markdown a note is rendered in into the HTML Apple Notes takes: headings, bullets, bold, italic, paragraphs.
enum NoteHTML {
    static func render(_ markdown: String) -> String {
        var out: [String] = []
        var bullets: [String] = []
        func flushBullets() {
            guard !bullets.isEmpty else { return }
            out.append("<ul>" + bullets.map { "<li>\($0)</li>" }.joined() + "</ul>")
            bullets = []
        }
        for line in markdown.split(whereSeparator: \.isNewline).map(String.init) {
            if let item = strip(line, prefix: "- [ ] ") ?? strip(line, prefix: "- ") {
                bullets.append(inline(item))
                continue
            }
            flushBullets()
            if let text = strip(line, prefix: "### ") {
                out.append("<h3>\(inline(text))</h3>")
            } else if let text = strip(line, prefix: "## ") {
                out.append("<h2>\(inline(text))</h2>")
            } else if let text = strip(line, prefix: "# ") {
                out.append("<h1>\(inline(text))</h1>")
            } else {
                out.append("<p>\(inline(line))</p>")
            }
        }
        flushBullets()
        return out.joined()
    }

    private static func strip(_ line: String, prefix: String) -> String? {
        line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
    }

    private static func inline(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return escaped
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
            .replacingOccurrences(of: #"\*\[([^\]]+)\]\*"#, with: "<i>[$1]</i>", options: .regularExpression)
    }
}
