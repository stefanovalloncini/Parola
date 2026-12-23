import Foundation

/// Parses WebVTT (.vtt) subtitle files into a ``Transcript``.
public enum VttImporter {
    public static func parse(contentsOf url: URL) throws -> Transcript {
        let data = try Data(contentsOf: url)
        let raw = String(decoding: data, as: UTF8.self)
        return parse(raw)
    }

    public static func parse(_ raw: String) -> Transcript {
        var reader = SubtitleReader(raw)
        reader.skipLines { !SubtitleReader.isBlank($0) && !$0.contains("-->") }
        while let first = reader.nextBlock() {
            if isBlockKeyword(first) {
                reader.skipLines { !SubtitleReader.isBlank($0) }
                continue
            }
            if !first.contains("-->") { reader.skipLine() }
            reader.readCue()
        }
        return reader.transcript(modelName: "youtube-subs")
    }

    static func isBlockKeyword(_ line: String) -> Bool {
        let prefix = line.split(separator: " ", maxSplits: 1).first.map(String.init) ?? line
        switch prefix.uppercased() {
        case "NOTE", "STYLE", "REGION":
            return true
        default:
            return false
        }
    }
}
