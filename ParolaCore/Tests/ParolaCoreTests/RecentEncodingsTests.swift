import CoreML
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

private final class CountingEncoder: AudioEncoding {
    private(set) var calls = 0
    var embedSize: Int? { 1 }

    func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
        calls += 1
        let output = try MLMultiArray(shape: [1], dataType: .float32)
        output[0] = NSNumber(value: try #require(features as? MLMultiArray)[0].floatValue * 10)
        return output
    }
}

private func features(_ value: Float) throws -> MLMultiArray {
    let array = try MLMultiArray(shape: [1, 4], dataType: .float32)
    for index in 0..<4 { array[index] = NSNumber(value: value) }
    return array
}

@Suite("Recent encodings")
struct RecentEncodingsTests {
    @Test("audio encoded a moment ago gets the same encoding back without a pass; other audio gets its own")
    func reusesOnlyTheSameInput() async throws {
        let inner = CountingEncoder()
        let encoder = RecentEncodings(wrapping: inner)
        let first = try #require(await encoder.encodeFeatures(features(1)) as? MLMultiArray)
        let again = try #require(await encoder.encodeFeatures(features(1)) as? MLMultiArray)
        let other = try #require(await encoder.encodeFeatures(features(2)) as? MLMultiArray)
        #expect(inner.calls == 2)
        #expect(again === first)
        #expect(other[0].floatValue == 20)
    }
}
