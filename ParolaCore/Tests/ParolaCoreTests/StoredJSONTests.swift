import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

@Suite("JSON values stored in defaults")
struct StoredJSONTests {
    private let key = "stored-json.rules"
    private let unreadable = Data(#"{"format":2,"rules":[]}"#.utf8)
    private let rules = [IgnoredSegmentRule(pattern: "Thanks for watching"), IgnoredSegmentRule(pattern: "uh/um", enabled: false)]

    /// Key order is the one thing two runs of JSONEncoder may differ in, so same length and same JSON means same bytes otherwise.
    private func isPlainEncoding(_ stored: Data?, of value: some Encodable) throws -> Bool {
        guard let stored else { return false }
        let plain = try JSONEncoder().encode(value)
        let parsed = { (data: Data) in try JSONSerialization.jsonObject(with: data) as? NSObject }
        return try stored.count == plain.count && parsed(stored) == parsed(plain)
    }

    @Test("a key with nothing stored reads as absent")
    func absent() {
        let defaults = temporaryDefaults("stored-json-")

        #expect(defaults.storedJSON([IgnoredSegmentRule].self, forKey: key) == .absent)
        #expect(defaults.readJSON([IgnoredSegmentRule].self, forKey: key) == nil)
    }

    @Test("a stored value reads back as written")
    func value() {
        let defaults = temporaryDefaults("stored-json-")
        defaults.writeJSON(rules, forKey: key)

        #expect(defaults.storedJSON([IgnoredSegmentRule].self, forKey: key) == .value(rules))
        #expect(defaults.readJSON([IgnoredSegmentRule].self, forKey: key) == rules)
    }

    @Test("bytes that don't decode read as unreadable, stay where they are and are logged by key alone")
    func unreadableBytes() {
        let defaults = temporaryDefaults("stored-json-")
        defaults.set(unreadable, forKey: key)
        let sink = CapturingDiagnosticsSink()

        let read = ParolaLog.withSink(sink) { defaults.storedJSON([IgnoredSegmentRule].self, forKey: key) }

        #expect(read == .unreadable)
        #expect(defaults.readJSON([IgnoredSegmentRule].self, forKey: key) == nil)
        #expect(defaults.data(forKey: key) == unreadable)
        #expect(defaults.object(forKey: UserDefaults.unreadableKey(for: key)) == nil)
        #expect(sink.records.count == 1)
        let line = sink.records.first?.message.rendered ?? ""
        #expect(line.contains(key))
        #expect(!line.contains("format"))
    }

    @Test("a stored string, as defaults write leaves one, reads as unreadable, stays put and is set aside by a write")
    func storedStringIsUnreadable() throws {
        let defaults = temporaryDefaults("stored-json-")
        defaults.set("by hand", forKey: key)

        #expect(defaults.storedJSON([IgnoredSegmentRule].self, forKey: key) == .unreadable)
        #expect(defaults.string(forKey: key) == "by hand")

        defaults.writeJSON(rules, forKey: key)

        #expect(defaults.string(forKey: UserDefaults.unreadableKey(for: key)) == "by hand")
        #expect(try isPlainEncoding(defaults.data(forKey: key), of: rules))
    }

    @Test("a loader takes the stored value, the fallback when nothing is stored, and nothing when the bytes can't be read")
    func loaded() {
        let fallback = [IgnoredSegmentRule(pattern: "suggested")]

        #expect(StoredJSON<[IgnoredSegmentRule]>.absent.loaded(ifAbsent: fallback) == fallback)
        #expect(StoredJSON.value(rules).loaded(ifAbsent: fallback) == rules)
        #expect(StoredJSON<[IgnoredSegmentRule]>.unreadable.loaded(ifAbsent: fallback) == nil)
    }

    @Test("the bytes written are what a plain JSONEncoder gives")
    func bytesMatchTheDefaultEncoder() throws {
        let defaults = temporaryDefaults("stored-json-")
        defaults.writeJSON(rules, forKey: key)

        #expect(try isPlainEncoding(defaults.data(forKey: key), of: rules))
    }

    @Test("a write over bytes that don't decode sets them aside first")
    func writeSetsUnreadableBytesAside() throws {
        let defaults = temporaryDefaults("stored-json-")
        defaults.set(unreadable, forKey: key)
        let sink = CapturingDiagnosticsSink()

        ParolaLog.withSink(sink) { defaults.writeJSON(rules, forKey: key) }

        #expect(defaults.data(forKey: UserDefaults.unreadableKey(for: key)) == unreadable)
        #expect(try isPlainEncoding(defaults.data(forKey: key), of: rules))
        #expect(sink.records.count == 1)
        #expect(sink.records.first?.message.rendered.contains(key) == true)
    }

    @Test("a second write over bytes that don't decode keeps the copy set aside the first time")
    func earlierCopyStays() {
        let defaults = temporaryDefaults("stored-json-")
        defaults.set(unreadable, forKey: key)
        defaults.writeJSON(rules, forKey: key)
        defaults.set(Data("later".utf8), forKey: key)

        defaults.writeJSON([IgnoredSegmentRule](), forKey: key)

        #expect(defaults.data(forKey: UserDefaults.unreadableKey(for: key)) == unreadable)
        #expect(defaults.readJSON([IgnoredSegmentRule].self, forKey: key) == [])
    }

    @Test("a write over bytes that decode sets nothing aside")
    func readableBytesAreNotSetAside() {
        let defaults = temporaryDefaults("stored-json-")
        defaults.writeJSON(rules, forKey: key)
        let sink = CapturingDiagnosticsSink()

        ParolaLog.withSink(sink) { defaults.writeJSON([IgnoredSegmentRule](), forKey: key) }

        #expect(defaults.object(forKey: UserDefaults.unreadableKey(for: key)) == nil)
        #expect(defaults.readJSON([IgnoredSegmentRule].self, forKey: key) == [])
        #expect(sink.records.isEmpty)
    }
}
