#if os(macOS)
import Foundation

/// Local files macOS can't open, like .mkv, .webm and .wmv, go through ffmpeg into a scratch copy the engines read; the file itself is never touched.
public enum MediaConversion {
    public static func ffmpegPath() -> String? {
        FFmpegTool.locate()
    }

    /// A media file intake takes by name that AVFoundation can't open.
    public static func needsConversion(_ url: URL) -> Bool {
        MediaFileKind(url: url).isMedia && !MediaFileKind.isOpenableByMacOS(name: url.lastPathComponent)
    }

    static func openableCopy(of url: URL, ffmpeg: String?, clock: any Clock<Duration>) async throws -> URL {
        try await copy(
            of: url, as: "m4a", ffmpeg: ffmpeg, clock: clock,
            missing: FixedFailureText.fileNeedsFFmpeg, failed: FixedFailureText.fileConversionFailed,
            convert: FFmpegTool.convertToM4A
        )
    }

    /// For a file macOS opens and then stops decoding partway, as Apple's AAC decoder does on a packet over 1 KB.
    static func decodedCopy(of url: URL, ffmpeg: String?, clock: any Clock<Duration>) async throws -> URL {
        try await copy(
            of: url, as: "wav", ffmpeg: ffmpeg, clock: clock,
            missing: FixedFailureText.audioPartlyUndecodable, failed: FixedFailureText.audioUndecodable,
            convert: FFmpegTool.convertToWAV
        )
    }

    private static func copy(
        of url: URL,
        as pathExtension: String,
        ffmpeg: String?,
        clock: any Clock<Duration>,
        missing: String,
        failed: String,
        convert: (URL, URL, String, Duration, any Clock<Duration>) async throws -> FFmpegTool.Ending
    ) async throws -> URL {
        guard let ffmpeg, await FFmpegTool.starts(at: ffmpeg, clock: clock) else {
            ParolaLog.notice(.models, "a file macOS can't decode needs ffmpeg, and none runs")
            throw ParolaError.unreadableFile(name: url.lastPathComponent, reason: missing)
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-convert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "." + pathExtension)
        let ending: FFmpegTool.Ending
        do {
            ending = try await convert(url, output, ffmpeg, budget(for: url), clock)
        } catch {
            discard(output)
            throw error
        }
        guard ending == .exited(0), FileManager.default.fileExists(atPath: output.path) else {
            ParolaLog.error(.models, "ffmpeg could not convert a local file")
            discard(output)
            throw ParolaError.unreadableFile(name: url.lastPathComponent, reason: failed)
        }
        return output
    }

    static func discard(_ converted: URL) {
        try? FileManager.default.removeItem(at: converted.deletingLastPathComponent())
    }

    /// ffmpeg pulls the audio out far faster than real time, so the size bounds it: two minutes, or a second per 2 MB.
    private static func budget(for url: URL) -> Duration {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        return .seconds(max(120, Int(bytes / 2_000_000)))
    }
}
#endif
