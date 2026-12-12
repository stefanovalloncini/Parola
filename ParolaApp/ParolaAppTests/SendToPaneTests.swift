import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Send To destinations")
struct SendToPaneTests {

    private func makeModel(features: Set<ParolaFeature> = Set(ParolaFeature.allCases)) -> AppModel {
        AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("sendto"),
            features: features
        )
    }

    private func obsidian(name: String, autoSend: Bool = false) -> AnyDestination {
        .obsidianFolder(
            ObsidianVaultFolderDestination(
                name: name,
                autoSend: autoSend,
                vaultBookmark: Data([0x01]),
                vaultPath: "/tmp/parola-sendto/\(name)"
            )
        )
    }

    @Test("the list round-trips through the defaults key")
    func roundTripsThroughDefaults() {
        let defaults = temporaryDefaults()
        let library = makeTempLibraryURL("sendto")
        let first = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: library)
        first.delivery.setDestinations([obsidian(name: "Vault", autoSend: true)])

        let second = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: library)
        second.delivery.loadDestinations()

        #expect(second.delivery.destinations.count == 1)
        #expect(second.delivery.destinations.first?.name == "Vault")
        #expect(second.delivery.destinations.first?.autoSend == true)
        guard case .obsidianFolder(let destination)? = second.delivery.destinations.first else {
            Issue.record("expected an Obsidian destination")
            return
        }
        #expect(destination.vaultPath == "/tmp/parola-sendto/Vault")
    }

    @Test("a network destination is wired to the app's secrets, and removing it deletes them")
    func secretsFollowTheList() async throws {
        let model = makeModel()
        let secrets = model.delivery.deliveryEnvironment.secrets
        let header = WebhookHeader(name: "X-Key", secretRef: "ref-header")
        try await secrets.set("header-value", for: "ref-header")
        try await secrets.set("notion-secret", for: "ref-notion")
        let hook = WebhookDestination(name: "Hook", urlText: "https://example.com/h", headers: [header])
        let notion = NotionDestination(name: "Notion", parentPageID: "p", secretRef: "ref-notion")

        model.delivery.setDestinations([.webhook(hook), .notion(notion)])
        #expect(model.delivery.destinations.flatMap(\.secretRefs).sorted() == ["ref-header", "ref-notion"])
        let stored = String(decoding: try JSONEncoder().encode(model.delivery.destinations), as: UTF8.self)
        #expect(!stored.contains("header-value"))
        #expect(!stored.contains("notion-secret"))

        model.delivery.removeDestination(id: notion.id)
        var gone = false
        for _ in 0..<3_000 where !gone {
            gone = try await secrets.get("ref-notion") == nil
            if !gone { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(gone)
        #expect(try await secrets.get("ref-header") == "header-value")
    }

    @Test("a header removed in an edit loses its secret")
    func removedHeaderLosesItsSecret() async throws {
        let model = makeModel()
        let secrets = model.delivery.deliveryEnvironment.secrets
        let keep = WebhookHeader(name: "A", secretRef: "ref-a")
        let drop = WebhookHeader(name: "B", secretRef: "ref-b")
        try await secrets.set("a", for: "ref-a")
        try await secrets.set("b", for: "ref-b")
        var hook = WebhookDestination(name: "Hook", urlText: "https://example.com/h", headers: [keep, drop])
        model.delivery.setDestinations([.webhook(hook)])

        hook.headers = [keep]
        model.delivery.updateDestination(.webhook(hook))

        var gone = false
        for _ in 0..<3_000 where !gone {
            gone = try await secrets.get("ref-b") == nil
            if !gone { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(gone)
        #expect(try await secrets.get("ref-a") == "a")
    }

    @Test("the row settings work on a network destination")
    func rowSettingsOnNetworkKinds() {
        let model = makeModel()
        let hook = WebhookDestination(name: "Hook", urlText: "https://example.com/h")
        model.delivery.setDestinations([.webhook(hook)])

        model.delivery.updateDestination(model.delivery.destination(id: hook.id)!.updating(autoSend: true, categories: [.meeting]))

        #expect(model.delivery.destinations.first?.autoSend == true)
        #expect(model.delivery.destinations.first?.categories == [.meeting])
        #expect(model.delivery.hasAutoSendDestination)
        #expect(model.delivery.sendableDestinations.count == 1)
    }

    @Test("add, update, remove and move all go through setDestinations")
    func listEditing() {
        let model = makeModel()
        let a = obsidian(name: "A")
        let b = obsidian(name: "B")

        model.delivery.addDestination(a)
        model.delivery.addDestination(b)
        #expect(model.delivery.destinations.map(\.name) == ["A", "B"])

        model.delivery.moveDestination(id: b.id, by: -1)
        #expect(model.delivery.destinations.map(\.name) == ["B", "A"])

        model.delivery.moveDestination(id: b.id, by: -1)
        #expect(model.delivery.destinations.map(\.name) == ["B", "A"], "a move off the end changes nothing")

        guard case .obsidianFolder(var edited) = a else {
            Issue.record("the destination the test built is not an obsidianFolder")
            return
        }
        edited.name = "A renamed"
        model.delivery.updateDestination(.obsidianFolder(edited))
        #expect(model.delivery.destinations.map(\.name) == ["B", "A renamed"])

        model.delivery.removeDestination(id: b.id)
        #expect(model.delivery.destinations.map(\.name) == ["A renamed"])
        #expect(model.defaults.readJSON([AnyDestination].self, forKey: "destinations")?.count == 1)
    }

    @Test("updating a destination the list does not hold adds it")
    func updateAddsWhenMissing() {
        let model = makeModel()
        model.delivery.updateDestination(obsidian(name: "New"))
        #expect(model.delivery.destinations.map(\.name) == ["New"])
    }

    @Test("a kind this build cannot run stays in the list and is never offered")
    func unsupportedIsKeptButNotOffered() {
        let model = makeModel()
        let raw = #"[{"kind":"notion","config":{"id":"6C9C1E1E-0000-0000-0000-0000000000AA","token":"x"}}]"#
        let stored = try! JSONDecoder().decode([AnyDestination].self, from: Data(raw.utf8))
        model.delivery.setDestinations(stored + [obsidian(name: "Vault")])

        #expect(model.delivery.destinations.count == 2)
        #expect(model.delivery.sendableDestinations.map(\.name) == ["Vault"])
    }

    @Test("a destination that is switched off is not offered in the menus")
    func disabledIsNotOffered() {
        let model = makeModel()
        var destination = ObsidianVaultFolderDestination(
            name: "Off", vaultBookmark: Data([0x01]), vaultPath: "/tmp/off"
        )
        destination.isEnabled = false
        model.delivery.setDestinations([.obsidianFolder(destination)])
        #expect(model.delivery.sendableDestinations.isEmpty)
    }

    @Test("with the feature off the list stays empty and nothing is written")
    func featureOffKeepsTheListEmpty() {
        let model = makeModel(features: Set(ParolaFeature.allCases).subtracting([.destinations]))
        model.delivery.setDestinations([obsidian(name: "Vault")])
        #expect(model.delivery.destinations.isEmpty)
        #expect(model.defaults.readJSON([AnyDestination].self, forKey: "destinations") == nil)
        #expect(!model.delivery.destinationsEnabled)
        #expect(model.delivery.sendableDestinations.isEmpty)
    }

    @Test("the stored list belongs to the Send To pane")
    func resetScope() {
        #expect(SettingsPaneScope.sendTo.defaultsKeys == ["destinations"])
        #expect(SettingsRoute.sendTo.isVisible(features: .all))
        #expect(!SettingsRoute.sendTo.isVisible(
            features: FeatureSet(enabled: Set(ParolaFeature.allCases).subtracting([.destinations]))
        ))
    }

    @Test("the sample note the editor sends carries text in both segments")
    func samplePayload() {
        let payload = DeliveryController.sampleDeliveryPayload()
        #expect(payload.transcript.segments.count == 2)
        #expect(payload.speakers.count == 2)
        #expect(!payload.title.isEmpty)
    }

    @Test("the test note lands in the folder the editor is pointing at")
    func testNoteWritesIntoTheVault() async throws {
        let model = makeModel()
        let vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-testnote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }
        let destination = ObsidianVaultFolderDestination(
            name: "Vault",
            vaultBookmark: try ObsidianVaultFolderDestination.bookmark(for: vault),
            vaultPath: vault.path,
            subfolder: "Inbox"
        )

        guard case .written(let url) = await model.delivery.sendTestNote(to: destination) else {
            Issue.record("expected the test note to be written")
            return
        }
        let written = try #require(url)
        #expect(written.lastPathComponent.hasSuffix(".md"))
        let note = try String(contentsOf: written, encoding: .utf8)
        #expect(note.contains("## Transcript"))
        #expect(await model.library.list().isEmpty, "a test note never touches the library")
    }

    @Test("a test note reports the reason when the folder is gone")
    func testNoteFailureIsReported() async throws {
        let model = makeModel()
        let vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-testnote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let destination = ObsidianVaultFolderDestination(
            name: "Vault",
            vaultBookmark: try ObsidianVaultFolderDestination.bookmark(for: vault),
            vaultPath: vault.path
        )
        try FileManager.default.removeItem(at: vault)

        guard case .failed(let message) = await model.delivery.sendTestNote(to: destination) else {
            Issue.record("expected the test note to fail")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test("a queue under a library override stays out of Application Support")
    func queueFollowsTheLibrary() {
        let model = makeModel()
        #expect(model.delivery.deliveryDirectory.path.hasPrefix(model.library.libraryURL.path))
        #expect(model.delivery.deliveryDirectory.lastPathComponent == "Delivery")
    }
}
