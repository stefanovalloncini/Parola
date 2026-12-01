import Foundation

extension AppModel {
    /// Removes one row of a Settings list with an undo step that puts it back where it was, and a redo that takes it out again.
    func removeRule<Rule: Identifiable & Sendable>(
        _ id: Rule.ID,
        from list: ReferenceWritableKeyPath<AppModel, [Rule]>,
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
        in list: ReferenceWritableKeyPath<AppModel, [Rule]>,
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
        to list: ReferenceWritableKeyPath<AppModel, [Rule]>,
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
        from list: ReferenceWritableKeyPath<AppModel, [Rule]>,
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

    private func registerRuleUndo(_ undoManager: UndoManager?, actionName: String, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void) {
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

    /// Find & Replace rules run top to bottom, so their order is the user's to set.
    func moveFindReplaceRules(fromOffsets source: IndexSet, toOffset destination: Int) {
        findReplaceRules.move(fromOffsets: source, toOffset: destination)
    }
}
