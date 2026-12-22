#if os(macOS)
import CoreAudio

/// What a tap takes in: the named processes, or every process but the excluded ones.
@available(macOS 14.2, *)
enum TapScope: Equatable, LogSafe {
    case processes([AudioObjectID])
    case allBut([AudioObjectID])

    var failureText: String {
        switch self {
        case .processes: FixedFailureText.appAudioDidNotStart
        case .allBut: FixedFailureText.systemAudioDidNotStart
        }
    }

    var logToken: String {
        switch self {
        case .processes: "app audio"
        case .allBut: "system audio"
        }
    }

    func makeDescription() -> CATapDescription {
        let description = switch self {
        case .processes(let objects): CATapDescription(stereoMixdownOfProcesses: objects)
        case .allBut(let objects): CATapDescription(stereoGlobalTapButExcludeProcesses: objects)
        }
        description.isPrivate = true
        return description
    }
}
#endif
