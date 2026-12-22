import Foundation
import os

/// How much of a chunked decode is done, as seconds of audio. A turn decodes many chunks at once, so the furthest position any
/// of them has reached runs ahead of the work: the sum of what each chunk has finished doesn't.
final class PieceProgress: Sendable {
    private struct State {
        var pieces: [WhisperChunks.Piece] = []
        var reached: [Int] = []
        var reported = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let sampleRate: Double
    private let windowSamples: Int
    private let report: @Sendable (Double) -> Void

    init(sampleRate: Int, windowSamples: Int, report: @escaping @Sendable (Double) -> Void) {
        self.sampleRate = Double(sampleRate)
        self.windowSamples = windowSamples
        self.report = report
    }

    var isPlanned: Bool { state.withLock { !$0.pieces.isEmpty } }

    func plan(_ pieces: [WhisperChunks.Piece]) {
        state.withLock {
            $0.pieces = pieces
            $0.reached = pieces.map(\.start)
        }
    }

    /// Where in the recording, in seconds, the chunk holding `seek` starts; nil before the run has planned its chunks.
    func chunkStart(ofSeek seek: Int) -> Double? {
        state.withLock { state in
            state.pieces.last { $0.start <= seek }.map { Double($0.start) / sampleRate }
        }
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
    }
}
