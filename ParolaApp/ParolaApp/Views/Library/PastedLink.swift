import AppKit
import Foundation
import ParolaCore

/// What ⌘V in the main window hands the link sheet: the addresses Parola can fetch, or nothing.
enum PastedLink {
    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= LinkList.longestAddress, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host() != nil,
              url.isYtDlpSupported || url.isDirectMediaLink else { return nil }
        return url
    }

    /// One link or playlist that is all the text, or every link of a text that names several, if Parola can fetch any.
    static func links(from text: String) -> [URL] {
        if let one = url(from: text) { return [one] }
        let list = LinkList(text)
        guard list.links.contains(where: canFetch), list.links.count > 1 || list.others.isEmpty else { return [] }
        return list.links
    }

    /// Each item's URL, or its text when it has none, all read once.
    static func links(on pasteboard: NSPasteboard) -> [URL] {
        let items = pasteboard.readObjects(forClasses: [NSURL.self, NSString.self]) ?? []
        return links(from: items.compactMap { ($0 as? URL)?.absoluteString ?? $0 as? String }.joined(separator: "\n"))
    }

    private static func canFetch(_ url: URL) -> Bool {
        url.isYtDlpSupported || url.isDirectMediaLink || url.isYouTubePlaylist
    }

    /// Looks at the kinds of data on offer, never the data: reading the contents outside a paste can make macOS ask.
    static func mayHoldLink(on pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.URL, .string]) != nil
    }
}
