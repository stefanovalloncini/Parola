import Foundation

/// What `parola --version` and `parola-mcp --version` print: the marketing version, the app build the tool belongs to
/// and the commit it was built from, each "unknown" when the build could not learn it.
public struct CommandLineVersion: Sendable, Equatable {
    public let version: String
    public let build: String?
    public let commit: String?
    public let commitDate: String?

    public init(version: String = Parola.version, build: String?, commit: String?, commitDate: String?) {
        self.version = version
        self.build = build
        self.commit = commit
        self.commitDate = commitDate
    }

    public var line: String {
        let source = commit.map { commit in (["commit \(commit)"] + [commitDate].compactMap { $0 }).joined(separator: ", ") }
        return "\(version) (build \(build ?? "unknown"), \(source ?? "commit unknown"))"
    }

    /// One line for stderr when the app at `app` is a newer build than this tool; nil when it isn't or either build is unknown.
    public func newerAppNote(appBuild: String?, app: URL, toolName: String) -> String? {
        guard let own = build.flatMap({ Int($0) }), let installed = appBuild.flatMap({ Int($0) }), installed > own else { return nil }
        let helper = app.appending(path: "Contents/Helpers/\(toolName)").path
        return "note: \(app.path) is build \(installed), newer than this \(toolName) (build \(own)). Its own \(toolName) is \(helper)."
    }

    /// The app a tool is compared with: the one it sits inside, or the one in /Applications.
    public static func comparedApp(executable: URL) -> URL {
        let helpers = executable.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        if helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents", app.pathExtension == "app" {
            return app
        }
        return URL(fileURLWithPath: "/Applications/Parola.app", isDirectory: true)
    }

    /// The `CFBundleVersion` of the app at `app`, or nil when there is no app there.
    public static func build(ofApp app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleVersion"] as? String
    }
}
