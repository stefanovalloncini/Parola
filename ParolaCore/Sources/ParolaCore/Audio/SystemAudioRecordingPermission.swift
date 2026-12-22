import Foundation

#if canImport(Darwin) && os(macOS)
import Darwin
import CoreAudio
#endif

/// Consent state for the System Audio Recording privacy control that gates
/// process taps. macOS has no public status API, so `current()` reads it via SPI.
public enum SystemAudioRecordingPermission: Sendable, Equatable {
    case granted
    case undetermined
    case denied

    /// What tccd answered for the two controls a process tap runs on, nil where the SPI is missing.
    public struct Reading: Sendable, Equatable {
        public var audioCapture: Int32?
        public var screenCapture: Int32?

        public init(audioCapture: Int32?, screenCapture: Int32?) {
            self.audioCapture = audioCapture
            self.screenCapture = screenCapture
        }

        /// macOS lets a tap run on Screen & System Audio Recording as well as on System Audio Recording Only, so either grant counts.
        public var status: SystemAudioRecordingPermission {
            if screenCapture == 0 { return .granted }
            return audioCapture.map(SystemAudioRecordingPermission.status(fromPreflight:)) ?? .undetermined
        }
    }

    /// `TCCAccessPreflight` answers 0 for allowed, 1 for denied and 2 for never asked (matched against tccd's verdicts on macOS 27.2).
    public static func status(fromPreflight raw: Int32) -> Self {
        switch raw {
        case 0: return .granted
        case 1: return .denied
        default: return .undetermined
        }
    }

    #if canImport(Darwin) && os(macOS)
    public static func current() -> Self {
        read().status
    }

    public static func read() -> Reading {
        TCCPreflightBridge.shared.reading()
    }

    /// Installs and immediately removes a global-tap IO proc so macOS raises the
    /// System Audio Recording consent dialog. The IO proc hookup blocks until the
    /// user answers a pending prompt, so completion means the prompt was resolved.
    @available(macOS 14.2, *)
    public static func triggerConsentPrompt() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                runConsentProbe()
                continuation.resume()
            }
        }
    }

    @available(macOS 14.2, *)
    private static func runConsentProbe() {
        guard (try? LiveAudioSourceFactory.requireRealSystemAudio()) != nil else { return }
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.isPrivate = true
        var tapID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return }
        defer { AudioHardwareDestroyProcessTap(tapID) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Parola Permission Probe",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString]
            ],
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else { return }
        defer { AudioHardwareDestroyAggregateDevice(aggregateID) }

        var procID: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, { _, _, _, _, _ in }) == noErr,
              let procID else { return }
        AudioDeviceDestroyIOProcID(aggregateID, procID)
    }
    #endif
}

#if canImport(Darwin) && os(macOS)

/// Unchecked Sendable: `dlopen` handle and function pointer are loaded once at init and read-only after.
private final class TCCPreflightBridge: @unchecked Sendable {
    static let shared = TCCPreflightBridge()

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    private let preflight: PreflightFn?

    private init() {
        let path = "/System/Library/PrivateFrameworks/TCC.framework/TCC"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            preflight = nil
            return
        }
        // TCC SPI; acceptable for direct distribution, not Mac App Store.
        preflight = dlsym(handle, "TCCAccessPreflight").map {
            unsafeBitCast($0, to: PreflightFn.self)
        }
    }

    func reading() -> SystemAudioRecordingPermission.Reading {
        guard let preflight else { return .init(audioCapture: nil, screenCapture: nil) }
        return .init(
            audioCapture: preflight("kTCCServiceAudioCapture" as CFString, nil),
            screenCapture: preflight("kTCCServiceScreenCapture" as CFString, nil)
        )
    }
}

#endif
