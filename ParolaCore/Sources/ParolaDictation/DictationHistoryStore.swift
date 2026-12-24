import AVFoundation
import Foundation
import ParolaCore

/// The dictation history on disk: `records/<id>.json`, `audio/<id>.m4a` and `trash/` for a delete that can be undone.
public actor DictationHistoryStore {
    public let folder: URL
    private var retention: DictationHistoryRetention
    private var compressing: Set<UUID> = []
    private var droppedWhileCompressing: Set<UUID> = []
    private var audioDroppedWhileCompressing: Set<UUID> = []

    private var recordsFolder: URL { folder.appendingPathComponent("records", isDirectory: true) }
    private var audioFolder: URL { folder.appendingPathComponent("audio", isDirectory: true) }
    private var trashFolder: URL { folder.appendingPathComponent("trash", isDirectory: true) }

    public init(folder: URL, retention: DictationHistoryRetention = .thirtyDays) {
        self.folder = folder
        self.retention = retention
    }

    public func setRetention(_ retention: DictationHistoryRetention) {
        self.retention = retention
    }

    /// Every readable record, newest first. Anything left in the trash by an earlier run is emptied.
    public func load() -> [DictationRecord] {
        emptyTrash()
        return readRecords()
    }

    public func audioURL(for record: DictationRecord) -> URL? {
        record.audioFileName.map { audioFolder.appendingPathComponent($0) }
    }

    /// A persisted take: `saved` is false when its record couldn't be written, as on a full disk.
    public struct Kept: Sendable, Equatable {
        public var record: DictationRecord
        public var saved: Bool
    }

    /// Writes the record, then compresses `audio` next to it. A delete, clear or sweep that lands meanwhile wins; nil comes back when the record is gone.
    public func persist(_ record: DictationRecord, audio source: URL?) async -> Kept? {
        var record = record
        record.audioFileName = nil
        prepareFolders()
        let saved = write(record)
        guard let source else { return Kept(record: record, saved: saved) }
        compressing.insert(record.id)
        let partial = audioFolder.appendingPathComponent("\(record.id.uuidString).tmp.m4a")
        let kept = audioFolder.appendingPathComponent(Self.audioName(record.id))
        let encoded = await Self.compress(source, to: partial)
        compressing.remove(record.id)
        Self.deleteScratch(source)
        let recordGone = droppedWhileCompressing.remove(record.id) != nil
        let audioGone = audioDroppedWhileCompressing.remove(record.id) != nil
        guard encoded, !recordGone, !audioGone else {
            try? FileManager.default.removeItem(at: partial)
            return recordGone ? nil : Kept(record: record, saved: saved)
        }
        do {
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.moveItem(at: partial, to: kept)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            return Kept(record: record, saved: saved)
        }
        record.audioFileName = kept.lastPathComponent
        return Kept(record: record, saved: write(record))
    }

    /// Turns a finished take into a record and persists it. Nothing is kept for a password field, and its scratch audio goes at once.
    public func keep(_ report: DictationTakeReport, id: UUID = UUID()) async -> Kept? {
        guard let record = DictationHistoryPolicy.record(for: report, id: id) else {
            if let audio = report.details.audioURL { Self.deleteScratch(audio) }
            return nil
        }
        return await persist(record, audio: report.details.audioURL)
    }

    public func update(_ record: DictationRecord) {
        prepareFolders()
        write(record)
    }

    /// Removes the record; its audio waits in the trash so `restore` can bring both back.
    public func delete(_ id: UUID) {
        if compressing.contains(id) { droppedWhileCompressing.insert(id) }
        try? FileManager.default.removeItem(at: recordURL(id))
        let name = Self.audioName(id)
        let audio = audioFolder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: audio.path) else { return }
        try? FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        let trashed = trashFolder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: trashed)
        try? FileManager.default.moveItem(at: audio, to: trashed)
    }

    /// Brings a deleted record back with its audio when the trash still has it, and returns the record as it stands.
    public func restore(_ record: DictationRecord) -> DictationRecord {
        prepareFolders()
        var record = record
        let name = Self.audioName(record.id)
        let back = audioFolder.appendingPathComponent(name)
        let trashed = trashFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: trashed.path) {
            try? FileManager.default.moveItem(at: trashed, to: back)
        }
        record.audioFileName = FileManager.default.fileExists(atPath: back.path) ? name : nil
        write(record)
        return record
    }

    public func clear() {
        droppedWhileCompressing.formUnion(compressing)
        for name in ["records", "audio", "trash"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// Deletes every recording and keeps the text. An interrupted take keeps its audio, since it has no text yet.
    public func removeAllAudio() -> [DictationRecord] {
        var records = readRecords()
        let interrupted = records.filter(\.isInterrupted)
        audioDroppedWhileCompressing.formUnion(compressing.subtracting(interrupted.map(\.id)))
        for index in records.indices where records[index].audioFileName != nil && !records[index].isInterrupted {
            records[index].audioFileName = nil
            write(records[index])
        }
        let keeping = Set(interrupted.compactMap(\.audioFileName))
        let files = (try? FileManager.default.contentsOfDirectory(at: audioFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keeping.contains(file.lastPathComponent) && !isCompressing(file) {
            try? FileManager.default.removeItem(at: file)
        }
        try? FileManager.default.removeItem(at: trashFolder)
        return records
    }

    /// Deletes what is past the limit: a record's text and audio at the retention, its audio alone after seven days. Returns the records that remain.
    @discardableResult
    public func sweep(now: Date = Date()) -> [DictationRecord] {
        var kept: [DictationRecord] = []
        var pastLimit = 0
        for var record in readRecords() {
            if !retention.keepsText(of: record.date, now: now) {
                if compressing.contains(record.id) { droppedWhileCompressing.insert(record.id) }
                try? FileManager.default.removeItem(at: recordURL(record.id))
                if let name = record.audioFileName { try? FileManager.default.removeItem(at: audioFolder.appendingPathComponent(name)) }
                pastLimit += 1
                continue
            }
            if let name = record.audioFileName, !record.isInterrupted, !retention.keepsAudio(of: record.date, now: now) {
                try? FileManager.default.removeItem(at: audioFolder.appendingPathComponent(name))
                record.audioFileName = nil
                write(record)
            }
            kept.append(record)
        }
        removeOrphanAudio(keeping: kept)
        emptyTrash()
        if pastLimit > 0 { ParolaLog.info(.dictation, "dictation history swept", [.count: .int(pastLimit)]) }
        return kept
    }

    public func emptyTrash() {
        try? FileManager.default.removeItem(at: trashFolder)
    }

    /// Deletes a take's audio only when it is dictation scratch, so a test fixture a mock points at is never touched.
    public nonisolated static func deleteScratch(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(RecordingScratch.dictationPrefix + "-") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func audioName(_ id: UUID) -> String { "\(id.uuidString).m4a" }

    private func recordURL(_ id: UUID) -> URL {
        recordsFolder.appendingPathComponent("\(id.uuidString).json")
    }

    private func prepareFolders() {
        let manager = FileManager.default
        for url in [recordsFolder, audioFolder] {
            try? manager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = folder
        try? root.setResourceValues(values)
    }

    @discardableResult
    private func write(_ record: DictationRecord) -> Bool {
        guard let data = try? Self.encoder.encode(record) else { return false }
        do {
            try data.write(to: recordURL(record.id), options: .atomic)
            return true
        } catch {
            ParolaLog.error(.dictation, "dictation history record not written", [.error: .error(error)])
            return false
        }
    }

    private func readRecords() -> [DictationRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: recordsFolder, includingPropertiesForKeys: nil)) ?? []
        var unreadable = 0
        let records = files.filter { $0.pathExtension == "json" }.compactMap { file -> DictationRecord? in
            guard let data = try? Data(contentsOf: file), let record = try? Self.decoder.decode(DictationRecord.self, from: data) else {
                unreadable += 1
                return nil
            }
            return record
        }
        if unreadable > 0 { ParolaLog.error(.dictation, "dictation history records unreadable", [.count: .int(unreadable)]) }
        return records.sorted { $0.date > $1.date }
    }

    private func removeOrphanAudio(keeping records: [DictationRecord]) {
        let referenced = Set(records.compactMap(\.audioFileName))
        let readable = Set(records.map(\.id.uuidString))
        let files = (try? FileManager.default.contentsOfDirectory(at: audioFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !referenced.contains(file.lastPathComponent) && !isCompressing(file) {
            // A record this version can't read, such as one a newer Parola wrote, still owns its audio.
            let id = file.deletingPathExtension().lastPathComponent
            if !readable.contains(id), FileManager.default.fileExists(atPath: recordsFolder.appendingPathComponent("\(id).json").path) { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func isCompressing(_ file: URL) -> Bool {
        compressing.contains { file.lastPathComponent.hasPrefix($0.uuidString) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    private static func compress(_ source: URL, to destination: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: encodeAAC(source, to: destination))
            }
        }
    }

    private static func encodeAAC(_ source: URL, to destination: URL) -> Bool {
        let chunk: AVAudioFrameCount = 8_192
        do {
            let input = try AVAudioFile(forReading: source)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: min(input.processingFormat.sampleRate, 16_000),
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ]
            let output = try AVAudioFile(
                forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )
            guard let converter = AVAudioConverter(from: input.processingFormat, to: output.processingFormat),
                  let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: chunk),
                  let outBuffer = AVAudioPCMBuffer(
                    pcmFormat: output.processingFormat,
                    frameCapacity: AVAudioFrameCount(Double(chunk) * output.processingFormat.sampleRate / input.processingFormat.sampleRate) + 1_024
                  )
            else { return false }
            var exhausted = false
            while true {
                outBuffer.frameLength = 0
                var failure: NSError?
                let status = converter.convert(to: outBuffer, error: &failure) { _, inputStatus in
                    if !exhausted {
                        try? input.read(into: inBuffer, frameCount: chunk)
                        exhausted = inBuffer.frameLength == 0
                    }
                    inputStatus.pointee = exhausted ? .endOfStream : .haveData
                    return exhausted ? nil : inBuffer
                }
                if status == .error || failure != nil { return false }
                if outBuffer.frameLength > 0 { try output.write(from: outBuffer) }
                if status == .endOfStream { return true }
            }
        } catch {
            return false
        }
    }
}
