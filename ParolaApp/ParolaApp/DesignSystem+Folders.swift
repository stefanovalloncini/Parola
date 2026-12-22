import SwiftUI
import ParolaCore

extension LibraryTint {
    var color: Color { theme.color }
    var nsColor: NSColor { theme.nsColor }

    private var theme: ThemeColor { .brand(pair) }
}

enum FolderSymbol {
    static let plain = "folder"

    /// What the edit sheet offers. A stored symbol outside this list still draws if the system has it.
    static let choices: [String] = [
        "folder", "briefcase", "person.2", "building.2", "graduationcap", "book",
        "mic", "waveform", "music.note", "film", "phone", "video",
        "star", "heart", "flag", "bookmark", "tag", "lightbulb",
        "hammer", "house", "airplane", "globe", "leaf", "stethoscope",
        "chart.bar", "doc.text", "calendar", "tray", "cart", "camera",
    ]

    static func name(of symbol: String) -> String {
        switch symbol {
        case "briefcase": String(localized: "Briefcase")
        case "person.2": String(localized: "People")
        case "building.2": String(localized: "Buildings")
        case "graduationcap": String(localized: "Graduation Cap")
        case "book": String(localized: "Book")
        case "mic": String(localized: "Microphone")
        case "waveform": String(localized: "Waveform")
        case "music.note": String(localized: "Music")
        case "film": String(localized: "Film")
        case "phone": String(localized: "Phone")
        case "video": String(localized: "Video")
        case "star": String(localized: "Star")
        case "heart": String(localized: "Heart")
        case "flag": String(localized: "Flag")
        case "bookmark": String(localized: "Bookmark")
        case "tag": String(localized: "Tag")
        case "lightbulb": String(localized: "Light Bulb")
        case "hammer": String(localized: "Hammer")
        case "house": String(localized: "House")
        case "airplane": String(localized: "Airplane")
        case "globe": String(localized: "Globe")
        case "leaf": String(localized: "Leaf")
        case "stethoscope": String(localized: "Stethoscope")
        case "chart.bar": String(localized: "Bar Chart")
        case "doc.text": String(localized: "Document")
        case "calendar": String(localized: "Calendar")
        case "tray": String(localized: "Tray")
        case "cart": String(localized: "Cart")
        case "camera": String(localized: "Camera")
        default: String(localized: "Folder")
        }
    }

    static func resolved(_ stored: String?) -> String {
        guard let stored, !stored.isEmpty, NSImage(systemSymbolName: stored, accessibilityDescription: nil) != nil else {
            return plain
        }
        return stored
    }
}

extension LibraryFolder {
    var tint: LibraryTint? { LibraryTint(stored: color) }
    var symbolName: String { FolderSymbol.resolved(symbol) }

    var badge: LibraryFolderBadge {
        LibraryFolderBadge(id: id, name: name, path: name, color: color, symbol: symbol)
    }
}

extension LibraryFolderBadge {
    var tint: LibraryTint? { LibraryTint(stored: color) }
    var symbolName: String { FolderSymbol.resolved(symbol) }
}

/// A folder's symbol in its colour; with no colour it takes the ink around it.
struct FolderGlyph: View {
    let symbol: String
    let tint: LibraryTint?
    var size: CGFloat = 13
    var onAccent = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(onAccent ? DS.Color.onAccent : tint?.color ?? DS.Color.secondaryText)
            .accessibilityHidden(true)
    }
}

/// The rounded square a folder card leads with: the colour as a wash, the symbol on it.
struct FolderTile: View {
    let symbol: String
    let tint: LibraryTint?
    var side: CGFloat = 32

    var body: some View {
        let ink = tint?.color ?? DS.Color.accent
        RoundedRectangle(cornerRadius: DS.Radius.forTile(side: side), style: .continuous)
            .fill(ink.opacity(0.16))
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.46, weight: .semibold))
                    .foregroundStyle(ink)
            }
            .accessibilityHidden(true)
    }
}
