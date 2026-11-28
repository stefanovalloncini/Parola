import Foundation

/// Translates the captions' confirmed lines one at a time, in the order they came, away from the
/// main actor. A line that fails is left as it was, and the next one is tried.
@MainActor
final class CaptionLineTranslator {
    struct Line: Sendable {
        let index: Int
        let text: String
    }

    enum Outcome: Sendable {
        case translated(Line, String)
        case failed(Line)
        case unavailable
    }

    private let continuation: AsyncStream<Line>.Continuation
    private var consumer: Task<Void, Never>?

    /// `makeTranslator` runs once, inside the consumer, so a slow session never holds the captions
    /// up: lines confirmed meanwhile wait in the stream. `nil` means no translator can run.
    init(
        source: String,
        target: String,
        makeTranslator: @escaping @Sendable () async -> (any TranscriptTranslating)?,
        report: @escaping @MainActor (Outcome) -> Void
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: Line.self)
        self.continuation = continuation
        consumer = Task {
            guard let translator = await makeTranslator() else {
                report(.unavailable)
                return
            }
            for await line in stream {
                if Task.isCancelled { return }
                do {
                    let result = try await translator.translate([(id: line.index, text: line.text)], from: source, to: target)
                    if Task.isCancelled { return }
                    let translated = result[line.index]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    report(translated.isEmpty ? .failed(line) : .translated(line, translated))
                } catch is CancellationError {
                    return
                } catch {
                    report(.failed(line))
                }
            }
        }
    }

    func enqueue(index: Int, text: String) {
        continuation.yield(Line(index: index, text: text))
    }

    /// Lets the lines already queued finish, then stops.
    func finish() async {
        continuation.finish()
        await consumer?.value
    }

    func cancel() {
        continuation.finish()
        consumer?.cancel()
    }
}
