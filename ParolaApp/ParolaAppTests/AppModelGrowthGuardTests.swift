import Foundation
import Testing

enum AppModelMemberCounter {
    private static let modifiers: Set<Substring> = [
        "private", "fileprivate", "internal", "public", "open", "package",
        "static", "class", "final", "lazy", "weak", "unowned", "nonisolated",
        "override", "required", "dynamic", "indirect",
    ]

    static func propertyCount(inClass name: String, in source: String) -> Int {
        var count = 0
        var insideClass = false
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if !insideClass {
                insideClass = declaresClass(named: name, line)
            } else if line == "}" {
                break
            } else if isMemberLine(line), startsProperty(line) {
                count += 1
            }
        }
        return count
    }

    private static func declaresClass(named name: String, _ line: Substring) -> Bool {
        guard line.hasSuffix("{") else { return false }
        let words = line.dropLast().split(separator: " ")
        guard let classIndex = words.firstIndex(of: "class"), classIndex + 1 < words.count else { return false }
        return words[classIndex + 1] == Substring(name) && words[..<classIndex].allSatisfy { $0 == "final" }
    }

    private static func isMemberLine(_ line: Substring) -> Bool {
        line.hasPrefix("    ") && !line.dropFirst(4).hasPrefix(" ")
    }

    private static func startsProperty(_ line: Substring) -> Bool {
        var rest = line.drop { $0 == " " }
        while let first = rest.first {
            if first == "@" {
                rest = rest.dropFirst().drop { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
                rest = dropParenthesised(rest)
            } else {
                let word = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if word == "var" || word == "let" {
                    return rest.dropFirst(word.count).first == " "
                }
                guard modifiers.contains(word) else { return false }
                rest = dropParenthesised(rest.dropFirst(word.count))
            }
            rest = rest.drop { $0 == " " }
        }
        return false
    }

    private static func dropParenthesised(_ text: Substring) -> Substring {
        guard text.first == "(" else { return text }
        var depth = 0
        for index in text.indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 { return text[text.index(after: index)...] }
            }
        }
        return ""
    }

    static func extensionFileCount(inDirectory directory: URL, named prefix: String) -> Int? {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        var count = 0
        for case let url as URL in walker
        where url.pathExtension == "swift" && url.lastPathComponent.hasPrefix(prefix + "+") {
            count += 1
        }
        return count
    }

    static func extensionsWithCode(inDirectory directory: URL, named name: String) -> [String: Int]? {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        var found: [String: Int] = [:]
        for case let url as URL in walker where url.pathExtension == "swift" {
            let file = url.lastPathComponent
            guard file != name + ".swift", !file.hasPrefix(name + "+"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let count = extensionsWithCode(of: name, in: source)
            if count > 0 {
                found[url.pathComponents.dropFirst(directory.pathComponents.count).joined(separator: "/")] = count
            }
        }
        return found
    }

    static func extensionsWithCode(of name: String, in source: String) -> Int {
        let opening = "extension " + name
        var count = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let code = droppingAttributesAndModifiers(line)
            guard code.hasPrefix(opening) else { continue }
            let after = code.dropFirst(opening.count).first
            guard after.map({ !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") }) ?? true,
                  let brace = source[line.startIndex...].firstIndex(of: "{") else { continue }
            if source[source.index(after: brace)...].first(where: { !$0.isWhitespace }) != "}" { count += 1 }
        }
        return count
    }

    static func hostConformances(inDirectory directory: URL, named name: String) -> Int? {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        var count = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            count += hostConformances(of: name, in: source)
        }
        return count
    }

    static func hostConformances(of name: String, in source: String) -> Int {
        let opening = "extension " + name + ":"
        var count = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let code = droppingAttributesAndModifiers(line)
            guard code.hasPrefix(opening) else { continue }
            let conformances = code.dropFirst(opening.count).prefix { $0 != "{" && $0 != "/" }.split(separator: ",")
            if conformances.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix("Host") }) { count += 1 }
        }
        return count
    }

    static func connectCalls(in source: String) -> Int {
        source.components(separatedBy: ".connect(to: self)").count - 1
    }

    private static func droppingAttributesAndModifiers(_ line: Substring) -> Substring {
        var rest = line.drop { $0.isWhitespace }
        while let first = rest.first {
            if first == "@" {
                rest = rest.dropFirst().drop { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
                rest = dropParenthesised(rest)
            } else {
                let word = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                guard modifiers.contains(word) else { return rest }
                rest = dropParenthesised(rest.dropFirst(word.count))
            }
            rest = rest.drop { $0.isWhitespace }
        }
        return rest
    }
}

@Suite("AppModel stops growing")
struct AppModelGrowthGuardTests {
    static let propertyCeiling = 706
    static let extensionFileCeiling = 85
    /// Extensions of AppModel with code in files outside AppModel.swift and AppModel+*.swift, by file; none may be added.
    static let extensionsWithCodeElsewhere: [String: Int] = [
        "AppVisibilityMode.swift": 1,
        "Dictation/DictationMenu.swift": 1,
        "MoveToApplications.swift": 1,
        "NonFatalWarning.swift": 1,
        "Rules/RuleListsController+IgnoredPhrases.swift": 1,
        "Rules/RuleListsController+LearnedWords.swift": 1,
        "Rules/RuleListsController+Snippets.swift": 1,
        "Rules/RuleListsController+TermPacks.swift": 1,
        "Rules/RuleListsController+WordRules.swift": 1,
        "Rules/RuleListsController.swift": 1,
        "Views/InspectorVisibility.swift": 4,
        "Views/ReadAloud/ReadAloudButton.swift": 1,
        "Views/Toolbar/NowReadingControl.swift": 1,
        "Views/Transcript/LivePassLine.swift": 1,
        "Windows/MainWindowCloseGuard.swift": 1,
    ]

    private var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ParolaApp", isDirectory: true)
    }

    @Test("AppModel.swift declares as many properties as the ceiling")
    func propertyCountMatchesCeiling() throws {
        let source = try String(contentsOf: appSources.appendingPathComponent("AppModel.swift"), encoding: .utf8)
        let found = AppModelMemberCounter.propertyCount(inClass: "AppModel", in: source)
        #expect(found > 0, "no AppModel class found in AppModel.swift, so the count can't be trusted")
        #expect(found <= Self.propertyCeiling, Comment(rawValue: Self.rise(of: "properties on AppModel", found, Self.propertyCeiling)))
        #expect(found >= Self.propertyCeiling, Comment(rawValue: Self.fall(of: "propertyCeiling", found)))
    }

    @Test("AppModel+*.swift files match the ceiling")
    func extensionFileCountMatchesCeiling() throws {
        let found = try #require(AppModelMemberCounter.extensionFileCount(inDirectory: appSources, named: "AppModel"))
        #expect(found > 0, "no AppModel+*.swift files found under \(appSources.path), so the count can't be trusted")
        #expect(found <= Self.extensionFileCeiling, Comment(rawValue: Self.rise(of: "AppModel+*.swift files", found, Self.extensionFileCeiling)))
        #expect(found >= Self.extensionFileCeiling, Comment(rawValue: Self.fall(of: "extensionFileCeiling", found)))
    }

    @Test("an extension of AppModel in any other file only declares a conformance")
    func extensionsElsewhereStayEmpty() throws {
        let found = try #require(AppModelMemberCounter.extensionsWithCode(inDirectory: appSources, named: "AppModel"))
        for (file, count) in found.sorted(by: { $0.key < $1.key }) {
            let allowed = Self.extensionsWithCodeElsewhere[file] ?? 0
            #expect(count <= allowed, Comment(rawValue: "\(file) puts code in an extension of AppModel. Put the code in the feature's own type; a file outside AppModel+*.swift gives AppModel at most an empty conformance, `extension AppModel: FeatureHost {}`. See docs/adding-a-feature.md."))
        }
        for (file, allowed) in Self.extensionsWithCodeElsewhere.sorted(by: { $0.key < $1.key }) {
            let count = found[file] ?? 0
            #expect(count >= allowed, Comment(rawValue: "\(file) now has \(count) extension(s) of AppModel with code. Lower its entry in extensionsWithCodeElsewhere to \(count), or remove it at 0."))
        }
    }

    @Test("every feature host AppModel conforms to is connected in AppModel.swift")
    func everyHostIsConnected() throws {
        let source = try String(contentsOf: appSources.appendingPathComponent("AppModel.swift"), encoding: .utf8)
        let connects = AppModelMemberCounter.connectCalls(in: source)
        let hosts = try #require(AppModelMemberCounter.hostConformances(inDirectory: appSources, named: "AppModel"))
        #expect(hosts == connects, Comment(rawValue: "AppModel conforms to \(hosts) feature host(s) and AppModel.swift has \(connects) `.connect(to: self)` line(s). Connect each feature with a host once in AppModel.init, right after settings.reportChanges: `feature.connect(to: self)`. See docs/adding-a-feature.md."))
    }

    private static func rise(of what: String, _ found: Int, _ ceiling: Int) -> String {
        "\(found) \(what), ceiling \(ceiling). Put the new state in the feature's own type; see docs/adding-a-feature.md."
    }

    private static func fall(of name: String, _ found: Int) -> String {
        "Lower \(name) in AppModelGrowthGuardTests.swift to \(found)."
    }
}

@Suite("AppModelMemberCounter")
struct AppModelMemberCounterTests {
    private func count(_ body: String) -> Int {
        AppModelMemberCounter.propertyCount(inClass: "AppModel", in: "final class AppModel {\n\(body)\n}\n")
    }

    @Test("counts stored and computed properties, with and without modifiers")
    func plainAndModified() {
        let body = """
            var a = 1
            let b = 2
            private var c = 3
            private(set) var d = 4
            fileprivate(set) var e = 5
            static let f = 6
            nonisolated static var g: Int { 7 }
            nonisolated(unsafe) static var h = 8
            lazy var i: Int = 9
            weak var j: AnyObject?
            var k: Int { 10 }
        """
        #expect(count(body) == 11)
    }

    @Test("counts a property once whether its attributes share the line or sit above it")
    func attributes() {
        let body = """
            @ObservationIgnored var a = 1
            @ObservationIgnored
            var b = 2
            @available(macOS 26, *) private var c = 3
            @available(macOS 26, *)
            @MainActor
            private(set) var d = 4
            @ObservationIgnored private let e = 5
        """
        #expect(count(body) == 5)
    }

    @Test("ignores members of nested types, locals, functions and comments")
    func ignoresDeeperAndOtherMembers() {
        let body = """
            var a = 1
            enum Phase {
                case idle
                var title: String { "" }
                static let shared = 1
            }
            func run() {
                let local = 1
                var other = 2
            }
            init() {
                let setup = 1
            }
            // var commented = 1
            /// let documented = 1
            typealias Name = String
        """
        #expect(count(body) == 1)
    }

    @Test("does not mistake words that start like var or let")
    func lookalikes() {
        let body = """
            var a = 1
            variable()
            letter = 2
            vars = 3
        """
        #expect(count(body) == 1)
    }

    @Test("counts only the named class")
    func namedClassOnly() {
        let source = """
            final class Other {
                var a = 1
            }

            @MainActor
            @Observable
            final class AppModel {
                var b = 1
                var c = 2
            }

            extension AppModel {
                var d = 3
            }
            """
        #expect(AppModelMemberCounter.propertyCount(inClass: "AppModel", in: source) == 2)
        #expect(AppModelMemberCounter.propertyCount(inClass: "Missing", in: source) == 0)
    }

    @Test("an extension with code counts; an empty conformance, a nested type's extension and a lookalike do not")
    func extensionsWithCode() {
        let source = """
            extension AppModel: FeatureHost {}

            extension AppModel: OtherHost {
            }

            extension AppModel.Route {
                var title: String { "" }
            }

            extension AppModelling {
                func run() {}
            }

            extension AppModel {
                func run() {}
            }

            @MainActor
            extension AppModel: Shown
            {
                var shown: Bool { true }
            }

            @MainActor extension AppModel: OneLineHost { var shown: Bool { true } }

            private extension AppModel { func hidden() {} }

            @MainActor extension AppModel: EmptyHost {}
            """
        #expect(AppModelMemberCounter.extensionsWithCode(of: "AppModel", in: source) == 4)
    }

    @Test("host conformances and connect calls are counted as the AppModel.swift check needs")
    func hostConformancesAndConnects() {
        let source = """
            extension AppModel: FeatureHost {}
            @MainActor extension AppModel: OtherHost {}
            extension AppModel: PaletteBackend {
            }
            extension AppModel.Route: RouteHost {}
            extension AppModel: Sendable, ThirdHost {}
            """
        let calls = """
                feature.connect(to: self)
                other.connect(to: model)
                third.connect(to: self)
            """
        #expect(AppModelMemberCounter.hostConformances(of: "AppModel", in: source) == 3)
        #expect(AppModelMemberCounter.connectCalls(in: calls) == 2)
    }
}
