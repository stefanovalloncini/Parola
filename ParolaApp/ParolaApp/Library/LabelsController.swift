import Foundation
import Observation
import ParolaCore

/// What the label code reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol LabelsHost: AnyObject {
    var libraryEntries: [LibraryEntry] { get }
    var deletedEntries: [LibraryEntry] { get }
    func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry?
    func patchLibraryEntries(_ ids: Set<LibraryEntry.ID>, _ edit: (LibraryEntry.ID, inout ParolaDocument.Manifest) -> Void)
    func refreshLibraryAndWait() async
    func refreshSearchResults()
    func registerUndoStep(actionName: String, target: AnyObject?, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void)
    func noteLibraryFailure(_ action: String, _ error: Error)
}

extension AppModel: LabelsHost {}

/// One label of the library, in every spelling its entries use; `name` is the most used one.
struct LabelRow: Identifiable, Equatable {
    let key: String
    let name: String
    let count: Int
    var id: String { key }
}

/// What the label sheet is asking a name for.
struct LabelPrompt: Identifiable, Equatable {
    enum Purpose: Equatable {
        case new([LibraryEntry.ID])
        case rename(String)
    }

    let id = UUID()
    let purpose: Purpose
}

struct PendingLabelDelete: Equatable {
    let name: String
    let transcripts: Int

    var title: String { String(localized: "Delete the label “\(name)”?") }

    var message: String {
        transcripts == 1
            ? String(localized: "Its transcript stays in your Library.")
            : String(localized: "Its \(transcripts) transcripts stay in your Library.")
    }
}

struct LabelChange: Sendable {
    let id: LibraryEntry.ID
    let edit: LabelEdit
}

/// One change to an entry's label list; applying it yields the change that undoes it.
enum LabelEdit {
    case add(String)
    case insert(String, at: Int)
    case remove(String)
    /// The new name where the old one was, or only the old one gone when the entry carries the new one already.
    case replace(String, with: String)

    func apply(to labels: inout [String]) -> LabelEdit? {
        switch self {
        case .add(let label):
            guard Self.index(of: label, in: labels) == nil else { return nil }
            labels.append(label)
            return .remove(label)
        case .insert(let label, let index):
            guard Self.index(of: label, in: labels) == nil else { return nil }
            labels.insert(label, at: min(index, labels.count))
            return .remove(label)
        case .remove(let label):
            guard let index = Self.index(of: label, in: labels) else { return nil }
            return .insert(labels.remove(at: index), at: index)
        case .replace(let old, let new):
            guard let index = Self.index(of: old, in: labels), labels[index] != new else { return nil }
            let stored = labels.remove(at: index)
            guard Self.index(of: new, in: labels) == nil else { return .insert(stored, at: index) }
            labels.insert(new, at: index)
            return .replace(new, with: stored)
        }
    }

    private static func index(of label: String, in labels: [String]) -> Int? {
        if let exact = labels.firstIndex(of: label) { return exact }
        let key = LibraryLabel.normalizedName(label)
        return labels.firstIndex { LibraryLabel.normalizedName($0) == key }
    }
}

/// The library's labels: their colours, the sidebar's rows, the page's label filter, and every edit to what an entry carries.
@MainActor
@Observable
final class LabelsController {
    private struct Write {
        let serial: Int
        let write: Task<Void, Never>
        let settled: Task<Void, Never>
    }

    /// Everything one undo step changes.
    private struct Step {
        var changes: [LabelChange] = []
        var colors: [LibraryLabel] = []
        /// The names the page's filter moves between when it shows the label being renamed.
        var renamed: (from: String, to: String)?
        let actionName: String
    }

    /// The labels on the library's entries, sorted by name; one only Recently Deleted entries carry has no row.
    private(set) var rows: [LabelRow] = []
    /// The Library page's Labels choice, kept here so a transcript opened over the list leaves it as it was.
    var labelFilter: String?
    var prompt: LabelPrompt?
    var pendingDelete: PendingLabelDelete?
    /// An entry's labels while writes are still on their way to disk; edits build on this list, not on the cache.
    private(set) var pendingLabels: [LibraryEntry.ID: [String]] = [:]
    /// Each label's stored colour by normalized name.
    private var colors: [String: String]

    @ObservationIgnored private var writes: [LibraryEntry.ID: Write] = [:]
    @ObservationIgnored private var writeSerial = 0
    @ObservationIgnored private var colorWork: Task<Void, Never>?
    @ObservationIgnored private var colorSerial = 0
    @ObservationIgnored private var keys: [String: String] = [:]
    @ObservationIgnored private weak var host: (any LabelsHost)?
    private let library: LibraryStore
    private let store: LibraryLabelStore

    init(library: LibraryStore) {
        self.library = library
        store = LibraryLabelStore(libraryURL: library.libraryURL)
        colors = Self.colors(of: store.initialLabels)
    }

    func connect(to host: any LabelsHost) {
        precondition(self.host == nil, "labels connect to their host once")
        self.host = host
    }
}

extension LabelsController {

    // MARK: - Reading

    func key(_ name: String) -> String {
        if let known = keys[name] { return known }
        let key = LibraryLabel.normalizedName(name)
        keys[name] = key
        return key
    }

    /// Nil draws the neutral dot: a label with no colour, or one a newer build chose.
    func tint(of name: String) -> LibraryTint? {
        LibraryTint(stored: colors[key(name)])
    }

    /// Every label in the library. Label suggestions are not scoped to the category the entry happens to be in.
    var allKnownLabels: [String] { rows.map(\.name) }

    func row(key: String) -> LabelRow? {
        rows.first { $0.key == key }
    }

    func labels(for id: LibraryEntry.ID) -> [String] {
        pendingLabels[id] ?? host?.libraryEntry(id: id)?.labels
            ?? host?.deletedEntries.first { $0.id == id }?.labels ?? []
    }

    /// The labels the library knows that at least one of the entries still lacks.
    func labelsToAdd(to ids: [LibraryEntry.ID]) -> [String] {
        let carried = ids.map { Set(labels(for: $0).map(key)) }
        return rows.filter { row in carried.contains { !$0.contains(row.key) } }.map(\.name)
    }

    func libraryEntriesChanged(_ entries: [LibraryEntry]) {
        var spellings: [String: [String: Int]] = [:]
        var counts: [String: Int] = [:]
        for entry in entries where !entry.labels.isEmpty {
            for label in entry.labels { spellings[key(label), default: [:]][label, default: 0] += 1 }
            for key in Set(entry.labels.map(key)) { counts[key, default: 0] += 1 }
        }
        let found = spellings.map { key, uses in
            LabelRow(key: key, name: Self.mostUsed(uses), count: counts[key] ?? 0)
        }
        .sorted { Self.reads($0.name, before: $1.name) }
        if found != rows { rows = found }
    }

    private static func mostUsed(_ uses: [String: Int]) -> String {
        uses.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
    }

    private static func reads(_ lhs: String, before rhs: String) -> Bool {
        let order = lhs.localizedStandardCompare(rhs)
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }

    /// Every label an entry carries, Recently Deleted included, by normalized name.
    private func carriedNames() -> [String: String] {
        var names = Dictionary(rows.map { ($0.key, $0.name) }) { first, _ in first }
        let hidden = (host?.deletedEntries ?? []).filter { pendingLabels[$0.id] == nil }.flatMap(\.labels)
        for label in hidden + pendingLabels.values.joined() where names[key(label)] == nil {
            names[key(label)] = label
        }
        return names
    }

    /// The label another name is taken by, nil when renaming to it merges nothing.
    func labelTaking(_ newName: String, from name: String) -> String? {
        let target = key(newName)
        return target == key(name) ? nil : carriedNames()[target]
    }

    // MARK: - Colours

    /// The colour `name` has, or would take as a new label.
    func tintOnceAdded(_ name: String) -> LibraryTint? {
        let carried = carriedNames()
        guard carried[key(name)] == nil else { return tint(of: name) }
        return LibraryTint(stored: nextColor(for: name, used: Set(carried.keys.compactMap { colors[$0] })))
    }

    /// The colour the label had before if no other has it now, else the first one free; past the last there is none.
    private func nextColor(for name: String, used: Set<String>) -> String? {
        if let kept = colors[key(name)], !used.contains(kept) { return kept }
        return LibraryTint.allCases.map(\.rawValue).first { !used.contains($0) }
    }

    /// Gives a colour to each name no entry carries yet. Called before the entries get them.
    func colorNewLabels(_ names: [String]) {
        let carried = carriedNames()
        var used = Set(carried.keys.compactMap { colors[$0] })
        var records: [LibraryLabel] = []
        for name in LibraryLabel.distinct(names) where carried[key(name)] == nil {
            let color = nextColor(for: name, used: used)
            if let color { used.insert(color) }
            if color != colors[key(name)] { records.append(LibraryLabel(name: name, color: color)) }
        }
        writeColors(records, reportsFailure: false)
    }

    func setTint(_ tint: LibraryTint?, of name: String) {
        guard colors[key(name)] != tint?.rawValue else { return }
        apply(Step(
            colors: [LibraryLabel(name: name, color: tint?.rawValue)],
            actionName: String(localized: "Change Label Color")
        ))
    }

    func reload() async {
        await colorWork?.value
        await store.reloadIfChangedElsewhere()
        adopt(await store.labels)
    }

    @discardableResult
    func reloadIfChangedElsewhere() -> Task<Void, Never> {
        Task { [weak self] in await self?.reload() }
    }

    /// Writes run one after another, so a quick undo and redo can't reach the file out of order.
    private func writeColors(_ records: [LibraryLabel], reportsFailure: Bool = true) {
        guard !records.isEmpty else { return }
        for record in records { colors[key(record.name)] = record.color }
        colorSerial &+= 1
        let serial = colorSerial
        let earlier = colorWork
        colorWork = Task { [weak self, store] in
            await earlier?.value
            do {
                try await store.set(records)
            } catch {
                if reportsFailure { self?.host?.noteLibraryFailure(String(localized: "Couldn't change the label's color"), error) }
            }
            let stored = await store.labels
            guard let self, colorSerial == serial else { return }
            adopt(stored)
        }
    }

    private func adopt(_ labels: [LibraryLabel]) {
        let found = Self.colors(of: labels)
        if found != colors { colors = found }
    }

    private static func colors(of labels: [LibraryLabel]) -> [String: String] {
        var found: [String: String] = [:]
        for label in labels { found[LibraryLabel.normalizedName(label.name)] = label.color }
        return found
    }

    /// The library's CSV file puts one label to a line, so a name never holds a line break.
    private static func cleaned(_ name: String) -> String {
        name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - An entry's labels

    /// False when the label is blank or the entry already carries it in any casing.
    @discardableResult
    func addLabel(_ label: String, to id: LibraryEntry.ID) -> Bool {
        addLabel(label, to: [id])
    }

    /// False when the label is blank or every entry carries it already; one undo step takes it off all of them.
    @discardableResult
    func addLabel(_ label: String, to ids: [LibraryEntry.ID]) -> Bool {
        let trimmed = Self.cleaned(label)
        guard !trimmed.isEmpty, !ids.isEmpty else { return false }
        colorNewLabels([trimmed])
        return apply(Step(
            changes: ids.map { LabelChange(id: $0, edit: .add(trimmed)) }, actionName: String(localized: "Add Label")
        ))
    }

    func removeLabel(_ label: String, from id: LibraryEntry.ID) {
        removeLabel(label, from: [id])
    }

    func removeLabel(_ label: String, from ids: [LibraryEntry.ID]) {
        apply(Step(
            changes: ids.map { LabelChange(id: $0, edit: .remove(label)) }, actionName: String(localized: "Remove Label")
        ))
    }

    /// Leaves the entry with exactly these labels, as one undo step. False when it has them already.
    @discardableResult
    func setLabels(_ names: [String], on id: LibraryEntry.ID) -> Bool {
        let wanted = LibraryLabel.distinct(names.map(Self.cleaned))
        let carried = labels(for: id)
        let gone = carried.filter { !LibraryLabel.contains($0, in: wanted) }
        let added = wanted.filter { !LibraryLabel.contains($0, in: carried) }
        colorNewLabels(added)
        return apply(Step(
            changes: gone.map { LabelChange(id: id, edit: .remove($0)) } + added.map { LabelChange(id: id, edit: .add($0)) },
            actionName: added.isEmpty ? String(localized: "Remove Label") : String(localized: "Add Label")
        ))
    }

    func awaitLabelWrites(for id: LibraryEntry.ID) async {
        await writes[id]?.settled.value
    }

    @discardableResult
    private func apply(_ step: Step) -> Bool {
        var lists: [LibraryEntry.ID: [String]] = [:]
        var inverses: [LabelChange] = []
        for change in step.changes {
            var next = lists[change.id] ?? labels(for: change.id)
            guard let inverse = change.edit.apply(to: &next) else { continue }
            inverses.append(LabelChange(id: change.id, edit: inverse))
            lists[change.id] = next
        }
        let recolored = step.colors.filter { colors[key($0.name)] != $0.color }
        guard !inverses.isEmpty || !recolored.isEmpty else { return false }
        let undo = Step(
            changes: inverses.reversed(),
            colors: recolored.map { LibraryLabel(name: $0.name, color: colors[key($0.name)]) },
            renamed: step.renamed.map { (from: $0.to, to: $0.from) },
            actionName: step.actionName
        )
        host?.registerUndoStep(actionName: step.actionName, target: nil) { $0.labels.revert(undo) }
        writeColors(recolored)
        writeLabels(lists)
        if let renamed = step.renamed { moveFilter(from: renamed.from, to: renamed.to) }
        return true
    }

    /// Undoing a merge leaves the filter on the label that is still there.
    private func moveFilter(from old: String, to new: String) {
        guard let filter = labelFilter else { return }
        if let row = row(key: key(filter)) {
            if row.name != filter { labelFilter = row.name }
        } else if key(filter) == key(old) {
            labelFilter = new
        }
    }

    /// An entry purged since the step has nothing to put back.
    private func revert(_ step: Step) {
        let deleted = Set(host?.deletedEntries.map(\.id) ?? [])
        var kept = step
        kept.changes.removeAll { host?.libraryEntry(id: $0.id) == nil && !deleted.contains($0.id) }
        apply(kept)
    }

    /// Writes to one entry queue behind each other; one library refresh follows the last of a burst, and the lists stay pending until it lands.
    private func writeLabels(_ lists: [LibraryEntry.ID: [String]]) {
        guard !lists.isEmpty else { return }
        for (id, labels) in lists { pendingLabels[id] = labels }
        host?.patchLibraryEntries(Set(lists.keys)) { id, manifest in
            if let labels = lists[id] { manifest.labels = labels }
        }
        writeSerial &+= 1
        let serial = writeSerial
        let earlier = Set(lists.keys.compactMap { writes[$0]?.write })
        let write = Task { [weak self, library] in
            for task in earlier { await task.value }
            do {
                try await library.setLabels(lists)
            } catch {
                self?.host?.noteLibraryFailure(String(localized: "Couldn't update labels"), error)
            }
        }
        let settled = Task { [weak self] in
            await write.value
            guard let self, lists.keys.contains(where: { writes[$0]?.serial == serial }) else { return }
            await host?.refreshLibraryAndWait()
            // The rows were patched ahead of the write, so the refresh finds nothing new to search again for.
            host?.refreshSearchResults()
            for id in lists.keys where writes[id]?.serial == serial {
                writes[id] = nil
                pendingLabels[id] = nil
            }
        }
        for id in lists.keys { writes[id] = Write(serial: serial, write: write, settled: settled) }
    }

    // MARK: - The label itself

    /// Renames the label on every entry that carries it, Recently Deleted ones too. A name another label has merges the two
    /// under that label's own spelling and colour.
    func rename(_ name: String, to newName: String) {
        let cleaned = Self.cleaned(newName)
        guard !cleaned.isEmpty, cleaned != name else { return }
        let target = labelTaking(cleaned, from: name)
        let final = target ?? cleaned
        let own = colors[key(name)]
        var records = [LibraryLabel(name: final, color: target.flatMap { colors[key($0)] } ?? own)]
        if key(final) != key(name) { records.append(LibraryLabel(name: name)) }
        apply(Step(
            changes: changes(to: name) { .replace($0, with: final) },
            colors: records,
            renamed: (from: name, to: final),
            actionName: target == nil ? String(localized: "Rename Label") : String(localized: "Merge Labels")
        ))
    }

    /// Takes the label off every entry that carries it, Recently Deleted ones too, and forgets its colour.
    func delete(_ name: String) {
        apply(Step(
            changes: changes(to: name) { .remove($0) },
            colors: [LibraryLabel(name: name)],
            actionName: String(localized: "Delete Label")
        ))
        if let filter = labelFilter, key(filter) == key(name) { labelFilter = nil }
    }

    /// One change for each spelling of the label on each entry.
    private func changes(to name: String, _ edit: (String) -> LabelEdit) -> [LabelChange] {
        guard let host else { return [] }
        let target = key(name)
        return (host.libraryEntries + host.deletedEntries).flatMap { entry in
            (pendingLabels[entry.id] ?? entry.labels).filter { key($0) == target }
                .map { LabelChange(id: entry.id, edit: edit($0)) }
        }
    }

    // MARK: - Asking first

    func askForNewLabel(for ids: [LibraryEntry.ID]) {
        prompt = LabelPrompt(purpose: .new(ids))
    }

    func askToRename(key: String) {
        if let row = row(key: key) { prompt = LabelPrompt(purpose: .rename(row.name)) }
    }

    func askToDelete(_ row: LabelRow) {
        pendingDelete = PendingLabelDelete(name: row.name, transcripts: row.count)
    }

    func confirmDelete() {
        guard let pending = pendingDelete else { return }
        pendingDelete = nil
        delete(pending.name)
    }
}
