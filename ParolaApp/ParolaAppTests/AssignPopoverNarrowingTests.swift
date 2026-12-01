import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Assign popover narrowing", .serialized)
struct AssignPopoverNarrowingTests {

    private static let personLeaf = "Assign.Button.Person."

    private func offered(in hosted: HostedWindow) -> Set<String> {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        hosted.host.layoutSubtreeIfNeeded()
        return Set(HostedAccessibility.elements(in: hosted.host).compactMap { element in
            guard let identifier = element.identifier, let range = identifier.range(of: Self.personLeaf) else { return nil }
            return String(identifier[range.upperBound...])
        })
    }

    private func element(_ suffix: String, in hosted: HostedWindow) -> HostedAccessibility.Element? {
        HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix(suffix) == true }
    }

    private func type(_ text: String, into hosted: HostedWindow) throws {
        let object = element("Assign.TextField.NewPerson", in: hosted)?.object
        let field = try #require(object as? NSTextField ?? (object as? NSCell)?.controlView as? NSTextField)
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
    }

    @Test("a saved transcript's popover narrows the people as a name is typed, and a name nobody has leaves the field and the footer")
    func savedTranscriptNarrows() async throws {
        let model = PeopleTestSupport.makeModel("assign-narrowing")
        for name in ["Anna", "Bruno", "Marianna"] { await model.addPerson(named: name) }
        let hosted = HostedWindow(AssignSpeakerPopover(label: "Speaker 1") {}.environment(model), width: 280, height: 420)
        defer { hosted.close() }
        #expect(offered(in: hosted) == ["Anna", "Bruno", "Marianna"])

        try type("ann", into: hosted)
        let narrowed = await waitUntil(timeoutMs: 3_000) { offered(in: hosted) == ["Anna", "Marianna"] }
        #expect(narrowed, "\(offered(in: hosted))")

        try type("Zoe", into: hosted)
        let none = await waitUntil(timeoutMs: 3_000) { offered(in: hosted).isEmpty }
        #expect(none, "\(offered(in: hosted))")
        #expect(element("Assign.TextField.NewPerson", in: hosted) != nil)
        #expect(element("Assign.Button.RenameLabel", in: hosted) != nil)
    }
}
