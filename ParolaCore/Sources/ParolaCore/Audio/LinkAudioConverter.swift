#if os(macOS)
import AVFoundation
import Foundation

/// Turns a finished link download into a file the transcription engines open: as it came, through AVFoundation, or through ffmpeg.
struct LinkAudioConverter: Sendable {
    let ffmpegPath: String?
    let site: String?
    let clock: any Clock<Duration>

    private enum Export: Sendable, Equatable {
        case converted
        case unreadable
        case noAudio
    }

    private enum ExportRace: Sendable {
        case finished(Export)
        case outOfTime
    }

    /// `budget` bounds each conversion. `.processing` is reported before the first one starts.
    func openableFile(
        from downloaded: URL, budget: Duration, progress: @Sendable (LinkFetchEvent) -> Void
    ) async throws -> URL {
        if try await opens(downloaded) { return downloaded }
        ParolaLog.notice(.youtube, "the downloaded audio can't be opened, so it is being converted")
        progress(.processing)
        let staged = downloaded.deletingLastPathComponent().appendingPathComponent("converting.m4a")
        defer { try? FileManager.default.removeItem(at: staged) }

        let export = try await exportWithAVFoundation(downloaded, to: staged, budget: budget)
        if export == .noAudio {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noAudio, site: site))
        }
        if export == .converted, try await opens(staged) {
            return try replace(downloaded, with: staged)
        }
        try? FileManager.default.removeItem(at: staged)

        guard let ffmpeg = ffmpegPath, await FFmpegTool.starts(at: ffmpeg, clock: clock) else {
            try Task.checkCancellation()
            ParolaLog.notice(.youtube, "there is no working ffmpeg to convert the download")
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .needsFFmpeg, site: site))
        }
        let ending = try await FFmpegTool.convertToM4A(downloaded, to: staged, using: ffmpeg, budget: budget, clock: clock)
        if case .timedOut = ending { throw timedOut(after: budget) }
        guard ending == .exited(0), try await opens(staged) else {
            ParolaLog.error(.youtube, "ffmpeg could not convert the download")
            let reason: LinkDownloadFailure.Reason = Self.lacksRoom(for: downloaded) ? .diskFull : .conversionFailed
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: reason, site: site))
        }
        return try replace(downloaded, with: staged)
    }

    /// ffmpeg's errors aren't read, so a failed conversion with less room left than the download itself is taken for a full disk.
    static func lacksRoom(for downloaded: URL) -> Bool {
        let folder = downloaded.deletingLastPathComponent()
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
              let size = try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return free < size
    }

    /// The same header read the transcription gate makes, so a file that passes here passes there.
    private func opens(_ file: URL) async throws -> Bool {
        let read = await BoundedFileRead.run(deadline: FileReadDeadline.header, clock: clock) {
            FileAudioSource(url: file).synchronousDuration()
        }
        guard case .done(let duration) = read else {
            try Task.checkCancellation()
            throw ParolaError.fileReadTimedOut(name: file.lastPathComponent)
        }
        return duration != nil
    }

    private func replace(_ downloaded: URL, with converted: URL) throws -> URL {
        let target = downloaded.deletingLastPathComponent().appendingPathComponent("audio.m4a")
        try FileManager.default.removeItem(at: downloaded)
        try FileManager.default.moveItem(at: converted, to: target)
        return target
    }

    private func timedOut(after budget: Duration) -> ParolaError {
        .linkDownloadFailed(LinkDownloadFailure(reason: .timedOut(seconds: Int(budget.components.seconds)), site: site))
    }

    private func exportWithAVFoundation(_ source: URL, to output: URL, budget: Duration) async throws -> Export {
        let clock = clock
        do {
            let race = try await withThrowingTaskGroup(of: ExportRace.self) { group in
                group.addTask {
                    let export = try await Self.exportM4A(from: source, to: output)
                    return .finished(export)
                }
                group.addTask {
                    try await clock.sleep(for: budget)
                    return .outOfTime
                }
                defer { group.cancelAll() }
                return try await group.next() ?? .outOfTime
            }
            guard case .finished(let export) = race else { throw timedOut(after: budget) }
            return export
        } catch let error as ParolaError {
            throw error
        } catch {
            try Task.checkCancellation()
            ParolaLog.notice(.youtube, "AVFoundation could not convert the download", [.error: .error(error)])
            return .unreadable
        }
    }

    private static func exportM4A(from source: URL, to output: URL) async throws -> Export {
        let asset = AVURLAsset(url: source)
        do {
            guard try await asset.load(.isReadable) else { return .unreadable }
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { return .noAudio }
        } catch {
            try Task.checkCancellation()
            return .unreadable
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            return .unreadable
        }
        try await session.export(to: output, as: .m4a)
        return .converted
    }
}
#endif
