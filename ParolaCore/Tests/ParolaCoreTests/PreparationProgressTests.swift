import AVFoundation
import Foundation
import os
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

@Suite("Progress and time left on a long run")
struct PreparationProgressTests {
    private func levels(silentSeconds: Double, voicedSeconds: Double) -> [Float] {
        let bucket = VoicedProfile.bucketSeconds
        return Array(repeating: 0.0001, count: Int(silentSeconds / bucket)) + Array(repeating: 0.1, count: Int(voicedSeconds / bucket))
    }

    @Test("a silent opening takes a small share of the work")
    func silenceWeighsLess() {
        let profile = VoicedProfile(levels: levels(silentSeconds: 3600, voicedSeconds: 3600))
        let atSilenceEnd = profile.fraction(atSeconds: 3600)
        #expect(atSilenceEnd < 0.3)
        #expect(atSilenceEnd > 0.2)
        #expect(profile.fraction(atSeconds: 0) == 0)
        #expect(profile.fraction(atSeconds: 7200) == 1)
        #expect(profile.fraction(atSeconds: 99999) == 1)
    }

    @Test("a recording with nothing above the floor counts position alone")
    func quietRecordingIsUniform() {
        let profile = VoicedProfile(levels: Array(repeating: 0.00001, count: 200))
        #expect(abs(profile.fraction(atSeconds: 50) - 0.5) < 0.001)
    }

    @Test("samples are measured in half-second buckets")
    func profileFromSamples() {
        let rate = Double(WhisperKit.sampleRate)
        let quiet = [Float](repeating: 0, count: Int(10 * rate))
        let loud = (0..<Int(10 * rate)).map { Float(sin(Double($0) * 0.05)) * 0.3 }
        let profile = VoicedProfile(samples: quiet + loud, sampleRate: rate)
        let half = profile.fraction(atSeconds: 10)
        #expect(half < 0.4)
        #expect(half > 0.2)
    }

    @Test("the countdown follows the recent rate, not the whole run's")
    func etaForgetsAnOldStretch() {
        var calc = ETACalculator()
        let start = Date(timeIntervalSince1970: 0)
        calc.observe(progress: 0, at: start)
        calc.observe(progress: 0.5, at: start.addingTimeInterval(50))
        calc.observe(progress: 0.52, at: start.addingTimeInterval(200))
        calc.observe(progress: 0.54, at: start.addingTimeInterval(300))
        let remaining = calc.remainingSeconds(at: start.addingTimeInterval(300))
        let overall = (1 - 0.54) / (0.54 / 300)
        #expect(remaining != nil)
        #expect(remaining! > overall * 3)
    }

    @Test("preparing reads 1 only once the first decode lands, so it never sits frozen at 100 percent")
    func preparingStopsShortOfOne() {
        #expect(WhisperKitTranscriber.preparedStep < 1)
        #expect(WhisperKitTranscriber.measuredStep < WhisperKitTranscriber.preparedStep)
    }

    @Test("a sign-off pass enters its own stage once and counts on the recording's seconds")
    func signOffStage() {
        let stages = OSAllocatedUnfairLock(initialState: [TranscribeStage]())
        let seconds = OSAllocatedUnfairLock(initialState: [Double]())
        let silenced = OSAllocatedUnfairLock(initialState: 0)
        let handlers = TranscribeHandlers(
            onProgress: { value in seconds.withLock { $0.append(value) } },
            onStage: { stage in stages.withLock { $0.append(stage) } }
        )
        let samples = [Float](repeating: 0, count: 10 * WhisperKit.sampleRate)
        let progress = WhisperKitTranscriber.stageProgress(.checkingSignOffs, of: samples, handlers: handlers) {
            silenced.withLock { $0 += 1 }
        }
        progress?(0)
        progress?(0.5)
        progress?(1)
        #expect(stages.withLock { $0 } == [.checkingSignOffs])
        #expect(silenced.withLock { $0 } == 1)
        #expect(seconds.withLock { $0 }.map { ($0 * 10).rounded() / 10 } == [0, 5, 10])
    }

    @Test("a stereo 48 kHz file read in several slices comes out mono at 16 kHz, and the reserve stays bounded")
    func readSamplesAcrossSlices() throws {
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("prep-stereo-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        do {
            let file = try AVAudioFile(forWriting: wav, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 4))
            buffer.frameLength = 48_000 * 4
            for channel in 0..<2 {
                let data = try #require(buffer.floatChannelData)[channel]
                for index in 0..<Int(buffer.frameLength) { data[index] = 0.25 }
            }
            try file.write(from: buffer)
        }
        let reports = OSAllocatedUnfairLock(initialState: [Double]())
        let samples = try WhisperKitTranscriber.readSamples(
            path: wav.path, channelMode: .sumChannels(nil), sliceSeconds: 1.024, progress: { value in reports.withLock { $0.append(value) } }
        )
        let seen = reports.withLock { $0 }
        #expect(seen.count == 4)
        #expect(seen == seen.sorted() && seen.last == 1)
        #expect(abs(samples.count - 16_000 * 4) < 4096)
        #expect(samples.capacity < Int(WhisperKitTranscriber.reservedSeconds * 16_000) + 16_000 * 2)
    }

    @Test("reading a file reports how far it is read and holds every sample")
    func readSamplesReports() throws {
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("prep-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        do {
            let file = try AVAudioFile(forWriting: wav, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024 * 47))
            buffer.frameLength = 1024 * 47
            try file.write(from: buffer)
        }
        let reports = OSAllocatedUnfairLock(initialState: [Double]())
        let samples = try WhisperKitTranscriber.readSamples(
            path: wav.path, channelMode: .sumChannels(nil), progress: { value in reports.withLock { $0.append(value) } }
        )
        #expect(samples.count == 1024 * 47)
        #expect(reports.withLock { $0 }.last == 1)
    }
}
