import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation

@Suite("AppModel rule persistence")
@MainActor
struct AppModelRulesTests {
    private func freshDefaults() -> UserDefaults {
        temporaryDefaults()
    }

    private func makeModel(defaults: UserDefaults) throws -> AppModel {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-appmodel-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return AppModel(libraryURL: tmp, defaults: defaults, exportsURL: tmp.appendingPathComponent("Exports", isDirectory: true))
    }

    private func makeReader(defaults: UserDefaults) -> AppModel {
        AppModel(
            libraryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-rules-reader-\(UUID().uuidString)", isDirectory: true),
            defaults: defaults
        )
    }

    @Test("auto-export rules survive a save and reload")
    func autoExportRoundTrip() throws {
        let defaults = freshDefaults()
        let writer = try makeModel(defaults: defaults)
        let rules = [
            AutoExportRule(
                sourceExtensions: ["m4a", "wav"],
                presetIDs: [ExportPreset.builtIn(for: .srt)!.id, ExportPreset.builtIn(for: .txt)!.id]
            ),
            AutoExportRule(
                sourceExtensions: ["mp3"],
                presetIDs: [ExportPreset.builtIn(for: .json)!.id],
                enabled: false
            ),
        ]
        writer.autoExportRules = rules

        let reader = makeReader(defaults: defaults)
        #expect(reader.autoExportRules == rules)
    }

    @Test("a stored Find & Replace list from before whole words moves to the word list, applying to both")
    func oldFindReplaceBlobMovesToWords() throws {
        let defaults = freshDefaults()
        let id = UUID()
        let blob = #"[{"id":"\#(id.uuidString)","find":"cat","replace":"dog","caseSensitive":false,"regex":false,"enabled":true}]"#
        defaults.set(Data(blob.utf8), forKey: "findReplaceRules")

        let reader = makeReader(defaults: defaults)
        #expect(reader.wordRules.map(\.find) == ["cat"])
        #expect(reader.wordRules.first?.id == id)
        #expect(reader.wordRules.first?.wholeWord == false)
        #expect(reader.wordRules.first?.appliesTo == .both)
        #expect(defaults.data(forKey: "findReplaceRules") == Data(blob.utf8))
    }

    @Test("the move to the word list runs once: a later launch keeps the user's edits and adds nothing back")
    func wordListMoveRunsOnce() throws {
        let defaults = freshDefaults()
        let old = [FindReplaceRule(find: "teh", replace: "the"), FindReplaceRule(find: "cat", replace: "dog")]
        defaults.set(try JSONEncoder().encode(old), forKey: "findReplaceRules")

        let first = makeReader(defaults: defaults)
        #expect(first.wordRules.map(\.id) == old.map(\.id))
        first.wordRules.removeAll { $0.find == "cat" }
        first.wordRules[0].appliesTo = .dictation

        let second = makeReader(defaults: defaults)
        #expect(second.wordRules.map(\.find) == ["teh"])
        #expect(second.wordRules.first?.appliesTo == .dictation)
    }

    @Test("dictation runs only the entries for dictation, transcripts only theirs")
    func wordRulesSplitByPlace() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.wordRules = [
            FindReplaceRule(find: "kuber", replace: "Kubernetes", wholeWord: true, appliesTo: .dictation),
            FindReplaceRule(find: "teh", replace: "the", wholeWord: true, appliesTo: .both),
            FindReplaceRule(find: "uhm", replace: "", wholeWord: true, appliesTo: .transcripts),
        ]
        #expect(model.dictationWordRules.map(\.find) == ["kuber", "teh"])
        #expect(model.transcriptWordRules.map(\.find) == ["teh", "uhm"])

        let dictated = await FindReplacePostProcessor(rules: model.dictationWordRules).process("kuber and teh uhm")
        #expect(dictated == "Kubernetes and the uhm")
    }

    @Test("the dictation prompt carries starred and dictation words, never transcript-only ones")
    func dictationPromptCarriesWords() throws {
        let model = try makeModel(defaults: freshDefaults())
        model.wordRules = [
            FindReplaceRule(find: "kuber", replace: "Kubernetes", appliesTo: .dictation),
            FindReplaceRule(find: "parolla", replace: "Parola", appliesTo: .both, starred: true),
            FindReplaceRule(find: "acme", replace: "ACME", appliesTo: .transcripts, starred: true),
            FindReplaceRule(find: "teh", replace: "the", appliesTo: .both),
        ]
        let prompt = model.dictationInitialPrompt(model: "openai_whisper-base")
        #expect(prompt == "Parola, Kubernetes")
    }

    @Test("a whole-word rule survives a save and reload")
    func wholeWordRoundTrip() throws {
        let defaults = freshDefaults()
        let writer = try makeModel(defaults: defaults)
        writer.wordRules = [FindReplaceRule(find: "cat", replace: "dog", wholeWord: true)]

        let reader = makeReader(defaults: defaults)
        #expect(reader.wordRules == writer.wordRules)
        #expect(reader.wordRules.first?.wholeWord == true)
    }

    @Test("ignored-segment rules survive a save and reload")
    func ignoredSegmentRoundTrip() throws {
        let defaults = freshDefaults()
        let writer = try makeModel(defaults: defaults)
        let rules = [
            IgnoredSegmentRule(pattern: "uh"),
            IgnoredSegmentRule(pattern: "[music]", enabled: false),
        ]
        writer.ignoredSegmentRules = rules

        let reader = makeReader(defaults: defaults)
        #expect(reader.ignoredSegmentRules == rules)
    }

    @Test("word-list entries survive a save and reload")
    func findReplaceRoundTrip() throws {
        let defaults = freshDefaults()
        let writer = try makeModel(defaults: defaults)
        let rules = [
            FindReplaceRule(find: "teh", replace: "the"),
            FindReplaceRule(find: "\\bok\\b", replace: "OK", caseSensitive: true, regex: true, enabled: false),
        ]
        writer.wordRules = rules

        let reader = makeReader(defaults: defaults)
        #expect(reader.wordRules == rules)
    }

    @Test("a fresh model with no stored rules starts with the suggested ignore phrases")
    func freshModelSeedsSuggestedPhrases() throws {
        let defaults = freshDefaults()
        let model = try makeModel(defaults: defaults)
        let reader = makeReader(defaults: defaults)
        #expect(reader.ignoredSegmentRules == model.ignoredSegmentRules)
        #expect(model.autoExportRules.isEmpty)
        #expect(model.ignoredSegmentRules.map(\.pattern) == SuggestedIgnoredPhrases.defaults)
        #expect(model.wordRules.isEmpty)
    }

    @Test("an empty saved ignore list stays empty on iOS")
    func emptyIgnoreListStaysEmpty() throws {
        let defaults = freshDefaults()
        defaults.set(try JSONEncoder().encode([IgnoredSegmentRule]()), forKey: "ignoredSegmentRules")
        let model = try makeModel(defaults: defaults)
        #expect(model.ignoredSegmentRules.isEmpty)
    }

    @Test("add-suggested on iOS skips phrases already there")
    func addSuggestedSkipsDuplicates() throws {
        let model = try makeModel(defaults: freshDefaults())
        model.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "Thanks for watching.")]
        let added = model.addSuggestedIgnoredPhrases()
        #expect(added == SuggestedIgnoredPhrases.defaults.count - 1)
        #expect(model.addSuggestedIgnoredPhrases() == 0)
    }

    @Test("a landed transcript gets the user's rules, then the Italian orthography")
    func coordinatorAppliesRulesThenOrthography() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "ehm")]
        model.wordRules = [FindReplaceRule(find: "perchè", replace: "per quale motivo")]
        let input = Transcript(
            segments: ["ehm", "perchè no", "un pò"].enumerated().map {
                TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: $1)
            },
            language: "it",
            modelName: "openai_whisper-tiny"
        )

        let out = await model.coordinator.postProcessed(input)

        #expect(out.segments.map(\.text) == ["per quale motivo no", "un po'"])
    }

    private func transcript(_ text: String) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
    }

    private func makeAudioFile(ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-autoexport-\(UUID().uuidString).\(ext)")
        try Data("audio".utf8).write(to: url)
        return url
    }

    @Test("auto-exports land in Documents, which Files lists, while the library stays out of it")
    func exportsShowInFiles() {
        #expect(AppModel.defaultExportsURL == URL.documentsDirectory.appending(path: "Exports", directoryHint: .isDirectory))
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool == true)
        #expect(Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool == true)
        #expect(!LibraryStore.defaultLibraryURL.standardizedFileURL.path.hasPrefix(URL.documentsDirectory.standardizedFileURL.path))
    }

    @Test("runAutoExports writes the planned presets for a matching rule")
    func runAutoExportsWritesFiles() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(
                sourceExtensions: ["m4a"],
                presetIDs: [ExportPreset.builtIn(for: .srt)!.id, ExportPreset.builtIn(for: .txt)!.id]
            ),
        ]
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("hello there"), audioSource: audio, title: "Call")

        model.runAutoExports(for: entry)

        let exportsDir = model.exportsURL
        let base = entry.title
        let srt = exportsDir.appendingPathComponent("\(base).srt")
        let txt = exportsDir.appendingPathComponent("\(base).txt")

        try await pollUntil {
            FileManager.default.fileExists(atPath: srt.path)
                && FileManager.default.fileExists(atPath: txt.path)
        }
        #expect(FileManager.default.fileExists(atPath: srt.path))
        #expect(FileManager.default.fileExists(atPath: txt.path))

        let txtContents = try String(contentsOf: txt, encoding: .utf8)
        #expect(txtContents.contains("hello there"))
    }

    @Test("two imports of files with the same name both keep their exports, dots and all")
    func sameNamedImportsKeepBothExports() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(
                sourceExtensions: ["m4a"],
                presetIDs: [ExportPreset.builtIn(for: .srt)!.id, ExportPreset.builtIn(for: .txt)!.id]
            ),
        ]
        let exportsDir = model.exportsURL
        var entries: [LibraryEntry] = []
        for text in ["first call", "second call"] {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-autoexport-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = folder.appendingPathComponent("Call 10.30.m4a")
            try Data("audio".utf8).write(to: audio)
            let entry = try await model.library.add(transcript: transcript(text), audioSource: audio, source: .file)
            #expect(entry.title == "Call 10.30")
            model.runAutoExports(for: entry)
            let expected = entries.isEmpty ? "Call 10.30" : "Call 10.30 (2)"
            try await pollUntil {
                ["srt", "txt"].allSatisfy {
                    FileManager.default.fileExists(atPath: exportsDir.appendingPathComponent("\(expected).\($0)").path)
                }
            }
            entries.append(entry)
        }

        let first = try String(contentsOf: exportsDir.appendingPathComponent("Call 10.30.txt"), encoding: .utf8)
        let second = try String(contentsOf: exportsDir.appendingPathComponent("Call 10.30 (2).txt"), encoding: .utf8)
        #expect(first.contains("first call"))
        #expect(second.contains("second call"))
        #expect(!FileManager.default.fileExists(atPath: exportsDir.appendingPathComponent("Call 10.srt").path))
    }

    @Test("an export name is taken when any of the import's formats already uses it")
    func oneImportsFormatsShareOneName() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(
                sourceExtensions: ["m4a"],
                presetIDs: [ExportPreset.builtIn(for: .srt)!.id, ExportPreset.builtIn(for: .txt)!.id]
            ),
        ]
        let exportsDir = model.exportsURL
        try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        try Data("someone else's".utf8).write(to: exportsDir.appendingPathComponent("Talk.txt"))
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("one name"), audioSource: audio, title: "Talk")

        model.runAutoExports(for: entry)

        try await pollUntil {
            ["srt", "txt"].allSatisfy {
                OutputMarker.owner(of: exportsDir.appendingPathComponent("Talk (2).\($0)")) == entry.id
            }
        }
        #expect(!FileManager.default.fileExists(atPath: exportsDir.appendingPathComponent("Talk.srt").path))
        #expect(try String(contentsOf: exportsDir.appendingPathComponent("Talk.txt"), encoding: .utf8) == "someone else's")
    }

    @Test("running an entry's rules again replaces its own exports instead of numbering them")
    func rerunReplacesItsOwnExports() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(sourceExtensions: ["m4a"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id]),
        ]
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("run twice"), audioSource: audio, title: "Talk")
        let exportsDir = model.exportsURL
        let target = exportsDir.appendingPathComponent("Talk.txt")

        model.runAutoExports(for: entry)
        try await pollUntil { OutputMarker.owner(of: target) == entry.id }
        try await model.library.updateTranscript(transcript("the second run's words"), for: entry.id)
        model.runAutoExports(for: entry)
        try await pollUntil {
            (try? String(contentsOf: target, encoding: .utf8))?.contains("the second run's words") == true
        }

        #expect(try String(contentsOf: target, encoding: .utf8).contains("the second run's words"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: exportsDir.path) == ["Talk.txt"])
    }

    @Test("a title with a slash exports into Exports, not a folder of its own")
    func slashInTitleStaysInExports() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(sourceExtensions: ["m4a"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id]),
        ]
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("slash title"), audioSource: audio, title: "Q3/Q4 review")

        model.runAutoExports(for: entry)

        let target = model.library.libraryURL.appendingPathComponent("Exports/Q3-Q4 review.txt")
        try await pollUntil { FileManager.default.fileExists(atPath: target.path) }
        #expect(try String(contentsOf: target, encoding: .utf8).contains("slash title"))
    }

    @Test("runAutoExports writes nothing when no rule matches the source extension")
    func runAutoExportsSkipsUnmatched() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .srt)!.id]),
        ]
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("hi"), audioSource: audio)

        model.runAutoExports(for: entry)

        try await Task.sleep(for: .milliseconds(200))
        let exportsDir = model.exportsURL
        #expect(FileManager.default.fileExists(atPath: exportsDir.path) == false)
    }

    @Test("runAutoExports ignores a disabled rule")
    func runAutoExportsIgnoresDisabled() async throws {
        let model = try makeModel(defaults: freshDefaults())
        model.autoExportRules = [
            AutoExportRule(
                sourceExtensions: ["m4a"],
                presetIDs: [ExportPreset.builtIn(for: .srt)!.id],
                enabled: false
            ),
        ]
        let audio = try makeAudioFile(ext: "m4a")
        let entry = try await model.library.add(transcript: transcript("hi"), audioSource: audio)

        model.runAutoExports(for: entry)

        try await Task.sleep(for: .milliseconds(200))
        let exportsDir = model.exportsURL
        #expect(FileManager.default.fileExists(atPath: exportsDir.path) == false)
    }
}

@Suite("Adding to a list of rules")
@MainActor
struct RuleListAddingTests {
    @Test("an entry being added joins the list with its first content, once, and leaves it when emptied")
    func joinsAndLeaves() {
        let kept = IgnoredSegmentRule(pattern: "uh")
        let page = Page(rules: [kept])
        let entry = RuleList.binding(
            adding: Bindable(page).draft, to: Bindable(page).rules, isBlank: { $0.pattern.isEmpty }
        )

        entry.wrappedValue.enabled = false
        #expect(page.rules == [kept])

        entry.wrappedValue.pattern = "h"
        entry.wrappedValue.pattern = "hm"
        #expect(page.rules.map(\.pattern) == ["uh", "hm"])

        entry.wrappedValue.pattern = ""
        #expect(page.rules == [kept])
    }

    @MainActor
    @Observable
    final class Page {
        var rules: [IgnoredSegmentRule]
        var draft = IgnoredSegmentRule(pattern: "")

        init(rules: [IgnoredSegmentRule]) { self.rules = rules }
    }
}

@Suite("Dictation snippets")
@MainActor
struct DictationSnippetTests {
    private func makeModel(defaults: UserDefaults) -> AppModel {
        AppModel(
            libraryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-snippets-\(UUID().uuidString)", isDirectory: true),
            defaults: defaults
        )
    }

    @Test("snippets survive a save and reload")
    func roundTrip() {
        let defaults = temporaryDefaults()
        let writer = makeModel(defaults: defaults)
        writer.snippets = [Snippet(trigger: "my email", replacement: "a@b.c"), Snippet(trigger: "x", replacement: "y", enabled: false)]
        #expect(makeModel(defaults: defaults).snippets == writer.snippets)
    }

    @Test("an import adds new triggers and skips known ones")
    func importSkipsDuplicates() throws {
        let model = makeModel(defaults: temporaryDefaults())
        model.snippets = [Snippet(trigger: "Sig", replacement: "old")]
        let data = try JSONEncoder().encode([Snippet(trigger: "sig", replacement: "new"), Snippet(trigger: "addr", replacement: "Via Roma 1")])
        #expect(try model.importSnippets(from: data) == 1)
        #expect(model.snippets.map(\.trigger) == ["Sig", "addr"])
    }

    @Test("a snippet imported again after its trigger was edited gets an id of its own")
    func importKeepsIDsApart() throws {
        let model = makeModel(defaults: temporaryDefaults())
        let original = Snippet(trigger: "sig", replacement: "Best, Anna")
        let data = try JSONEncoder().encode([original])
        #expect(try model.importSnippets(from: data) == 1)
        model.snippets[0].trigger = "sign off"
        #expect(try model.importSnippets(from: data) == 1)
        #expect(model.snippets.map(\.trigger) == ["sign off", "sig"])
        #expect(Set(model.snippets.map(\.id)).count == 2)
    }

    @Test("dictated text expands an enabled trigger and leaves a disabled one")
    func dictationExpands() async {
        let snippets = [
            Snippet(trigger: "my email", replacement: "a@b.c"),
            Snippet(trigger: "my phone", replacement: "123", enabled: false),
        ]
        let out = await DictationText.process("send it to my email or my phone", language: "en", words: [], snippets: snippets)
        #expect(out.contains("a@b.c"))
        #expect(out.contains("my phone"))
    }

    @Test("what a snippet puts in stays as written, while the words around it take capitals and spoken punctuation")
    func snippetTextIsNotRewritten() async {
        let snippets = [Snippet(trigger: "my note", replacement: "iPhone tips: say new line. then comma\n")]
        let out = await DictationText.process("hello comma my note", language: "en", words: [], snippets: snippets)
        #expect(out == "Hello, iPhone tips: say new line. then comma\n")
    }
}
