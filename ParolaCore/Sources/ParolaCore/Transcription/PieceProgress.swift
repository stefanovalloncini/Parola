import Foundation
import os

/// How much of a chunked decode is done, as seconds of audio. A turn decodes many chunks at once, so the furthest position any
/// of them has reached runs ahead of the work: the sum of what each chunk has finished doesn't.
final class PieceProgress: Sendable {
    private struct State {
        var pieces: [WhisperChunks.Piece] = []
        var reached: [Int] = []
        var reported = 0
        var firstPassDone = false
        var held: [Int: [LiveLine]] = [:]
        /// The chunk whose lines are next in spoken order.
        var speaking = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let sampleRate: Double
    private let windowSamples: Int
    private let report: @Sendable (Double) -> Void
    private let onLines: (@Sendable ([LiveLine]) -> Void)?

    init(
        sampleRate: Int, windowSamples: Int, onLines: (@Sendable ([LiveLine]) -> Void)? = nil, report: @escaping @Sendable (Double) -> Void
    ) {
        self.sampleRate = Double(sampleRate)
        self.windowSamples = windowSamples
        self.report = report
        self.onLines = onLines
    }

    var isPlanned: Bool { state.withLock { !$0.pieces.isEmpty } }

    func plan(_ pieces: [WhisperChunks.Piece]) {
        state.withLock {
            $0.pieces = pieces
            $0.reached = pieces.map(\.start)
        }
    }

    /// The chunk holding `seek`, in seconds of the recording; nil before the run has planned its chunks.
    func chunk(ofSeek seek: Int) -> Range<Double>? {
        state.withLock { state in
            state.pieces.last { $0.start <= seek }.map { Double($0.start) / sampleRate..<Double(max($0.start, $0.end)) / sampleRate }
        }
    }

    /// The lines of the chunk holding `seek`, handed on once every chunk before it has given its own. Chunks are decoded side by
    /// side and end in any order. After the first pass nothing is: what is decoded then corrects lines already handed over.
    func heard(_ lines: [LiveLine], seek: Int) {
        release { state in
            guard !state.firstPassDone, let index = state.pieces.lastIndex(where: { $0.start <= seek }) else { return }
            state.held[index, default: []] += lines
        }
    }

    func finishFirstPass() {
        release { state in
            state.reached = state.pieces.map(\.end)
            state.firstPassDone = true
        }
    }

    private func release(_ change: @Sendable (inout State) -> Void = { _ in }) {
        guard let onLines else { return state.withLock { change(&$0) } }
        let lines = state.withLock { state -> [LiveLine] in
            change(&state)
            var lines: [LiveLine] = []
            for index in state.held.keys.filter({ $0 < state.speaking }).sorted() { lines += state.held.removeValue(forKey: index) ?? [] }
            while state.speaking < state.pieces.count {
                lines += state.held.removeValue(forKey: state.speaking) ?? []
                guard state.reached[state.speaking] >= state.pieces[state.speaking].end else { break }
                state.speaking += 1
            }
            return lines
        }
        if !lines.isEmpty { onLines(lines) }
    }

    /// A window starting at `seek` (samples on the recording's clock) was decoded.
    func windowDecoded(seek: Int) {
        advance { state in
            guard let index = state.pieces.lastIndex(where: { $0.start <= seek }) else { return }
            state.reached[index] = max(state.reached[index], min(seek + windowSamples, state.pieces[index].end))
        }
    }

    func piecesDecoded(_ indices: Range<Int>) {
        advance { state in
            for index in indices where state.pieces.indices.contains(index) {
                state.reached[index] = state.pieces[index].end
            }
        }
    }

    private func advance(_ change: @Sendable (inout State) -> Void) {
        let seconds: Double? = state.withLock { state in
            change(&state)
            let done = zip(state.pieces, state.reached).reduce(0) { $0 + ($1.1 - $1.0.start) }
            guard done > state.reported else { return nil }
            state.reported = done
            return Double(done) / sampleRate
        }
        if let seconds { report(seconds) }
        release()
    }
}
