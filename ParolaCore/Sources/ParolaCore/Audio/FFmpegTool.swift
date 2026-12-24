#if os(macOS)
import Foundation
import os

/// ffmpeg, for the downloads macOS can't read on its own and the files its decoder gives up on partway.
enum FFmpegTool {
    typealias Ending = ToolProcess.Ending

    private static let verified = OSAllocatedUnfairLock(initialState: Set<String>())

    static func locate(searchPath: String = YouTubeProcess.augmentedEnvironment()["PATH"] ?? "") -> String? {
        for directory in searchPath.split(separator: ":") {
            let candidate = "\(directory)/ffmpeg"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// A copy can exist and still die at launch (a Homebrew build with its libraries gone), so `-version` runs; only a copy that starts is remembered.
    static func starts(at path: String, clock: any Clock<Duration> = ContinuousClock()) async -> Bool {
        if verified.withLock({ $0.contains(path) }) { return true }
        guard case .exited(0)? = try? await run(path, ["-version"], budget: .seconds(10), clock: clock) else { return false }
        verified.withLock { _ = $0.insert(path) }
        return true
    }

    /// Writes silence for sound that starts late or breaks off, as in a screen recording: the engines' decoder skips such a stretch, and every line after it would come too early.
    private static let keepsTime = ["-af", "aresample=async=1:first_pts=0"]

    /// Re-encodes the first audio stream as AAC in an m4a file.
    static func convertToM4A(
        _ input: URL, to output: URL, using ffmpeg: String, budget: Duration, clock: any Clock<Duration>
    ) async throws -> Ending {
        try await run(
            ffmpeg,
            ["-nostdin", "-y", "-v", "error", "-i", input.path, "-map", "0:a:0", "-vn"] + keepsTime + ["-c:a", "aac", "-b:a", "160k", output.path],
            budget: budget,
            clock: clock
        )
    }

    /// The first audio stream as AAC Apple's decoder plays to the end, through AudioToolbox's encoder where this ffmpeg has it.
    static func convertForPlayback(
        _ input: URL, to output: URL, using ffmpeg: String, bitrate: Int, budget: Duration, clock: any Clock<Duration>
    ) async throws -> Ending {
        var ending = Ending.failedToStart
        for encoder in ["aac_at", "aac"] {
            ending = try await run(
                ffmpeg,
                ["-nostdin", "-y", "-v", "error", "-i", input.path, "-map", "0:a:0", "-vn"] + keepsTime + ["-c:a", encoder, "-b:a", "\(bitrate)", output.path],
                budget: budget,
                clock: clock
            )
            if case .exited(let status) = ending, status != 0 { continue }
            return ending
        }
        return ending
    }

    /// The first audio stream as 16 kHz mono PCM, which every engine opens and no Apple decoder can refuse.
    static func convertToWAV(
        _ input: URL, to output: URL, using ffmpeg: String, budget: Duration, clock: any Clock<Duration>
    ) async throws -> Ending {
        try await run(
            ffmpeg,
            ["-nostdin", "-y", "-v", "error", "-i", input.path, "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", output.path],
            budget: budget,
            clock: clock
        )
    }

    private static func run(
        _ path: String, _ arguments: [String], budget: Duration, clock: any Clock<Duration>
    ) async throws -> Ending {
        try await ToolProcess.run(
            path, arguments, environment: YouTubeProcess.augmentedEnvironment(), budget: budget, clock: clock
        ).ending
    }
}
#endif
