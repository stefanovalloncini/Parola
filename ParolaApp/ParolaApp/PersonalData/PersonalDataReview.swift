import Foundation
import ParolaCore

/// What the export sheet found to hide, what the person left as it is, and the copy its preview shows. It lasts as long as the sheet, so
/// the next export hides everything again.
@MainActor
@Observable
final class PersonalDataReview {
    /// What a new search is due for when it changes.
    struct Key: Equatable {
        let spec: ExportSpec
        let transcript: Transcript
        let words: String
        let leftKinds: String
    }

    /// The hidden copy the preview shows.
    struct Copy {
        let transcript: Transcript
        let title: String?
        let takeNotes: [TakeNote]
        let revision: Int

        /// `spec` with the copy's own title and notes.
        func titling(_ spec: ExportSpec) -> ExportSpec {
            var titled = spec
            titled.options.documentTitle = title
            titled.options.takeNotes = takeNotes
            return titled
        }
    }

    private(set) var findings: [PersonalDataFinding] = []
    /// Nil until the first search ends, and while nothing is to be hidden.
    private(set) var count: PersonalDataCount?
    private(set) var copy: Copy?
    /// The findings that go out as they are.
    private(set) var left: Set<PersonalDataFinding.ID> = []

    @ObservationIgnored private var key: Key?
    @ObservationIgnored private var found: PersonalDataSearch?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var copying: Task<Void, Never>?

    /// Short enough to feel at once, long enough that a word being typed is searched for once.
    static let pause = Duration.milliseconds(300)

    /// `whole` finds what the whole transcript holds, for an export of part of it.
    func search(for key: Key?, with finder: PersonalDataFinder?, after whole: () async -> PersonalDataMask? = { nil }) async {
        copying?.cancel()
        guard let key, let finder else {
            (self.key, found, findings, count, copy) = (nil, nil, [], nil, nil)
            return
        }
        if self.key != nil {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
        }
        let result = await key.spec.hidingPersonalData(in: key.transcript, with: finder, after: await whole()).search
        guard !Task.isCancelled else { return }
        self.key = key
        found = result
        findings = result.findings
        left.formIntersection(result.findings.map(\.id))
        await makeCopy()
    }

    /// Hides a finding again, or leaves it as it is in this export.
    @discardableResult
    func setHidden(_ hidden: Bool, _ finding: PersonalDataFinding.ID) -> Task<Void, Never> {
        if hidden { left.remove(finding) } else { left.insert(finding) }
        copying?.cancel()
        let task = Task { await makeCopy() }
        copying = task
        return task
    }

    private func makeCopy() async {
        guard let key, let found else { return }
        let left = left
        count = found.count(leaving: left)
        let made = await Task.detached(priority: .userInitiated) { key.spec.hiding(key.transcript, with: found.mask(leaving: left)) }.value
        guard !Task.isCancelled, left == self.left else { return }
        revision += 1
        copy = Copy(
            transcript: made.transcript, title: made.spec.options.documentTitle, takeNotes: made.spec.options.takeNotes, revision: revision
        )
    }
}
