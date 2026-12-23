import ParolaCore
import SwiftUI

extension EnvironmentValues {
    /// Nil wherever a program's real settings must stay out of reach: a sandbox, a test, a Debug build and Parola Dev.
    @Entry var programConnections: ProgramConnections?
}

/// Which programs are connected to Parola, and connecting and removing them. Only Settings holds it: `AppModel` doesn't,
/// so no bridge command and no MCP tool can reach it.
@MainActor
@Observable
final class ProgramConnections {
    enum Status: Equatable {
        case checking
        case known(ProgramConnection)
        case failed(ProgramConnectionFailure)
    }

    /// The program whose settings are being changed now.
    private(set) var changing: MCPProgram?
    private var statuses: [MCPProgram: Status] = [:]
    private var failures: [MCPProgram: ProgramConnectionFailure] = [:]
    private var changed: Set<MCPProgram> = []
    @ObservationIgnored private var reads: [MCPProgram: Task<Void, Never>] = [:]
    private let connector: ProgramConnector

    init(connector: ProgramConnector) {
        self.connector = connector
    }

    /// Nil too for a Parola on a disk image or another volume, whose path is gone once that is ejected.
    static func make(for bootstrap: AppBootstrap, server: String?) -> ProgramConnections? {
        guard let home = bootstrap.programHome, let server, !server.hasPrefix("/Volumes/") else { return nil }
        let places: ProgramPlaces = bootstrap.mode == .normal ? .mac(home: home) : .confined(to: home)
        return ProgramConnections(connector: ProgramConnector(places: places, server: server))
    }

    func status(of program: MCPProgram) -> Status { statuses[program] ?? .checking }

    /// What went wrong with the last Connect, Remove or Replace. News from the settings clears it, except that an entry may
    /// be lost: that stays until the next of the three.
    func failure(of program: MCPProgram) -> ProgramConnectionFailure? { failures[program] }

    /// Programs read their servers as they start, so one that is open still has the old list.
    func wasChanged(_ program: MCPProgram) -> Bool { changed.contains(program) }

    @discardableResult
    func refresh(_ program: MCPProgram) -> Task<Void, Never>? {
        guard changing != program else { return nil }
        reads[program]?.cancel()
        let connector = connector
        let task = Task {
            let status = await Self.status(of: program, connector)
            guard !Task.isCancelled else { return }
            if let before = statuses[program], before != status, !mayHaveLostAnEntry(program) { failures[program] = nil }
            statuses[program] = status
        }
        reads[program] = task
        return task
    }

    private func mayHaveLostAnEntry(_ program: MCPProgram) -> Bool {
        if case .oldEntryMayBeGone? = failures[program] { true } else { false }
    }

    /// Adds Parola's entry, in place of the foreign one on show if there is one.
    @discardableResult
    func connect(_ program: MCPProgram) -> Task<Void, Never>? {
        var shown: MCPServerEntry?
        if case .known(.other(let entry)) = status(of: program) { shown = entry }
        return change(program) { [shown] in try await $0.connect(program, replacing: shown) }
    }

    @discardableResult
    func disconnect(_ program: MCPProgram) -> Task<Void, Never>? {
        change(program) { try await $0.disconnect(program) }
    }

    private func change(
        _ program: MCPProgram, _ work: @escaping @Sendable (ProgramConnector) async throws -> Void
    ) -> Task<Void, Never>? {
        guard changing == nil else { return nil }
        changing = program
        reads[program]?.cancel()
        failures[program] = nil
        let connector = connector
        return Task {
            do {
                try await work(connector)
                changed.insert(program)
            } catch {
                let failure = error as? ProgramConnectionFailure ?? .refused
                ParolaLog.error(.settings, "the parola entry of \(program) could not be changed", [.error: .safe(failure)])
                failures[program] = failure
            }
            let status = await Self.status(of: program, connector)
            // The entry that stopped the change is on show now, and says more than the failure does.
            if case .known(.other) = status, failures[program] == .changed { failures[program] = nil }
            statuses[program] = status
            changing = nil
        }
    }

    private static func status(of program: MCPProgram, _ connector: ProgramConnector) async -> Status {
        do {
            return .known(try await connector.connection(to: program))
        } catch {
            return .failed(error as? ProgramConnectionFailure ?? .refused)
        }
    }
}
