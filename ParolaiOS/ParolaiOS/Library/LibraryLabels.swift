import Foundation
import Observation
import ParolaCore

/// The library's labels: their colours, the one the list is filtered by, and the edits the Labels sheet makes.
@MainActor
@Observable
final class LibraryLabels {
    /// The label whose transcripts the library shows; nil shows them all.
    var filter: String?
    /// The labels on the library's entries; one only Recently Deleted entries carry isn't among them.
    private(set) var known: [String] = []
    /// Each label's stored colour by normalized name.
    private var colors: [String: String]
    /// A change of labels is in the library, or an edit failed.
    @ObservationIgnored var saved: (@MainActor ((any Error)?) -> Void)?
    @ObservationIgnored private var hidden: [String] = []
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let store: LibraryLabelStore

    init(library: LibraryStore) {
        self.library = library
        store = LibraryLabelStore(libraryURL: library.libraryURL)
        colors = Self.colors(of: store.initialLabels)
    }

    /// The filter goes with its last transcript, so the list never stays empty behind it.
    func libraryChanged(active: [LibraryEntry], deleted: [LibraryEntry]) {
        let found = LibraryLabel.known(in: active.map(\.labels))
        if found != known { known = found }
        hidden = LibraryLabel.known(in: deleted.map(\.labels))
        if let filter { self.filter = spelling(of: filter) }
    }

    /// The label as the library spells it, nil when no entry carries it.
    func spelling(of name: String) -> String? {
        let key = LibraryLabel.normalizedName(name)
        return known.first { LibraryLabel.normalizedName($0) == key }
    }

    /// Nil draws the neutral dot: a label with no colour, or one a newer build chose.
    func tint(of name: String) -> LibraryTint? {
        LibraryTint(stored: colors[LibraryLabel.normalizedName(name)])
    }

    func setTint(_ tint: LibraryTint?, of name: String) {
        guard self.tint(of: name) != tint else { return }
        setColor(tint?.rawValue, of: name, reportsFailure: true)
    }

    /// A label new to the library takes a colour no other has, as on the Mac.
    func colorIfNew(_ name: String) {
        let carried = known + hidden
        guard !LibraryLabel.contains(name, in: carried) else { return }
        let color = LibraryLabel.newColor(
            had: colors[LibraryLabel.normalizedName(name)],
            used: Set(carried.compactMap { colors[LibraryLabel.normalizedName($0)] }),
            palette: LibraryTint.allCases.map(\.rawValue)
        )
        if color != colors[LibraryLabel.normalizedName(name)] { setColor(color, of: name, reportsFailure: false) }
        // Taken from now on, so a second new label right after this one gets another.
        known = LibraryLabel.known(in: [known, [name]])
    }

    /// Writes run in the order they were asked for, so of two quick taps the second stands.
    func setLabels(_ labels: [String], for id: LibraryEntry.ID) {
        let earlier = lastWrite
        lastWrite = Task {
            await earlier?.value
            do {
                try await library.setLabels(labels, for: id)
                saved?(nil)
            } catch {
                ParolaLog.error(.library, "the labels were not saved", [.error: .error(error)])
                saved?(error)
            }
        }
    }

    private func setColor(_ color: String?, of name: String, reportsFailure: Bool) {
        colors[LibraryLabel.normalizedName(name)] = color
        let earlier = lastWrite
        lastWrite = Task {
            await earlier?.value
            do {
                try await store.set([LibraryLabel(name: name, color: color)])
            } catch {
                ParolaLog.error(.library, "a label's colour was not saved", [.error: .error(error)])
                colors = Self.colors(of: await store.labels)
                if reportsFailure { saved?(error) }
            }
        }
    }

    private static func colors(of labels: [LibraryLabel]) -> [String: String] {
        Dictionary(labels.compactMap { label in label.color.map { (LibraryLabel.normalizedName(label.name), $0) } }) { first, _ in first }
    }
}
