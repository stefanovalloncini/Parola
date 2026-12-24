import AVFoundation
import Foundation
import ScreenCaptureKit
import Testing
@testable import ParolaCore

@Suite("Model download and capture start failures")
struct ModelDownloadFailureTests {
    private enum HubError: Error {
        case networkError(URLError)
    }

    private func reason(_ error: any Error) -> String? {
        guard case ParolaError.modelDownloadFailed(let name, let reason) = ModelDownloadFailure.wrapping(error, model: "m") else {
            return nil
        }
        #expect(name == "m")
        return reason
    }

    @Test("offline errors read as the network, bare or wrapped, and a full disk as the disk; nothing carries an NSError dump")
    func classifiesTheCause() {
        #expect(reason(URLError(.notConnectedToInternet)) == FixedFailureText.downloadOffline)
        #expect(reason(URLError(.timedOut)) == FixedFailureText.downloadOffline)
        #expect(reason(HubError.networkError(URLError(.networkConnectionLost))) == FixedFailureText.downloadOffline)
        let wrapped = NSError(domain: "Hub", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.cannotFindHost)])
        #expect(reason(wrapped) == FixedFailureText.downloadOffline)

        #expect(reason(CocoaError(.fileWriteOutOfSpace)) == FixedFailureText.downloadDiskFull)
        let posix = NSError(domain: "Write", code: 2, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(reason(posix) == FixedFailureText.downloadDiskFull)

        let other = reason(URLError(.badServerResponse)) ?? ""
        #expect(!other.contains("Error Domain") && !other.contains("UserInfo"))
    }

    @Test("a hotel's login page, seen as a wrong certificate or as a page in place of the file list, says so and keeps nothing")
    func loginPageIsNamed() async throws {
        #expect(reason(URLError(.serverCertificateUntrusted)) == FixedFailureText.downloadIntercepted)
        #expect(!ModelDownloadFailure.isWorthAnotherTry(URLError(.serverCertificateUntrusted)))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-login-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ModelStore(modelsDirectory: folder, managedConfiguration: ManagedConfiguration(plistOverride: [:]))
        let source = try #require(ModelCatalog.variant(id: "cohere_transcribe-2.0-nano")).downloadSource
        let hotel = HubStub { _ in .ok("<!DOCTYPE html><title>Welcome</title>") }
        let failure = await #expect(throws: ParolaError.self) {
            _ = try await store.fetchFiles(of: source, model: "m", urlSession: hotel.makeSession(), progress: nil)
        }
        guard case .modelDownloadFailed(_, FixedFailureText.downloadIntercepted)? = failure else {
            Issue.record("said \(String(describing: failure))")
            return
        }
    }

    @Test("a downloader's own failure keeps its reason under the model's name, and other Parola errors pass through")
    func keepsParolaErrors() {
        #expect(reason(ParolaError.modelDownloadFailed("argmaxinc/whisperkit-coreml", underlying: "Tree HTTP 503")) == "Tree HTTP 503")
        let mismatch = ParolaError.modelChecksumMismatch(file: "a", expected: "1", got: "2")
        guard case ParolaError.modelChecksumMismatch = ModelDownloadFailure.wrapping(mismatch, model: "m") else {
            Issue.record("the checksum mismatch was rewrapped")
            return
        }
    }

    @Test("a declined ScreenCaptureKit start asks for the permission even when it reads as granted; other failures don't")
    func screenCaptureStartFailures() {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        let failed = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue)
        #expect(SystemAudioSource.startFailureReason(for: declined, screenRecordingGranted: true) == FixedFailureText.systemAudioNotAllowed)
        #expect(SystemAudioSource.startFailureReason(for: failed, screenRecordingGranted: true) == FixedFailureText.systemAudioDidNotStart)
        #expect(SystemAudioSource.startFailureReason(for: failed, screenRecordingGranted: false) == FixedFailureText.systemAudioNotAllowed)
    }

    @Test("a capture write that fails on a full disk says so, with no error text", arguments: [
        CocoaError(.fileWriteOutOfSpace) as NSError, NSError(domain: "com.apple.coreaudio.avfaudio", code: -40),
    ])
    func writerNamesAFullDisk(error: NSError) {
        let writer = CaptureFileWriter { _ in throw error }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8)!
        buffer.frameLength = 8
        writer.write(buffer)
        #expect(writer.failure == FixedFailureText.recordingDiskFull)
    }
}
