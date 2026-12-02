import WhisperKit

extension DecodingOptions {
    /// These options with the run's own choices laid over them; the standard choices change nothing.
    func applying(_ choice: WhisperDecoding) -> DecodingOptions {
        var options = self
        if !choice.chunksAtPauses { options.chunkingStrategy = nil }
        return options
    }
}
