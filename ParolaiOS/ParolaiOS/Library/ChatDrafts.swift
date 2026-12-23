import Observation
import ParolaCore

/// The questions typed in Chat and not sent yet, by transcript. They last as long as the app stays open.
@MainActor
@Observable
final class ChatDrafts {
    private var texts: [LibraryEntry.ID: String] = [:]

    subscript(entryID: LibraryEntry.ID) -> String {
        get { texts[entryID] ?? "" }
        set { texts[entryID] = newValue.isEmpty ? nil : newValue }
    }

    /// A question that got no answer comes back, unless another is being typed.
    func giveBack(_ question: String, for entryID: LibraryEntry.ID) {
        if self[entryID].allSatisfy(\.isWhitespace) { self[entryID] = question }
    }
}
