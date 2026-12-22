import Foundation
import os
#if os(macOS)
import Security
#endif

/// The file the Mac app and its desktop widgets share, in the App Group container both are signed into.
public enum DesktopWidgetStore {
    /// The Info.plist key that names the group without its Team ID prefix.
    public static let groupNameKey = "ParolaAppGroupName"

    /// The group's id, or nil unless this code is signed by the team the group belongs to and holds its entitlement:
    /// macOS asks the person before it hands any other process the container, so such a process never touches it.
    public static func authorizedGroup(named name: String?, teamID: String?, entitledGroups: [String]) -> String? {
        guard let name, !name.isEmpty, let teamID, !teamID.isEmpty else { return nil }
        let id = "\(teamID).\(name)"
        return entitledGroups.contains(id) ? id : nil
    }

    /// This process's container, worked out on first use; nil in a build signed to run locally, which has no team.
    public static let containerURL: URL? = {
        #if os(macOS)
        let name = Bundle.main.object(forInfoDictionaryKey: groupNameKey) as? String
        guard let id = authorizedGroup(named: name, teamID: signingTeamID(), entitledGroups: entitledGroups()) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
        #else
        return nil
        #endif
    }()

    /// The app holds this file's lock from its first write until the process ends, however it ends.
    static let presenceFileName = "desktop-widgets.running"

    static let linkKeyFileName = "desktop-widgets.key"

    private static let held = OSAllocatedUnfairLock<[String: Int32]>(initialState: [:])

    @discardableResult
    public static func write(_ snapshot: DesktopWidgetSnapshot, to directory: URL?) -> Bool {
        guard let directory else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            holdPresence(in: directory)
            keepLinkKey(in: directory)
            try JSONEncoder().encode(snapshot).write(to: directory.appendingPathComponent(DesktopWidgetSnapshot.fileName), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// The take counts only while the app that wrote it is running.
    public static func read(from directory: URL?) -> DesktopWidgetSnapshot? {
        guard let directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent(DesktopWidgetSnapshot.fileName)),
              var snapshot = try? JSONDecoder().decode(DesktopWidgetSnapshot.self, from: data)
        else { return nil }
        if snapshot.take != nil, !isAppRunning(in: directory) { snapshot.take = nil }
        return snapshot
    }

    /// The random word a widget's Record link carries, which a web page has no way to read; nil until the app has written once.
    public static func linkKey(in directory: URL?) -> String? {
        guard let directory,
              let key = try? String(contentsOf: directory.appendingPathComponent(linkKeyFileName), encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    private static func keepLinkKey(in directory: URL) {
        guard linkKey(in: directory) == nil else { return }
        try? Data(UUID().uuidString.utf8).write(to: directory.appendingPathComponent(linkKeyFileName), options: .atomic)
    }

    private static func holdPresence(in directory: URL) {
        let path = directory.appendingPathComponent(presenceFileName).path
        held.withLock { held in
            guard held[path] == nil else { return }
            let file = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard file >= 0 else { return }
            // A widget checking at this instant holds it for a moment.
            for _ in 0..<20 {
                if flock(file, LOCK_EX | LOCK_NB) == 0 {
                    held[path] = file
                    return
                }
                usleep(5_000)
            }
            close(file)
        }
    }

    /// Only a missing file or a free lock says the app is gone; a check that fails any other way leaves the take showing.
    private static func isAppRunning(in directory: URL) -> Bool {
        let file = open(directory.appendingPathComponent(presenceFileName).path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return errno != ENOENT }
        defer { close(file) }
        return flock(file, LOCK_SH | LOCK_NB) != 0
    }

    #if os(macOS)
    private static func signingTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any]
        else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func entitledGroups() -> [String] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String] ?? []
    }
    #endif
}
