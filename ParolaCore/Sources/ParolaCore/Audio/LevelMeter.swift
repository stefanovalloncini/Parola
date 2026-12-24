import Foundation
import os

/// How loud a live capture is, written once per buffer from the capture's own thread and read by a meter
/// when it draws. Nothing is pushed to the reader, so a take costs the main thread nothing between frames.
public final class LevelMeter: Sendable {
    /// A buffer at or above this counts as sound; a reader can rest its display clock while none arrives.
    public static let soundFloor: Float = 0.05

    private struct Reading {
        var level: Float = 0
        var peak: Float = 0
        var lastSound: ContinuousClock.Instant?
        var firstReadingAt: ContinuousClock.Instant?
        var lastReadingAt: ContinuousClock.Instant?
        var lastSignalAt: ContinuousClock.Instant?
        var missesSound = false
        var endedAt: ContinuousClock.Instant?
        var keepsTimeFrom: ContinuousClock.Instant?
    }

    private let reading = OSAllocatedUnfairLock(initialState: Reading())
    private static let signposter = OSSignposter(subsystem: "app.parola.core", category: "audio.level")

    public init() {}

    /// `level` is a 0...1 amplitude, as `AudioLevel` maps a buffer; `capturedAt`, when the capture knows it, is when the
    /// buffer's first sample was heard, which a first reading keeps rather than the moment it was metered. `allZeros` says
    /// every sample in it was exactly zero, which only a capture that checks passes.
    public func record(_ level: Float, capturedAt: ContinuousClock.Instant? = nil, allZeros: Bool = false) {
        let clamped = level.isFinite ? min(1, max(0, level)) : 0
        let now = ContinuousClock.now
        let soundNow: ContinuousClock.Instant? = clamped >= Self.soundFloor ? now : nil
        let first = reading.withLock { reading in
            reading.level = clamped
            reading.peak = max(reading.peak, clamped)
            if let soundNow { reading.lastSound = soundNow }
            let first = reading.firstReadingAt == nil
            if first { reading.firstReadingAt = reading.keepsTimeFrom ?? capturedAt ?? now }
            reading.lastReadingAt = now
            if !allZeros { reading.lastSignalAt = now }
            return first
        }
        if first { Self.signposter.emitEvent("first-buffer") }
    }

    /// The most recent buffer's level.
    public var level: Float {
        reading.withLock(\.level)
    }

    /// The loudest buffer since the previous call, so a reader slower than the capture keeps its peaks.
    public func takePeak() -> Float {
        reading.withLock { reading in
            let peak = reading.peak
            reading.peak = reading.level
            return peak
        }
    }

    /// When a buffer last reached `soundFloor`; nil before any did.
    public var lastSound: ContinuousClock.Instant? {
        reading.withLock(\.lastSound)
    }

    /// When this meter's first reading came in, silent or not; nil before any did.
    public var firstReadingAt: ContinuousClock.Instant? {
        reading.withLock(\.firstReadingAt)
    }

    /// When the latest reading came in, silent or not, so a reader can tell a capture that stopped from one gone quiet.
    public var lastReadingAt: ContinuousClock.Instant? {
        reading.withLock(\.lastReadingAt)
    }

    /// When a buffer last carried any sample but zero; nil while every one has been zeros, as an input cut off sends.
    public var lastSignalAt: ContinuousClock.Instant? {
        reading.withLock(\.lastSignalAt)
    }

    /// Something plays and none of it has reached the capture for a while. Only a capture that can tell it from a quiet Mac says so.
    public var missesSound: Bool {
        reading.withLock(\.missesSound)
    }

    func setMissesSound(_ misses: Bool) {
        reading.withLock { $0.missesSound = misses }
    }

    /// Set by a capture whose file starts at this moment, heard or not, and gets what it misses later as silence. A first
    /// reading keeps it, so the take's clock starts where the file does.
    public var keepsTimeFrom: ContinuousClock.Instant? {
        reading.withLock(\.keepsTimeFrom)
    }

    func keepTime(from moment: ContinuousClock.Instant) {
        reading.withLock { $0.keepsTimeFrom = moment }
    }

    /// Where a finished take's track ends, which a reset keeps: when the last reading before the capture stopped came in, or
    /// the Stop for a file filled up to it.
    public var endedAt: ContinuousClock.Instant? {
        reading.withLock(\.endedAt)
    }

    /// `end` is where a file filled with silence past its last reading ends.
    public func reset(endingAt end: ContinuousClock.Instant? = nil) {
        reading.withLock { $0 = Reading(endedAt: end ?? $0.lastReadingAt ?? $0.endedAt) }
    }

    /// Returns `seconds` after the first reading, which a live take can get long before its model is ready, or once
    /// `noAudioLimit` passes with no reading at all.
    public func waitForAudio(
        seconds: Double, noAudioLimit: Duration? = nil, clock: any Clock<Duration> = ContinuousClock()
    ) async {
        let poll = Duration.milliseconds(50)
        var waited = Duration.zero
        var firstReading = firstReadingAt
        while firstReading == nil {
            if let noAudioLimit, waited >= noAudioLimit { return }
            do { try await Task.sleep(for: poll, clock: clock) } catch { return }
            waited += poll
            firstReading = firstReadingAt
        }
        guard let firstReading else { return }
        try? await Task.sleep(for: .seconds(seconds) - firstReading.duration(to: .now), clock: clock)
    }
}
