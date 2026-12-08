import Foundation
import PackagePlugin

/// Writes `buildStamp` before each build: the build number in `ParolaApp/project.yml` and the commit, nil where unknown.
@main
struct BuildStamp: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let output = context.pluginWorkDirectoryURL.appending(path: "Stamp", directoryHint: .isDirectory)
        return [.prebuildCommand(
            displayName: "Stamping \(target.name) with its build and commit",
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", Self.script, "stamp", context.package.directoryURL.path, output.path],
            outputFilesDirectory: output
        )]
    }

    // Rewrites the file only when it changes, so an unchanged commit doesn't relink the tool on every build.
    private static let script = #"""
    package="$1"; output="$2"
    mkdir -p "$output"
    build=$(sed -n -E 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([0-9]+)"?.*$/\1/p' "$package/../ParolaApp/project.yml" 2>/dev/null | head -1)
    commit=$(/usr/bin/git -C "$package" log -1 --format=%h 2>/dev/null)
    date=$(/usr/bin/git -C "$package" log -1 --format=%cs 2>/dev/null)
    literal() { case "$1" in ''|*[!0-9a-f-]*) printf 'nil' ;; *) printf '"%s"' "$1" ;; esac; }
    file="$output/GeneratedBuildStamp.swift"
    {
      printf 'import ParolaCore\n\n'
      printf 'let buildStamp = CommandLineVersion(build: %s, commit: %s, commitDate: %s)\n' "$(literal "$build")" "$(literal "$commit")" "$(literal "$date")"
    } > "$file.new"
    if cmp -s "$file.new" "$file"; then rm -f "$file.new"; else mv "$file.new" "$file"; fi
    """#
}
