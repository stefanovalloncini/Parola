import Foundation
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Silent recordings")
struct SilentRecordingTests {
    /// Two seconds of a quiet room's noise with a short tone in it, `level` in dBFS.
    private func room(wordAt start: Double?, level: Double = 0) throws -> URL {
        var noise = SystemRandomNumberGenerator()
        var samples = (0..<32_000).map { _ in Float.random(in: -0.0004...0.0004, using: &noise) }
        if let start {
            let peak = Float(pow(10, level / 20))
            for index in 0..<4_800 { samples[Int(start * 16_000) + index] += peak * Float(sin(Double(index) * 0.08)) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("silent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try TestAudio.write(channels: [samples], to: folder.appendingPathComponent("take.wav"))
    }

    @Test("an empty room is silent; a faint word is not, in the middle or in the first moment, nor is a file that can't be read")
    func onlyAnEmptyRoomIsSilent() throws {
        let files = [try room(wordAt: nil), try room(wordAt: 1, level: -50), try room(wordAt: 0, level: -45)]
        defer { for file in files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
        #expect(files.map(SilentRecording.isSilent) == [true, false, false])
        #expect(!SilentRecording.isSilent(URL(fileURLWithPath: "/nowhere/take.wav")))
    }
}
