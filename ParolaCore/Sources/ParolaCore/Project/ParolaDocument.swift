import Foundation

/// `.parola` document — a directory bundle with manifest, transcript JSON, and optional audio.
public struct ParolaDocument: Sendable {
    public struct Manifest: Codable, Sendable, Equatable {
        public static let currentVersion = 2

        public var version: Int
        public var createdAt: Date
        public var originalAudioName: String
        /// A stored display title. When nil, the title is derived from `originalAudioName`
        /// (with the audio extension stripped). Kept separate so titles with dots survive.
        public var title: String?
        /// Where `title` came from. Nil on a generated stamp or a bundle written before this field existed.
        public var titleSource: TitleSource?
        public var modelName: String
        public var language: String
        public var category: EntryCategory
        public var deletedAt: Date?
        public var updatedAt: Date?
        public var lastOpenedAt: Date?
        public var audioFilename: String?
        public var labels: [String]
        public var segmentNotes: [String: String]
        public var favoriteSegments: [Int]
        public var pinned: Bool
        /// Media length in seconds. Absent on bundles written before it was recorded.
        public var durationSeconds: Double?
        /// SHA-256 of the imported file's bytes, the key the duplicate check works on. Absent on
        /// bundles written before version 2, and on transcripts imported without their media.
        public var sourceDigest: String?
        /// Wall-clock seconds the engine run took. Absent on bundles written before it was
        /// recorded, and on transcripts that never ran through a file transcription.
        public var transcriptionSeconds: Double?
        /// Words of spoken text, counted when the bundle is written so the statistics page never
        /// has to open transcript.json. Absent on bundles written before it was recorded.
        public var wordCount: Int?
        /// Where the media came from. Bundles written before it was stamped derive it from the model name.
        public var source: EntrySource
        /// Short title and one-line summary written on device when the transcription finished.
        public var aiTitle: String?
        public var shortSummary: String?
        /// Where this transcript has been sent, oldest first.
        public var deliveries: [DeliveryReceipt]
        /// Which person each speaker label in this transcript stands for, keyed by the label the
        /// segments carry now.
        public var speakerAssignments: [String: UUID]
        /// Moments marked while the take recorded, kept so every transcript it gets makes them favorites again.
        public var takeMarkers: [TimeInterval]?
        /// The app a meeting was recorded from, as its bundle ID. Absent on mic takes, imports, links and older bundles.
        public var sourceAppBundleID: String?
        /// The web address a link transcription came from. Absent on files, takes and bundles written before it was kept.
        public var sourceLink: String?
        /// The library folder this transcript is filed in. Absent when unfiled; an ID the folder list doesn't hold also reads as unfiled.
        public var folderID: UUID?
        /// The speakers of a conversation made from one file per speaker, in track order; the audio is then their mix. Absent on everything else.
        public var conversationSpeakers: [String]?
        /// Moments the user flagged, by time. Nil until the first flag lands; a manifest that has take markers and no flags reads them as flags.
        public var flags: [EntryFlag]?
        /// When the user deleted the audio and kept the transcript. A reader treats the entry as having no audio from then on, whatever files are left.
        public var audioDeletedAt: Date?
        /// The guests of the calendar event the meeting was recorded during, offered first when its speakers are named.
        /// Kept only in the library: a copy of the bundle leaves them out.
        public var speakerCandidates: [SpeakerCandidate]?
        /// When Transcribe Again made the transcript the entry holds; nil while it holds the one it was made with.
        public var transcribedAt: Date?
        /// The transcript the last Transcribe Again replaced, kept beside it until one of the two is kept.
        /// Kept only in the library: a copy of the bundle leaves it out.
        public var previousTranscript: PreviousTranscriptStamp?
        /// Stamped by every trim or restore that swaps the entry's content in one step; nil while it holds what it was made with.
        public var contentID: UUID?
        /// When the recording the entry holds was trimmed; nil when it holds an untrimmed one.
        public var trimmed: TrimStamp?
        /// On a Recently Deleted copy a trim or a restore made: the entry it came from. Kept only in the library: a copy
        /// of the bundle leaves it out, and Put Back clears it.
        public var replacedBy: ReplacedContent?
        /// Names the conversation gave speakers nobody named, offered until the person answers, and the ones turned down.
        /// Kept only in the library: a copy of the bundle leaves them out.
        public var speakerNameSuggestions: SpeakerNameSuggestions?
        /// The CSV row this entry was imported from, as `MeetingRecord.importKey`, so the same row never comes in twice. Absent on everything else.
        public var importKey: String?
        /// Lines the user wrote about the recording, earliest first. Nil when there are none.
        public var takeNotes: [TakeNote]?
        /// The words a run wrote when it finished with all of the entry's own audio, in the language spoken: the mark of a full transcription.
        /// Absent when nothing vouches for that, and again once another transcript or other audio takes the place of either.
        public var fullTranscriptionWords: Int?
        /// Set while the words are only the take's live text. Absent on everything else, and on bundles written before it was kept.
        public var liveText: LiveTextStamp?
        /// When a recording began. Absent on everything else, and on bundles written before it was kept.
        public var startedAt: Date?

        public init(
            version: Int = Manifest.currentVersion,
            createdAt: Date = Date(),
            originalAudioName: String,
            title: String? = nil,
            titleSource: TitleSource? = nil,
            modelName: String,
            language: String,
            category: EntryCategory = .transcription,
            deletedAt: Date? = nil,
            updatedAt: Date? = nil,
            lastOpenedAt: Date? = nil,
            audioFilename: String? = nil,
            labels: [String] = [],
            segmentNotes: [String: String] = [:],
            favoriteSegments: [Int] = [],
            pinned: Bool = false,
            durationSeconds: Double? = nil,
            sourceDigest: String? = nil,
            transcriptionSeconds: Double? = nil,
            wordCount: Int? = nil,
            source: EntrySource? = nil,
            aiTitle: String? = nil,
            shortSummary: String? = nil,
            deliveries: [DeliveryReceipt] = [],
            speakerAssignments: [String: UUID] = [:],
            takeMarkers: [TimeInterval]? = nil,
            sourceAppBundleID: String? = nil,
            sourceLink: String? = nil,
            folderID: UUID? = nil,
            conversationSpeakers: [String]? = nil,
            flags: [EntryFlag]? = nil,
            audioDeletedAt: Date? = nil,
            speakerCandidates: [SpeakerCandidate]? = nil,
            transcribedAt: Date? = nil,
            previousTranscript: PreviousTranscriptStamp? = nil,
            contentID: UUID? = nil,
            trimmed: TrimStamp? = nil,
            replacedBy: ReplacedContent? = nil,
            speakerNameSuggestions: SpeakerNameSuggestions? = nil,
            importKey: String? = nil,
            takeNotes: [TakeNote]? = nil,
            fullTranscriptionWords: Int? = nil,
            liveText: LiveTextStamp? = nil,
            startedAt: Date? = nil
        ) {
            self.version = version
            self.createdAt = createdAt
            self.originalAudioName = originalAudioName
            self.title = title
            self.titleSource = titleSource
            self.modelName = modelName
            self.language = language
            self.category = category
            self.deletedAt = deletedAt
            self.updatedAt = updatedAt
            self.lastOpenedAt = lastOpenedAt
            self.audioFilename = audioFilename
            self.labels = labels
            self.segmentNotes = segmentNotes
            self.favoriteSegments = favoriteSegments
            self.pinned = pinned
            self.durationSeconds = durationSeconds
            self.sourceDigest = sourceDigest
            self.transcriptionSeconds = transcriptionSeconds
            self.wordCount = wordCount
            self.source = source ?? Manifest.derivedSource(modelName: modelName)
            self.aiTitle = aiTitle
            self.shortSummary = shortSummary
            self.deliveries = deliveries
            self.speakerAssignments = speakerAssignments
            self.takeMarkers = takeMarkers
            self.sourceAppBundleID = sourceAppBundleID
            self.sourceLink = sourceLink
            self.folderID = folderID
            self.conversationSpeakers = conversationSpeakers
            self.flags = flags
            self.audioDeletedAt = audioDeletedAt
            self.speakerCandidates = speakerCandidates
            self.transcribedAt = transcribedAt
            self.previousTranscript = previousTranscript
            self.contentID = contentID
            self.trimmed = trimmed
            self.replacedBy = replacedBy
            self.speakerNameSuggestions = speakerNameSuggestions
            self.importKey = importKey
            self.takeNotes = takeNotes
            self.fullTranscriptionWords = fullTranscriptionWords
            self.liveText = liveText
            self.startedAt = startedAt
        }

        /// The most a length or a word count may say, well past any recording, so the library's totals stay in range.
        private static let mostSeconds: Double = 100_000 * 3600
        private static let mostWords = 1_000_000_000

        private static func possibleSeconds(_ seconds: Double) -> Double? {
            (0...mostSeconds).contains(seconds) ? seconds : nil
        }

        /// Nil for a name that leads out of the document. By byte, as the file system splits a path.
        private static func fileOfItsOwn(_ name: String) -> String? {
            name.utf8.contains(UInt8(ascii: "/")) || name == ".." || name == "." ? nil : name
        }

        /// A bundle written before the field kept one trace of a link: the sentinel a caption fetcher stamps.
        static func derivedSource(modelName: String) -> EntrySource {
            modelName.hasPrefix("youtube-") ? .web : .file
        }

        private enum CodingKeys: String, CodingKey {
            case version
            case createdAt
            case originalAudioName
            case title
            case titleSource
            case modelName
            case language
            case category
            case deletedAt
            case updatedAt
            case lastOpenedAt
            case audioFilename
            case labels
            case segmentNotes
            case favoriteSegments
            case pinned
            case durationSeconds
            case sourceDigest
            case transcriptionSeconds
            case wordCount
            case source
            case aiTitle
            case shortSummary
            case deliveries
            case speakerAssignments
            case takeMarkers
            case sourceAppBundleID
            case sourceLink
            case folderID
            case conversationSpeakers
            case flags
            case audioDeletedAt
            case speakerCandidates
            case transcribedAt
            case previousTranscript
            case contentID
            case trimmed
            case replacedBy
            case speakerNameSuggestions
            case importKey
            case takeNotes
            case fullTranscriptionWords
            case liveText
            case startedAt
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            createdAt = try c.decode(Date.self, forKey: .createdAt)
            originalAudioName = try c.decode(String.self, forKey: .originalAudioName)
            title = try c.decodeIfPresent(String.self, forKey: .title)
            titleSource = try c.decodeIfPresent(TitleSource.self, forKey: .titleSource)
            modelName = try c.decode(String.self, forKey: .modelName)
            language = try c.decode(String.self, forKey: .language)
            category = try c.decodeIfPresent(EntryCategory.self, forKey: .category) ?? .transcription
            deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
            updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
            lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
            audioFilename = try c.decodeIfPresent(String.self, forKey: .audioFilename).flatMap(Self.fileOfItsOwn)
            labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
            segmentNotes = try c.decodeIfPresent([String: String].self, forKey: .segmentNotes) ?? [:]
            favoriteSegments = Array(Set(try c.decodeIfPresent([Int].self, forKey: .favoriteSegments) ?? [])).sorted()
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
            durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds).flatMap(Self.possibleSeconds)
            sourceDigest = try c.decodeIfPresent(String.self, forKey: .sourceDigest)
            transcriptionSeconds = try c.decodeIfPresent(Double.self, forKey: .transcriptionSeconds).flatMap(Self.possibleSeconds)
            wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount).flatMap { (0...Self.mostWords).contains($0) ? $0 : nil }
            source = try c.decodeIfPresent(EntrySource.self, forKey: .source)
                ?? Manifest.derivedSource(modelName: modelName)
            aiTitle = try c.decodeIfPresent(String.self, forKey: .aiTitle)
            shortSummary = try c.decodeIfPresent(String.self, forKey: .shortSummary)
            deliveries = try c.decodeIfPresent([DeliveryReceipt].self, forKey: .deliveries) ?? []
            speakerAssignments = try c.decodeIfPresent([String: UUID].self, forKey: .speakerAssignments) ?? [:]
            takeMarkers = try c.decodeIfPresent([TimeInterval].self, forKey: .takeMarkers)
            sourceAppBundleID = try c.decodeIfPresent(String.self, forKey: .sourceAppBundleID)
            sourceLink = try c.decodeIfPresent(String.self, forKey: .sourceLink)
            folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
            conversationSpeakers = try c.decodeIfPresent([String].self, forKey: .conversationSpeakers)
            flags = try c.decodeIfPresent([EntryFlag].self, forKey: .flags)
                ?? takeMarkers.flatMap { $0.isEmpty ? nil : EntryFlag.fromTakeMarkers($0) }
            audioDeletedAt = try c.decodeIfPresent(Date.self, forKey: .audioDeletedAt)
            speakerCandidates = try c.decodeIfPresent([SpeakerCandidate].self, forKey: .speakerCandidates)
            transcribedAt = try c.decodeIfPresent(Date.self, forKey: .transcribedAt)
            previousTranscript = try? c.decodeIfPresent(PreviousTranscriptStamp.self, forKey: .previousTranscript)
            contentID = try? c.decodeIfPresent(UUID.self, forKey: .contentID)
            trimmed = try? c.decodeIfPresent(TrimStamp.self, forKey: .trimmed)
            replacedBy = try? c.decodeIfPresent(ReplacedContent.self, forKey: .replacedBy)
            speakerNameSuggestions = try? c.decodeIfPresent(SpeakerNameSuggestions.self, forKey: .speakerNameSuggestions)
            importKey = try? c.decodeIfPresent(String.self, forKey: .importKey)
            takeNotes = try? c.decodeIfPresent([TakeNote].self, forKey: .takeNotes)
            fullTranscriptionWords = try? c.decodeIfPresent(Int.self, forKey: .fullTranscriptionWords)
            liveText = try? c.decodeIfPresent(LiveTextStamp.self, forKey: .liveText)
            startedAt = try? c.decodeIfPresent(Date.self, forKey: .startedAt)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(version, forKey: .version)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(originalAudioName, forKey: .originalAudioName)
            try c.encodeIfPresent(title, forKey: .title)
            try c.encodeIfPresent(titleSource, forKey: .titleSource)
            try c.encode(modelName, forKey: .modelName)
            try c.encode(language, forKey: .language)
            try c.encode(category, forKey: .category)
            try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
            try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
            try c.encodeIfPresent(lastOpenedAt, forKey: .lastOpenedAt)
            try c.encodeIfPresent(audioFilename, forKey: .audioFilename)
            if !labels.isEmpty {
                try c.encode(labels, forKey: .labels)
            }
            if !segmentNotes.isEmpty {
                try c.encode(segmentNotes, forKey: .segmentNotes)
            }
            if !favoriteSegments.isEmpty {
                try c.encode(Array(Set(favoriteSegments)).sorted(), forKey: .favoriteSegments)
            }
            if pinned {
                try c.encode(pinned, forKey: .pinned)
            }
            try c.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
            try c.encodeIfPresent(sourceDigest, forKey: .sourceDigest)
            try c.encodeIfPresent(transcriptionSeconds, forKey: .transcriptionSeconds)
            try c.encodeIfPresent(wordCount, forKey: .wordCount)
            try c.encode(source, forKey: .source)
            try c.encodeIfPresent(aiTitle, forKey: .aiTitle)
            try c.encodeIfPresent(shortSummary, forKey: .shortSummary)
            if !deliveries.isEmpty {
                try c.encode(deliveries, forKey: .deliveries)
            }
            if !speakerAssignments.isEmpty {
                try c.encode(speakerAssignments, forKey: .speakerAssignments)
            }
            try c.encodeIfPresent(takeMarkers, forKey: .takeMarkers)
            try c.encodeIfPresent(sourceAppBundleID, forKey: .sourceAppBundleID)
            try c.encodeIfPresent(sourceLink, forKey: .sourceLink)
            try c.encodeIfPresent(folderID, forKey: .folderID)
            try c.encodeIfPresent(conversationSpeakers, forKey: .conversationSpeakers)
            try c.encodeIfPresent(flags, forKey: .flags)
            try c.encodeIfPresent(audioDeletedAt, forKey: .audioDeletedAt)
            if let speakerCandidates, !speakerCandidates.isEmpty {
                try c.encode(speakerCandidates, forKey: .speakerCandidates)
            }
            try c.encodeIfPresent(transcribedAt, forKey: .transcribedAt)
            try c.encodeIfPresent(previousTranscript, forKey: .previousTranscript)
            try c.encodeIfPresent(contentID, forKey: .contentID)
            try c.encodeIfPresent(trimmed, forKey: .trimmed)
            try c.encodeIfPresent(replacedBy, forKey: .replacedBy)
            if let speakerNameSuggestions, !speakerNameSuggestions.isEmpty {
                try c.encode(speakerNameSuggestions, forKey: .speakerNameSuggestions)
            }
            try c.encodeIfPresent(importKey, forKey: .importKey)
            if let takeNotes, !takeNotes.isEmpty {
                try c.encode(takeNotes, forKey: .takeNotes)
            }
            try c.encodeIfPresent(fullTranscriptionWords, forKey: .fullTranscriptionWords)
            try c.encodeIfPresent(liveText, forKey: .liveText)
            try c.encodeIfPresent(startedAt, forKey: .startedAt)
        }
    }

    public var transcript: Transcript
    public var audioURL: URL?
    public var manifest: Manifest

    public init(transcript: Transcript, audioURL: URL?, manifest: Manifest) {
        self.transcript = transcript
        self.audioURL = audioURL
        self.manifest = manifest
    }

    /// An entry's date is when it was saved. A recording saved on a later day than it began, as one that ran past midnight, gets the
    /// moment it began, so it is listed, searched and counted under that day.
    static func listedDate(startedAt: Date?, savedAt: Date, calendar: Calendar = .current) -> Date {
        guard let startedAt, startedAt < savedAt, !calendar.isDate(startedAt, inSameDayAs: savedAt) else { return savedAt }
        return startedAt
    }

    /// Writes a `.parola` bundle atomically. The `.parola` extension is appended if missing.
    /// `audioURL: nil` produces a transcript-only bundle.
    @discardableResult
    public static func write(
        transcript: Transcript,
        audioURL source: URL?,
        to destination: URL,
        category: EntryCategory = .transcription,
        deletedAt: Date? = nil,
        titleOverride: String? = nil,
        titleSource: TitleSource? = nil,
        sourceDigest: String? = nil,
        entrySource: EntrySource? = nil,
        movesAudio: Bool = false,
        takeMarkers: [TimeInterval]? = nil,
        takeMarkerLabels: [String?]? = nil,
        takeNotes: [TakeNote] = [],
        sourceAppBundleID: String? = nil,
        folderID: UUID? = nil,
        conversationSpeakers: [String]? = nil,
        audioDeletedAt: Date? = nil,
        speakerCandidates: [SpeakerCandidate]? = nil,
        imported: ImportedEntry? = nil,
        startedAt: Date? = nil,
        isFullTranscription: Bool = false,
        isLiveText: Bool = false
    ) throws -> URL {
        let target = destination.pathExtension == "parola"
            ? destination
            : destination.appendingPathExtension("parola")
        let staging = target.appendingPathExtension("tmp")

        let fm = FileManager.default
        if fm.fileExists(atPath: staging.path) {
            try fm.removeItem(at: staging)
        }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        var movedAudio: URL?
        do {
            var originalAudioName = ""
            var audioFilename: String?
            if let source {
                let audioExt = MediaSniff.correctedExtension(for: source) ?? (source.pathExtension.isEmpty ? "wav" : source.pathExtension)
                let audioName = "audio.\(audioExt)"
                let staged = staging.appendingPathComponent(audioName)
                if movesAudio {
                    try fm.moveItem(at: source, to: staged)
                    movedAudio = staged
                } else {
                    try fm.copyItem(at: source, to: staged)
                }
                originalAudioName = source.lastPathComponent
                audioFilename = audioName
            }
            let title = titleOverride.flatMap { $0.isEmpty ? nil : $0 }
            let markers = takeMarkers.flatMap { $0.isEmpty ? nil : $0 }
            let notes = takeNotes.tidied()

            let manifest = Manifest(
                createdAt: imported?.createdAt ?? listedDate(startedAt: startedAt, savedAt: Date()),
                originalAudioName: originalAudioName,
                title: title,
                titleSource: title == nil ? nil : titleSource,
                modelName: transcript.modelName,
                language: transcript.language,
                category: category,
                deletedAt: deletedAt,
                audioFilename: audioFilename,
                labels: imported?.labels ?? [],
                segmentNotes: imported?.segmentNotes ?? [:],
                favoriteSegments: TakeMarkers.favoriteSegmentIDs(markers: markers ?? [], segments: transcript.segments),
                durationSeconds: transcript.durationSeconds.flatMap { $0 > 0 ? $0 : nil },
                sourceDigest: source == nil ? nil : sourceDigest,
                transcriptionSeconds: transcript.transcriptionSeconds,
                wordCount: transcript.wordCount,
                source: entrySource,
                takeMarkers: markers,
                sourceAppBundleID: sourceAppBundleID,
                sourceLink: SourceLink.webAddress(of: transcript.sourceURL),
                folderID: folderID,
                conversationSpeakers: conversationSpeakers,
                flags: markers.map { EntryFlag.fromTakeMarkers($0, labels: takeMarkerLabels ?? []) },
                audioDeletedAt: source == nil ? audioDeletedAt : nil,
                speakerCandidates: speakerCandidates.flatMap { $0.isEmpty ? nil : $0 },
                importKey: imported?.key,
                takeNotes: notes.isEmpty ? nil : notes,
                fullTranscriptionWords: isFullTranscription ? transcript.wordCount : nil,
                liveText: isLiveText ? LiveTextStamp() : nil,
                startedAt: startedAt
            )
            try writeJSON(manifest, to: staging.appendingPathComponent("manifest.json"))
            // Word timings make transcript.json the biggest file in the bundle; indenting it costs more than it's worth.
            try writeJSON(transcript, to: staging.appendingPathComponent("transcript.json"), pretty: false)

            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.moveItem(at: staging, to: target)
        } catch {
            if let movedAudio, let source { try? fm.moveItem(at: movedAudio, to: source) }
            try? fm.removeItem(at: staging)
            throw error
        }

        return target
    }

    /// Rewrites the manifest of an existing `.parola` bundle in place. Does not touch audio or transcript files.
    public static func updateManifest(
        at bundleURL: URL,
        transform: (inout Manifest) throws -> Void
    ) throws {
        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw ParolaError.ioError("Parola document does not exist: \(bundleURL.path)")
        }
        var manifest: Manifest = try readJSON(at: manifestURL)
        try transform(&manifest)
        try writeJSON(manifest, to: manifestURL)
    }

    /// Like `updateManifest`, but leaves the file alone when the transform changes nothing. True when it wrote.
    @discardableResult
    public static func updateManifestIfChanged(
        at bundleURL: URL,
        transform: (inout Manifest) throws -> Void
    ) throws -> Bool {
        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw ParolaError.ioError("Parola document does not exist: \(bundleURL.path)")
        }
        let original: Manifest = try readJSON(at: manifestURL)
        var manifest = original
        try transform(&manifest)
        guard manifest != original else { return false }
        try writeJSON(manifest, to: manifestURL)
        return true
    }

    /// Reads a `.parola` bundle. `audioURL` is nil for transcript-only bundles.
    public static func read(at url: URL) throws -> ParolaDocument {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ParolaError.ioError("Parola document does not exist: \(url.path)")
        }
        let manifestURL = url.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw ParolaError.ioError("Parola document is missing manifest.json: \(url.path)")
        }
        let manifest: Manifest = try readJSON(at: manifestURL)
        guard manifest.version <= Manifest.currentVersion else {
            throw ParolaError.ioError(FixedFailureText.documentTooNew(version: manifest.version))
        }
        let transcript: Transcript = try readJSON(at: url.appendingPathComponent("transcript.json"))

        let audioURL = audioURL(in: url, manifest: manifest)

        return ParolaDocument(transcript: transcript, audioURL: audioURL, manifest: manifest)
    }

    /// Reads a document handed over from outside the library: audio that is only a link to another file is left out.
    public static func readReceived(at url: URL) throws -> ParolaDocument {
        var document = try read(at: url)
        if let audio = document.audioURL, isLink(audio) { document.audioURL = nil }
        return document
    }

    /// Removes the links among a copied document's files; what they lead to stays.
    static func removeLinks(in bundleURL: URL) throws {
        for file in try FileManager.default.contentsOfDirectory(at: bundleURL, includingPropertiesForKeys: nil) where isLink(file) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// The transcript's spoken text, joined the way `Transcript.text` joins it, without decoding word
    /// timings, the chat or the translation. For previews of many bundles at once.
    public static func readTranscriptText(at bundleURL: URL) throws -> String {
        let transcript: SpokenText = try readJSON(at: bundleURL.appendingPathComponent("transcript.json"))
        return ScriptSpacing.joined(transcript.segments.lazy.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private struct SpokenText: Decodable {
        struct Segment: Decodable {
            let text: String
        }

        let segments: [Segment]
    }

    /// The transcript's paragraphed text, as `TranscriptParagraphRule.plainText(of:)` gives it, decoding only text, speaker and times:
    /// no word timings, chat or translation. For handing out a row's transcript without opening it.
    public static func readPlainText(at bundleURL: URL) throws -> String {
        TranscriptParagraphRule.plainText(of: try readSpokenTranscript(at: bundleURL))
    }

    /// The lines alone, with their speakers and times, for handing out a row's words without decoding the rest.
    public static func readSpokenTranscript(at bundleURL: URL) throws -> Transcript {
        let spoken: SpokenSegments = try readJSON(at: bundleURL.appendingPathComponent("transcript.json"))
        let segments = spoken.segments.enumerated().map { index, segment in
            TranscriptSegment(id: index, start: segment.start, end: segment.end, text: segment.text, speaker: segment.speaker)
        }
        return Transcript(segments: segments, language: "", modelName: "")
    }

    private struct SpokenSegments: Decodable {
        struct Segment: Decodable {
            let text: String
            let speaker: String?
            let start: Double
            let end: Double
        }

        let segments: [Segment]
    }

    static func audioURL(in bundleURL: URL, manifest: Manifest) -> URL? {
        guard manifest.audioDeletedAt == nil else { return nil }
        let fm = FileManager.default
        if let stamped = manifest.audioFilename, !stamped.isEmpty {
            let candidate = bundleURL.appendingPathComponent(stamped)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        let contents = (try? fm.contentsOfDirectory(at: bundleURL, includingPropertiesForKeys: nil)) ?? []
        let audioCandidates = contents
            .filter { $0.lastPathComponent.hasPrefix("audio.") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return audioCandidates.first
    }

    private static func writeJSON<T: Encodable>(_ value: T, to url: URL, pretty: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    private static func readJSON<T: Decodable>(at url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }
}
