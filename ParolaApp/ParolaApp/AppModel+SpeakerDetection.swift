import Foundation
import ParolaCore

/// The kinds of recording Detect speakers can be set for one by one; a link counts as a file, a meeting as app and system audio.
enum SpeakerDetectionKind: String, CaseIterable, Sendable {
    case files
    case microphone
    case systemAudio

    init(_ source: EntrySource) {
        switch source {
        case .file, .web: self = .files
        case .microphone: self = .microphone
        case .systemAudio: self = .systemAudio
        }
    }
}

extension AppModel {
    /// Each kind follows Detect speakers until it is set on its own.
    func detectsSpeakers(in kind: SpeakerDetectionKind) -> Bool {
        switch speakerDetectionRaw(kind) {
        case "on": true
        case "off": false
        default: diarize
        }
    }

    func detectsSpeakers(for source: EntrySource) -> Bool {
        detectsSpeakers(in: SpeakerDetectionKind(source))
    }

    func setDetectsSpeakers(_ isOn: Bool, in kind: SpeakerDetectionKind) {
        let raw = isOn ? "on" : "off"
        switch kind {
        case .files: diarizeFilesRaw = raw
        case .microphone: diarizeMicrophoneRaw = raw
        case .systemAudio: diarizeSystemAudioRaw = raw
        }
    }

    var detectsSpeakersAnywhere: Bool {
        SpeakerDetectionKind.allCases.contains { detectsSpeakers(in: $0) }
    }

    /// The Library page's switch: what a dropped file gets, moving the main switch while files still follow it.
    var detectsSpeakersInFiles: Bool {
        get { detectsSpeakers(in: .files) }
        set {
            if diarizeFilesRaw.isEmpty {
                diarize = newValue
            } else {
                setDetectsSpeakers(newValue, in: .files)
            }
        }
    }

    private func speakerDetectionRaw(_ kind: SpeakerDetectionKind) -> String {
        switch kind {
        case .files: diarizeFilesRaw
        case .microphone: diarizeMicrophoneRaw
        case .systemAudio: diarizeSystemAudioRaw
        }
    }
}
