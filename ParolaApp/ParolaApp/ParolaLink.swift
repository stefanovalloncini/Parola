import Foundation
import ParolaCore

/// What a `parola://` link asks for. A link never deletes, sends or changes data; unknown parameters are ignored.
enum ParolaLink: Equatable {
    case transcribe(path: String)
    case dictate
    case stop
    case record(title: String?)
    case meeting(title: String?)
    case search(query: String?)
    case settings(pane: String?)
    case open(entry: String, seconds: Double?, tab: AppModel.TranscriptPaneMode?)

    init?(url: URL, scheme: String) {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .reduce(into: [String: String]()) { dict, item in
                if let value = item.value { dict[item.name] = value }
            } ?? [:]
        func text(_ name: String) -> String? {
            let value = query[name]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        switch parolaLinkHost(url) {
        case "transcribe":
            guard let path = query["path"] else { return nil }
            self = .transcribe(path: path)
        case "dictate": self = .dictate
        case "stop": self = .stop
        case "record": self = .record(title: text("title"))
        case "meeting": self = .meeting(title: text("title"))
        case "search": self = .search(query: text("q"))
        case "settings": self = .settings(pane: text("pane"))
        case "open":
            guard let entry = query["entry"] else { return nil }
            let seconds = query["t"].flatMap { Timecode.parse($0) ?? Double($0) }
            self = .open(entry: entry, seconds: seconds, tab: seconds == nil ? text("tab").flatMap(AppModel.TranscriptPaneMode.init(rawValue:)) : nil)
        default: return nil
        }
    }
}
