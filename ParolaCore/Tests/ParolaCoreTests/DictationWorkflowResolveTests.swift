import Foundation
import Testing
@testable import ParolaDictation

@Suite("Dictation workflow resolve")
struct DictationWorkflowResolveTests {
    private let chrome = "com.google.Chrome"
    private let gmail = URL(string: "https://mail.gmail.com/u/0")
    private let other = URL(string: "https://news.ycombinator.com")

    private func resolve(_ rows: [DictationWorkflow], url: URL?, bundleID: String? = "com.google.Chrome") -> ResolvedWorkflow {
        DictationWorkflowMap.resolve(in: ["com.google.Chrome": rows], bundleID: bundleID, url: url)
    }

    @Test("an app row alone settles every field it sets")
    func appRowOnly() {
        let row = DictationWorkflow(promptID: "P", language: "it", insertion: .keystroke)
        #expect(resolve([row], url: gmail) == ResolvedWorkflow(promptID: "P", language: "it", insertion: .keystroke))
    }

    @Test("a URL rule alone applies on a match and nothing elsewhere")
    func urlRuleOnly() {
        let rule = DictationWorkflow(promptID: "G", language: "fr", insertion: .keystroke, urlPattern: "gmail.com")
        #expect(resolve([rule], url: gmail) == ResolvedWorkflow(promptID: "G", language: "fr", insertion: .keystroke))
        #expect(resolve([rule], url: other) == ResolvedWorkflow())
        #expect(resolve([rule], url: nil) == ResolvedWorkflow())
    }

    @Test("a partial URL rule leaves each unset field to the app row")
    func partialURLRule() {
        let app = DictationWorkflow(promptID: "A", language: "it", insertion: .keystroke)
        let promptOnly = DictationWorkflow(promptID: "G", urlPattern: "gmail.com")
        #expect(resolve([app, promptOnly], url: gmail) == ResolvedWorkflow(promptID: "G", language: "it", insertion: .keystroke))
        let languageOnly = DictationWorkflow(language: "de", urlPattern: "gmail.com")
        #expect(resolve([app, languageOnly], url: gmail) == ResolvedWorkflow(promptID: "A", language: "de", insertion: .keystroke))
        let insertionOnly = DictationWorkflow(insertion: .paste, urlPattern: "gmail.com")
        #expect(resolve([app, insertionOnly], url: gmail) == ResolvedWorkflow(promptID: "A", language: "it", insertion: .paste))
    }

    @Test("sends decodes from a saved workflow that has no such field and is read from the app row or the URL rule")
    func sendsOverride() throws {
        let old = try JSONDecoder().decode(DictationWorkflow.self, from: Data(#"{"promptID":"P","insertion":"keystroke"}"#.utf8))
        #expect(old.sends == nil)
        #expect(old == DictationWorkflow(promptID: "P", insertion: .keystroke))
        let restored = DictationWorkflowMap.decode(legacy: DictationWorkflowMap.encode(["com.google.Chrome": [DictationWorkflow(sends: false)]]))
        #expect(restored["com.google.Chrome"]?.first?.sends == false)
        #expect(DictationWorkflow(sends: true).isEmpty == false)

        #expect(resolve([DictationWorkflow(sends: false)], url: other).sends == false)
        let app = DictationWorkflow(sends: false)
        let rule = DictationWorkflow(urlPattern: "gmail.com", sends: true)
        #expect(resolve([app, rule], url: gmail).sends == true)
        #expect(resolve([app, rule], url: other).sends == false)
        #expect(resolve([app, DictationWorkflow(promptID: "G", urlPattern: "gmail.com")], url: gmail).sends == false)
    }

    @Test("a URL rule that sets Paste wins over a Keystrokes app row")
    func pasteOverKeystrokes() {
        let app = DictationWorkflow(insertion: .keystroke)
        let rule = DictationWorkflow(insertion: .paste, urlPattern: "gmail.com")
        #expect(resolve([app, rule], url: gmail).insertion == .paste)
        #expect(resolve([app, rule], url: other).insertion == .keystroke)
    }

    @Test("no rows, an unknown app or no bundle id resolve to nothing")
    func noRows() {
        #expect(resolve([], url: gmail) == ResolvedWorkflow())
        #expect(resolve([DictationWorkflow(promptID: "A")], url: gmail, bundleID: "com.other") == ResolvedWorkflow())
        #expect(resolve([DictationWorkflow(promptID: "A")], url: gmail, bundleID: nil) == ResolvedWorkflow())
    }

    @Test("the first matching URL rule wins and an empty field counts as unset")
    func firstMatchAndEmptyStrings() {
        let first = DictationWorkflow(promptID: "", language: "", urlPattern: "gmail.com")
        let second = DictationWorkflow(promptID: "S", urlPattern: "mail")
        let app = DictationWorkflow(promptID: "A", language: "it")
        #expect(resolve([app, first, second], url: gmail) == ResolvedWorkflow(promptID: "A", language: "it"))
    }

    @Test("a stale prompt id on a URL rule inherits the app row's prompt")
    func staleURLRulePrompt() {
        let app = DictationWorkflow(promptID: "mail")
        let rule = DictationWorkflow(promptID: "gone", language: "de", urlPattern: "gmail.com")
        let out = DictationWorkflowMap.resolve(in: [chrome: [app, rule]], bundleID: chrome, url: gmail, promptExists: { $0 == "mail" })
        #expect(out == ResolvedWorkflow(promptID: "mail", language: "de"))
    }

    @Test("a stale prompt id on an app row alone resolves to the global prompt")
    func staleAppRowPrompt() {
        let app = DictationWorkflow(promptID: "gone", language: "it")
        let out = DictationWorkflowMap.resolve(in: [chrome: [app]], bundleID: chrome, url: gmail, promptExists: { _ in false })
        #expect(out == ResolvedWorkflow(language: "it"))
    }
}
