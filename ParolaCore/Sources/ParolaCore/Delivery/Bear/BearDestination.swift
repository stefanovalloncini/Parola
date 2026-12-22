import Foundation

/// Creates a note in Bear through its `bear://` URL scheme.
public struct BearDestination: DeliveryDestinationSettings, Codable, Sendable, Equatable {
    public static let kind = DestinationKind.bear
    static let appName = "Bear"
    static let baseURL = "bear://x-callback-url/create"
    /// Past this many characters of encoded URL the transcript is left out; the real limit of the scheme is not documented.
    static let maxURLLength = 32_000

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var autoSend: Bool
    public var categories: Set<EntryCategory>
    public var titleFormat: TitleFormat
    public var body: ObsidianBodyOptions
    public var environment: DeliveryEnvironment = .live

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        autoSend: Bool = false,
        categories: Set<EntryCategory> = Set(EntryCategory.allCases),
        titleFormat: TitleFormat = .title,
        body: ObsidianBodyOptions = ObsidianBodyOptions(),
        environment: DeliveryEnvironment = .live
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.autoSend = autoSend
        self.categories = categories
        self.titleFormat = titleFormat
        self.body = body
        self.environment = environment
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, autoSend, categories, titleFormat, body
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
        try c.encode(body, forKey: .body)
    }

    // MARK: - Delivery

    public func deliver(_ payload: DeliveryPayload) async throws -> DeliveryReceipt {
        do {
            try await environment.localApps.open(createURL(for: payload), app: Self.appName)
        } catch let failure as LocalAppFailure {
            throw DeliveryError.localApp(failure)
        }
        return DeliveryReceipt(destinationID: id, destinationName: name, deliveredAt: Date(), location: nil)
    }

    /// The `create` URL for a payload. A transcript too long for the scheme is replaced by a line saying so.
    public func createURL(for payload: DeliveryPayload) -> URL {
        let title = titleFormat.title(for: payload)
        var url = Self.url(title: title, text: markdown(for: payload, options: body, title: title), labels: payload.labels)
        if url.absoluteString.count > Self.maxURLLength, body.transcript {
            var shorter = body
            shorter.transcript = false
            let text = markdown(for: payload, options: shorter, title: title)
                + "\nThe transcript was left out because it is too long to send to Bear.\n"
            url = Self.url(title: title, text: text, labels: payload.labels)
        }
        return url
    }

    private func markdown(for payload: DeliveryPayload, options: ObsidianBodyOptions, title: String) -> String {
        let noFrontmatter = ObsidianFrontmatterOptions(
            title: false, date: false, duration: false, source: false, language: false,
            model: false, speakers: false, tags: false, summary: false
        )
        return ObsidianNoteRenderer.render(
            payload, options: ObsidianNoteOptions(frontmatter: noFrontmatter, body: options), title: title, heading: false
        )
    }

    /// Bear splits `tags` at commas and writes each one after a "#", so a label loses both.
    private static func tags(_ labels: [String]) -> String {
        labels
            .map { $0.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "#", with: "") }
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: ",")
    }

    private static func url(title: String, text: String, labels: [String]) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encoded(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        let tags = tags(labels)
        let query = "title=\(encoded(title.isEmpty ? "Untitled" : title))&text=\(encoded(text))"
            + (tags.isEmpty ? "" : "&tags=\(encoded(tags))") + "&open_note=no&show_window=no"
        return URL(string: "\(baseURL)?\(query)") ?? URL(string: baseURL)!
    }
}
