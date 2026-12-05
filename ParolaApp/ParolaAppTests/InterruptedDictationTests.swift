import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Interrupted dictation pickup")
struct InterruptedDictationTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("interrupted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String, bytes: Int, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        return url
    }

    @Test("a quiet file with audio is offered, an empty one deleted, a running one left alone")
    func pickup() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let old = now.addingTimeInterval(-120)
        let valid = try file("parola-dictation-A.wav", bytes: 64_000, in: dir)
        let empty = try file("parola-dictation-B.wav", bytes: 44, in: dir)
        let running = try file("parola-dictation-C.wav", bytes: 64_000, in: dir)
        let held = try file("parola-dictation-D.wav", bytes: 64_000, in: dir)
        let take = try file("parola-mic-E.wav", bytes: 64_000, in: dir)
        let files: [(url: URL, modified: Date)] = [
            (valid, old), (empty, old), (running, now.addingTimeInterval(-2)), (held, old), (take, old),
        ]
        let found = AppModel.interruptedDictations(in: files, inUse: [held.resolvingSymlinksInPath().path], now: now)
        #expect(found.offered.map(\.url) == [valid])
        #expect(found.offered.map(\.modified) == [old])
        #expect(found.empty == [empty])
    }

    @Test("a file cut off with its header unwritten reads back with its length")
    func duration() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("parola-dictation-F.wav")
        let frames = 16_000
        var data = Data()
        func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF"); le32(36); ascii("WAVE")
        ascii("fmt "); le32(16); le16(1); le16(1); le32(16_000); le32(32_000); le16(2); le16(16)
        ascii("data"); le32(0)
        data.append(Data(count: frames * 2))
        try data.write(to: url)
        let seconds = try #require(AppModel.readableDictationDuration(url))
        #expect(abs(seconds - 1) < 0.01)
    }
}
