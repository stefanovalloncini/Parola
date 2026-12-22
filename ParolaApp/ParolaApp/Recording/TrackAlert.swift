import Foundation
import ParolaCore

/// A track of the running take that brings no sound, as its warning names it while it lasts.
enum TrackAlert: Equatable {
    case micSendsNothing
    /// The microphone sends buffers of nothing but zeros: cut off somewhere, not a quiet room.
    case micAllZeros
    /// The Mac side: a meeting's call, or the app a take records, named.
    case macSendsNothing(app: String?)
    /// A take of the whole Mac: something plays and none of it arrives.
    case wholeMacSendsNothing

    /// How long after an unmute the microphone's meter is not read.
    static let unmuteGrace: Duration = .seconds(1)

    func message(bundle: Bundle = .main) -> String {
        switch self {
        case .micSendsNothing: String(localized: "No sound from the microphone.", bundle: bundle)
        case .micAllZeros: String(localized: "The microphone is silent.", bundle: bundle)
        case .macSendsNothing(nil): String(localized: "No sound from the call.", bundle: bundle)
        case .macSendsNothing(let app?): String(localized: "No sound from \(app).", bundle: bundle)
        case .wholeMacSendsNothing: String(localized: "No sound from your Mac.", bundle: bundle)
        }
    }

    var symbol: String {
        switch self {
        case .micSendsNothing, .micAllZeros: "mic.slash"
        case .macSendsNothing, .wholeMacSendsNothing: "speaker.slash"
        }
    }

    /// The Mac side first, as it is the take's own track; nil for a track the take doesn't record or doesn't watch.
    static func of(mac: TrackHealth?, mic: TrackHealth?, app: @autoclosure () -> String?) -> TrackAlert? {
        if mac == .sendsNothing { return .macSendsNothing(app: app()) }
        switch mic {
        case .sendsNothing?: return .micSendsNothing
        case .allZeros?: return .micAllZeros
        case .sending?, nil: return nil
        }
    }
}
