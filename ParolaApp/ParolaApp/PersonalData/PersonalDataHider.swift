import AppKit
import Foundation
import ParolaCore

/// What hiding personal data reads of the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol PersonalDataSource: AnyObject {
    var settings: UserSettings { get }
    var managedConfiguration: ManagedConfiguration { get }
    var peopleController: PeopleController { get }
    var libraryEntries: [LibraryEntry] { get }
    var transcript: Transcript? { get }
}

extension AppModel: PersonalDataSource {}

/// The one place that knows whether personal data is hidden in what leaves the app, and makes the hidden copy. The transcript in the
/// library is never changed.
@MainActor
struct PersonalDataHider {
    /// What goes out, and how much is hidden in it; nil while hiding is off.
    struct Outgoing: Sendable {
        var content: PersonalDataContent
        var count: PersonalDataCount?

        var transcript: Transcript { content.transcript }
        var title: String { content.title ?? "" }
    }

    private let source: any PersonalDataSource

    init(_ source: any PersonalDataSource) {
        self.source = source
    }

    // MARK: - The setting

    var isManaged: Bool { source.managedConfiguration.hidePersonalData }
    var isOn: Bool { isManaged || source.settings.hidesPersonalData }

    var isOnlineManaged: Bool { source.managedConfiguration.hidePersonalDataFromOnlineAI }
    var hidesOnline: Bool { isOnlineManaged || source.settings.hidesPersonalDataOnline }

    /// An administrator's policy hides every kind; a person can leave some visible.
    private func rules(managed: Bool) -> PersonalDataRules {
        let left = managed ? [] : source.settings.personalDataLeftKinds
        return PersonalDataRules(
            kinds: Set(PersonalDataKind.choices).subtracting(left), words: PersonalDataRules.words(in: source.settings.personalDataWords)
        )
    }

    /// Everyone Parola has a name for: the people directory, the speakers named in any transcript and the guests of any meeting.
    private var knownNames: [String] {
        var names = Set(source.peopleController.people.map(\.name))
        names.formUnion(source.transcript?.uniqueSpeakers ?? [])
        for entry in source.libraryEntries {
            names.formUnion(entry.speakerAssignments.keys)
            names.formUnion(entry.speakerCandidates.map(\.name))
            names.formUnion(entry.manifest.conversationSpeakers ?? [])
        }
        return names.sorted()
    }

    /// Looks for what to hide in what leaves the app; nil while hiding is off.
    var finder: PersonalDataFinder? { isOn ? readyFinder : nil }

    /// The same whatever the switch says now, for a send that was asked for while it was on.
    var readyFinder: PersonalDataFinder { PersonalDataFinder(rules: rules(managed: isManaged), people: knownNames) }

    /// What a save that carries the voices or the whole entry says while hiding is on; nil while it is off.
    var notHiddenNote: String? { isOn ? PersonalDataText.notHidden() : nil }

    /// What is hidden from online services; nil while that is off.
    var onlineRules: PersonalDataRules? { hidesOnline ? rules(managed: isOnlineManaged) : nil }

    /// Hides personal data in one exchange with an online service; nil while that is off.
    func onlineExchange() -> PersonalDataExchange? {
        onlineRules.map { PersonalDataExchange(rules: $0, people: knownNames) }
    }

    // MARK: - Hidden copies

    func outgoing(_ content: PersonalDataContent) async -> Outgoing {
        guard let finder else { return Outgoing(content: content) }
        let search = await finder.search(content)
        let hidden = await Task.detached(priority: .userInitiated) { search.mask().hiding(content) }.value
        return Outgoing(content: hidden, count: search.count())
    }

    func outgoing(_ transcript: Transcript, title: String? = nil) async -> Outgoing {
        await outgoing(PersonalDataContent(transcript: transcript, title: title))
    }

    /// A text on its own, such as a summary or an AI answer.
    func outgoing(text: String) async -> (text: String, count: PersonalDataCount?) {
        let hidden = await outgoing(PersonalDataContent(texts: [text]))
        return (hidden.content.texts.first ?? text, hidden.count)
    }

    /// What an export writes and how: the spec with its own title and notes hidden, and the transcript.
    func outgoing(_ transcript: Transcript, as spec: ExportSpec) async -> (spec: ExportSpec, transcript: Transcript, count: PersonalDataCount?) {
        guard let finder else { return (spec, transcript, nil) }
        let hidden = await spec.hidingPersonalData(in: transcript, with: finder)
        return (hidden.spec, hidden.transcript, hidden.search.count(leaving: spec.options.leavesFindings))
    }

    // MARK: - Copying

    /// Copies a text of the app's own, and says how much was hidden in it.
    @discardableResult
    static func copy(_ text: String, from model: AppModel, to pasteboard: NSPasteboard = .general) -> Task<Void, Never> {
        let hider = PersonalDataHider(model)
        guard hider.isOn else {
            TranscriptPasteboard.write(text, to: pasteboard)
            return Task {}
        }
        return Task {
            let hidden = await hider.outgoing(text: text)
            TranscriptPasteboard.write(hidden.text, to: pasteboard)
            note(hidden.count, on: model)
        }
    }

    /// Says how much was hidden, where no review came first. Silent while hiding is off.
    static func note(_ count: PersonalDataCount?, on model: AppModel) {
        guard let count else { return }
        model.exportNotice = .personalDataHidden(count)
    }
}

extension ExportNotice {
    static func personalDataHidden(_ count: PersonalDataCount) -> ExportNotice {
        var notice = ExportNotice(message: PersonalDataText.hidden(count), failures: [], folder: nil, tone: .info)
        notice.detail = PersonalDataText.caution(count)
        return notice
    }
}
