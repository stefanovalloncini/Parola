import SwiftUI
import Testing
@testable import Parola

@Suite("DSSpinner")
struct DSSpinnerTests {
    @Test("each control size resolves to one fixed side")
    func fixedSides() {
        #expect(DSSpinner.side(for: .mini) == 12)
        #expect(DSSpinner.side(for: .small) == 16)
        #expect(DSSpinner.side(for: .regular) == 20)
    }
}
