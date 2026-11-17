import Foundation
import os
import Testing
@testable import ParolaCore

@Suite struct PieceProgressTests {
    private let rate = 100
    private func pieces(_ count: Int) -> [WhisperChunks.Piece] {
        (0..<count).map { WhisperChunks.Piece(start: $0 * 3000, end: ($0 + 1) * 3000, heardTo: ($0 + 1) * 3000) }
    }

    private func make(_ count: Int) -> (PieceProgress, OSAllocatedUnfairLock<[Double]>) {
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        let progress = PieceProgress(sampleRate: rate, windowSamples: 3000) { value in seen.withLock { $0.append(value) } }
        progress.plan(pieces(4))
        return (progress, seen)
    }

    @Test func aWindowFarAheadDoesNotCountTheChunksBeforeIt() {
        let (progress, seen) = make(4)
        progress.windowDecoded(seek: 3 * 3000)
        #expect(seen.withLock { $0 } == [30])
    }

    @Test func finishedTurnsCountInFull() {
        let (progress, seen) = make(4)
        progress.windowDecoded(seek: 3000)
        progress.piecesDecoded(0..<4)
        #expect(seen.withLock { $0 } == [30, 120])
    }

    @Test func repeatedWindowsReportNothingNew() {
        let (progress, seen) = make(4)
        progress.windowDecoded(seek: 0)
        progress.windowDecoded(seek: 0)
        #expect(seen.withLock { $0.count } == 1)
    }

    @Test func aLongPieceCountsItsWindowsAsTheyFinish() {
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        let progress = PieceProgress(sampleRate: rate, windowSamples: 3000) { value in seen.withLock { $0.append(value) } }
        progress.plan([WhisperChunks.Piece(start: 0, end: 5000, heardTo: 5000)])
        progress.windowDecoded(seek: 0)
        progress.windowDecoded(seek: 3000)
        #expect(seen.withLock { $0 } == [30, 50])
    }
}
