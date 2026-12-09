import Foundation
import ParolaCore

/// A microphone switch under way, for the take it belongs to.
struct TakeMicSwitch: Equatable {
    let takeID: Int
    let target: String
}

/// What the take's warning slot says after a switch that didn't go through.
struct TakeMicSwitchNote: Equatable {
    let takeID: Int
    let message: String
}

/// One row of a take's microphone menu; System Default's uid is empty, as in Settings.
struct TakeMicChoice: Equatable {
    let uid: String
    let name: String
    let checked: Bool
}

extension AppModel {
    /// How long the warning slot keeps a switch that didn't go through.
    nonisolated static let micSwitchNoteLife: Duration = .seconds(10)

    /// System Default first, then the Mac's inputs; the input the take listens on is checked, found as the Stage's menu finds it.
    nonisolated static func takeMicChoices(
        devices: [AudioInputDevice], inUse: String?, savedUID: String, bundle: Bundle = .main
    ) -> [TakeMicChoice] {
        let checked = StageDeviceMenu.checkedRow(countingIn: false, takeDevice: inUse, savedUID: savedUID, devices: devices)
        return StageDeviceMenu.rows(devices, bundle: bundle).map { TakeMicChoice(uid: $0.id, name: $0.name, checked: $0.id == checked) }
    }

    /// The row the take's microphone menus check, among the inputs last read.
    var takeMicInUseUID: String? {
        StageDeviceMenu.checkedRow(
            countingIn: false, takeDevice: takeMicDeviceName, savedUID: checkedInputUID(among: takeInputDevices), devices: takeInputDevices
        )
    }

    /// System Default stands for the input that is the default now, so picking it moves nothing while the take listens there.
    nonisolated static func pickMovesInput(_ uid: String, inUse: String?, devices: [AudioInputDevice]) -> Bool {
        let picked = uid.isEmpty ? devices.first(where: \.isDefault)?.uid ?? "" : uid
        return picked != inUse
    }

    /// The name of the input the take's microphone listens on: a mic take's own, or a meeting's You track.
    var takeMicDeviceName: String? {
        recording?.source == .systemAudio ? takeMicDevice : recording?.device
    }

    /// A take with a microphone that is capturing, with no switch under way, can move its microphone; one still starting can't yet.
    var takeCanSwitchMicrophone: Bool {
        recording?.isCapturing == true && takeHasMicrophone && takeMicSwitch == nil && takeMicSwitcher != nil
    }

    /// What moves the take's microphone: the live session, the capture a file take records, or a meeting's You track.
    private var takeMicSwitcher: (@Sendable (String?) async -> MicSwitchOutcome)? {
        guard let take = recording else { return nil }
        switch take.source {
        case .microphone:
            if let stream = streamingSession { return { await stream.switchInput(to: $0) } }
            if let capture = liveSource as? any LiveAudioSource { return { await capture.switchInput(to: $0) } }
            return nil
        case .systemAudio:
            guard let track = micTrack, track.takeID == take.takeID, !track.lostFile, let capture = track.capture else { return nil }
            return { await capture.switchInput(to: $0) }
        }
    }

    /// Moves the take's microphone to the input `uid` names, "" for System Default, for this take only; the setting stays.
    /// A pick of the input it already listens on changes nothing, unless that microphone stopped.
    func switchTakeMicrophone(to uid: String, name: String?) {
        guard let take = recording, takeCanSwitchMicrophone, let switcher = takeMicSwitcher else { return }
        let wasStopped = take.source == .systemAudio && takeMicTrackState == .stopped
        guard wasStopped || Self.pickMovesInput(uid, inUse: takeMicInUseUID, devices: takeInputDevices) else { return }
        let target = name ?? (uid.isEmpty ? String(localized: "System Default") : uid)
        let previous = takeMicDeviceName
        ParolaLog.notice(.audioRecording, "switching a take's microphone")
        takeMicSwitch = TakeMicSwitch(takeID: take.takeID, target: target)
        dropTakeMicSwitchNote()
        noteTipUsed(.takeMicrophone)
        let device = uid.isEmpty ? nil : uid
        Task { [weak self] in
            let outcome = await switcher(device)
            self?.takeMicSwitchEnded(outcome, take: take.takeID, device: device, target: target, previous: previous, wasStopped: wasStopped)
        }
    }

    private func takeMicSwitchEnded(
        _ outcome: MicSwitchOutcome, take takeID: Int, device: String?, target: String, previous: String?, wasStopped: Bool
    ) {
        guard takeMicSwitch?.takeID == takeID else { return }
        takeMicSwitch = nil
        guard let session = recording, session.takeID == takeID, session.isRunning else { return }
        switch outcome {
        case .switched(let name):
            takeSwitchedInput = (takeID, device)
            noteTakeMicDevice(name ?? target, take: takeID)
        case .keptPrevious(let name):
            if let name { noteTakeMicDevice(name, take: takeID) }
            raiseTakeMicSwitchNote(Self.micSwitchFailedMessage(target: target, still: name ?? previous), take: takeID)
        case .unavailable:
            raiseTakeMicSwitchNote(Self.micSwitchFailedMessage(target: target, still: wasStopped ? nil : previous), take: takeID)
        case .stopped:
            // One that stopped with the switch is told by the take's own stop; one already stopped hears the switch didn't help.
            if wasStopped { raiseTakeMicSwitchNote(Self.micSwitchFailedMessage(target: target, still: nil), take: takeID) }
        }
        refreshTakeInputDevices()
    }

    /// Records the input's name where the Stage and the menus read it; a meeting's take keeps its own name for the Mac audio.
    func noteTakeMicDevice(_ name: String, take takeID: Int) {
        guard recording?.takeID == takeID else { return }
        if recording?.source == .systemAudio {
            if takeMicDevice != name { takeMicDevice = name }
        } else {
            updateSession(of: takeID) { $0.device = name }
        }
    }

    private func raiseTakeMicSwitchNote(_ message: String, take takeID: Int) {
        takeMicSwitchNote = TakeMicSwitchNote(takeID: takeID, message: message)
        let clock = clock
        takeMicSwitchNoteExpiry?.cancel()
        takeMicSwitchNoteExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.micSwitchNoteLife, clock: clock)
            guard !Task.isCancelled, self?.takeMicSwitchNote?.takeID == takeID else { return }
            self?.takeMicSwitchNote = nil
        }
    }

    func dropTakeMicSwitchNote() {
        takeMicSwitchNoteExpiry?.cancel()
        takeMicSwitchNoteExpiry = nil
        if takeMicSwitchNote != nil { takeMicSwitchNote = nil }
    }

    /// Reads the Mac's inputs again, off the main thread, for the menus that list them during a take.
    func refreshTakeInputDevices() {
        guard !takeInputsReading else { return }
        takeInputsReading = true
        let lookup = inputDevicesLookup
        Task { [weak self] in
            let devices = await Self.askCoreAudio { lookup() }
            guard let self else { return }
            self.takeInputsReading = false
            if self.takeInputDevices != devices { self.takeInputDevices = devices }
        }
    }

    /// A meeting's You track names the input it opened, off the main thread, as a mic take names its own.
    func nameMicTrackDevice(_ takeID: Int) {
        let lookup = takeInputNameLookup
        Task { [weak self] in
            guard let self else { return }
            let uid = await self.takeInputDeviceUID()
            guard let name = await Self.askCoreAudio({ lookup(uid) }) else { return }
            self.noteTakeMicDevice(name, take: takeID)
        }
    }

    /// The system default input the You lane offers once your microphone stopped mid-meeting; nil while nothing is left to switch to.
    var takeMicSwitchOffer: String? {
        guard takeMicTrackState == .stopped, takeMicSwitch == nil, recording?.isCapturing == true,
              let track = micTrack, track.takeID == recording?.takeID, track.capture != nil, !track.lostFile else { return nil }
        return takeInputDevices.first(where: \.isDefault)?.name
    }

    /// How often the Stage reads the Mac's inputs again while it shows a take's microphone menu, so one plugged in since is listed.
    nonisolated static let takeInputsRead: Duration = .seconds(3)

    /// A take that gives way, or stops capturing, takes its switch state with it.
    func takeMicrophoneChanged(from old: RecordingSession?) {
        let sameTake = recording?.takeID == old?.takeID
        if !sameTake || recording?.isRunning != true {
            dropTakeMicSwitchNote()
            if takeMicSwitch != nil { takeMicSwitch = nil }
            if takeMicDevice != nil { takeMicDevice = nil }
            takeSwitchedInput = nil
        }
        if let take = recording, take.isCapturing, old?.isCapturing != true || !sameTake { refreshTakeInputDevices() }
    }

    nonisolated static func micSwitchFailedMessage(target: String, still: String?, bundle: Bundle = .main) -> String {
        guard let still else { return String(localized: "Couldn't switch to \(target).", bundle: bundle) }
        return String(localized: "Couldn't switch to \(target). Still recording with \(still).", bundle: bundle)
    }

    nonisolated static func micSwitchingMessage(_ target: String, bundle: Bundle = .main) -> String {
        String(localized: "Switching to \(target)…", bundle: bundle)
    }

    nonisolated static func micSwitchOfferTitle(_ name: String, bundle: Bundle = .main) -> String {
        String(localized: "Switch to \(name)", bundle: bundle)
    }
}
