import Foundation

/// The app a take was dictated into, read where its capture ended.
public struct DictationTarget: Sendable, Equatable {
    public var processID: Int32
    public var bundleID: String?
    public var appName: String?
    public var url: URL?
    /// True when a password field or secure keyboard input was active as the capture ended.
    public var isSecure: Bool

    public init(processID: Int32, bundleID: String? = nil, appName: String? = nil, url: URL? = nil, isSecure: Bool = false) {
        self.processID = processID
        self.bundleID = bundleID
        self.appName = appName
        self.url = url
        self.isSecure = isSecure
    }
}

/// The cleanup and the insertion one take uses, built from its target.
public struct DictationTakeBinding: Sendable {
    public var postProcessor: any TextPostProcessor
    public var inserter: any TextInserter
    public var target: DictationTarget?
    /// The language the take's words are meant to go in in, as a code, when it isn't the one spoken.
    public var translatesInto: String?

    public init(
        postProcessor: any TextPostProcessor, inserter: any TextInserter, target: DictationTarget? = nil, translatesInto: String? = nil
    ) {
        self.postProcessor = postProcessor
        self.inserter = inserter
        self.target = target
        self.translatesInto = translatesInto
    }
}

/// Where the words of a take that is no dictation go. The coordinator holds no inserter for such a take and reports none of it,
/// so its words reach no app, no clipboard and no History by way of dictation.
public struct DictationHandover: Sendable {
    public var words: @Sendable (String) async -> Void
    /// Called instead when no words came, or when the Mac was locking: why, and what was heard.
    public var missed: @Sendable (DictationOutcome, String) async -> Void

    public init(words: @escaping @Sendable (String) async -> Void, missed: @escaping @Sendable (DictationOutcome, String) async -> Void) {
        self.words = words
        self.missed = missed
    }
}

public struct DictationPipelineConfiguration: Sendable {
    public var modelName: String?
    public var language: String?
    public var initialPrompt: String?
    public var deviceUID: String?
    public var streamingEnabled: Bool
    public var workflows: [String: [DictationWorkflow]]
    public var postProcessor: any TextPostProcessor
    public var pasteDelayMs: Int
    /// Read per press: whether the take's audio is kept for the history.
    public var keepsAudio: Bool
    /// Off for a take whose text stays in the app: no app or page is read for it, so `bind` gets nil and the take's report names no app.
    public var readsTarget: Bool
    public var bind: (@Sendable (DictationTarget?) -> DictationTakeBinding)?
    /// Set for a take that is no dictation, and made where its capture ends: it takes the place of the processor, `bind` and the inserter.
    /// A quit drops such a take instead of waiting for it.
    public var handover: (@Sendable (DictationTarget?) -> DictationHandover)?

    public init(
        modelName: String? = nil,
        language: String? = nil,
        initialPrompt: String? = nil,
        deviceUID: String? = nil,
        streamingEnabled: Bool = true,
        workflows: [String: [DictationWorkflow]] = [:],
        postProcessor: any TextPostProcessor,
        pasteDelayMs: Int = 0,
        keepsAudio: Bool = false,
        readsTarget: Bool = true,
        bind: (@Sendable (DictationTarget?) -> DictationTakeBinding)? = nil,
        handover: (@Sendable (DictationTarget?) -> DictationHandover)? = nil
    ) {
        self.modelName = modelName
        self.language = language
        self.initialPrompt = initialPrompt
        self.deviceUID = deviceUID
        self.streamingEnabled = streamingEnabled
        self.workflows = workflows
        self.postProcessor = postProcessor
        self.pasteDelayMs = pasteDelayMs
        self.keepsAudio = keepsAudio
        self.readsTarget = readsTarget
        self.bind = bind
        self.handover = handover
    }
}
