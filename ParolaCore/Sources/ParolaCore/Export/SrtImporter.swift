import Foundation

/// Parses SubRip (.srt) subtitle files into a ``Transcript``.
public enum SrtImporter {
    public static func parse(contentsOf url: URL) throws -> Transcript {
        let data = try Data(contentsOf: url)
        let raw = String(decoding: data, as: UTF8.self)
        return parse(raw)
    }

    public static func parse(_ raw: String) -> Transcript {
        var reader = SubtitleReader(raw)
        while let first = reader.nextBlock() {
            if Int(first.trimmingCharacters(in: .whitespaces)) != nil { reader.skipLine() }
            reader.readCue()
        }
        return reader.transcript(modelName: "imported-srt")
    }
}
