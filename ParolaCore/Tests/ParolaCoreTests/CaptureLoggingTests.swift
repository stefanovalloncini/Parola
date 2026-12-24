import AVFoundation
import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore

// .logFacade: RecordingScratchTests reads the same process-wide scratch directory this suite redirects.
@Suite("Capture logging", .serialized, .logFacade)
struct CaptureLoggingTests {
    private func withSink(_ body: (CapturingDiagnosticsSink) throws -> Void) rethrows {
        let sink = CapturingDiagnosticsSink()
        try ParolaLog.withSink(sink) { try body(sink) }
    }

    private func records(
        _ sink: CapturingDiagnosticsSink, message: String
    ) -> [LogRecord] {
        sink.records.filter { $0.message.rendered == message }
    }

    @Test("a latched write failure is reported once, with the drops so far")
    func writeFailureIsReportedOnce() throws {
        try withSink { sink in
            let writer = CaptureFileWriter { _ in throw CocoaError(.fileWriteOutOfSpace) }
            writer.noteDrop()
            writer.noteDrop()
            writer.write(Self.buffer())
            writer.write(Self.buffer())
            writer.write(Self.buffer())

            let latched = records(sink, message: "capture write failed, take latched")
            #expect(latched.count == 1)
            let record = try #require(latched.first)
            #expect(record.category == .audioRecording)
            #expect(record.level == .error)
            #expect(record.fields[.error]?.text == "NSCocoaErrorDomain.640")
            #expect(record.fields[.count]?.text == "2")
        }
    }

    @Test("a clean take reports nothing")
    func cleanTakeIsSilent() {
        withSink { sink in
            let writer = CaptureFileWriter { _ in }
            writer.noteDrop()
            for _ in 0..<32 { writer.write(Self.buffer()) }

            let audioRecordingRecords = sink.records.filter { $0.category == .audioRecording }
            #expect(audioRecordingRecords.isEmpty)
        }
    }

    @Test("a scratch directory that cannot be created is reported")
    func scratchDirectoryFailure() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-capture-logging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let scratch = parent.appendingPathComponent("inflight", isDirectory: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: parent.path
        )
        RecordingScratch.setDirectory(scratch)
        defer {
            RecordingScratch.setDirectory(nil)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: parent.path
            )
            try? FileManager.default.removeItem(at: parent)
        }

        try withSink { sink in
            let url = RecordingScratch.fileURL(prefix: "parola-mic")
            #expect(url.deletingLastPathComponent().path == scratch.path)

            let record = try #require(
                records(sink, message: "could not create the recording scratch directory").first
            )
            #expect(record.category == .audioRecording)
            #expect(record.level == .error)
            #expect(record.fields[.error] != nil)
            #expect(record.formattedLine.contains("inflight") == false)
        }
    }

    // The live sources need real hardware to fail, so their sites are pinned in source instead.
    private func audioSource(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "Tests/ParolaCoreTests/CaptureLoggingTests.swift",
            with: "Sources/ParolaCore/Audio/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private func expectCalls(
        _ calls: [String], in source: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for call in calls {
            #expect(source.contains(call), "missing log site: \(call)", sourceLocation: sourceLocation)
        }
    }

    @Test("the microphone source logs input, format, converter, engine and cut-short failures, and every step of a restart")
    func micSites() throws {
        let source = try audioSource("MicAudioSource")
        expectCalls([
            #"ParolaLog.fault(.audioCapture, "could not build the capture format")"#,
            #"ParolaLog.notice(.audioCapture, "a microphone start finished after its cancel; closing it")"#,
            #"ParolaLog.notice(.audioCapture, "restarting the microphone on request")"#,
            #"ParolaLog.error(.audioCapture, "the restarted microphone had already stopped")"#,
            #"ParolaLog.notice( .audioCapture, "the microphone is open", [.device: .int(Int(opened.signature.deviceID ?? 0)), .count: .int(opened.channels), .format: .int(opened.rate)] )"#,
            #"ParolaLog.error(.audioCapture, "the microphone's engine did not answer in time")"#,
            #"ParolaLog.error(.audioCapture, "could not open the microphone input", [.error: .error(error)])"#,
            #"ParolaLog.error( .audioCapture, "microphone input can't be tapped", [.count: .int(Int(hardwareFormat.channelCount)), .stage: .safe(problem)] )"#,
            #"ParolaLog.error(.audioCapture, "no tap format for the microphone input", [.count: .int(Int(hardwareFormat.channelCount))])"#,
            #"ParolaLog.fault(.audioCapture, "could not create the audio converter")"#,
            #"ParolaLog.error(.audioCapture, "audio engine failed to start", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "the microphone's input changed")"#,
            #"ParolaLog.notice(.audioCapture, "configuration change ignored: same input", fields)"#,
            #"ParolaLog.notice(.audioCapture, "configuration change: the input is different or stopped", fields)"#,
            #"ParolaLog.notice(.audioCapture, "the microphone sent no first buffer in time")"#,
            #"ParolaLog.notice(.audioCapture, "the microphone stopped sending buffers")"#,
            #"ParolaLog.notice(.audioCapture, "the microphone is sending again", [.attempt: .int(restartsWithoutAudio)])"#,
            #"ParolaLog.error(.audioCapture, "the microphone gave up after restarts that brought no audio", [.attempt: .int(restartsWithoutAudio)])"#,
            #"ParolaLog.notice(.audioCapture, "restarting the microphone", [.stage: .safe(cause), .attempt: .int(restartsWithoutAudio)])"#,
            #"ParolaLog.notice(.audioCapture, "a microphone restart failed after its capture stopped", [.error: .error(error)])"#,
            #"ParolaLog.error(.audioCapture, "no microphone is left to restart on")"#,
            #"ParolaLog.error(.audioCapture, "the microphone gave up after restarts that failed", [.error: .error(error), .attempt: .int(restartsWithoutAudio)])"#,
            #"ParolaLog.error( .audioCapture, "the microphone restart failed and will be tried again", [.error: .error(error), .attempt: .int(restartsWithoutAudio), .elapsed: .duration(wait)] )"#,
            #"ParolaLog.error(.audioCapture, "the microphone stopped sending audio")"#,
            #"ParolaLog.notice(.audioCapture, "filled the microphone's gap with silence", [.elapsed: .duration(gap)])"#,
            #"ParolaLog.notice(.audioCapture, "the microphone hands its sound over this many milliseconds late", [.offset: .int(delay)])"#,
            #"ParolaLog.error( .audioRecording, "take cut short by a write failure", [.count: .int(writer.droppedChunks)] )"#,
            #"ParolaLog.error(.audioCapture, "the microphone did not stop in time; finishing the take without it")"#,
            #"ParolaLog.error(.audioCapture, "could not set the input device", [.count: .int(Int(status))])"#,
            #"ParolaLog.notice(.audioCapture, "switching the microphone", [.running: .flag(!wasEnded)])"#,
            #"ParolaLog.error(.audioCapture, "the microphone switch found no input; the capture stays ended")"#,
            #"ParolaLog.error(.audioCapture, "the microphone switch failed; going back to the previous input")"#,
            #"ParolaLog.error(.audioCapture, "neither microphone came up after a switch")"#,
            #"ParolaLog.error(.audioCapture, "a microphone switch attempt failed", [.error: .error(error), .attempt: .int(attempt)])"#,
            #"ParolaLog.notice(.audioCapture, "the switched microphone sent no first buffer in time", [.attempt: .int(attempt)])"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 35)
    }

    @Test("the system audio source logs availability, start and cut-short failures, and a capture that stops on its own")
    func systemAudioSites() throws {
        let source = try audioSource("SystemAudioSource")
        expectCalls([
            #"ParolaLog.error( .audioCapture, "screencapturekit unavailable, screen recording granted \(CGPreflightScreenCaptureAccess())", [.error: .error(error)] )"#,
            #"ParolaLog.error(.audioCapture, "no display available for system audio")"#,
            #"ParolaLog.error( .audioCapture, "system audio capture failed to start, screen recording granted \(CGPreflightScreenCaptureAccess())", [.error: .error(error)] )"#,
            #"ParolaLog.error(.audioRecording, "system audio take cut short by a write failure")"#,
            #"ParolaLog.error(.audioCapture, "system audio capture stopped on its own", [.error: .error(error)])"#,
            #"ParolaLog.error(.audioCapture, "could not bring the system audio capture back", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "system audio capture came back on a new stream")"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 7)
    }

    @Test("the whole-Mac source logs a tap that hands over to screen capture, and a refusal")
    func systemMixSites() throws {
        let source = try audioSource("SystemMixAudioSource")
        expectCalls([
            #"ParolaLog.notice(.audioCapture, "the system audio tap did not start, recording through screen capture", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "system audio not recorded, system audio recording is refused")"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 2)
    }

    @Test("the process tap source logs the tap, the aggregate device, a cut-short take and each retarget or rebuild outcome")
    func processTapSites() throws {
        let source = try audioSource("ProcessTapAudioSource")
        expectCalls([
            #"ParolaLog.error( .audioCapture, "could not create the audio process tap", [.count: .int(description.processes.count)] )"#,
            #"ParolaLog.notice(.audioCapture, "could not create the audio process tap with process restore on, trying without it")"#,
            #"ParolaLog.notice( .audioCapture, "the \(scope) tap is open, system audio permission \(SystemAudioRecordingPermission.read())", [.count: .int(Int(srcFormat.channelCount)), .format: .int(Int(srcFormat.sampleRate))] )"#,
            #"ParolaLog.error(.audioCapture, "tap aggregate device failed to start")"#,
            #"ParolaLog.error(.audioRecording, "app audio take cut short by a write failure")"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap not retargeted, it is not running")"#,
            #"ParolaLog.error(.audioCapture, "could not retarget the app audio tap", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap changed format when retargeted, building a new one")"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap follows a new audio process", [.count: .int(objects.count)])"#,
            #"ParolaLog.error(.audioCapture, "could not rebuild the app audio tap", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap rebuilt on a new audio process", [.count: .int(objects.count)])"#,
            #"ParolaLog.error(.audioCapture, "could not listen for the app audio tap's format", [.count: .int(Int(status))])"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap changed format mid-take")"#,
            #"ParolaLog.notice(.audioCapture, "filled the app audio tap's gap with silence", [.elapsed: .duration(gap)])"#,
            #"ParolaLog.notice( .audioCapture, "app audio tap format changed", [.count: .int(Int(format.channelCount)), .format: .int(Int(format.sampleRate))] )"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap waits for the app's first audio process")"#,
            #"ParolaLog.error(.audioCapture, "could not start the app audio tap the take waited for", [.error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "app audio tap started on the app's first audio process", [.count: .int(objects.count)])"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 18)
    }

    @Test("the whole-Mac tap logs its start, each rebuild, a stop that took too long, a cut-short take and its end")
    func wholeMacTapSites() throws {
        let source = try audioSource("WholeMacTapSource")
        expectCalls([
            #"ParolaLog.error(.audioCapture, "could not read Parola's own audio processes, so no system audio tap was built")"#,
            #"ParolaLog.notice(.audioCapture, "the system audio tap leaves out Parola's own audio processes", [.count: .int(own.count)])"#,
            #"ParolaLog.notice(.audioCapture, "the system audio tap is running", [.elapsed: .duration(waited)])"#,
            #"ParolaLog.error(.audioCapture, "could not rebuild the system audio tap", [.stage: .safe(cause), .error: .error(error)])"#,
            #"ParolaLog.notice(.audioCapture, "the system audio tap was built again", [.stage: .safe(cause)])"#,
            #"ParolaLog.error(.audioCapture, "the system audio tap did not stop in time; going on without it")"#,
            #"ParolaLog.error(.audioCapture, "the system audio tap stopped and could not be brought back")"#,
            #"ParolaLog.error(.audioRecording, "system audio take cut short by a write failure")"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 8)
    }

    // The pinned counts are also what rules out a per-buffer record appearing later.
    @Test("the writer and the scratch directory log once each")
    func writerAndScratchSites() throws {
        let writer = try audioSource("CaptureFileWriter")
        expectCalls([
            #"ParolaLog.error( .audioRecording, "capture write failed, take latched", [.error: .error(error), .count: .int(droppedChunks)] )"#,
        ], in: writer)
        #expect(writer.components(separatedBy: "ParolaLog.").count - 1 == 1)

        let scratch = try audioSource("RecordingScratch")
        expectCalls([
            #"ParolaLog.error( .audioRecording, "could not create the recording scratch directory", [.error: .error(error)] )"#,
        ], in: scratch)
        #expect(scratch.components(separatedBy: "ParolaLog.").count - 1 == 1)
    }

    @Test("no capture path hands the log an error's localized description")
    func neverLogsLocalizedDescriptions() throws {
        let files = [
            "CaptureFileWriter", "MicAudioSource", "SystemAudioSource", "SystemMixAudioSource",
            "ProcessTapAudioSource", "WholeMacTapSource", "RecordingScratch",
        ]
        for name in files {
            let source = try audioSource(name)
            for chunk in source.components(separatedBy: "ParolaLog.").dropFirst() {
                #expect(
                    Self.call(startingAt: chunk).contains("localizedDescription") == false,
                    "\(name) logs an error's localized description"
                )
            }
        }
    }

    private static func call(startingAt text: String) -> String {
        var depth = 0
        var call = ""
        for character in text {
            call.append(character)
            if character == "(" { depth += 1 }
            if character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
        }
        return call
    }

    private static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private static func buffer(frames: AVAudioFrameCount = 8) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        return buffer
    }
}
