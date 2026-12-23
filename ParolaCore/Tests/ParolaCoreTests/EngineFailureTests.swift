@preconcurrency import FluidAudio
import Foundation
import Testing
@testable import ParolaCore

@Suite("A library's error becomes what a person can do about it")
struct EngineFailureTests {
    private let coreML = NSError(domain: "com.apple.CoreML", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to build the plan"])

    @Test("damaged files name the model to download again, and a full memory never does")
    func loading() {
        guard case ParolaError.modelLoadFailed("m", _) = EngineFailure.wrapping(coreML, engine: "Parakeet", step: .loading, model: "m") else {
            Issue.record("a Core ML error while loading should name the model")
            return
        }
        let memory = NSError(domain: "com.apple.CoreML", code: 0, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOMEM)])
        #expect(EngineFailure.cause(of: memory, step: .loading) == .outOfMemory)
        guard case ParolaError.engineFailed = WhisperKitTranscriber.loadFailure(memory, model: "m") else {
            Issue.record("a full memory should not send anyone to download the model again")
            return
        }
    }

    @Test("a run's failure keeps the library's words for the command line and out of the sentence")
    func running() throws {
        let error = EngineFailure.wrapping(ASRError.processingFailed("code -14"), engine: "Parakeet", step: .transcribing)
        guard case ParolaError.engineFailed(let failure) = error else {
            Issue.record("expected engineFailed, got \(error)")
            return
        }
        #expect(failure.cause == .other && !failure.sentence.contains("-14"))
        #expect(error.localizedDescription.hasPrefix(failure.sentence) && error.localizedDescription.contains("code -14"))
        #expect(!LogErrorKind.describe(error).contains("-14"))
    }

    @Test("the failure crosses from the helper process whole, and bare library text is worded on arrival")
    func acrossTheHelper() throws {
        let failure = EngineFailure(engine: "Parakeet", step: .transcribing, cause: .outOfMemory, detail: "x")
        let data = try #require(HelperCoding.encode(HelperFailure(ParolaError.engineFailed(failure))))
        guard case ParolaError.engineFailed(failure)? = HelperCoding.decode(HelperFailure.self, from: data)?.error else {
            Issue.record("the failure should arrive as it left")
            return
        }
        let bare = HelperFailure(coreML).error
        guard case ParolaError.engineFailed = EngineFailure.wrapping(bare, engine: "Whisper", step: .transcribing) else {
            Issue.record("a library's text from the helper should be wrapped")
            return
        }
    }
}
