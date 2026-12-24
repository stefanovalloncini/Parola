import Foundation

/// How long a long file takes on a phone with little memory, from the speeds WhisperKit's makers measured on it:
/// https://huggingface.co/spaces/argmaxinc/whisperkit-benchmarks
enum ReadingSpeed {
    /// Seconds of sound read in a second, the slowest measured, by the phone's chip: A14 and A15.
    private static let measured: [String: [String: Double]] = [
        "iPhone13,": ["openai_whisper-small": 6.7, "openai_whisper-base": 23, "openai_whisper-tiny": 40],
        "iPhone14,": ["openai_whisper-small": 10, "openai_whisper-base": 28, "openai_whisper-tiny": 41],
    ]
    private static let longFile = 3_600.0
    /// Room for the checks after the reading, which nobody has measured.
    private static let margin = 1.25

    /// Nil for less than an hour of sound, and for a model or a phone without a figure.
    static func minutes(for seconds: Double, model: String, phone: String = phone) -> Int? {
        guard seconds >= longFile, let speed = measured.first(where: { phone.hasPrefix($0.key) })?.value[model] else { return nil }
        return Int((seconds / speed * margin / 300).rounded(.up)) * 5
    }

    static func note(for seconds: Double, model: String) -> String? {
        guard let minutes = minutes(for: seconds, model: model) else { return nil }
        let time = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return String(localized: "This takes about \(time). You can lock the iPhone meanwhile.")
    }

    static let phone: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}
