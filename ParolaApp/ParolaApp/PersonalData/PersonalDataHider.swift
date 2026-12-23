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
    var personalDataFindings: PersonalDataFindings { get }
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

    /// Everyone Parola has a name for: the people directory, the speakers named in any transcript, the guests of any meeting and whoever
    /// uses this Mac.
    private var knownNames: [String] {
        var names = Set(source.peopleController.people.map(\.name) + [NSFullUserName()])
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

    /// Hides personal data in one exchange with an online service; nil while that is off. `transcript` is the one it is about.
    func onlineExchange(about transcript: Transcript? = nil) async -> PersonalDataExchange? {
        guard let rules = onlineRules else { return nil }
        let whole = await found(in: transcript.map { PersonalDataContent(transcript: $0) }, rules: rules)
        return PersonalDataExchange(rules: rules, people: knownNames, after: whole)
    }

    private func found(in whole: PersonalDataContent?, rules: PersonalDataRules) async -> PersonalDataMask? {
        guard let whole else { return nil }
        return await source.personalDataFindings.mask(of: whole, rules: rules, people: knownNames)
    }

    /// What the whole of a transcript holds, for an export of part of it; nil while hiding is off.
    func found(in transcript: Transcript) async -> PersonalDataMask? {
        isOn ? await found(in: PersonalDataContent(transcript: transcript), rules: rules(managed: isManaged)) : nil
    }

    // MARK: - Hidden copies

    /// `whole` is what `content` is a part of, whose names and numbers are hidden in the part too.
    func outgoing(_ content: PersonalDataContent, within whole: PersonalDataContent? = nil) async -> Outgoing {
        guard isOn else { return Outgoing(content: content) }
        let search = await search(content, within: whole)
        let hidden = await Task.detached(priority: .userInitiated) { search.mask().hiding(content) }.value
        return Outgoing(content: hidden, count: search.count())
    }

    /// The search behind ``outgoing(_:within:)`` whatever the switch says now, for something asked for while it was on.
    func search(_ content: PersonalDataContent, within whole: PersonalDataContent?) async -> PersonalDataSearch {
        await readyFinder.search(content, after: await found(in: whole, rules: rules(managed: isManaged)))
    }

    func outgoing(_ transcript: Transcript, title: String? = nil) async -> Outgoing {
        await outgoing(PersonalDataContent(transcript: transcript, title: title))
    }

    /// A text on its own, such as a summary or an AI answer.
    func outgoing(text: String, within whole: PersonalDataContent? = nil) async -> (text: String, count: PersonalDataCount?) {
        let hidden = await outgoing(PersonalDataContent(texts: [text]), within: whole)
        return (hidden.content.texts.first ?? text, hidden.count)
    }

    /// What an export writes and how: the spec with its own title and notes hidden, and the transcript, which may be part of `whole`.
    func outgoing(
        _ transcript: Transcript, of whole: Transcript? = nil, as spec: ExportSpec
    ) async -> (spec: ExportSpec, transcript: Transcript, count: PersonalDataCount?) {
        guard let finder else { return (spec, transcript, nil) }
        let known: PersonalDataMask? = if let whole, whole != transcript { await found(in: whole) } else { nil }
        let hidden = await spec.hidingPersonalData(in: transcript, with: finder, after: known)
        return (hidden.spec, hidden.transcript, hidden.search.count(leaving: spec.options.leavesFindings))
    }

    // MARK: - Copying

    /// Copies part of a transcript, and says how much was hidden in it.
    @discardableResult
    static func copy(_ text: String, of transcript: Transcript?, from model: AppModel, to pasteboard: NSPasteboard = .general) -> Task<Bool, Never> {
        copy(text, within: transcript.map { PersonalDataContent(transcript: $0) }, from: model, to: pasteboard)
    }

    /// The task answers whether the text reached the pasteboard, so a button says Copied only then.
    @discardableResult
    static func copy(
        _ text: String, within whole: PersonalDataContent? = nil, from model: AppModel, to pasteboard: NSPasteboard = .general
    ) -> Task<Bool, Never> {
        let hider = PersonalDataHider(model)
        guard hider.isOn else {
            TranscriptPasteboard.write(text, to: pasteboard)
            return Task { true }
        }
        // A paste before the copy is ready gets nothing, and not what was copied before.
        pasteboard.clearContents()
        let findings = model.personalDataFindings
        findings.keep(text, behind: pasteboard)
        let turn = pasteboard.changeCount
        return Task {
            let hidden = await hider.outgoing(text: text, within: whole)
            guard pasteboard.changeCount == turn else { return false }
            TranscriptPasteboard.write(hidden.text, to: pasteboard)
            findings.keep(text, behind: pasteboard)
            note(hidden.count, on: model)
            return true
        }
    }

    /// A line as a drag takes it.
    static func drag(_ text: String, of transcript: Transcript?, from model: AppModel) -> TranscriptLineDragItem {
        let hider = PersonalDataHider(model)
        guard hider.isOn else { return TranscriptLineDragItem(text: text, hiding: nil) }
        return TranscriptLineDragItem(text: text, hiding: { @MainActor [weak model] in
            guard let model else { return "" }
            let hidden = await PersonalDataHider(model).outgoing(text: text, within: transcript.map { PersonalDataContent(transcript: $0) })
            note(hidden.count, on: model)
            return hidden.text
        })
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
