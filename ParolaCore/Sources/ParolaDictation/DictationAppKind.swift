import Foundation

/// What people write in an app or on a site, for the kinds Fits the app has a style for.
public enum DictationAppKind: CaseIterable, Sendable {
    case chat
    case mail

    /// The kind of the page when a browser shows one, else of the app; nil when Parola knows neither.
    public init?(bundleID: String?, url: URL?) {
        if let url, let kind = Self.allCases.first(where: { kind in kind.sites.contains { Self.shows(url, site: $0) } }) {
            self = kind
        } else if let id = bundleID?.lowercased(), let kind = Self.allCases.first(where: { kind in kind.apps.contains { $0.lowercased() == id } }) {
            self = kind
        } else {
            return nil
        }
    }

    /// The built-in style that suits it.
    public var style: DictationModePreset {
        let name = switch self {
        case .chat: "Message"
        case .mail: "Email"
        }
        return DictationModePreset.builtIns.first { $0.name == name } ?? .voice
    }

    /// Bundle ids, the best known first.
    public var apps: [String] {
        switch self {
        case .chat: [
            "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.microsoft.teams2", "com.microsoft.teams",
            "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "org.whispersystems.signal-desktop", "com.hnc.Discord", "com.facebook.archon",
            "Mattermost.Desktop", "im.riot.app",
        ]
        case .mail: [
            "com.apple.mail", "com.microsoft.Outlook", "com.readdle.SparkDesktop", "com.readdle.smartemail-Mac", "org.mozilla.thunderbird",
            "com.mimestream.Mimestream", "it.bloop.airmail2", "com.freron.MailMate", "ch.protonmail.desktop", "com.superhuman.electron",
        ]
        }
    }

    /// Hosts, some with the start of a path.
    var sites: [String] {
        switch self {
        case .chat: [
            "app.slack.com", "web.whatsapp.com", "web.telegram.org", "discord.com/channels", "teams.microsoft.com", "teams.live.com",
            "teams.cloud.microsoft", "messenger.com", "messages.google.com", "chat.google.com", "mail.google.com/chat",
        ]
        case .mail: [
            "mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft",
            "mail.proton.me", "mail.yahoo.com", "app.fastmail.com", "icloud.com/mail",
        ]
        }
    }

    /// Whole names only, so `notslack.com` is no Slack, and a site covers the names under it.
    private static func shows(_ url: URL, site: String) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let parts = site.split(separator: "/", maxSplits: 1).map(String.init)
        guard host == parts[0] || host.hasSuffix("." + parts[0]) else { return false }
        guard parts.count > 1 else { return true }
        let path = "/" + parts[1]
        return url.path() == path || url.path().hasPrefix(path + "/")
    }
}
