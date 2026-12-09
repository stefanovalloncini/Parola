import ArgumentParser
import Foundation
import ParolaCore

struct Models: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "List, download, add and remove transcription models.",
        subcommands: [List.self, Download.self, Add.self, Remove.self, Path.self]
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List available and installed models, grouped by category."
        )

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Flag(help: "Flat list, ungrouped.")
        var flat: Bool = false

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = ModelStore.shared
            let scan = store.scan()
            let entries = scan.listedCatalog
            let installedNames = Set(entries.filter(\.isInstalled).map(\.name))

            if json {
                print(try Self.jsonText(entries))
                return
            }

            if flat {
                for line in Self.flatLines(entries) { print(line) }
                return
            }

            let grouped = ModelCatalog.groupedForPicker(isInstalled: installedNames.contains, added: scan.addedVariants)
            let nameWidth = (entries.map { $0.name.count }.max() ?? 0) + 2

            for (index, group) in grouped.enumerated() {
                let (category, variants) = group
                if index > 0 { print("") }
                print(category.displayName.uppercased())
                for variant in variants {
                    let installed = entries.first { $0.name == variant.id }?.isInstalled ?? false
                    let mark = installed ? "✓" : " "
                    let name = variant.id.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                    let size = Self.sizeText(variant.sizeBytes > 0 ? Int(variant.sizeBytes) : nil, builtIn: variant.engineID == .appleSpeech)
                    let langs: String
                    switch variant.languageScope {
                    case .some(.only(let codes)) where codes == ["en"]: langs = "English"
                    case .some(.only(let codes)): langs = "\(codes.count) languages"
                    default: langs = "Multilingual"
                    }
                    print("\(mark)  \(name)\(variant.displayName) — \(langs), \(size)")
                    print("      \(variant.tagline)")
                }
            }

            let extra = (try? store.installedModels())?.filter { entry in
                !entries.contains { $0.name == entry.name }
            } ?? []
            if !extra.isEmpty {
                print("\nOTHER INSTALLED")
                for m in extra {
                    let name = m.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                    let bytes = m.approximateSizeBytes ?? m.installedURL.flatMap { store.sizeOnDisk(at: $0) }
                    let size = bytes.map(humanBytes) ?? "—"
                    print("✓  \(name)\(m.label) — \(size)")
                }
            }

            let unusable = scan.addedFolders.compactMap { folder in folder.problem.map { (folder.name, $0) } }
            if !unusable.isEmpty {
                print("\nADDED BUT NOT USABLE")
                for (name, problem) in unusable {
                    print("✗  \(name.padding(toLength: nameWidth, withPad: " ", startingAt: 0))\(problem)")
                }
            }

            let superseded = store.supersededInstalls()
            if !superseded.isEmpty {
                print("\nUNUSED COPIES")
                for old in superseded {
                    let name = old.url.lastPathComponent
                        .padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                    let size = store.sizeOnDisk(at: old.url).map(humanBytes) ?? "—"
                    print("✗  \(name)\(old.displayName) — \(size)")
                    print("      An earlier release installed it here. Run: parola models rm \(old.variantID) --leftovers")
                }
            }
        }

        /// Apple Speech ships with macOS, so it has no download size to show.
        static func sizeText(_ bytes: Int?, builtIn: Bool) -> String {
            if builtIn { return "built in" }
            return bytes.map(humanBytes) ?? "—"
        }

        static func jsonText(_ entries: [ModelInfo]) throws -> String {
            String(decoding: try JSONEncoder.pretty.encode(entries), as: UTF8.self)
        }

        static func flatLines(_ entries: [ModelInfo]) -> [String] {
            let labelWidth = (entries.map { $0.label.count }.max() ?? 0) + 2
            let nameWidth = (entries.map { $0.name.count }.max() ?? 0) + 2
            return entries.map { m in
                let mark = m.isInstalled ? "✓" : " "
                let size = sizeText(m.approximateSizeBytes.flatMap { $0 > 0 ? $0 : nil }, builtIn: ModelCatalog.variant(id: m.name)?.engineID == .appleSpeech)
                let label = m.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
                let name = m.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                return "\(mark)  \(name)\(label)\(size)"
            }
        }
    }

    struct Download: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "download",
            abstract: "Download a model variant into the local cache."
        )

        @Argument(help: "Model variant name (e.g. openai_whisper-tiny).")
        var name: String

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = ModelStore.shared
            if store.isInstalled(name) {
                let path = store.installedURL(for: name).path
                print("Already installed: \(path)")
                return
            }
            // Without this the registry is empty and every model takes the generic
            // HuggingFace path instead of its engine's own downloader.
            await ParolaCoreBootstrap.registerBuiltInEngines()
            stderr("Downloading \(name)…")
            let progress = ProgressReporter(label: name)
            defer { progress.finish() }
            let url = try await store.download(variant: name, progress: { p in progress.update(p) })
            progress.finish()
            print("Installed at \(url.path)")
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "add",
            abstract: "Add a WhisperKit model folder of your own.",
            discussion: """
            The folder needs MelSpectrogram.mlmodelc, AudioEncoder.mlmodelc and TextDecoder.mlmodelc, and the \
            model's tokenizer.json and tokenizer_config.json unless Parola already has the tokenizer of that Whisper \
            size. Parola copies the folder into Added Models in the models folder and never goes online for it. The \
            model is named after the folder: pass that name to --model.
            """
        )

        @Argument(help: "The model folder.", completion: .directory)
        var folder: String

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
            let name = try ModelStore.shared.addModel(from: url)
            print("Added \(name). Transcribe with it: parola transcribe <file> --model \"\(name)\"")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rm",
            abstract: "Delete a downloaded model, or move an added one to the Trash.",
            aliases: ["remove"]
        )

        @Argument(help: "Model variant name, an added model's name, or a directory name from the OTHER INSTALLED list.")
        var name: String

        @Flag(help: "Delete only the UNUSED COPIES of this model, keeping the one in use.")
        var leftovers: Bool = false

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = ModelStore.shared
            if leftovers {
                try store.deleteLeftovers(variant: name)
                print("Removed the unused copies of \(name).")
                return
            }
            let added = ModelCatalog.shippedVariant(id: name) == nil && store.addedModelURL(named: name) != nil
            try store.deleteAny(idOrPath: name)
            print(added ? "Moved \(name) to the Trash." : "Removed \(name).")
        }
    }

    struct Path: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "path",
            abstract: "Print the directory where models are cached."
        )

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = ModelStore.shared
            print(store.directory.path)
        }
    }
}
