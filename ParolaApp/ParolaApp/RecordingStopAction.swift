import Foundation

/// What Stop does with a recording started from the app.
enum RecordingStopAction: String, CaseIterable, Identifiable {
    case transcribe
    case saveAudioOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .transcribe: return String(localized: "Transcribe it")
        case .saveAudioOnly: return String(localized: "Save the audio only")
        }
    }
}
