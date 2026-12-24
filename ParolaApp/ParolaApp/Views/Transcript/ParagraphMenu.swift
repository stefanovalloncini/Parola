import AppKit
import SwiftUI
import ParolaCore

/// What Copy and Copy Link put on the pasteboard from a transcript, as plain text.
@MainActor
enum TranscriptPasteboard {
    static func write(_ string: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    /// The link that opens the entry at `seconds`.
    static func link(entryID: LibraryEntry.ID, seconds: Double) -> URL? {
        var components = URLComponents()
        components.scheme = AppVariant.current.urlScheme
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "entry", value: entryID),
            URLQueryItem(name: "t", value: String(format: "%.2f", seconds)),
        ]
        return components.url
    }

    /// "Look Up “word”", the selection cut short the way the system's own item does.
    static func lookUpTitle(_ selection: String) -> String {
        let flat = selection.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let shown = flat.count > 24 ? String(flat.prefix(23)) + "…" : flat
        return String(localized: "Look Up “\(shown)”")
    }
}

/// A paragraph's right-click menu in Paragraphs, which VoiceOver lists as the paragraph's actions too.
@MainActor
struct ParagraphMenu {
    /// The segment the click landed on; "here" for every item that acts on a place.
    let segment: TranscriptSegment?
    let context: TranscriptTextMenuContext
    let turnText: String
    let isOneVoice: Bool
    let host: TranscriptHost
    let model: AppModel
    var pasteboard: NSPasteboard = .general
    /// Off where the text is typed into as it stands.
    var offersEdit = true

    var groups: [[MenuActionItem]] {
        [placeItems, copyItems, annotateItems]
    }

    private var hasEntry: Bool { host.entryID != nil }

    /// The items that start something at `segment`; a new "… Here" item belongs in this group.
    var placeItems: [MenuActionItem] {
        var items: [MenuActionItem] = []
        let playback = host.playback
        if playback.player != nil {
            let segment = segment
            items.append(MenuActionItem(
                id: "play", title: Text("Play from Here"), symbol: "play", isEnabled: { segment != nil },
                leaf: "Chunk.MenuItem.Play"
            ) {
                if let segment { playback.play(from: segment) }
            })
        }
        if host.readingKey != nil {
            let model = model
            let segmentID = segment?.id
            items.append(MenuActionItem(
                id: "readFromHere", title: Text("Read Aloud from Here"), symbol: DS.Symbol.readAloud,
                isEnabled: { segmentID != nil && model.readingBlockedReason == nil }, leaf: "Chunk.MenuItem.ReadFromHere"
            ) {
                guard let segmentID else { return }
                Task { await model.readAloud(ReadAloudRequest(kind: .transcript, fromSegment: segmentID)) }
            })
        }
        if host.isEditable {
            items += MarkMenuItems.items(at: segment, hasEntry: hasEntry, model: model, leafPrefix: "Chunk")
        }
        return items
    }

    var copyItems: [MenuActionItem] {
        let pasteboard = pasteboard
        let model = model
        let host = host
        var items: [MenuActionItem] = []
        if let selected = context.selectedText {
            items.append(MenuActionItem(id: "copy", title: Text("Copy"), symbol: "doc.on.doc", leaf: "Chunk.MenuItem.Copy") {
                PersonalDataHider.copy(selected, of: host.transcript, from: model, to: pasteboard)
            })
            if !isOneVoice, let name = TranscriptParagraphRule.speakerLabel(for: segment?.speaker) {
                items.append(MenuActionItem(
                    id: "copyWithSpeakerName", title: Text("Copy with Speaker Name"), symbol: "person.text.rectangle",
                    leaf: "Chunk.MenuItem.CopyWithSpeakerName"
                ) {
                    PersonalDataHider.copy(name + "\n" + selected, of: host.transcript, from: model, to: pasteboard)
                })
            }
        } else {
            let turn = turnText
            items.append(MenuActionItem(
                id: "copy", title: isOneVoice ? Text("Copy Paragraph") : Text("Copy Turn"), symbol: "doc.on.doc",
                leaf: "Chunk.MenuItem.CopyTurn"
            ) {
                PersonalDataHider.copy(turn, of: host.transcript, from: model, to: pasteboard)
            })
        }
        let link = host.entryID.flatMap { entryID in segment.flatMap { TranscriptPasteboard.link(entryID: entryID, seconds: $0.start) } }
        items.append(MenuActionItem(
            id: "copyLink", title: Text("Copy Link"), symbol: "link", isEnabled: { link != nil }, leaf: "Chunk.MenuItem.CopyLink"
        ) {
            if let link { TranscriptPasteboard.write(link.absoluteString, to: pasteboard) }
        })
        if let selected = context.selectedText, let lookUp = context.lookUp {
            items.append(MenuActionItem(
                id: "lookUp", title: Text(verbatim: TranscriptPasteboard.lookUpTitle(selected)), symbol: "character.book.closed",
                leaf: "Chunk.MenuItem.LookUp", perform: lookUp
            ))
        }
        return items
    }

    /// Edits, notes and favorites change the document, so only the main window offers them.
    var annotateItems: [MenuActionItem] {
        guard host.isEditable, let segment else { return [] }
        let model = model
        let hasEntry = hasEntry
        let hasNote = host.note(for: segment.id)?.isEmpty == false
        let isFavorite = host.favorites.contains(segment.id)
        var items: [MenuActionItem] = []
        if offersEdit {
            items.append(MenuActionItem(
                id: "edit", title: Text("Edit Segment"), symbol: "pencil", leaf: "Chunk.MenuItem.Edit"
            ) { model.beginEditing(segment) })
        }
        items += [
            MenuActionItem(
                id: "note", title: hasNote ? Text("Edit Note…") : Text("Add Note…"), symbol: "note.text",
                isEnabled: { hasEntry }, leaf: "Chunk.MenuItem.Note"
            ) { model.beginEditingNote(for: segment) },
            MenuActionItem(
                id: "favorite", title: isFavorite ? Text("Unfavorite") : Text("Favorite"), symbol: isFavorite ? "star.slash" : "star",
                isEnabled: { hasEntry }, leaf: "Chunk.MenuItem.Favorite"
            ) { model.toggleSegmentFavorite(segment.id) },
        ]
        if model.ruleLists.offersIgnorePhrase(segment) {
            items.append(MenuActionItem(
                id: "ignorePhrase", title: Text("Ignore This Phrase…"), symbol: "eye.slash", leaf: "Chunk.MenuItem.IgnorePhrase"
            ) { model.ruleLists.beginIgnoringPhrase(of: segment) })
        }
        return items
    }
}

/// Add Flag Here and Start Chapter Here, the same in a paragraph's menu and a card's.
@MainActor
enum MarkMenuItems {
    static func items(at segment: TranscriptSegment?, hasEntry: Bool, model: AppModel, leafPrefix: String) -> [MenuActionItem] {
        [
            MenuActionItem(
                id: "addFlag", title: Text("Add Flag Here"), symbol: "flag", isEnabled: { segment != nil && hasEntry },
                leaf: "\(leafPrefix).MenuItem.AddFlag"
            ) {
                if let segment { model.addFlag(at: segment.start) }
            },
            MenuActionItem(
                id: "startChapter", title: Text("Start Chapter Here"), symbol: "text.line.first.and.arrowtriangle.forward",
                isEnabled: { segment != nil }, leaf: "\(leafPrefix).MenuItem.StartChapter"
            ) {
                if let segment { model.startChapter(at: segment) }
            },
        ]
    }
}
