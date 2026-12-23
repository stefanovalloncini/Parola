import Foundation
import Observation
import ParolaCore

/// How far a file run is and the words it has so far, apart from its phase: a percent or a new line redraws only what reads it.
@MainActor
@Observable
final class FileRunProgress {
    private(set) var stage: TranscribeStage?
    /// The part of the file that has been read, in whole percents; nil while there is nothing to count.
    private(set) var fraction: Double?
    private(set) var lines: [LiveLine] = []

    func clear() {
        enter(nil)
        if !lines.isEmpty { lines = [] }
    }

    func enter(_ stage: TranscribeStage?) {
        if self.stage != stage { self.stage = stage }
        if fraction != nil { fraction = nil }
    }

    func read(_ part: Double) {
        guard stage == .transcribing else { return }
        let shown = (min(max(part, 0), 1) * 100).rounded(.down) / 100
        if shown > fraction ?? 0 { fraction = shown }
    }

    /// Lines come in the order they were decoded, which isn't always the order they were said in.
    func add(_ new: [LiveLine]) {
        lines = (lines + new).sorted { $0.start < $1.start }
    }
}
