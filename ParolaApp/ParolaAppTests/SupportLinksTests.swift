import Foundation
import Testing
@testable import Parola

@Suite("Support links")
struct SupportLinksTests {
    @Test("repository points at the GitHub repo")
    func repository() {
        #expect(SupportLinks.repository.absoluteString == "https://github.com/stefanovalloncini/Parola")
    }

    @Test("feedback opens a new issue on the repo")
    func feedback() {
        #expect(SupportLinks.feedback.absoluteString == "https://github.com/stefanovalloncini/Parola/issues/new")
    }
}
