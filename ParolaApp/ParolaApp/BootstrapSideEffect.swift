import Foundation

enum BootstrapSideEffect: Sendable, Hashable {
    case sparkle
    case launchAtLogin
    case menuBarExtra
    case dockIconRegistration
    case appIntentsDonation
    case meetingDetector
    case watchedFolders
    case dictationHotkey
    case micHotkey
    case captionsHotkey
    case scratchpadHotkey
    /// The shortcuts that pause, mark or mute a take from any app; they hold their keys only while a take records.
    case takeHotkeys
    /// The system notification center, which a sandbox or a test host never reaches, so neither asks for permission.
    case notifications
    /// The Mac's sleep and wake, which a gate run on a Mac that sleeps must not turn into paused test takes.
    case systemSleep
    case libraryPurgeOnLaunch
    case dictationHistorySweep
    case refreshYtDlp
    case liveCaptionsTranslateRestore
    case automationBridge
    case modelsPathSync
    case diagnosticsLog
    case staleWindowKeyPrune
    /// The Screen Recording and System Audio permission reads, which a test-mode launch skips so it never touches TCC.
    case capturePermissionChecks
    /// The real audio output, Now Playing and media-key targets for Read Aloud; a sandbox or a test reads in silence without it.
    case readAloudSystem
    /// The Mac's Spotlight index, which a sandbox or a test never writes to, so its entries stay out of the real app's results.
    case spotlight
    /// Core Audio's list of the apps on the microphone, read while a file run decodes, so a call slows the run.
    case callYield
    /// The level meter in Settings ▸ Microphone, which opens the real input; a sandbox never does, so macOS never asks on its behalf.
    case microphonePreview
    /// The desktop widgets' snapshot, which a sandbox or a test never writes, so the widgets keep showing the real library.
    case desktopWidgets
    /// File transcription and the downloaded language model in the bundled helper process; a sandbox or a test runs them in the app.
    case engineHelper
    /// Apple Reminders, which a sandbox or a test never reads or writes, so it neither asks for access nor adds to the real lists.
    case reminders

    static let all: Set<BootstrapSideEffect> = [
        .sparkle, .launchAtLogin, .menuBarExtra, .dockIconRegistration, .appIntentsDonation,
        .meetingDetector, .watchedFolders, .dictationHotkey, .micHotkey, .captionsHotkey, .scratchpadHotkey, .takeHotkeys, .notifications,
        .systemSleep, .libraryPurgeOnLaunch, .dictationHistorySweep, .refreshYtDlp, .liveCaptionsTranslateRestore,
        .automationBridge, .modelsPathSync, .diagnosticsLog, .staleWindowKeyPrune,
        .capturePermissionChecks, .readAloudSystem, .spotlight, .callYield, .microphonePreview, .desktopWidgets, .engineHelper,
        .reminders,
    ]

    static let testing: Set<BootstrapSideEffect> = [.automationBridge]

    /// Parola Dev runs beside Parola, so it never checks for updates or adds its takes to Spotlight.
    static let dev: Set<BootstrapSideEffect> = all.subtracting([.sparkle, .spotlight])
}
