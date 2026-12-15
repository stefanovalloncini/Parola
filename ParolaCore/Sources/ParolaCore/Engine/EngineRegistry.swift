import Foundation

/// Builds the transcribers a registry hands out to run somewhere else, such as the app's helper process; `local` makes
/// the engine in this process, for when that place can't be reached.
public protocol TranscriberHost: Sendable {
    func transcriber(for engineID: EngineID, store: ModelStore, local: @escaping @Sendable () -> any Transcriber) -> any Transcriber
}

public actor EngineRegistry {
    public static let shared = EngineRegistry()

    public typealias Factory = @Sendable (ModelStore) -> any Transcriber
    public typealias Downloader = @Sendable (
        String,
        ModelStore,
        (@Sendable (Double) -> Void)?
    ) async throws -> URL

    private struct Entry {
        let capabilities: EngineCapabilities
        let factory: Factory
        let downloader: Downloader?
    }

    private var entries: [EngineID: Entry] = [:]
    private let clock: any Clock<Duration>
    private let mocks: MockTranscriberRegistry
    /// Nil runs every engine in this process, as the CLI, the MCP server and tests do. A mock always runs here.
    public nonisolated let host: (any TranscriberHost)?

    public init(clock: any Clock<Duration> = ContinuousClock(), host: (any TranscriberHost)? = nil) {
        self.init(clock: clock, mocks: .shared, host: host)
    }

    init(clock: any Clock<Duration> = ContinuousClock(), mocks: MockTranscriberRegistry, host: (any TranscriberHost)? = nil) {
        self.clock = clock
        self.mocks = mocks
        self.host = host
    }

    public func register(
        engineID: EngineID,
        capabilities: EngineCapabilities,
        factory: @escaping Factory,
        downloader: Downloader? = nil
    ) {
        entries[engineID] = Entry(
            capabilities: capabilities,
            factory: factory,
            downloader: downloader
        )
    }

    /// The mock answering for the engine, if any. A model it serves never needs to be on disk.
    func mock(for engineID: EngineID) async -> MockTranscriberResponse? {
        await mocks.resolve(for: engineID)
    }

    public func transcriber(for engineID: EngineID, store: ModelStore) async throws -> any Transcriber {
        let installed = await mock(for: engineID)
        return try transcriber(for: engineID, store: store, mock: installed)
    }

    /// Builds from a mock the caller already read, so its download decision and the engine it runs agree.
    func transcriber(
        for engineID: EngineID,
        store: ModelStore,
        mock: MockTranscriberResponse?
    ) throws -> any Transcriber {
        if let mock {
            return MockTranscriber.make(response: mock, clock: clock)
        }
        guard let entry = entries[engineID] else {
            throw ParolaError.engineNotRegistered(engineID.rawValue)
        }
        guard let host else { return entry.factory(store) }
        let factory = entry.factory
        return host.transcriber(for: engineID, store: store) { factory(store) }
    }

    public func capabilities(for engineID: EngineID) -> EngineCapabilities? {
        entries[engineID]?.capabilities
    }

    public func downloader(for engineID: EngineID) -> Downloader? {
        entries[engineID]?.downloader
    }

    public func registeredEngines() -> [EngineID] {
        Array(entries.keys).sorted { $0.rawValue < $1.rawValue }
    }

    public func isRegistered(_ engineID: EngineID) -> Bool {
        entries[engineID] != nil
    }
}
