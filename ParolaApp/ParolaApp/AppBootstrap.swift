import Foundation
import ParolaCore

// Every stored property is a `let`; the two that aren't plainly Sendable say why beside them.
struct AppBootstrap: @unchecked Sendable {
    enum Mode: Sendable { case normal, test }

    let mode: Mode
    let library: URL?
    let models: URL?
    let defaultsSuite: String?
    nonisolated(unsafe) let defaultsOverride: UserDefaults?  // UserDefaults is documented thread-safe; Foundation just hasn't marked it Sendable.
    let sideEffects: Set<BootstrapSideEffect>
    let filePicker: FilePicker
    let clock: any Clock<Duration>  // `any Clock<Duration>` isn't Sendable-marked, but the clocks we hand out (ContinuousClock, TestClock, ImmediateClock) are all immutable, safe-to-share instances.
    let enabledFeaturesOverride: Set<ParolaFeature>?
    let fileReadDeadline: Duration
    /// Test mode hides the first-run introduction; this flag is how a sandbox asks for it back.
    let showsIntroduction: Bool
    /// A normal launch asks before the bridge records or touches a file; test mode asks only when this is set.
    let asksAutomationConsent: Bool
    /// Where API keys are read and written. Left nil, a test-mode launch keeps them in memory and
    /// a normal launch uses the keychain, so a sandbox never writes into the real one.
    let apiKeyStore: (any APIKeyStore)?
    /// Where Send To secrets live, with the same default as `apiKeyStore`.
    let deliverySecrets: (any SecretStore)?
    /// Nil fetches links through the web fetcher.
    let linkFetcher: (any LinkFetcher)?
    /// Where Parola keeps its own yt-dlp and Deno. A test host and a test model get a folder of their own.
    let linkToolsFolder: LinkToolsFolder
    /// A sandbox that acts like a Mac without Homebrew, and still checks for tool updates the way a launch does.
    let parolaOnlyLinkTools: Bool
    /// Tests only: what link tools use in place of the real yt-dlp lookup, GitHub and Homebrew's deadline.
    let linkToolsStandIns: LinkToolsController.StandIns?
    /// Tests only: the wall clock audio removal is due by.
    let audioRemovalStandIns: AudioRemovalController.StandIns?
    /// Tests only: what burning subtitles uses in place of the burner and of the sound a burn carries.
    let burnStandIns: BurnController.StandIns?
    /// Tests only: what the rule lists use in place of the field watch, the spell checker and the learned-word notice's check.
    let ruleListsStandIns: RuleListsController.StandIns?
    /// Tests only: what runs inside the people's queued work, before a rename's cascade and after each speaker-map write.
    let peopleStandIns: PeopleController.StandIns?
    /// Test mode only: stands in for the free bytes on the models folder's disk.
    let freeSpace: Int64?
    /// Test mode only: stands in for the Mac's memory.
    let physicalMemory: UInt64?
    /// Test mode only: stands in for the language of the keyboard layout, which a sandbox or a test never reads from the real input source.
    let keyboardLanguage: String?
    /// Test mode only: Read Aloud renders with the Mac's own voices and the voices in `--models`, into the silent output.
    let readsWithRealVoices: Bool
    /// Test mode and the test host only: where a move to the Trash lands, since the system call ignores a sandboxed home.
    let trashFolder: URL?
    /// The home folder with the settings of the programs Parola connects to. Nil keeps them out of reach, as in every test, a
    /// Debug build and Parola Dev; a sandbox gets a made-up one inside its own cache folder.
    let programHome: URL?

    init(
        mode: Mode,
        library: URL? = nil,
        models: URL? = nil,
        defaultsSuite: String? = nil,
        defaultsOverride: UserDefaults? = nil,
        sideEffects: Set<BootstrapSideEffect>,
        filePicker: FilePicker,
        clock: any Clock<Duration> = ContinuousClock(),
        enabledFeaturesOverride: Set<ParolaFeature>? = nil,
        fileReadDeadline: Duration = FileReadDeadline.header,
        showsIntroduction: Bool = false,
        asksAutomationConsent: Bool = false,
        apiKeyStore: (any APIKeyStore)? = nil,
        deliverySecrets: (any SecretStore)? = nil,
        linkFetcher: (any LinkFetcher)? = nil,
        linkToolsFolder: LinkToolsFolder = .standard,
        parolaOnlyLinkTools: Bool = false,
        linkToolsStandIns: LinkToolsController.StandIns? = nil,
        audioRemovalStandIns: AudioRemovalController.StandIns? = nil,
        burnStandIns: BurnController.StandIns? = nil,
        ruleListsStandIns: RuleListsController.StandIns? = nil,
        peopleStandIns: PeopleController.StandIns? = nil,
        freeSpace: Int64? = nil,
        physicalMemory: UInt64? = nil,
        keyboardLanguage: String? = nil,
        readsWithRealVoices: Bool = false,
        trashFolder: URL? = nil,
        programHome: URL? = nil
    ) {
        self.mode = mode
        self.library = library
        self.models = models
        self.defaultsSuite = defaultsSuite
        self.defaultsOverride = defaultsOverride
        self.sideEffects = sideEffects
        self.filePicker = filePicker
        self.clock = clock
        self.enabledFeaturesOverride = enabledFeaturesOverride
        self.fileReadDeadline = fileReadDeadline
        self.showsIntroduction = showsIntroduction
        self.asksAutomationConsent = asksAutomationConsent
        self.apiKeyStore = apiKeyStore
        self.deliverySecrets = deliverySecrets
        self.linkFetcher = linkFetcher
        self.linkToolsFolder = linkToolsFolder
        self.parolaOnlyLinkTools = parolaOnlyLinkTools
        self.linkToolsStandIns = linkToolsStandIns
        self.audioRemovalStandIns = audioRemovalStandIns
        self.burnStandIns = burnStandIns
        self.ruleListsStandIns = ruleListsStandIns
        self.peopleStandIns = peopleStandIns
        self.freeSpace = freeSpace
        self.physicalMemory = physicalMemory
        self.keyboardLanguage = keyboardLanguage
        self.readsWithRealVoices = readsWithRealVoices
        self.trashFolder = trashFolder
        self.programHome = programHome
    }

    static let normal: AppBootstrap = AppBootstrap(
        mode: .normal,
        sideEffects: AppVariant.current == .dev ? BootstrapSideEffect.dev : BootstrapSideEffect.all,
        filePicker: SystemFilePicker(),
        programHome: OneRunningCopy.isReleaseBuild && AppVariant.current == .standard ? .homeDirectory : nil
    )

    /// A `--test-mode` launch reads its sandbox from the flags; the unit-test host gets one of its own. A Release build has no test mode, whatever it is launched with.
    static func test(
        from args: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppBootstrap? {
        #if DEBUG
        guard args.contains("--test-mode") else { return testHost(environment: environment) }
        let map = parseKeyValueFlags(args)
        return AppBootstrap(
            mode: .test,
            library: map["--library"].map { URL(fileURLWithPath: $0) },
            models: map["--models"].map { URL(fileURLWithPath: $0) },
            defaultsSuite: map["--defaults-suite"],
            defaultsOverride: nil,
            sideEffects: BootstrapSideEffect.testing
                .union(args.contains("--watch-calls") ? [.callYield] : [])
                .union(args.contains("--watch-meetings") ? [.meetingDetector] : []),
            filePicker: TestFilePicker(),
            clock: ContinuousClock(),
            enabledFeaturesOverride: map["--enabled-features"].map { raw in
                Set(raw.split(separator: ",").compactMap { ParolaFeature(rawValue: String($0)) })
            },
            showsIntroduction: args.contains("--show-introduction"),
            asksAutomationConsent: args.contains("--ask-automation-consent"),
            apiKeyStore: map["--test-keychain-service"].map { KeychainAPIKeyStore(service: $0) },
            parolaOnlyLinkTools: map["--link-tools"] == "parola-only",
            freeSpace: map["--test-free-space"].flatMap { Int64($0) },
            physicalMemory: map["--test-memory"].flatMap { UInt64($0) },
            keyboardLanguage: map["--test-keyboard-language"],
            readsWithRealVoices: args.contains("--real-voices"),
            trashFolder: map["--cache-dir"].map { URL(fileURLWithPath: $0).appending(path: "Trash", directoryHint: .isDirectory) },
            programHome: map["--cache-dir"].map { URL(fileURLWithPath: $0).appending(path: "Home", directoryHint: .isDirectory) }
        )
        #else
        return nil
        #endif
    }

    /// Every test builds its own AppModel; the host's only has to stay off the user's settings, library, models and keychain.
    static func testHost(environment: [String: String]) -> AppBootstrap? {
        guard TestHostSandbox.isTestHost(environment) else { return nil }
        let sandbox = TestHostSandbox.current
        return AppBootstrap(
            mode: .test,
            library: sandbox.library,
            models: sandbox.models,
            defaultsSuite: sandbox.defaultsSuite,
            sideEffects: [],
            filePicker: TestFilePicker(),
            apiKeyStore: InMemoryAPIKeyStore(),
            deliverySecrets: InMemorySecretStore(),
            linkToolsFolder: LinkToolsFolder(
                root: sandbox.library.deletingLastPathComponent().appending(path: "Tools", directoryHint: .isDirectory)
            ),
            trashFolder: sandbox.library.deletingLastPathComponent().appending(path: "Trash", directoryHint: .isDirectory)
        )
    }

    var defaults: UserDefaults {
        if let defaultsOverride { return defaultsOverride }
        if let defaultsSuite, let store = UserDefaults(suiteName: defaultsSuite) { return store }
        return .standard
    }

    private static func parseKeyValueFlags(_ args: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for arg in args where arg.hasPrefix("--") {
            guard let eq = arg.firstIndex(of: "=") else { continue }
            let key = String(arg[..<eq])
            let value = String(arg[arg.index(after: eq)...])
            out[key] = value
        }
        return out
    }
}

extension EngineHelperLink {
    /// The helper process a launch runs file transcription and the downloaded model in. A sandbox, the test host and a Mac
    /// with `parola.enginesInApp` set run them in the app.
    static func forLaunch(_ bootstrap: AppBootstrap) -> EngineHelperLink? {
        usesHelper(bootstrap) ? .bundled() : nil
    }

    static func usesHelper(_ bootstrap: AppBootstrap, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        bootstrap.mode == .normal && bootstrap.sideEffects.contains(.engineHelper) && !TestHostSandbox.isTestHost(environment)
            && !bootstrap.defaults.bool(forKey: EngineHelperLink.inAppDefaultsKey)
    }
}
