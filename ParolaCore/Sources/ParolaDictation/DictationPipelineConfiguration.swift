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
    /// Gets the take's report in place of the coordinator's own handler, for a take that is no dictation.
    public var finished: (@Sendable (DictationTakeReport) async -> Void)?

    public init(
        postProcessor: any TextPostProcessor, inserter: any TextInserter, target: DictationTarget? = nil,
        finished: (@Sendable (DictationTakeReport) async -> Void)? = nil
    ) {
        self.postProcessor = postProcessor
        self.inserter = inserter
        self.target = target
        self.finished = finished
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
        bind: (@Sendable (DictationTarget?) -> DictationTakeBinding)? = nil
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
    }
}
