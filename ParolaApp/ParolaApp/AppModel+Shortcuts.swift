import AppKit
import Foundation
import ParolaCore

extension AppModel {
    // MARK: - Shortcuts

    func isAvailable(_ shortcut: LibraryShortcut) -> Bool {
        switch shortcut.kind {
        case .microphone: canStartTake(.microphone)
        case .systemAudio, .recordApp: canStartTake(.systemAudio)
        case .liveCaptions, .scratchpad, .openFiles, .link, .batch: true
        }
    }

    func run(_ shortcut: LibraryShortcut) {
        guard isAvailable(shortcut) else { return }
        switch shortcut.kind {
        case .recordApp:
            guard let bundleID = shortcut.bundleID else { return }
            startAppRecording(bundleID: bundleID, name: installedAppName(bundleID) ?? shortcut.appName ?? bundleID)
        case .microphone: startRecordingFromWindow(source: .microphone)
        case .systemAudio: startRecordingFromWindow(source: .systemAudio)
        case .liveCaptions: toggleLiveCaptions()
        case .scratchpad: scratchpad?.toggle()
        case .openFiles: presentOpenPanel(into: windowIntakeFolder)
        case .link: openLinkSheet(prefill: nil)
        case .batch: openBatch()
        }
    }

    /// A capture scoped to one app only sees the audio processes that exist when it starts, and falls back to the whole mix when none match, so a closed app is refused here.
    func startAppRecording(bundleID: String, name: String) {
        guard appIsRunning(bundleID) else {
            phase = .failed(message: String(localized: "Open \(name) first."))
            return
        }
        pendingCaptureBundleIDs = [bundleID]
        pendingSourceAppBundleID = bundleID
        pendingCallApp = MeetingDetector.knownMeetingApps[bundleID] == nil ? nil : bundleID
        pendingRecordingCategory = .meeting
        startRecording(source: .systemAudio)
    }

    /// The name the store resolved off the main thread; never a LaunchServices call from a view.
    func installedAppName(_ bundleID: String) -> String? {
        shortcuts.appNames[bundleID]
    }

    // MARK: - A link in the search field

    func updateSearchLink() {
        let link = features.isEnabled(.youtube) ? PastedLink.url(from: searchQuery) : nil
        searchLink = link
        searchLinkMatches = link.map { SourceLink.entries(matching: $0, in: libraryEntries) } ?? []
    }

    /// Return in the field and Transcribe on the link page run the link sheet's run, then clear the field.
    func transcribeSearchLink() {
        guard let link = searchLink else { return }
        noteIntake(link: link.absoluteString, folder: windowIntakeFolder)
        transcribeYouTube(urlString: link.absoluteString)
        search("")
    }

    /// Return: open what the link already made, else transcribe it. Any other query is left to search.
    func submitSearchLink(on route: Route) {
        guard route == .transcript, searchLink != nil else { return }
        if !searchLinkMatches.isEmpty { return openSearchLinkMatch() }
        refreshYtDlpAvailability()
        guard ytDlpAvailable || searchLink?.isDirectMediaLink == true else { return }
        transcribeSearchLink()
    }

    /// The library's entries made from this link, newest first.
    func libraryEntries(madeFrom link: URL) -> [LibraryEntry] {
        SourceLink.entries(matching: link, in: libraryEntries)
    }

    /// Open on the entry the link sheet says the link already made.
    func openLinkSheetMatch(_ entry: LibraryEntry) {
        youtubeSheetOpen = false
        _ = loadEntry(entry.id)
    }

    func fetchSearchLinkCaptions() {
        guard let link = searchLink else { return }
        _ = fetchYouTubeSubs(urlString: link.absoluteString)
        search("")
    }

    /// Open on the newest entry made from the link.
    func openSearchLinkMatch() {
        guard let entry = searchLinkMatches.first else { return }
        search("")
        _ = loadEntry(entry.id)
    }
}

extension AppModel {
    /// The Open panel on Applications, for a Record <app> shortcut the lists don't offer.
    func chooseAnotherApp() async {
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard let url = await filePicker.chooseApplication(startingAt: applications),
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        shortcuts.add(.app(bundleID: bundleID, name: name))
    }
}
