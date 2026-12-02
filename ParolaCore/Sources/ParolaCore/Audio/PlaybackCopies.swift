#if os(macOS)
import AudioToolbox
import AVFoundation
import CryptoKit
import Foundation

/// The audio the player plays in place of a file's own when macOS can't open it (.mkv, .webm) or its AAC decoder gives up
/// partway: an AAC copy ffmpeg makes, kept in the entry beside its media, or in the temporary folder for a file outside the library.
public actor PlaybackCopies {
    public static let shared = PlaybackCopies()

    private let ffmpegPath: @Sendable () -> String?
    private let temporaryFolder: URL
    private let clock: any Clock<Duration>
    private var making: [URL: Task<URL?, Never>] = [:]

    public static let defaultTemporaryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-playback", isDirectory: true)

    public init(
        ffmpegPath: @escaping @Sendable () -> String? = MediaConversion.ffmpegPath,
        temporaryFolder: URL = PlaybackCopies.defaultTemporaryFolder,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.ffmpegPath = ffmpegPath
        self.temporaryFolder = temporaryFolder
        self.clock = clock
    }

    /// The copy to play for `media`: one already kept, such as the track a transcription fell back to, or one made now
    /// when the file needs it; nil when the file plays as it is or no copy can be had.
    public func audio(for media: URL) async -> URL? {
        guard let destination = PlaybackCopy.destination(for: media, temporaryFolder: temporaryFolder) else { return nil }
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        let probe = await BoundedFileRead.run(deadline: FileReadDeadline.header) { PlaybackCopy.channelsNeedingCopy(media) }
        guard case .done(let channels?) = probe else { return nil }
        if let running = making[destination] { return await running.value }
        let task = Task { [ffmpegPath, clock] in
            await PlaybackCopy.make(from: media, to: destination, channels: channels, ffmpeg: ffmpegPath(), clock: clock)
        }
        making[destination] = task
        let made = await task.value
        making[destination] = nil
        return made
    }
}

public enum PlaybackCopy {
    /// Apple's AAC decoder refuses a packet over 1 KB per channel with -50; ffmpeg decodes them, and Teams writes them.
    static let decodablePacketBytesPerChannel = 1024
    static let bitratePerChannel = 64_000

    /// The channels to encode for a file the player can't play to the end as it is; nil for any other file.
    static func channelsNeedingCopy(_ url: URL) -> Int? {
        if MediaConversion.needsConversion(url) { return 2 }
        return channelsIfUndecodable(url)
    }

    static func outgrowsDecoder(maximumPacketBytes: Int, channels: Int) -> Bool {
        maximumPacketBytes > decodablePacketBytesPerChannel * max(channels, 1)
    }

    /// The channel count of an AAC file with a packet Apple's decoder refuses, read from the packet table without decoding; nil for any other file.
    static func channelsIfUndecodable(_ url: URL) -> Int? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format) == noErr,
              format.mFormatID == kAudioFormatMPEG4AAC else { return nil }
        var largest: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyMaximumPacketSize, &size, &largest) == noErr else { return nil }
        let channels = Int(format.mChannelsPerFrame)
        return outgrowsDecoder(maximumPacketBytes: Int(largest), channels: channels) ? max(channels, 1) : nil
    }

    /// Named after the media's size and date, so a copy of audio since replaced is never played.
    static func destination(for media: URL, temporaryFolder: URL) -> URL? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: media.path),
              let bytes = attributes[.size] as? UInt64,
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        let fingerprint = "\(bytes)-\(Int64((modified.timeIntervalSince1970 * 1000).rounded()))"
        let folder = media.deletingLastPathComponent()
        if folder.pathExtension == "parola" {
            return folder.appendingPathComponent("\(bundlePrefix)\(fingerprint).m4a")
        }
        let path = SHA256.hash(data: Data(media.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return temporaryFolder.appendingPathComponent("\(path)-\(fingerprint).m4a")
    }

    static let bundlePrefix = "playback-"

    static func make(from media: URL, to destination: URL, channels: Int, ffmpeg: String?, clock: any Clock<Duration>) async -> URL? {
        guard let ffmpeg, await FFmpegTool.starts(at: ffmpeg, clock: clock) else {
            ParolaLog.notice(.models, "a file macOS can't play to the end has no copy to play without ffmpeg")
            return nil
        }
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appendingPathComponent("parola-playback-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("copy.m4a")
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let ending = try await FFmpegTool.convertForPlayback(
                media, to: staged, using: ffmpeg, bitrate: bitratePerChannel * min(channels, 2),
                budget: MediaConversion.budget(for: media), clock: clock
            )
            guard ending == .exited(0), fileManager.fileExists(atPath: staged.path), channelsIfUndecodable(staged) == nil else {
                ParolaLog.error(.models, "ffmpeg could not make a copy to play")
                return nil
            }
            return try place(staged, at: destination, for: media)
        } catch {
            ParolaLog.error(.models, "a copy to play was not kept", [.error: .error(error)])
            return nil
        }
    }

    /// Nil when the media went while the copy was made: an entry whose audio was deleted keeps no copy of it.
    static func place(_ staged: URL, at destination: URL, for media: URL) throws -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: media.path) else { return nil }
        let folder = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        if folder.pathExtension == "parola" { removeCopies(in: folder) }
        try fileManager.moveItem(at: staged, to: destination)
        return destination
    }

    /// Moves a copy a run made into place as `media`'s copy to play; its scratch folder goes with it.
    @discardableResult
    static func keep(_ copy: URL, for media: URL, temporaryFolder: URL = PlaybackCopies.defaultTemporaryFolder) -> Bool {
        let fileManager = FileManager.default
        defer { ConvertScratch.discard(holding: copy) }
        guard let destination = destination(for: media, temporaryFolder: temporaryFolder) else { return false }
        let folder = destination.deletingLastPathComponent()
        let isBundle = folder.pathExtension == "parola"
        guard !isBundle || fileManager.fileExists(atPath: folder.path) else { return false }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            if isBundle { removeCopies(in: folder) }
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: copy, to: destination)
            return true
        } catch {
            ParolaLog.error(.models, "a copy to play was not kept", [.error: .error(error)])
            return false
        }
    }

    /// The copy already kept for `source`, named for its path, size and date, if there is one.
    static func keptCopy(for source: URL, temporaryFolder: URL = PlaybackCopies.defaultTemporaryFolder) -> URL? {
        guard let kept = destination(for: source, temporaryFolder: temporaryFolder),
              FileManager.default.fileExists(atPath: kept.path) else { return nil }
        return kept
    }

    /// Hands a copy kept for a file outside the library to the entry that now holds that file; moving it means it is adopted once.
    static func adopt(_ kept: URL, into media: URL, temporaryFolder: URL = PlaybackCopies.defaultTemporaryFolder) {
        guard let target = destination(for: media, temporaryFolder: temporaryFolder), target != kept else { return }
        let folder = target.deletingLastPathComponent()
        do {
            if folder.pathExtension == "parola" { removeCopies(in: folder) }
            try FileManager.default.moveItem(at: kept, to: target)
        } catch {
            ParolaLog.error(.models, "a copy to play stayed outside the entry", [.error: .error(error)])
        }
    }

    /// Removes a kept copy of another track when `media` is a file the player plays as it is, so only ffmpeg's copies of
    /// files macOS can't play survive.
    static func dropStaleTrackCopy(for media: URL, temporaryFolder: URL = PlaybackCopies.defaultTemporaryFolder) {
        guard let kept = keptCopy(for: media, temporaryFolder: temporaryFolder), channelsNeedingCopy(media) == nil else { return }
        try? FileManager.default.removeItem(at: kept)
    }

    static let keptCopyLifetime: TimeInterval = 24 * 3600

    /// Copies for files outside the library that no entry took within a day.
    static func sweep(_ folder: URL, olderThan lifetime: TimeInterval, now: Date) {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.wholeMatch(of: temporaryName) != nil {
            let file = folder.appendingPathComponent(name)
            guard let modified = (try? fileManager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > lifetime else { continue }
            try? fileManager.removeItem(at: file)
        }
    }

    /// Only the names `destination` writes: a look-alike of the user's own stays.
    private static func removeCopies(in bundle: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bundle.path)) ?? []
        for name in names where name.wholeMatch(of: bundleName) != nil {
            try? FileManager.default.removeItem(at: bundle.appendingPathComponent(name))
        }
    }

    private static var bundleName: Regex<Substring> { /playback-[0-9]+--?[0-9]+\.m4a/ }

    static func isBundleCopyName(_ name: String) -> Bool {
        name.wholeMatch(of: bundleName) != nil
    }
    private static var temporaryName: Regex<Substring> { /[0-9a-f]{16}-[0-9]+--?[0-9]+\.m4a/ }

    /// What the player plays: the copy alone, or the media's own video over the copy's sound.
    @concurrent
    public static func playerAsset(media: URL, audio: URL) async -> AVAsset {
        let copy = AVURLAsset(url: audio)
        let source = AVURLAsset(url: media)
        guard let video = try? await source.loadTracks(withMediaType: .video).first,
              let sound = try? await copy.loadTracks(withMediaType: .audio).first,
              let length = try? await source.load(.duration),
              let soundLength = try? await copy.load(.duration),
              let transform = try? await video.load(.preferredTransform)
        else { return copy }
        let start = (try? await source.loadTracks(withMediaType: .audio).first?.load(.timeRange).start) ?? .zero
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: video, at: .zero)) != nil,
              (try? soundTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(soundLength, CMTimeSubtract(length, start))), of: sound, at: start)) != nil
        else { return copy }
        videoTrack.preferredTransform = transform
        return composition
    }
}
#endif
