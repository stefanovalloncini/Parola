import Foundation

/// The steps between a live take's Stop and its text, each logged with how long it took, so a slow Stop can be read
/// from the log. Steps log only inside `during`: the same decodes and checks run all through a take and stay quiet there.
public enum StopTrace {
    public enum Step: String, LogSafe {
        /// The decode running when Stop landed, from the Stop to its end.
        case runningDecode
        case finalDecode
        /// The lines a stop prints, and those of them over audio the loop heard voice in.
        case heldLines
        /// The language check on the lines a stop prints.
        case check
        case heardLine
        case turnDecode
        case languageDecode
        case rescueDecode
        /// The decode of voice the printed lines stop short of.
        case voicePastLines
        /// The loop's whole flush, from the Stop.
        case flush
        case drained
        case savedAudio
        case finished
        case landed
        case filePass

        public var logToken: String { rawValue }
    }

    @TaskLocal static var isOn = false

    nonisolated(nonsending) static func during<T>(_ operation: nonisolated(nonsending) () async throws -> T) async rethrows -> T {
        try await $isOn.withValue(true, operation: operation)
    }

    /// Logs `step` as ended now, when inside `during`.
    static func ended(_ step: Step, since start: ContinuousClock.Instant, _ fields: [LogField: LogValue] = [:]) {
        guard isOn else { return }
        log(step, since: start, fields)
    }

    public static func log(_ step: Step, since start: ContinuousClock.Instant, _ fields: [LogField: LogValue] = [:]) {
        var fields = fields
        fields[.stage] = .safe(step)
        fields[.elapsed] = .duration(start.duration(to: .now))
        ParolaLog.notice(.streaming, "stop step", fields)
    }
}
