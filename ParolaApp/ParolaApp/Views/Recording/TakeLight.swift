import SwiftUI

/// The take's light, one lamp wherever its state shows: a red dot while it records, a grey one while it starts or finishes, a pause sign while it pauses, a warning sign once it stopped.
struct TakeLight: View {
    let take: RecordingSession
    var pulsesFrom: Date?

    nonisolated static let pauseSymbol = "pause.fill"
    nonisolated static let stoppedSymbol = "exclamationmark.triangle.fill"

    /// The sign drawn in the dot's place; nil while the dot shows.
    nonisolated static func symbol(for take: RecordingSession) -> String? {
        switch TakeRemote.lamp(for: take) {
        case .paused: pauseSymbol
        case .stopped: stoppedSymbol
        case .recording, .waiting: nil
        }
    }

    var body: some View {
        let lamp = TakeRemote.lamp(for: take)
        if let symbol = Self.symbol(for: take) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(lamp.tint.color)
                .accessibilityHidden(true)
        } else {
            RecDot(color: lamp.tint.color, pulsesFrom: pulsesFrom)
        }
    }
}
