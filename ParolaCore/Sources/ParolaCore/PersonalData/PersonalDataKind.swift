import Foundation

/// A kind of personal data Parola can hide in what leaves it.
public enum PersonalDataKind: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case name
    case phone
    case email
    case address
    case card
    case iban
    case idNumber
    /// A word the person asked to hide always, whatever it is.
    case word

    public var id: String { rawValue }

    /// The kinds a person can leave visible; their own words are hidden whenever hiding is on.
    public static let choices: [PersonalDataKind] = allCases.filter { $0 != .word }

    /// Which kind a stretch of text takes when two are found in it, lowest first.
    var rank: Int {
        switch self {
        case .email: 0
        case .iban: 1
        case .idNumber: 2
        case .card: 3
        case .phone: 4
        case .address: 5
        case .word: 6
        case .name: 7
        }
    }
}

/// What stands in the place of hidden text, such as [PHONE] or [NAME 1], in the app's language.
public struct PersonalDataPlaceholders: Sendable, Hashable {
    private let labels: [PersonalDataKind: String]

    public init(labels: [PersonalDataKind: String]) {
        self.labels = labels
    }

    public static var localized: PersonalDataPlaceholders {
        PersonalDataPlaceholders(labels: [
            .name: String(localized: "NAME"),
            .phone: String(localized: "PHONE"),
            .email: String(localized: "E-MAIL"),
            .address: String(localized: "ADDRESS"),
            .card: String(localized: "CARD"),
            .iban: String(localized: "IBAN"),
            .idNumber: String(localized: "ID NUMBER"),
            .word: String(localized: "HIDDEN"),
        ])
    }

    func label(_ kind: PersonalDataKind) -> String {
        labels[kind] ?? kind.rawValue.uppercased()
    }

    /// `[PHONE]`, `[NAME 2]`, or `[NAME 2b]` for a second way the same name is written.
    func text(_ kind: PersonalDataKind, number: Int? = nil, form: Int = 0) -> String {
        guard let number else { return "[\(label(kind))]" }
        return "[\(label(kind)) \(number)\(Self.formSuffix(form))]"
    }

    /// Nothing for the first form, then b, c … z, aa, ab.
    static func formSuffix(_ form: Int) -> String {
        guard form > 0 else { return "" }
        var left = form
        var suffix = ""
        while left >= 0 {
            suffix = String(UnicodeScalar(UInt8(97 + left % 26))) + suffix
            left = left / 26 - 1
        }
        return suffix
    }
}

/// What to hide: the kinds looked for, the words always hidden and what stands in their place.
public struct PersonalDataRules: Sendable, Hashable {
    public var kinds: Set<PersonalDataKind>
    public var words: [String]
    public var placeholders: PersonalDataPlaceholders

    public init(
        kinds: Set<PersonalDataKind> = Set(PersonalDataKind.choices), words: [String] = [],
        placeholders: PersonalDataPlaceholders = .localized
    ) {
        self.kinds = kinds
        self.words = words
        self.placeholders = placeholders
    }

    /// The words of a typed list, split at commas, semicolons and line ends.
    public static func words(in list: String) -> [String] {
        list.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    func hides(_ kind: PersonalDataKind) -> Bool {
        kind == .word || kinds.contains(kind)
    }
}

/// Where in an export a piece of personal data was found.
public enum PersonalDataPlace: Sendable, Hashable {
    case line(start: Double)
    case speaker
    case translation(start: Double)
    case title
    case fileName
    case summary
    case chapter
    case actionItem
    case note
    case label
    case chat
    case text
}

/// One person, number or address found, however often and in however many ways it is written.
public struct PersonalDataFinding: Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: PersonalDataKind
    /// The words as they were first found.
    public let text: String
    /// What stands in their place.
    public let placeholder: String
    /// Every place it is in, in reading order.
    public let places: [PersonalDataPlace]
}

/// How much was found, for the line that says so.
public struct PersonalDataCount: Sendable, Equatable {
    /// Different findings of each kind; a person mentioned ten times counts once.
    public let byKind: [PersonalDataKind: Int]
    /// False when the system's own list of names couldn't be asked, so only the names Parola knows were looked for.
    public let looksUpNames: Bool

    public init(byKind: [PersonalDataKind: Int] = [:], looksUpNames: Bool = true) {
        self.byKind = byKind
        self.looksUpNames = looksUpNames
    }

    public init(_ findings: [PersonalDataFinding], looksUpNames: Bool) {
        self.init(byKind: findings.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }, looksUpNames: looksUpNames)
    }

    public var total: Int { byKind.values.reduce(0, +) }

    /// The two together; nil when neither hid anything because hiding is off.
    public static func sum(_ one: PersonalDataCount?, _ other: PersonalDataCount?) -> PersonalDataCount? {
        guard let one, let other else { return one ?? other }
        return PersonalDataCount(
            byKind: one.byKind.merging(other.byKind, uniquingKeysWith: +), looksUpNames: one.looksUpNames && other.looksUpNames
        )
    }
}

/// All the text an export, a copy or a delivery can carry. The hidden copy of it is what goes out.
public struct PersonalDataContent: Sendable, Equatable {
    public var transcript: Transcript
    public var title: String?
    public var aiTitle: String?
    public var shortSummary: String?
    public var labels: [String]
    public var takeNotes: [TakeNote]
    /// The notes on lines, keyed by the line's id as the library keeps them.
    public var segmentNotes: [String: String]
    /// Text that belongs to no field, such as an AI answer.
    public var texts: [String]
    /// The texts go to a language model: questions someone typed, and instructions that quote a transcript.
    var isPrompt = false

    public init(
        transcript: Transcript = Transcript(segments: [], language: "", modelName: ""), title: String? = nil, aiTitle: String? = nil,
        shortSummary: String? = nil, labels: [String] = [], takeNotes: [TakeNote] = [], segmentNotes: [String: String] = [:],
        texts: [String] = []
    ) {
        self.transcript = transcript
        self.title = title
        self.aiTitle = aiTitle
        self.shortSummary = shortSummary
        self.labels = labels
        self.takeNotes = takeNotes
        self.segmentNotes = segmentNotes
        self.texts = texts
    }
}
