import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Export sheet layout", .serialized)
struct ExportSheetLayoutTests {
    private func makeModel() -> AppModel {
        let model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            filePicker: TestFilePicker(),
            libraryURL: makeTempLibraryURL("export-sheet-layout")
        )
        model.transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello world.", speaker: "Ada"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Goodbye.", speaker: "Grace"),
            ],
            language: "en",
            modelName: "stub"
        )
        model.openExportSheet()
        model.setExportSpec(ExportSpec(style: .transcript, format: .txt))
        return model
    }

    private func host(_ model: AppModel) -> HostedWindow {
        HostedWindow(ExportSheet().environment(model), width: 820, height: 620)
    }

    private func source() throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/ExportSheetLayoutTests.swift",
            with: "ParolaApp/Views/Export/ExportSheet.swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test("the rows that only move times come with the timestamps")
    func timeRowsComeWithTheTimestamps() {
        let model = makeModel()
        let hosted = host(model)
        defer { hosted.close() }
        func shows(_ leaf: String) -> Bool {
            hosted.host.layoutSubtreeIfNeeded()
            return HostedAccessibility.elements(in: hosted.host).contains { $0.identifier?.hasSuffix(leaf) == true }
        }
        let moving = ["Toggle.EndTimestamps", "Toggle.Milliseconds", "Toggle.MediaTimecode", "TextField.Offset"]
        for leaf in ["Toggle.Timestamps", "Toggle.Speakers", "Picker.Grouping", "Picker.Style", "Picker.Format"] {
            let shown = shows("Export.\(leaf)")
            #expect(shown, "no \(leaf)")
        }
        for leaf in moving {
            let shown = shows("Export.\(leaf)")
            #expect(!shown, "\(leaf) has no times to move")
        }
        var options = model.exportSheetSpec.options
        options.timestamps = true
        model.setExportSpec(ExportSpec(style: .transcript, format: .txt, options: options))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        for leaf in moving {
            let shown = shows("Export.\(leaf)")
            #expect(shown, "no \(leaf) with the timestamps on")
        }
    }

    @Test("a picker row's label stays on one line in English and Italian, for every format")
    func pickerLabelsNeverWrap() throws {
        let rows: [(ExportFormat, [String: String])] = [
            (.html, ["Theme": "Tema", "Grouping": "Raggruppamento"]),
            (.srt, ["Caption length": "Lunghezza dei sottotitoli", "Grouping": "Raggruppamento"]),
            (.txt, ["Grouping": "Raggruppamento"]),
        ]
        for (format, titles) in rows {
            for italian in [false, true] {
                let model = makeModel()
                model.setExportSpec(ExportSpec(style: .transcript, format: format))
                let view = ExportSheet().environment(model).environment(\.locale, Locale(identifier: italian ? "it" : "en"))
                let hosted = HostedWindow(view, width: 820, height: 620)
                defer { hosted.close() }
                let elements = HostedAccessibility.elements(in: hosted.host)
                for (english, translated) in titles {
                    let title = italian ? translated : english
                    let found = elements.first { $0.words.contains(title) }
                    let label = try #require(found, "no \(title) for \(format.rawValue)")
                    #expect(label.frame.height < 20, "\(title) wraps to \(label.frame.height) pt for \(format.rawValue)")
                }
            }
        }
    }

    @Test("Close sits beside Export on the trailing side, and Copy to Clipboard leads")
    func closeSitsBesideTheDefaultButton() throws {
        let model = makeModel()
        let hosted = host(model)
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        func frame(_ leaf: String) throws -> CGRect {
            let found = elements.first { $0.identifier?.hasSuffix(leaf) == true }
            return try #require(found, "no \(leaf)").frame
        }
        let copy = try frame("Export.Button.Copy")
        let close = try frame("Export.Button.Close")
        let export = try frame("Export.Button.Export")
        #expect(copy.minX < close.minX)
        #expect(close.maxX <= export.minX)
        #expect(export.minX - close.maxX < 24)
    }

    @Test("Copy to Clipboard says Copied once the text is on the pasteboard")
    func copyConfirms() async throws {
        let model = makeModel()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("export-layout-\(UUID())"))
        let run = model.copyExportToPasteboard(pasteboard: pasteboard)
        let landed = await run?.value
        #expect(landed == true)
        #expect(pasteboard.string(forType: .string)?.isEmpty == false)
        let sheet = try source()
        #expect(sheet.contains(#"Text(copied ? "Copied" : "Copy to Clipboard")"#))
        #expect(sheet.contains("if await model.copyExportToPasteboard(pasteboard: .general, leaving: personalData.left)?.value == true { showCopied() }"))
    }
}
