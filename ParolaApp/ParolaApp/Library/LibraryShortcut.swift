import Foundation
import ParolaCore

/// One button the Library page and the sidebar offer: a recording, a tool, or a page.
struct LibraryShortcut: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case recordApp, microphone, systemAudio, liveCaptions, scratchpad, openFiles, link, batch
    }

    var kind: Kind
    var bundleID: String?
    var appName: String?

    static func app(bundleID: String, name: String) -> LibraryShortcut {
        LibraryShortcut(kind: .recordApp, bundleID: bundleID, appName: name)
    }

    static func of(_ kind: Kind) -> LibraryShortcut {
        LibraryShortcut(kind: kind)
    }

    var id: String {
        kind == .recordApp ? "app.\(bundleID ?? "")" : kind.rawValue
    }

    /// The feature that has to be on in this build, nil for a shortcut that always works.
    var feature: ParolaFeature? {
        switch kind {
        case .recordApp, .systemAudio: .meetings
        case .microphone: .micRecording
        case .liveCaptions: .liveCaptions
        case .scratchpad: .dictation
        case .link: .youtube
        case .batch: .batch
        case .openFiles: nil
        }
    }

    /// Whether pressing it starts a take, so its tile carries the recording dot.
    var startsRecording: Bool {
        switch kind {
        case .recordApp, .microphone, .systemAudio: true
        case .liveCaptions, .scratchpad, .openFiles, .link, .batch: false
        }
    }

    var systemImage: String {
        switch kind {
        case .recordApp, .systemAudio: DS.Symbol.systemAudio
        case .microphone: DS.Symbol.microphone
        case .liveCaptions: "captions.bubble"
        case .scratchpad: "note.text"
        case .openFiles: DS.Symbol.openFiles
        case .link: "link"
        case .batch: DS.Symbol.queue
        }
    }

    /// The source key for a shortcut that has no app name in it.
    var titleKey: String {
        switch kind {
        case .recordApp: "Record %@"
        case .microphone: "Record Microphone"
        case .systemAudio: "Record System Audio"
        case .liveCaptions: "Live Captions"
        case .scratchpad: "Scratchpad"
        case .openFiles: "Open Files…"
        case .link: "Transcribe Link…"
        case .batch: "Queue"
        }
    }

    var helpKey: String {
        switch kind {
        case .recordApp: "Records only the sound %@ plays."
        case .microphone: "Starts a take from the microphone."
        case .systemAudio: "Records everything your Mac plays."
        case .liveCaptions: "Captions what your Mac plays or what you say, in a floating window."
        case .scratchpad: "Opens the dictation scratchpad."
        case .openFiles: "Choose audio or video files to transcribe."
        case .link: "Transcribe a link from YouTube or another site."
        case .batch: "Opens the Queue."
        }
    }

    /// A tile's name: the menus' title without the ellipsis a button that opens something carries, and with Teams short enough for the tile.
    func tileTitle(appName resolved: String? = nil, bundle: Bundle = .main) -> String {
        switch kind {
        case .openFiles: String(localized: "Open Files", bundle: bundle)
        case .link: String(localized: "Transcribe Link", bundle: bundle)
        case .recordApp: title(appName: (resolved ?? appName)?.replacingOccurrences(of: "Microsoft Teams", with: "Teams"), bundle: bundle)
        default: title(appName: resolved, bundle: bundle)
        }
    }

    func title(appName resolved: String? = nil, bundle: Bundle = .main) -> String {
        let key = String.LocalizationValue(stringLiteral: titleKey)
        guard kind == .recordApp else { return String(localized: key, bundle: bundle) }
        return String(format: String(localized: key, bundle: bundle), resolved ?? appName ?? bundleID ?? "")
    }

    func help(appName resolved: String? = nil, bundle: Bundle = .main) -> String {
        let key = String.LocalizationValue(stringLiteral: helpKey)
        let base = String(localized: key, bundle: bundle)
        let text = kind == .recordApp ? String(format: base, resolved ?? appName ?? bundleID ?? "") : base
        guard startsRecording else { return text }
        return text + " " + String(localized: "Pressing it starts a recording.", bundle: bundle)
    }
}

/// The meeting apps the defaults look for, in the order the first installed one wins.
enum MeetingShortcutApps {
    struct App: Equatable, Sendable {
        let name: String
        let bundleIDs: [String]
    }

    static let all: [App] = [
        App(name: "Zoom", bundleIDs: ["us.zoom.xos"]),
        App(name: "Microsoft Teams", bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"]),
        App(name: "Webex", bundleIDs: ["Cisco-Systems.Spark", "com.cisco.webexmeetingsapp", "com.cisco.webex.meetings"]),
        App(name: "Google Meet", bundleIDs: ["com.google.Meet"]),
    ]

    /// Each meeting app that is installed, under the first of its bundle IDs that is.
    static func installed(where isInstalled: (String) -> Bool) -> [LibraryShortcut] {
        all.compactMap { app in
            app.bundleIDs.first(where: isInstalled).map { LibraryShortcut.app(bundleID: $0, name: app.name) }
        }
    }
}

extension LibraryShortcut {
    /// The first installed meeting app, else system audio; then captions, files and links.
    static func defaults(meetingApps: [LibraryShortcut]) -> [LibraryShortcut] {
        [meetingApps.first ?? .of(.systemAudio), .of(.liveCaptions), .of(.openFiles), .of(.link)]
    }

    /// The shortcut an `id` names: a kind such as `microphone`, or `app.<bundleID>`.
    static func fromID(_ id: String) -> LibraryShortcut? {
        if id.hasPrefix("app.") {
            let bundleID = String(id.dropFirst(4))
            return bundleID.isEmpty ? nil : .app(bundleID: bundleID, name: MeetingDetector.knownMeetingApps[bundleID] ?? bundleID)
        }
        return Kind(rawValue: id).flatMap { $0 == .recordApp ? nil : .of($0) }
    }

    static func encode(_ list: [LibraryShortcut]) -> String? {
        (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func decode(_ text: String) -> [LibraryShortcut]? {
        guard let list = try? JSONDecoder().decode([LibraryShortcut].self, from: Data(text.utf8)) else { return nil }
        var seen = Set<String>()
        return list.filter { ($0.kind != .recordApp || $0.bundleID != nil) && seen.insert($0.id).inserted }
    }
}
