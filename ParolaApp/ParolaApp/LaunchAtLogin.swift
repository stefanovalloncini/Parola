import Foundation
import ParolaCore
import ServiceManagement

/// Open at login. Only a launch that owns the `.launchAtLogin` side effect reaches SMAppService; a sandbox or a test host keeps the switch in memory, so it never registers its own copy of the app.
@MainActor
final class LaunchAtLogin {
    private let status: () -> Bool
    private let write: (Bool) throws -> Void

    init(status: @escaping () -> Bool, write: @escaping (Bool) throws -> Void) {
        self.status = status
        self.write = write
    }

    static func system() -> LaunchAtLogin {
        LaunchAtLogin(
            status: { SMAppService.mainApp.status == .enabled },
            write: { enabled in
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            }
        )
    }

    static func inMemory() -> LaunchAtLogin {
        final class Box { var enabled = false }
        let box = Box()
        return LaunchAtLogin(status: { box.enabled }, write: { box.enabled = $0 })
    }

    var isEnabled: Bool { status() }

    /// The switch's state after asking for `enabled`, and the error to show when the system refused.
    func set(_ enabled: Bool) -> (isOn: Bool, error: String?) {
        do {
            try write(enabled)
            return (enabled, nil)
        } catch {
            ParolaLog.error(.settings, "open at login was not changed", [.error: .error(error)])
            return (status(), String(localized: "macOS didn't let Parola change this. Change it in System Settings → General → Login Items & Extensions."))
        }
    }
}
