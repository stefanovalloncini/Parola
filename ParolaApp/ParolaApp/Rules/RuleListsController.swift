import Foundation
import ParolaCore
import ParolaDictation

/// What the rule lists report failures to, each an existing member of `AppModel`.
@MainActor
protocol RuleListsHost: AnyObject {
    // MARK: - Run
    var phase: AppModel.Phase { get set }
    // MARK: - Export
    var exportNotice: ExportNotice? { get set }
}

extension AppModel: RuleListsHost {}

/// The word list, the ignored phrases and the snippets a person edits in Settings, term packs, and the words learned from a fix.
@MainActor
@Observable
final class RuleListsController {
    /// What a test puts in place of the field watch, the spell checker and the check that the learned-word notice can show.
    struct StandIns {
        /// The field a take went into, watched for a hand fix; nil leaves fixes unwatched, as in tests and the sandbox.
        var fixWatchField: (@Sendable (Int32) -> any FixWatchField)?
        var spellingKnows: @MainActor (String, String?) -> Bool = { SpellingCheck.knows($0, language: $1) }
        /// Nil asks the dictation controller.
        var canAnnounceLearnedWord: (@MainActor () -> Bool)?
    }

    var ignoredSegmentRules: [IgnoredSegmentRule] = [] {
        didSet { saveIgnoredSegmentRules() }
    }
    var ignoredPhraseDraft: IgnoredPhraseDraft?

    /// The word list: corrections for dictation and find and replace rules for transcripts, in the order they run.
    var wordRules: [FindReplaceRule] = [] {
        didSet { saveWordRules() }
    }
    @ObservationIgnored lazy var wordRuleHits = WordRuleHits { [weak self] in
        Task { @MainActor in self?.scheduleWordRuleHitsSave() }
    }
    @ObservationIgnored var wordRuleHitsSave: Task<Void, Never>?

    var pendingRuleImport: PendingRuleImport?

    var snippets: [Snippet] = [] {
        didSet {
            saveSnippets()
        }
    }

    @ObservationIgnored var fixWatch: Task<Void, Never>?
    @ObservationIgnored private(set) weak var host: (any RuleListsHost)?

    let settings: UserSettings
    let defaults: UserDefaults
    let clock: any Clock<Duration>
    let filePicker: FilePicker
    let dictationController: DictationController
    let fixWatchField: (@Sendable (Int32) -> any FixWatchField)?
    let spellingKnows: @MainActor (String, String?) -> Bool
    let canAnnounceLearnedWord: @MainActor () -> Bool

    init(
        settings: UserSettings, defaults: UserDefaults, clock: any Clock<Duration>, filePicker: FilePicker,
        dictationController: DictationController, standIns: StandIns = StandIns()
    ) {
        self.settings = settings
        self.defaults = defaults
        self.clock = clock
        self.filePicker = filePicker
        self.dictationController = dictationController
        self.fixWatchField = standIns.fixWatchField
        self.spellingKnows = standIns.spellingKnows
        self.canAnnounceLearnedWord = standIns.canAnnounceLearnedWord ?? { dictationController.canShowLearned }
    }

    static func make(
        for bootstrap: AppBootstrap, settings: UserSettings, defaults: UserDefaults, dictationController: DictationController
    ) -> RuleListsController {
        var standIns = bootstrap.ruleListsStandIns ?? StandIns()
        if standIns.fixWatchField == nil, bootstrap.mode != .test, bootstrap.sideEffects.contains(.dictationHotkey) {
            standIns.fixWatchField = { FocusedFixField(processID: $0) }
        }
        return RuleListsController(
            settings: settings, defaults: defaults, clock: bootstrap.clock, filePicker: bootstrap.filePicker,
            dictationController: dictationController, standIns: standIns
        )
    }

    func connect(to host: any RuleListsHost) {
        precondition(self.host == nil, "the rule lists connect to their host once")
        self.host = host
    }
}

extension RuleListsController {
    /// Removes one row of a Settings list with an undo step that puts it back where it was, and a redo that takes it out again.
    func removeRule<Rule: Identifiable & Sendable>(
        _ id: Rule.ID,
        from list: ReferenceWritableKeyPath<RuleListsController, [Rule]>,
        undoManager: UndoManager?,
        actionName: String
    ) {
        guard let index = self[keyPath: list].firstIndex(where: { $0.id == id }) else { return }
        let rule = self[keyPath: list].remove(at: index)
        // A key path to a main-actor property isn't Sendable, but undo only ever runs it on the main actor.
        nonisolated(unsafe) let list = list
        registerRuleUndo(undoManager, actionName: actionName) { model in
            model.restoreRule(rule, at: index, in: list, undoManager: undoManager, actionName: actionName)
        }
    }

    private func restoreRule<Rule: Identifiable & Sendable>(
        _ rule: Rule,
        at index: Int,
        in list: ReferenceWritableKeyPath<RuleListsController, [Rule]>,
        undoManager: UndoManager?,
        actionName: String
    ) {
        guard !self[keyPath: list].contains(where: { $0.id == rule.id }) else { return }
        self[keyPath: list].insert(rule, at: min(index, self[keyPath: list].count))
        // As in removeRule: the key path is only used on the main actor.
        nonisolated(unsafe) let list = list
        registerRuleUndo(undoManager, actionName: actionName) { model in
            model.removeRule(rule.id, from: list, undoManager: undoManager, actionName: actionName)
        }
    }

    func addRules<Rule: Identifiable & Sendable>(
        _ added: [Rule],
        to list: ReferenceWritableKeyPath<RuleListsController, [Rule]>,
        undoManager: UndoManager?,
        actionName: String
    ) {
        guard !added.isEmpty else { return }
        self[keyPath: list].append(contentsOf: added)
        // As in removeRule: the key path is only used on the main actor.
        nonisolated(unsafe) let list = list
        registerRuleUndo(undoManager, actionName: actionName) { model in
            model.removeRules(added, from: list, undoManager: undoManager, actionName: actionName)
        }
    }

    private func removeRules<Rule: Identifiable & Sendable>(
        _ removed: [Rule],
        from list: ReferenceWritableKeyPath<RuleListsController, [Rule]>,
        undoManager: UndoManager?,
        actionName: String
    ) {
        let ids = Set(removed.map(\.id))
        self[keyPath: list].removeAll { ids.contains($0.id) }
        // As in removeRule: the key path is only used on the main actor.
        nonisolated(unsafe) let list = list
        registerRuleUndo(undoManager, actionName: actionName) { model in
            model.addRules(removed, to: list, undoManager: undoManager, actionName: actionName)
        }
    }

    private func registerRuleUndo(_ undoManager: UndoManager?, actionName: String, _ revert: @escaping @MainActor @Sendable (RuleListsController) -> Void) {
        guard let undoManager else { return }
        let opensGroup = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
            && undoManager.groupingLevel == 0
        if opensGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { revert(model) }
        }
        undoManager.setActionName(actionName)
        if opensGroup { undoManager.endUndoGrouping() }
    }
}
