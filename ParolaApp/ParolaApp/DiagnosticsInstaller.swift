import Foundation
import ParolaCore

@MainActor
final class DiagnosticsInstaller {
    /// Set at launch so the quit's flush in `AppDelegate` can reach the sink it installed.
    static var current: DiagnosticsInstaller?

    static var defaultDirectory: URL { DiagnosticsBootstrap.defaultDirectory }

    nonisolated let directory: URL
    private nonisolated let bootstrap: DiagnosticsBootstrap

    init(
        directory: URL = DiagnosticsInstaller.defaultDirectory,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        flushInterval: Duration = .seconds(2)
    ) {
        self.directory = directory
        // `stopPeriodicFlush` runs at terminate; the atexit drain writes whatever is logged after the quit's flush.
        self.bootstrap = DiagnosticsBootstrap(
            directory: directory,
            environment: environment,
            periodicFlush: true,
            flushInterval: flushInterval
        )
    }

    /// A unit-test host must not install the sink — seeded failures would land in the user's own export.
    @discardableResult
    static func installIfWanted(
        sideEffects: Set<BootstrapSideEffect>,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DiagnosticsInstaller? {
        guard sideEffects.contains(.diagnosticsLog),
              environment["XCTestConfigurationFilePath"] == nil
        else { return nil }
        let installer = DiagnosticsInstaller(environment: environment)
        current = installer
        return installer
    }

    nonisolated static func minimumLevel(environment: [String: String]) -> LogLevel {
        DiagnosticsBootstrap.minimumLevel(environment: environment)
    }

    func stopPeriodicFlush() {
        bootstrap.stopPeriodicFlush()
    }

    /// The quit's last flush step; the terminate fallback runs it with the main thread blocked, so it must not hop to it.
    nonisolated func flushForTermination() async {
        await bootstrap.flush()
    }

    nonisolated func startNewFile() async {
        await bootstrap.startNewFile()
    }
}
