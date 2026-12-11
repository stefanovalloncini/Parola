import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge test-mode gate")
struct BridgeTestModeGateTests {

    private func makeRig(mode: AppBootstrap.Mode) throws -> (model: AppModel, server: ParolaAutomationServer) {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: mode,
            library: makeTempLibraryURL("test-mode-gate"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker()
        ))
        return (model, try ParolaAutomationServer(model: model))
    }

    private func testAreaNames(of server: ParolaAutomationServer) -> [String] {
        server.commandNames().filter { server.command(named: $0)?.area == .test }
    }

    private func handshakeNames(_ server: ParolaAutomationServer) async throws -> Set<String> {
        let reply = await server.dispatch(id: "handshake", cmd: "_handshake", args: AutomationArgs())
        guard case .object(let fields)? = reply.result, case .array(let names)? = fields["commands"] else {
            throw AutomationError.notFound(kind: "field", id: "commands")
        }
        return Set(names.compactMap { name -> String? in
            guard case .string(let text) = name else { return nil }
            return text
        })
    }

    @Test("the handshake carries a summary for every command it lists, and for no other")
    func handshakeSummarisesWhatItServes() async throws {
        let rig = try makeRig(mode: .normal)
        let reply = await rig.server.dispatch(id: "handshake", cmd: "_handshake", args: AutomationArgs())
        guard case .object(let fields)? = reply.result, case .object(let summaries)? = fields["summaries"] else {
            throw AutomationError.notFound(kind: "field", id: "summaries")
        }

        #expect(Set(summaries.keys) == (try await handshakeNames(rig.server)))
        #expect(summaries["ping"] == .string("Liveness check; returns {pong: true}."))
        #expect(summaries.values.allSatisfy { $0 != .string("") })
    }

    @Test("a launch outside test mode refuses every test-area command before it validates or runs")
    func normalModeRefusesTestCommands() async throws {
        let rig = try makeRig(mode: .normal)
        let names = testAreaNames(of: rig.server)
        #expect(names.count >= 41)

        for name in names {
            let reply = await rig.server.dispatch(id: "gate", cmd: name, args: AutomationArgs())
            #expect(reply.ok == false, "\(name) ran outside test mode")
            #expect(reply.error?.code == "PRECONDITION", "\(name) answered \(String(describing: reply.error?.code))")
            #expect(reply.error?.message == "\(name) is only available in --test-mode")
        }
        withExtendedLifetime(rig.model) {}
    }

    @Test("the commands that act with Parola's own grants or controls are test-area commands")
    func actingCommandsAreInTheTestArea() throws {
        let rig = try makeRig(mode: .normal)
        let moved = [
            "pressNoticeAction", "setShortcuts", "answerVoiceAcknowledgement",
            "pauseRecording", "resumeRecording", "addRecordingMarker", "discardRecording",
            "clickElement", "listClickable",
        ]
        for name in moved {
            #expect(rig.server.command(named: name)?.area == .test, "\(name) is not a test-area command")
        }
        withExtendedLifetime(rig.model) {}
    }

    @Test("the handshake lists the test-area commands in test mode and leaves them out otherwise")
    func handshakeFollowsTheMode() async throws {
        let normal = try makeRig(mode: .normal)
        let normalNames = try await handshakeNames(normal.server)
        #expect(normalNames.contains("ping"))
        #expect(normalNames.isDisjoint(with: testAreaNames(of: normal.server)))

        let test = try makeRig(mode: .test)
        let testNames = try await handshakeNames(test.server)
        #expect(testNames.isSuperset(of: testAreaNames(of: test.server)))
        #expect(testNames.contains("ping"))

        #expect(normal.server.commandNames() == test.server.commandNames(), "the catalog itself stays whole in every mode")
        withExtendedLifetime((normal.model, test.model)) {}
    }

    @Test("a sandbox reaches the mini player, the comparison and Add Model…, and each says what it can't do")
    func sandboxWindowComparisonAndModelCommands() async throws {
        let rig = try makeRig(mode: .test)
        func dispatch(_ cmd: String, _ args: [String: AutomationValue]) async -> AutomationResponse {
            await rig.server.dispatch(id: cmd, cmd: cmd, args: AutomationArgs(args))
        }

        let open = await dispatch("openAppWindow", ["window": .string("miniPlayer")])
        #expect(open.error?.code == "PRECONDITION", "a model with no window scene has no opener")
        let close = await dispatch("closeAppWindow", ["window": .string("miniPlayer")])
        #expect(close.result == .object(["closed": .int(0)]))
        #expect(ParolaAutomationServer.appWindowScenes["miniPlayer"] == "mini-player")

        let compare = await dispatch("openComparison", ["entryID": .string("no-such-entry")])
        #expect(compare.error?.code == "INVALID_ARGS")

        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("parola-no-model-\(UUID().uuidString)")
        let added = await dispatch("addModelFolder", ["path": .string(missing.path)])
        guard case .object(let fields)? = added.result else {
            Issue.record("addModelFolder replied \(String(describing: added.error))")
            return
        }
        #expect(fields["problem"] == .string("Choose a folder that holds a WhisperKit model."))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        withExtendedLifetime(rig.model) {}
    }

    @Test("a sandbox opens Trim Audio… only on an entry it could trim, and closes it")
    func sandboxTrimSheetCommands() async throws {
        let rig = try makeRig(mode: .test)
        let missing = await rig.server.dispatch(id: "open", cmd: "openTrimSheet", args: AutomationArgs(["id": .string("no-such-entry")]))
        #expect(missing.error?.code == "PRECONDITION")
        #expect(missing.error?.message == "That transcript isn't in the library.")
        #expect(rig.model.entryTrims.sheet == nil)
        let badLines = await rig.server.dispatch(
            id: "lines", cmd: "openTrimSheet", args: AutomationArgs(["id": .string("no-such-entry"), "lines": .array([.string("x")])])
        )
        #expect(badLines.ok == false)
        let closed = await rig.server.dispatch(id: "close", cmd: "closeTrimSheet", args: AutomationArgs())
        #expect(closed.result == .object(["open": .null]))
        let detect = await rig.server.dispatch(id: "detect", cmd: "detectSpeakersAgain", args: AutomationArgs(["count": .int(2)]))
        #expect(detect.result == .object(["started": .bool(false), "available": .bool(false)]), "nothing is open to detect speakers in")
        withExtendedLifetime(rig.model) {}
    }
}
