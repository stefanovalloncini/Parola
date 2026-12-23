import AppKit
import Foundation
import UniformTypeIdentifiers

/// Captures every pasteboard item with the representations a restore can use, so the paste inserter
/// can put back what the user had — images and file references included, not just plain text.
struct PasteboardSnapshot: Sendable {
    static let defaultByteBudget = 32 * 1024 * 1024
    static let defaultTimeBudget: Duration = .milliseconds(300)
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Whether a password manager marked what is on the pasteboard as not for others to read.
    nonisolated static func isConcealed(_ pasteboard: NSPasteboard) -> Bool {
        isMarked(pasteboard, with: [concealedType])
    }

    /// Concealed as a password is, or put there by an app or for a moment only: nobody copied it to be read.
    nonisolated static func isMarkedPrivate(_ pasteboard: NSPasteboard) -> Bool {
        isMarked(pasteboard, with: [concealedType] + ClipboardPasteInserter.transientMarkers)
    }

    private nonisolated static func isMarked(_ pasteboard: NSPasteboard, with marks: [NSPasteboard.PasteboardType]) -> Bool {
        let types = (pasteboard.types ?? []) + (pasteboard.pasteboardItems ?? []).flatMap(\.types)
        return types.contains(where: marks.contains)
    }

    private let items: [[String: Data]]

    private init(items: [[String: Data]]) {
        self.items = items
    }

    var isEmpty: Bool { items.allSatisfy(\.isEmpty) }

    var plainText: String? {
        items.lazy.compactMap { $0[NSPasteboard.PasteboardType.string.rawValue] }.first.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Lazy providers (Office, browsers) can take long to render; this keeps that wait off the main actor.
    static func capture(named name: NSPasteboard.Name, byteBudget: Int = defaultByteBudget) async -> PasteboardSnapshot {
        (try? await OffMain.io { capture(from: NSPasteboard(name: name), byteBudget: byteBudget) }) ?? PasteboardSnapshot(items: [])
    }

    /// A concealed item (a copied password) is never captured or put back: the restore would defeat the manager's timed clear.
    /// Over either budget only the plain text is kept: a big lazy copy (a spreadsheet range rendered as PDF and TIFF) can't hold up the paste.
    nonisolated static func capture(
        from pasteboard: NSPasteboard, byteBudget: Int = defaultByteBudget, timeBudget: Duration = defaultTimeBudget
    ) -> PasteboardSnapshot {
        if isConcealed(pasteboard) {
            return PasteboardSnapshot(items: [])
        }
        let deadline = ContinuousClock.now + timeBudget
        var captured: [[String: Data]] = []
        var budget = byteBudget
        var overBudget = false
        reading: for item in pasteboard.pasteboardItems ?? [] {
            var representations: [String: Data] = [:]
            for type in restorableTypes(of: item) {
                guard ContinuousClock.now < deadline else {
                    overBudget = true
                    break reading
                }
                guard let data = item.data(forType: type) else { continue }
                if data.count > budget {
                    overBudget = true
                    break reading
                }
                budget -= data.count
                representations[type.rawValue] = data
            }
            captured.append(representations)
        }
        if overBudget {
            // A skipped representation would restore a lying half-item (e.g. a file
            // reference without its data); keep only the plain text instead.
            let read = captured.first?[NSPasteboard.PasteboardType.string.rawValue]
            let string = read ?? pasteboard.string(forType: .string).map { Data($0.utf8) }
            captured = string.map { [[NSPasteboard.PasteboardType.string.rawValue: $0]] } ?? []
        }
        return PasteboardSnapshot(items: captured.filter { !$0.isEmpty })
    }

    /// Plain text first, so a capture over budget already holds it, and renderings (images, PDF) last, as they are the slow ones.
    /// Aliases macOS derives again from the real types on restore (dyn., legacy pasteboard names, UTF-16 copies of the text)
    /// and file promises are left out, unless an item offers nothing else.
    nonisolated static func restorableTypes(of item: NSPasteboardItem) -> [NSPasteboard.PasteboardType] {
        let hasText = item.types.contains(.string)
        let usable = item.types.filter { isRestorable($0) && !(hasText && textCopies.contains($0.rawValue)) }
        let types = usable.isEmpty ? item.types : usable
        let renderings = types.filter { $0 != .string && isRendering($0) }
        return types.filter { $0 == .string } + types.filter { $0 != .string && !isRendering($0) } + renderings
    }

    private nonisolated static let textCopies: Set<String> = ["public.utf16-external-plain-text", "public.utf16-plain-text"]

    private nonisolated static func isRendering(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue).map { $0.conforms(to: .image) || $0.conforms(to: .pdf) } ?? false
    }

    private nonisolated static func isRestorable(_ type: NSPasteboard.PasteboardType) -> Bool {
        let raw = type.rawValue
        if raw.hasPrefix("dyn.") || raw.hasPrefix("CorePasteboardFlavorType") || raw.hasSuffix(" pasteboard type") { return false }
        if raw.hasPrefix("NS"), raw.hasSuffix("PboardType") { return false }
        return !promiseTypes.contains(raw)
    }

    private nonisolated static let promiseTypes: Set<String> = [
        "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type",
        "com.apple.pasteboard.promised-suggested-file-name", "com.apple.NSFilePromiseItemMetaData",
    ]

    @MainActor
    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (rawType, data) in representations {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawType))
            }
            return item
        }
        guard !restored.isEmpty else { return }
        pasteboard.writeObjects(restored)
    }
}
