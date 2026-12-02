import Foundation
import os

/// `--stream`'s line on stderr: the end of the text decoded so far, drawn again in place as it grows.
final class LiveText: Sendable {
    private struct State {
        var shown: String?
        var finished = false
    }

    private let width: Int
    private let write: @Sendable (String) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        width: Int = LiveText.terminalWidth(),
        write: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }
    ) {
        self.width = width
        self.write = write
    }

    /// What the engine calls with the partial text.
    var handler: @Sendable (String) -> Void {
        { [self] text in show(text) }
    }

    func show(_ text: String) {
        let line = Self.fitted(text, width: width)
        state.withLock { state in
            guard !state.finished, !line.isEmpty, line != state.shown else { return }
            state.shown = line
            write("\r\u{1B}[2K… \(line)")
        }
    }

    /// Clears the line for good: a check's bar or the transcript comes next.
    func finish() {
        state.withLock { state in
            guard !state.finished else { return }
            state.finished = true
            if state.shown != nil { write("\r\u{1B}[2K") }
        }
    }

    /// The last whole words of `text` that fit after "… " without reaching the last column.
    static func fitted(_ text: String, width: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let room = max(1, width - 3)
        guard flat.count > room else { return flat }
        let tail = flat.suffix(room)
        guard let space = tail.firstIndex(of: " ") else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }

    static func terminalWidth() -> Int {
        var size = winsize()
        guard ioctl(STDERR_FILENO, UInt(TIOCGWINSZ), &size) == 0, size.ws_col > 0 else { return 80 }
        return Int(size.ws_col)
    }
}
