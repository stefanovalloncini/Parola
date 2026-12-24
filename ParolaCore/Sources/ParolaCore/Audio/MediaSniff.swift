import Foundation
import UniformTypeIdentifiers

/// What a media file's first bytes say it is, for a file whose name has no extension or names another kind.
public enum MediaSniff {
    static let headerLength = 4096

    /// The extension the content calls for when the name would be read wrong: none, one macOS doesn't know, or another kind of media.
    /// nil when the name fits, the content isn't media intake takes, or the name is a kind intake turns away on purpose (`.wma`).
    public static func correctedExtension(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if MediaFileKind(url: url) == .unreadable, let type = UTType(filenameExtension: ext), !type.isDynamic { return nil }
        guard let found = fileExtension(ofContentsOf: url), family(of: ext) != family(of: found) else { return nil }
        return found
    }

    /// Only a plain file: opening a pipe would wait for a writer, and reading it would take bytes the engine needs.
    static func fileExtension(ofContentsOf url: URL) -> String? {
        let target = url.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: target) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headerLength) else { return nil }
        return fileExtension(ofHeader: [UInt8](data))
    }

    static func fileExtension(ofHeader bytes: [UInt8]) -> String? {
        func text(_ tag: String, at offset: Int) -> Bool {
            let tag = Array(tag.utf8)
            return bytes.count >= offset + tag.count && Array(bytes[offset..<offset + tag.count]) == tag
        }
        if ["RIFF", "RF64", "BW64"].contains(where: { text($0, at: 0) }) {
            if text("WAVE", at: 8) { return "wav" }
            return text("AVI ", at: 8) ? "avi" : nil
        }
        if text("FORM", at: 0) {
            if text("AIFF", at: 8) { return "aiff" }
            return text("AIFC", at: 8) ? "aifc" : nil
        }
        if text("caff", at: 0) { return "caf" }
        if text("fLaC", at: 0) { return "flac" }
        if text("OggS", at: 0) { return "ogg" }
        if text("#!AMR", at: 0) { return "amr" }
        if text("ftyp", at: 4) { return isoExtension(brand: bytes.count >= 12 ? Array(bytes[8..<12]) : []) }
        if ["moov", "mdat", "wide"].contains(where: { text($0, at: 4) }) { return "mov" }
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) {
            return String(decoding: bytes.prefix(64), as: UTF8.self).contains("webm") ? "webm" : "mkv"
        }
        if bytes.starts(with: asfHeader) { return "wmv" }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0xBA]) { return "mpg" }
        if isTransportStream(bytes, packet: 188, lead: 0) || isTransportStream(bytes, packet: 192, lead: 4) { return "m2ts" }
        if text("ID3", at: 0) { return mpegAudio(bytes, at: id3End(bytes)) ?? "mp3" }
        return mpegAudio(bytes, at: 0)
    }

    private static let asfHeader: [UInt8] = [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C]

    private static func isoExtension(brand: [UInt8]) -> String {
        switch String(decoding: brand, as: UTF8.self) {
        case "M4A ", "M4B ", "M4P ": "m4a"
        case "M4V ", "M4VH", "M4VP": "m4v"
        case "qt  ": "mov"
        case let brand where brand.hasPrefix("3gp") || brand.hasPrefix("3g2"): "3gp"
        default: "mp4"
        }
    }

    private static func isTransportStream(_ bytes: [UInt8], packet: Int, lead: Int) -> Bool {
        guard bytes.count > lead + 2 * packet else { return false }
        return (0..<3).allSatisfy { bytes[lead + $0 * packet] == 0x47 }
    }

    /// Where the audio starts after an ID3v2 tag, whose size is stored seven bits to a byte.
    private static func id3End(_ bytes: [UInt8]) -> Int {
        guard bytes.count >= 10 else { return bytes.count }
        let size = bytes[6..<10].reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
        let footer = bytes[5] & 0x10 != 0 ? 10 : 0
        return 10 + size + footer
    }

    /// An ADTS frame for AAC, or an MPEG audio frame whose version, layer, bit rate and sample rate are all ones the format allows.
    private static func mpegAudio(_ bytes: [UInt8], at offset: Int) -> String? {
        guard offset >= 0, bytes.count >= offset + 4, bytes[offset] == 0xFF else { return nil }
        let second = bytes[offset + 1], third = bytes[offset + 2]
        if second & 0xF6 == 0xF0 { return "aac" }
        guard second & 0xE0 == 0xE0 else { return nil }
        let version = (second >> 3) & 0x3, layer = (second >> 1) & 0x3
        let bitRate = third >> 4, sampleRate = (third >> 2) & 0x3
        guard version != 1, layer != 0, bitRate != 0, bitRate != 0xF, sampleRate != 3 else { return nil }
        return "mp3"
    }

    /// Names that read the same content, so a file named for one of them is left as it is.
    private static let families: [String: String] = {
        let groups: [String: [String]] = [
            "wav": ["wav", "wave", "bwf"],
            "aiff": ["aif", "aiff", "aifc"],
            "ogg": ["ogg", "oga", "opus", "spx", "ogv"],
            "mp3": ["mp3", "mp2", "mp1", "mpa", "mpga"],
            "aac": ["aac", "adts"],
            "mp4": ["mp4", "m4a", "m4b", "m4p", "m4r", "m4v", "mov", "qt", "3gp", "3gpp", "3g2", "3gp2"],
            "amr": ["amr", "3ga"],
            "mkv": ["mkv", "mka", "mks", "mk3d", "webm"],
            "wmv": ["wmv", "wma", "asf"],
            "m2ts": ["m2ts", "mts", "m2t"],
            "mpg": ["mpg", "mpeg", "m2p", "mpe", "vob", "m1v", "m2v"],
        ]
        var families: [String: String] = [:]
        for (family, names) in groups {
            for name in names { families[name] = family }
        }
        return families
    }()

    private static func family(of ext: String) -> String {
        families[ext] ?? ext
    }
}
