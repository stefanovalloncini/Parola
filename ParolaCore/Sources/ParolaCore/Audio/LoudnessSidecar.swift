import Foundation

/// The entry's loudness, kept in its bundle beside the manifest so it is worked out once per file. The file names
/// the media's size and modification time; when either changes, reading it gives nil and the peaks are measured again.
public enum LoudnessSidecar {
    public static let fileName = "loudness.peaks"

    static let magic: [UInt8] = Array("PLDN".utf8)
    static let version: UInt8 = 1
    static let headerLength = 27

    public struct Source: Sendable, Equatable {
        public let bytes: UInt64
        public let modifiedMilliseconds: Int64

        public init(bytes: UInt64, modifiedMilliseconds: Int64) {
            self.bytes = bytes
            self.modifiedMilliseconds = modifiedMilliseconds
        }

        public init?(media: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: media.path),
                  let bytes = attributes[.size] as? UInt64,
                  let modified = attributes[.modificationDate] as? Date
            else { return nil }
            self.init(bytes: bytes, modifiedMilliseconds: Int64((modified.timeIntervalSince1970 * 1000).rounded()))
        }
    }

    public static func encode(_ peaks: LoudnessPeaks, source: Source) -> Data {
        var data = Data(capacity: headerLength + peaks.levels.count)
        data.append(contentsOf: magic)
        data.append(version)
        append(UInt16((LoudnessPeaks.secondsPerLevel * 1000).rounded()), to: &data)
        append(source.bytes, to: &data)
        append(UInt64(bitPattern: source.modifiedMilliseconds), to: &data)
        append(UInt32(peaks.levels.count), to: &data)
        data.append(contentsOf: peaks.levels)
        return data
    }

    /// nil for a damaged file, an unknown version, or one written for other media.
    public static func decode(_ data: Data, source: Source) -> LoudnessPeaks? {
        let bytes = [UInt8](data)
        guard bytes.count >= headerLength,
              Array(bytes[0..<4]) == magic,
              bytes[4] == version,
              integer(bytes, at: 5, size: 2) == UInt64((LoudnessPeaks.secondsPerLevel * 1000).rounded()),
              integer(bytes, at: 7, size: 8) == source.bytes,
              integer(bytes, at: 15, size: 8) == UInt64(bitPattern: source.modifiedMilliseconds),
              integer(bytes, at: 23, size: 4) == UInt64(bytes.count - headerLength)
        else { return nil }
        return LoudnessPeaks(levels: Array(bytes[headerLength...]))
    }

    public static func read(bundle: URL, media: URL) -> LoudnessPeaks? {
        guard let source = Source(media: media),
              let data = try? Data(contentsOf: bundle.appendingPathComponent(fileName))
        else { return nil }
        return decode(data, source: source)
    }

    public static func write(_ peaks: LoudnessPeaks, bundle: URL, source: Source) throws {
        try encode(peaks, source: source).write(to: bundle.appendingPathComponent(fileName), options: .atomic)
    }

    /// Peaks with the size and modification time of the media they describe.
    public struct Measured: Sendable, Equatable {
        public let peaks: LoudnessPeaks
        public let source: Source

        public init(peaks: LoudnessPeaks, source: Source) {
            self.peaks = peaks
            self.source = source
        }
    }

    /// The saved peaks when they still match the media, else measured now and saved. nil when the media can't be
    /// read in time, or changed while it was measured: nothing is saved then.
    @concurrent
    public static func loadOrMeasure(
        bundle: URL,
        media: URL,
        measure: @escaping @Sendable (URL) async throws -> LoudnessPeaks = { try await LoudnessPeaks.measure($0) }
    ) async -> Measured? {
        let found = await BoundedFileRead.run(deadline: FileReadDeadline.header) { () -> (source: Source?, saved: LoudnessPeaks?, copy: URL?) in
            let source = Source(media: media)
            let saved = source.flatMap { source in
                (try? Data(contentsOf: bundle.appendingPathComponent(fileName))).flatMap { decode($0, source: source) }
            }
            return (source, saved, playbackCopy(of: media))
        }
        guard case .done(let found) = found, let source = found.source else { return nil }
        if let saved = found.saved { return Measured(peaks: saved, source: source) }
        // The copy is what plays: the track a run fell back to, or the sound of a file macOS can't play to the end.
        var peaks: LoudnessPeaks?
        if let copy = found.copy { peaks = try? await measure(copy) }
        if peaks == nil, !Task.isCancelled {
            peaks = try? await measure(media)
        }
        guard let peaks, !Task.isCancelled else { return nil }
        let after = await BoundedFileRead.run(deadline: FileReadDeadline.header) { Source(media: media) }
        guard case .done(let now) = after, now == source else { return nil }
        do {
            try write(peaks, bundle: bundle, source: source)
        } catch {
            ParolaLog.notice(.library, "loudness was not saved", [.error: .error(error)])
        }
        return Measured(peaks: peaks, source: source)
    }

    private static func playbackCopy(of media: URL) -> URL? {
        #if os(macOS)
        guard let copy = PlaybackCopy.destination(for: media, temporaryFolder: FileManager.default.temporaryDirectory),
              FileManager.default.fileExists(atPath: copy.path) else { return nil }
        return copy
        #else
        return nil
        #endif
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func integer(_ bytes: [UInt8], at offset: Int, size: Int) -> UInt64 {
        (0..<size).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }
}
