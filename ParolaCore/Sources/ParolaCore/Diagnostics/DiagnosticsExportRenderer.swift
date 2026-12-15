import Foundation

extension DiagnosticsExport {
    private static let unknown = "unknown"
    private static let labelWidth = 18

    static func render(
        reading: DiagnosticsReading,
        environment: DiagnosticsEnvironment,
        generatedAt: Date,
        crashReports: SystemCrashReports? = nil
    ) -> String {
        let attached = crashReports?.included ?? []
        var lines = ["Parola Diagnostics — generated \(Date.ISO8601FormatStyle().format(generatedAt))"]
        lines += attached.isEmpty
            ? ["No transcript text, file names, or paths are included."]
            : [
                "The log holds no transcript text, file names, or paths.",
                "The crash reports at the end hold file paths and this Mac's model, and no transcript text.",
            ]
        lines.append("")
        lines += header(environment)
        if let crashReports { lines.append(row("Crash reports", crashReportsText(crashReports))) }
        let delivery = deliveryLines(environment.deliveryLog)
        if !delivery.isEmpty {
            lines.append("")
            lines += delivery
        }
        lines.append("")
        if reading.records.isEmpty {
            lines.append("No diagnostics recorded.")
        } else {
            for record in reading.records { lines += recordLines(record) }
        }
        let footer = footerLines(reading)
        if !footer.isEmpty {
            lines.append("")
            lines += footer
        }
        if !attached.isEmpty {
            lines += ["", "System crash reports (\(attached.count))"]
            for report in attached { lines += ["", "==> \(report.name) <==", report.text] }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func crashReportsText(_ reports: SystemCrashReports) -> String {
        let period = "from the last \(SystemCrashReports.maxAgeDays) days"
        let found = reports.included.isEmpty ? "none \(period)" : "\(reports.included.count) \(period)"
        return reports.leftOut > 0 ? "\(found), \(reports.leftOut) more left out over the cap" : found
    }

    private static func header(_ environment: DiagnosticsEnvironment) -> [String] {
        [
            [
                "App \(appVersionText(environment))",
                "macOS \(environment.osVersion)",
                environment.arch,
                byteText(environment.physicalMemoryBytes),
                environment.localeIdentifier,
            ].joined(separator: "  "),
            row("Permissions", permissionsText(environment)),
            row("Engines registered", enginesText(environment.engines)),
            row("Models", modelsText(environment.models)),
            row("Library", libraryText(environment)),
            row("Features", featuresText(environment.features)),
            row("AI models", selectionText(environment.languageModelSelection)),
            row("AI services", environment.aiServices.isEmpty ? "none configured" : environment.aiServices.joined(separator: ", ")),
        ]
    }

    /// Kind and provider only: a model name the user typed and an endpoint they pointed at are not
    /// structural facts, and an API key never reaches this struct at all.
    private static func selectionText(_ selection: LanguageModelSelection) -> String {
        LanguageModelTask.allCases
            .map { "\($0.rawValue)=\(selection[$0].logToken)" }
            .joined(separator: " ")
    }

    /// Destination names, entry ids and note paths stay out: the report promises none of them.
    private static func deliveryLines(_ entries: [DeliveryLogEntry]) -> [String] {
        guard !entries.isEmpty else { return [] }
        return ["Delivery log (\(entries.count))"] + entries.map { entry in
            "  \(Date.ISO8601FormatStyle().format(entry.at))  \(entry.event.rawValue)  attempt \(entry.attempt)"
        }
    }

    private static func row(_ label: String, _ value: String) -> String {
        let padding = String(repeating: " ", count: max(0, labelWidth - label.count))
        return "\(label)\(padding)  \(value)"
    }

    private static func appVersionText(_ environment: DiagnosticsEnvironment) -> String {
        guard let version = environment.appVersion else { return unknown }
        guard let build = environment.appBuild else { return version }
        return "\(version) (\(build))"
    }

    private static func permissionsText(_ environment: DiagnosticsEnvironment) -> String {
        let items: [(String, DiagnosticsEnvironment.Permission?)] = [
            ("microphone", environment.microphone),
            ("screenRecording", environment.screenRecording),
            ("systemAudio", environment.systemAudio),
            ("accessibility", environment.accessibility),
        ]
        let rendered = items.compactMap { name, state in state.map { "\(name)=\($0.rawValue)" } }
        return rendered.isEmpty ? "unknown" : rendered.joined(separator: " ")
    }

    /// The order the app and CLI register engines in, so the row reads the same way every time.
    private static let engineOrder: [EngineID] = [.whisperKit, .parakeet, .appleSpeech, .cohere]

    private static func enginesText(_ engines: [EngineID: Bool]) -> String {
        guard !engines.isEmpty else { return unknown }
        let known = engineOrder.compactMap { id in engines[id].map { (id, $0) } }
        let extra = engines.keys.filter { !engineOrder.contains($0) }
            .sorted { $0.rawValue < $1.rawValue }
            .compactMap { id in engines[id].map { (id, $0) } }
        return (known + extra)
            .map { "\($0.0.logToken)=\($0.1 ? "ok" : "unavailable")" }
            .joined(separator: " ")
    }

    private static func modelsText(_ models: [DiagnosticsEnvironment.InstalledModel]) -> String {
        guard !models.isEmpty else { return "none installed" }
        return models
            .map { "\($0.token.logToken) (\($0.bytes.map(byteText) ?? "size \(unknown)"))" }
            .joined(separator: ", ")
    }

    private static func libraryText(_ environment: DiagnosticsEnvironment) -> String {
        let entries = environment.libraryEntryCount.map { "\($0) entries" } ?? "\(unknown) entries"
        let bytes = environment.libraryBytes.map(byteText) ?? "not measured"
        return "\(entries), \(bytes)"
    }

    private static func featuresText(_ features: FeatureSet) -> String {
        if features == .all { return "all enabled" }
        if features.enabled.isEmpty { return "none enabled" }
        return features.enabled.map(\.rawValue).sorted().joined(separator: ", ")
    }

    private static func recordLines(_ record: ExportedRecord) -> [String] {
        var lines = [
            "\(record.timestampText)  \(record.level)"
                + "  \(shortSubsystem(record.subsystem))/\(record.category)  \(record.message)",
        ]
        if !record.fields.isEmpty {
            let fields = record.fields.keys.sorted()
                .map { "\($0)=\(record.fields[$0] ?? "")" }
                .joined(separator: " ")
            lines.append("    \(fields)")
        }
        return lines
    }

    private static func shortSubsystem(_ subsystem: String) -> String {
        guard let last = subsystem.split(separator: ".").last else { return unknown }
        return String(last)
    }

    private static func footerLines(_ reading: DiagnosticsReading) -> [String] {
        var footer: [String] = []
        if reading.skippedLines > 0 {
            let noun = reading.skippedLines == 1 ? "line" : "lines"
            footer.append(
                "\(reading.skippedLines) \(noun) skipped: unreadable or written by a newer version of Parola."
            )
        }
        if reading.skippedFiles > 0 {
            let noun = reading.skippedFiles == 1 ? "file" : "files"
            footer.append("\(reading.skippedFiles) \(noun) skipped: could not be read.")
        }
        if reading.truncated {
            let cap = reading.maxBytes >= 1_000_000
                ? "\(reading.maxBytes / 1_000_000) MB"
                : "\(reading.maxBytes) bytes"
            footer.append("Oldest records dropped: the store is over the export's \(cap) cap.")
        }
        return footer
    }

    /// 1024-based, one decimal, so 34,359,738,368 bytes reads as the 32 GB the machine advertises.
    static func byteText(_ bytes: UInt64) -> String {
        let units = ["KB", "MB", "GB", "TB"]
        guard bytes >= 1024 else { return "\(bytes) bytes" }
        var value = Double(bytes) / 1024
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        let rounded = (value * 10).rounded() / 10
        let text = rounded == rounded.rounded()
            ? String(Int(rounded))
            : String(format: "%.1f", rounded)
        return "\(text) \(units[index])"
    }
}
