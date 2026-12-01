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

    /// The saved peaks when they still match the media, else measured now and saved; nil when the media can't be read.
    @concurrent
    public static func loadOrMeasure(bundle: URL, media: URL) async -> LoudnessPeaks? {
        if let saved = read(bundle: bundle, media: media) { return saved }
        guard let source = Source(media: media) else { return nil }
        var peaks = try? await LoudnessPeaks.measure(media)
        #if os(macOS)
        if peaks == nil, !Task.isCancelled,
           let copy = PlaybackCopy.destination(for: media, temporaryFolder: FileManager.default.temporaryDirectory),
           FileManager.default.fileExists(atPath: copy.path) {
            peaks = try? await LoudnessPeaks.measure(copy)
        }
        #endif
        guard let peaks, !Task.isCancelled else { return nil }
        do {
            try write(peaks, bundle: bundle, source: source)
        } catch {
            ParolaLog.notice(.library, "loudness was not saved", [.error: .error(error)])
        }
        return peaks
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func integer(_ bytes: [UInt8], at offset: Int, size: Int) -> UInt64 {
        (0..<size).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }
}
