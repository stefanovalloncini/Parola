import Foundation
import ParolaCore
import ParolaDictation

@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored let exportsURL: URL
    let settings: UserSettings
    @ObservationIgnored let coordinator: TranscriptionCoordinator
    let labels: LibraryLabels
    let summaries: SummaryRuns
    let intelligence: AppleIntelligence
    let chatDrafts = ChatDrafts()
    let playback = PlaybackController()
    let dictation = DictationSession()
    @ObservationIgnored let recordingActivity = RecordingActivityOwner()
    let downloadGate = CellularDownloadGate()
    @ObservationIgnored let crashReports: CrashReportStore
    @ObservationIgnored var crashCollector: CrashReportCollector?
    @ObservationIgnored var cardModelIsAvailable: () async -> Bool = {
        guard !LibraryStore.isTestProcess else { return false }
        return await LanguageModelFactory.onDeviceAvailability().isAvailable
    }
    @ObservationIgnored var generateCardMetadata: @Sendable (Transcript) async throws -> CardMetadata = { try await CardMetadataService.generate(for: $0) }
    @ObservationIgnored var cardMetadataTail: Task<Void, Never>?
    @ObservationIgnored var cardsSettled: Set<LibraryEntry.ID> = []
    @ObservationIgnored var liveCaptionsTeardown: (@MainActor () async -> Void)?

    var availableModels: [ModelInfo] = []
    var modelsBeingDeleted: Set<String> = []
    /// What is coming down, one after the other, whichever page asked for it.
    let downloadLane: DownloadLane
    let speakerModels: SpeakerModelDownloads
    /// Why a download ended without its model, until it is tried again or dismissed.
    var modelFailures: [String: String] = [:]
    /// The models with files here that can't run as they are, as the last scan found them.
    var incompleteModels: [String: IncompleteModel] = [:]
    var modelDiskBytes: [String: Int] = [:]
    var freeDiskBytes: Int64?
    @ObservationIgnored var modelDownloadTasks: [String: Task<Void, Never>] = [:]
    var libraryEntries: [LibraryEntry] = []
    var deletedEntries: [LibraryEntry] = []
    /// Entries compare by id, so a rename, a save or an open shows only here.
    var libraryRevision = 0
    /// Entries compare by id, so a list refresh alone doesn't tell a view that an entry lost its audio.
    var audioDeletions: [LibraryEntry.ID: Date] = [:]
    var searchScores: [LibraryEntry.ID: Int]?
    var searchSnippets: [LibraryEntry.ID: String] = [:]
    var currentQuery = ""
    var searchResults: [LibraryEntry]? {
        searchScores.map { scores in
            libraryEntries
                .filter { scores[$0.id] != nil }
                .sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
        }
    }
    var autoExportRules: [AutoExportRule] = [] {
        didSet { saveAutoExportRules() }
    }
    var ignoredSegmentRules: [IgnoredSegmentRule] = [] {
        didSet { saveIgnoredSegmentRules() }
    }
    /// The word list: corrections for dictation and find and replace rules for transcripts, in the order they run.
    var wordRules: [FindReplaceRule] = [] {
        didSet { saveWordRules() }
    }
    @ObservationIgnored lazy var wordRuleHits = WordRuleHits { [weak self] in
        Task { @MainActor in self?.scheduleWordRuleHitsSave() }
    }
    @ObservationIgnored var wordRuleHitsSave: Task<Void, Never>?
    var snippets: [Snippet] = [] {
        didSet { saveSnippets() }
    }
    var lastError: String?
    /// The open pages that can show `lastError`, the front one last.
    var failureAlertPages: [UUID] = []
    var pendingOpenEntryID: LibraryEntry.ID?
    let widgets = WidgetPublisher()
    let backgroundRuns = BackgroundRunController()
    @ObservationIgnored let runNotifier = SystemRunNotifier()
    @ObservationIgnored let shareInboxImporter: ShareInboxImporter
    var crashReportOffer: CrashReport?
    var crashReportOfferFile: URL?
    var promptOutput: PromptOutput?
    var runningPrompt: RunningPrompt?

    @ObservationIgnored let promptLibrary = PromptLibrary()
    @ObservationIgnored let peopleStore = PeopleStore()

    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var restoringAll: Task<Void, Never>?
    @ObservationIgnored var modelListTask: Task<Void, Never>?
    @ObservationIgnored var storageTask: Task<Void, Never>?

    static let trashRetentionDays = 30

    /// Documents is what Files lists under On My iPhone › Parola; the library stays in Application Support.
    static var defaultExportsURL: URL {
        URL.documentsDirectory.appending(path: "Exports", directoryHint: .isDirectory)
    }

    nonisolated static func modelLabel(_ id: String) -> String {
        ModelCatalog.variant(id: id)?.displayName ?? id
    }

    struct PromptOutput: Identifiable {
        let id = UUID()
        let entryID: LibraryEntry.ID
        let promptName: String
        let text: String
        /// What the text states and the transcript doesn't, for a prompt that should add nothing.
        var unsaid: [String] = []
    }

    init(
        libraryURL: URL = LibraryStore.defaultLibraryURL,
        defaults: UserDefaults = .standard,
        crashReportsDirectory: URL = CrashReportStore.defaultDirectory,
        exportsURL: URL = AppModel.defaultExportsURL,
        intelligence: AppleIntelligence = AppleIntelligence()
    ) {
        self.intelligence = intelligence
        self.defaults = defaults
        self.exportsURL = exportsURL
        let downloadLane = DownloadLane(defaults: defaults)
        self.downloadLane = downloadLane
        speakerModels = SpeakerModelDownloads(lane: downloadLane)
        crashReports = CrashReportStore(directory: crashReportsDirectory)
        let store = LibraryStore(libraryURL: libraryURL, mirrorsToSpotlight: !LibraryStore.isTestProcess)
        self.library = store
        labels = LibraryLabels(library: store)
        summaries = SummaryRuns(library: store)
        let userSettings = UserSettings(defaults: defaults)
        self.settings = userSettings
        let coordinator = TranscriptionCoordinator(library: store, settings: userSettings)
        self.coordinator = coordinator
        self.shareInboxImporter = ShareInboxImporter(library: store, coordinator: coordinator, background: backgroundRuns)
        coordinator.onComplete = { [weak self] entry in
            self?.refreshLibrary()
            // The run may have downloaded its model first.
            self?.refreshModelList()
            self?.runAutoExports(for: entry)
            self?.queueCardMetadata(for: entry.id)
        }
        coordinator.downloadGate = downloadGate
        coordinator.fetchSpeakerModels(through: speakerModels)
        coordinator.runObserver = backgroundRuns
        coordinator.onSalvage = { [weak self] in self?.refreshLibrary() }
        coordinator.onFileFailure = { [weak self] in self?.lastError = $0 }
        coordinator.onNotesSaved = { [weak self] in self?.entryEditEnded($0) }
        labels.saved = { [weak self] in self?.entryEditEnded($0) }
        coordinator.endLiveCaptions = { [weak self] in
            await self?.dictation.endAndWait()
            await self?.endLiveCaptions()
        }
        shareInboxImporter.onExistingEntry = { [weak self] id in self?.pendingOpenEntryID = id }
        shareInboxImporter.onGaveUp = { [weak self] name in
            self?.lastError = String(localized: "Couldn't transcribe \(name). It's in your library: open it and tap Transcribe.")
        }
        coordinator.isPlaybackRunning = { [weak self] in self?.playback.isOutputActive ?? false }
        configureDictation()
        loadAutoExportRules()
        loadIgnoredSegmentRules()
        loadWordRules()
        loadSnippets()
        coordinator.postProcessor = { [weak self] in
            TranscriptPostProcessor(
                ignoredRules: self?.ignoredSegmentRules ?? [],
                findReplaceRules: self?.transcriptWordRules ?? [],
                hits: self?.wordRuleHits
            )
        }
        refreshModelList()
        Task {
            await store.warmSearchIndex()
            await store.catchUpExtraIndexer()
        }
        refreshLibrary()
        let trusted = ClockTrust.date(in: defaults)
        Task { [weak self] in
            let purge = await store.purgeDeletedOlderThan(days: AppModel.trashRetentionDays, now: trusted)
            guard purge.purged > 0 || purge.failed > 0 else { return }
            self?.refreshLibrary()
        }
    }
}
