import Foundation
import AppKit
import Network
import ScreenCaptureKit
import Security
import ParolaCore

/// TCP-loopback IPC server for external tooling (e.g. parola-mcp). Line-delimited JSON,
/// `{id, cmd, args, auth}` → `AutomationResponse`. Writes the port to
/// `~/Library/Caches/Parola/bridge.port` and the auth token to `bridge.token` on start.
@MainActor
final class ParolaAutomationServer {
    static let serverVersion: Int = 2

    private let listener: NWListener
    private weak var model: AppModel?
    private let portFileURL: URL
    private let tokenFileURL: URL
    private let authToken: String
    private let discovery: BridgeDiscovery
    private let startedAt: Date
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var connectionTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var onPortReady: (@MainActor (UInt16) -> Void)?

    private var commands: [String: AutomationCommand] = [:]
    private var revision: Int = 0
    private(set) var runningCommandCount = 0
    /// Test mode: the gate a mock live take's model load waits behind, from `holdStart` until it is released.
    var heldStreamingStart: MockTranscriberGate?
    /// Test seam: what `quit` does once its work is done; a test host must not terminate.
    var terminateApp: @MainActor () -> Void = { AppQuit.request() }
    private let auditLog: AutomationAuditLog?
    let revisionLog: RevisionLog

    init(
        model: AppModel,
        auditLog: AutomationAuditLog? = nil,
        revisionLog: RevisionLog? = nil,
        cacheDirectory: URL? = nil
    ) throws {
        self.model = model
        self.auditLog = auditLog
        self.revisionLog = revisionLog ?? RevisionLog()

        self.listener = try NWListener(using: Self.listenerParameters())

        let dir: URL
        if let cacheDirectory {
            dir = cacheDirectory
        } else {
            let caches = try FileManager.default.url(
                for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            dir = caches.appendingPathComponent(AppVariant.current.name, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.portFileURL = dir.appendingPathComponent("bridge.port")
        self.tokenFileURL = dir.appendingPathComponent("bridge.token")
        self.authToken = Self.generateToken()
        self.discovery = BridgeDiscovery(cacheDir: dir)
        self.startedAt = Date()

        self.commands = Self.buildCatalog(server: self)
    }

    /// `acceptLocalOnly` alone means the local network: only the loopback interface keeps the bridge to this Mac.
    static func listenerParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    private static func buildCatalog(server: ParolaAutomationServer) -> [String: AutomationCommand] {
        let lists: [[AutomationCommand]] = [
            server.coreCommands(),
            server.modelCommands(),
            server.transcriptCommands(),
            server.exportCommands(),
            server.deliveryCommands(),
            server.aiCommands(),
            server.peopleCommands(),
            server.libraryCommands(),
            server.entryEditCommands(),
            server.compareCommands(),
            server.folderCommands(),
            server.batchCommands(),
            server.recordingCommands(),
            server.dictationCommands(),
            server.dictationHistoryCommands(),
            server.promptCommands(),
            server.settingsCommands(),
            server.wordCommands(),
            server.windowCommands(),
            server.waitCommands(),
            server.lifecycleCommands(),
            server.revisionLogCommands(),
            server.diagnosticsCommands(),
            server.simulationCommands(),
            server.mockCommands(),
            server.readAloudCommands(),
            server.accessibilityCommands(),
        ]
        var out: [String: AutomationCommand] = [:]
        for list in lists {
            for cmd in list { out[cmd.name] = cmd }
        }
        return out
    }

    func commandNames() -> [String] { commands.keys.sorted() }

    func servedCommandNames() -> [String] {
        commands.values.filter { $0.area != .test || isTestMode }.map(\.name).sorted()
    }

    func command(named name: String) -> AutomationCommand? { commands[name] }

    var isTestMode: Bool { model?.mode == .test }

    func capabilities() -> [String] {
        [
            "envelope.v2",
            "errorCodes",
            "perInstanceCatalog",
        ]
    }

    func currentRevision() -> Int { revision }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for i in 0..<bytes.count { bytes[i] = UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    func start(onPortReady: (@MainActor (UInt16) -> Void)? = nil) {
        self.onPortReady = onPortReady
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port {
                    let portString = "\(port.rawValue)"
                    try? portString.write(to: self.portFileURL, atomically: true, encoding: .utf8)
                    try? self.authToken.write(to: self.tokenFileURL, atomically: true, encoding: .utf8)
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: self.tokenFileURL.path
                    )
                    try? self.discovery.write(
                        port: port.rawValue,
                        token: self.authToken,
                        pid: Int(ProcessInfo.processInfo.processIdentifier),
                        startedAt: self.startedAt,
                        serverVersion: Self.serverVersion
                    )
                    FileHandle.standardError.write(
                        Data("[ParolaAutomationServer] listening on 127.0.0.1:\(portString)\n".utf8)
                    )
                    ParolaLog.notice(.appBridge, "bridge listening on port \(Int(port.rawValue))")
                    self.onPortReady?(port.rawValue)
                }
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in
                self?.accept(conn)
            }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener.cancel()
        for conn in connections.values { conn.cancel() }
        connections.removeAll()
        for task in connectionTasks.values { task.cancel() }
        connectionTasks.removeAll()
        if let written = try? String(contentsOf: tokenFileURL, encoding: .utf8), written == authToken {
            try? FileManager.default.removeItem(at: portFileURL)
            try? FileManager.default.removeItem(at: tokenFileURL)
            discovery.remove()
        }
    }

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        connections[key] = conn
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor in
                    self?.connectionTasks.removeValue(forKey: key)?.cancel()
                    self?.connections.removeValue(forKey: key)
                }
            default: break
            }
        }
        conn.start(queue: .main)
        connectionTasks[key] = Task { @MainActor [weak self] in
            await self?.runConnection(conn, key: key)
        }
    }

    private func runConnection(_ conn: NWConnection, key: ObjectIdentifier) async {
        defer { conn.cancel() }
        let input = BridgeConnectionInput(conn) { [weak self] in self?.connectionTasks[key]?.cancel() }
        var reader = BridgeLineReader()
        while !Task.isCancelled {
            let chunk: BridgeConnectionInput.Chunk
            switch await input.next() {
            case .chunk(let received):
                chunk = received
            case .failed(let error):
                FileHandle.standardError.write(
                    Data("[ParolaAutomationServer] receive error: \(error)\n".utf8)
                )
                ParolaLog.error(.appBridge, "bridge receive failed", [.error: .error(error)])
                return
            }
            if let data = chunk.data { reader.append(data) }
            var lines: [Data] = []
            var tooLong = false
            do {
                while let line = try reader.nextLine() { lines.append(line) }
            } catch {
                tooLong = true
            }
            for (index, lineData) in lines.enumerated() {
                var out = await handle(line: lineData, watching: chunk.isComplete ? nil : input)
                guard !Task.isCancelled else { return }
                out.append(0x0A)
                await send(out, on: conn, ending: chunk.isComplete && !tooLong && index == lines.count - 1)
            }
            if tooLong {
                ParolaLog.notice(.appBridge, "bridge closed a connection whose request line passed the size limit")
                await send(Self.lineTooLongReply(), on: conn, ending: true)
                return
            }
            if chunk.isComplete { return }
        }
    }

    private static func lineTooLongReply() -> Data {
        var out = AutomationResponseEncoder.encode(.failure(
            id: "",
            command: "",
            error: .invalidRequest("request line is longer than 16 MB"),
            serverVersion: serverVersion,
            elapsedMs: 0
        ))
        out.append(0x0A)
        return out
    }

    private func send(_ data: Data, on conn: NWConnection, ending: Bool) async {
        await withCheckedContinuation { cont in
            conn.send(content: data, isComplete: ending, completion: .contentProcessed { sendErr in
                if let sendErr {
                    FileHandle.standardError.write(
                        Data("[ParolaAutomationServer] send error: \(sendErr)\n".utf8)
                    )
                    ParolaLog.error(.appBridge, "bridge send failed", [.error: .error(sendErr)])
                }
                if ending {
                    conn.cancel()
                }
                cont.resume()
            })
        }
    }

    func handle(line: Data, watching input: BridgeConnectionInput? = nil) async -> Data {
        let start = ContinuousClock.now
        let token = authToken
        let parsed = try? await OffMain.io { Self.parse(line: line, token: token) }

        switch parsed {
        case .request(let id, let cmd, let args):
            return AutomationResponseEncoder.encode(await run(id: id, cmd: cmd, args: args, watching: input))
        case .rejected(let id, let cmd):
            ParolaLog.notice(.appBridge, "bridge rejected a command with a bad token")
            return AutomationResponseEncoder.encode(.failure(
                id: id,
                command: cmd,
                error: .permission("auth required"),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            ))
        case .invalidJSON(let message):
            return AutomationResponseEncoder.encode(.failure(
                id: "",
                command: "",
                error: .internal("invalid JSON: \(message)"),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            ))
        case nil:
            return AutomationResponseEncoder.encode(.failure(
                id: "",
                command: "",
                error: .internal("the request could not be read"),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            ))
        }
    }

    /// A wait is cancelled when its client goes away; any other command runs to the end whatever its connection does.
    private func run(
        id: String,
        cmd: String,
        args: AutomationArgs,
        watching input: BridgeConnectionInput?
    ) async -> AutomationResponse {
        let isWaiter = commands[cmd]?.kind == .waiter
        let work = Task { @MainActor in await self.dispatch(id: id, cmd: cmd, args: args) }
        if isWaiter { input?.watch() }
        defer { input?.unwatch() }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            if isWaiter { work.cancel() }
        }
    }

    private enum ParsedLine: Sendable {
        case invalidJSON(String)
        case rejected(id: String, cmd: String)
        case request(id: String, cmd: String, args: AutomationArgs)
    }

    private nonisolated static func parse(line: Data, token: String) -> ParsedLine {
        let object: [String: Any]
        do {
            object = try JSONSerialization.jsonObject(with: line) as? [String: Any] ?? [:]
        } catch {
            return .invalidJSON(error.localizedDescription)
        }
        let id = object["id"] as? String ?? ""
        let cmd = object["cmd"] as? String ?? ""
        guard authenticates(object["auth"] as? String ?? "", token: token) else {
            return .rejected(id: id, cmd: cmd)
        }
        return .request(id: id, cmd: cmd, args: AutomationArgs(jsonObject: object["args"] as? [String: Any] ?? [:]))
    }

    func dispatch(id: String, cmd: String, args parsedArgs: AutomationArgs) async -> AutomationResponse {
        runningCommandCount += 1
        defer { runningCommandCount -= 1 }
        let start = ContinuousClock.now

        guard let model else {
            return .failure(
                id: id,
                command: cmd,
                error: .appDead("AppModel released"),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
        }

        guard let command = commands[cmd] else {
            let response = AutomationResponse.failure(
                id: id, command: cmd,
                error: .unknownCommand(cmd),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
            await auditLog?.record(id: id, command: cmd, args: parsedArgs, ok: false, elapsedMs: response.elapsedMs, errorCode: response.error?.code)
            return response
        }

        guard command.area != .test || isTestMode else {
            let response = AutomationResponse.failure(
                id: id, command: cmd,
                error: .precondition("\(cmd) is only available in --test-mode"),
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
            await auditLog?.record(id: id, command: cmd, args: parsedArgs, ok: false, elapsedMs: response.elapsedMs, errorCode: response.error?.code)
            return response
        }

        let context = AutomationContext(model: model, server: self)

        do {
            let validatedArgs = try command.validate(parsedArgs)
            if model.automationConsent.isEnforced, let reason = command.asksFirst?(validatedArgs, model) {
                try await model.automationConsent.authorise(reason, for: command)
            }
            let result = try await command.handler(validatedArgs, context)
            if command.kind == .mutating {
                revision &+= 1
                let stateSnapshot = snapshotState()
                let entry = RevisionEntry(
                    revision: revision,
                    timestamp: Date(),
                    cause: cmd,
                    snapshotHash: RevisionLog.hash(stateSnapshot)
                )
                await revisionLog.append(entry)
            }
            let response = AutomationResponse.success(
                id: id, command: cmd,
                result: result,
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
            await auditLog?.record(id: id, command: cmd, args: validatedArgs, ok: true, elapsedMs: response.elapsedMs)
            return response
        } catch let err as AutomationError {
            let response = AutomationResponse.failure(
                id: id, command: cmd,
                error: err,
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
            await auditLog?.record(id: id, command: cmd, args: parsedArgs, ok: false, elapsedMs: response.elapsedMs, errorCode: err.code)
            return response
        } catch {
            ParolaLog.error(.appBridge, "bridge command threw an unmapped error", [.error: .error(error)])
            let mapped: AutomationError = .internal("\(error)")
            let response = AutomationResponse.failure(
                id: id, command: cmd,
                error: mapped,
                serverVersion: Self.serverVersion,
                elapsedMs: Self.elapsedMs(since: start)
            )
            await auditLog?.record(id: id, command: cmd, args: parsedArgs, ok: false, elapsedMs: response.elapsedMs, errorCode: mapped.code)
            return response
        }
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let dur = ContinuousClock.now - start
        let components = dur.components
        return Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }

    private nonisolated static func authenticates(_ candidate: String, token: String) -> Bool {
        let lhs = Array(token.utf8)
        let rhs = Array(candidate.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count { diff |= lhs[i] ^ rhs[i] }
        return diff == 0
    }

    static let writableSettingKeys = SettingKey.bridgeWritableKeys

    static func watchedFoldersValue(_ model: AppModel) -> AutomationValue {
        guard let store = model.watchedFoldersIfWatching else { return .array([]) }
        return .array(store.folders.map { folder in
            .object([
                "id": .string(folder.id.uuidString),
                "path": .string(folder.displayPath),
                "unavailable": .bool(store.isUnavailable(folder.id)),
                "options": watchedFolderOptionsValue(folder.options),
                "summary": folder.options.summary(
                    presets: model.exportPresets, batchIsEnabled: model.features.isEnabled(.batch),
                    folderName: model.folderPathName(model.libraryFolders.resolved(folder.options.libraryFolderID)),
                    destinationNames: model.delivery.destinationNames,
                    serviceName: model.transcriptionService(id: folder.options.transcriptionServiceID)?.name,
                    aiIsEnabled: model.features.isEnabled(.ai)
                ).map { .string($0) } ?? .null,
            ])
        })
    }

    static func watchedFolderOptionsValue(_ options: WatchedFolderOptions) -> AutomationValue {
        .object([
            "autoTranscribe": .bool(options.autoTranscribes),
            "includeSubfolders": .bool(options.includesSubfolders),
            "saveToLibrary": .bool(options.savesToLibrary),
            "exportPresetIDs": .array(options.exportPresetIDs.map { .string($0.uuidString) }),
            "exportTo": .string(options.exportsToAutoExportFolder ? "autoExportFolder" : "nextToFile"),
            "libraryFolderID": options.libraryFolderID.map { .string($0.uuidString) } ?? .null,
            "transcriptionServiceID": options.transcriptionServiceID.map { .string($0.uuidString) } ?? .null,
            "exportRecording": .bool(options.exportsRecording),
            "exportSummary": options.exportsSummary.map(AutomationValue.bool) ?? .null,
        ])
    }

    func runScreenshot(requestedFileName: String?) async throws -> AutomationValue {
        let target = try resolveScreenshotPath(requestedFileName)
        return try await captureMainWindow(path: target.path)
    }

    private func resolveScreenshotPath(_ requested: String?) throws -> URL {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let dir = caches.appendingPathComponent(AppVariant.current.name, isDirectory: true).appendingPathComponent("Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let requested else {
            let name = "screenshot-\(Int(Date().timeIntervalSince1970)).png"
            return dir.appendingPathComponent(name)
        }
        let bare = (requested as NSString).lastPathComponent
        guard !bare.isEmpty, !bare.contains("/"), !bare.contains("..") else {
            throw AutomationError.invalidArgs(field: "path", reason: "must be a bare filename")
        }
        return dir.appendingPathComponent(bare)
    }

    static func mainAutomationWindow() -> NSWindow? {
        NSApp.windows.first {
            $0.isVisible && $0.contentView != nil && !$0.isMiniaturized && $0.frame.size.width > 200
        }
    }

    private func captureMainWindow(path: String) async throws -> AutomationValue {
        guard let window = Self.mainAutomationWindow() else {
            throw AutomationError.precondition("no visible main window to capture")
        }
        do {
            return try await captureViaScreenCaptureKit(window: window, path: path)
        } catch {
            // SwiftUI content is GPU/IOSurface-backed, so an in-app CALayer/cacheDisplay
            // render comes back blank — the only faithful capture goes through the window
            // server, which needs Screen Recording. Surface the window number so a process
            // that already holds the grant can capture it instead of failing opaquely.
            throw AutomationError.permission(
                "screenshot needs Screen Recording permission (\(error.localizedDescription)). "
                + "Capture window \(window.windowNumber) from a permitted process — "
                + "`screencapture -o -x -l\(window.windowNumber) <path>` — or grant Parola Screen Recording in System Settings."
            )
        }
    }

    private func captureViaScreenCaptureKit(window: NSWindow, path: String) async throws -> AutomationValue {
        let windowID = CGWindowID(window.windowNumber)
        let windowTitle = window.title
        let scale = window.backingScaleFactor

        let content = try await SCShareableContent.current
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw AutomationError.permission("window \(windowID) not visible to ScreenCaptureKit — Screen Recording permission may be missing")
        }

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = Int(scWindow.frame.width * scale)
        config.height = Int(scWindow.frame.height * scale)
        config.showsCursor = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let pixelWidth = cgImage.width
        let pixelHeight = cgImage.height
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: pixelWidth, height: pixelHeight)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw AutomationError.internal("failed to encode PNG")
        }
        try pngData.write(to: URL(fileURLWithPath: path))
        return .object([
            "path": .string(path),
            "width": .int(pixelWidth),
            "height": .int(pixelHeight),
            "bytes": .int(pngData.count),
            "windowTitle": .string(windowTitle),
            "windowNumber": .int(window.windowNumber),
            "method": .string("screenCaptureKit"),
        ])
    }

    func snapshotState(residentModels: [String] = []) -> AutomationValue {
        guard let model else { return .null }
        let defaults = model.defaults
        let selectedModel = defaults.string(forKey: SettingKey.selectedModel.rawValue) ?? ModelCatalog.defaultModelID()
        let language = defaults.string(.selectedLanguageRaw)
        let appTheme = defaults.string(.appTheme)
        let themePreset = defaults.string(.appAccentColor)
        let themeIsCustom = defaults.bool(.themeIsCustom)
        let useStreaming = defaults.bool(.useStreaming)
        let translate = defaults.bool(.translate)

        return .object([
            "phase": .string(Self.phaseName(for: model)),
            "phaseDetail": Self.phaseDetail(for: model),
            "recordingStartedAt": model.recordingStartedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
            "recording": Self.recordingState(of: model, now: Date()),
            "recoveryOffer": model.pendingRecovery.map { .string($0.kind.rawValue) } ?? .null,
            "route": .string(model.route.rawValue),
            "settingsPane": .string(model.settingsPane),
            "libraryFilter": .string(model.libraryFilter?.rawValue ?? ""),
            "libraryBrowsingAll": .bool(model.isBrowsingWholeLibrary),
            "folderFilter": model.folderFilter.map { .string($0.uuidString) } ?? .null,
            "folders": Self.foldersState(model),
            "pendingFolderDelete": Self.pendingDeleteState(model),
            "linkPage": .object([
                "shown": .bool(model.searchLink != nil),
                "link": model.searchLink.map { .string($0.absoluteString) } ?? .null,
                "alreadyInLibrary": .array(model.searchLinkMatches.map { .string($0.id) }),
            ]),
            "libraryOrigin": .string(model.transcriptOrigin?.bridgeName ?? ""),
            "selectedModel": .string(selectedModel),
            "language": .string(language),
            "translate": .bool(translate),
            "useStreaming": .bool(useStreaming),
            "ytDlpAvailable": .bool(model.linkTools.ytDlpAvailable),
            "ytDlpVersion": .string(model.linkTools.ytDlpVersion?.text ?? ""),
            "ytDlpStale": .bool(model.linkTools.ytDlpIsStale),
            "ytDlpUpdating": .bool(model.linkTools.ytDlpUpdating),
            "ytDlpOrigin": .string(model.linkTools.ytDlpOrigin.map { $0 == .parola ? "parola" : "system" } ?? "none"),
            "linkToolsActivity": .string(model.linkTools.activity.rawValue),
            "linkToolsProgress": model.linkTools.progress?.fraction.map { .double($0) } ?? .null,
            "linkToolsError": model.linkTools.errorMessage.map { .string($0) } ?? .null,
            "appTheme": .string(appTheme),
            "themePreset": .string(themePreset),
            "themeIsCustom": .bool(themeIsCustom),
            "hasTranscript": .bool(model.transcript != nil),
            "transcriptSegments": .int(model.transcript?.segments.count ?? 0),
            "availableModels": .array(AppModel.selectableModelNames(model.availableModels).map { .string($0) }),
            "downloads": Self.downloadsState(model),
            "isRunningPrompt": .bool(model.isRunningPrompt),
            "youtubeSheetOpen": .bool(model.youtubeSheetOpen),
            "liveCaptionsActive": .bool(model.liveCaptions?.isActive ?? false),
            "liveCaptionsTranslateTarget": .string(model.settings.liveCaptionsTranslateTarget),
            "batchJobCount": .int(model.batchJobs.count),
            "batchFilesWaiting": .int(model.batchFilesBeingChecked + model.deferredArrivals.count + model.deferredJobs.count),
            "burn": Self.burnState(model.burn.burnJob),
            "exportNotice": Self.exportNoticeState(model.exportNotice),
            "takeSavedNotice": Self.takeSavedState(model),
            "arrivalNotice": Self.arrivalNoticeState(model),
            "noticesWaitForStage": .bool(model.noticesWaitForStage),
            "dropPayload": .string(model.dropDragPayload?.name ?? ""),
            "dropPayloadCount": .int(model.dropDragPayload?.count ?? 0),
            "dropHighlight": .string(model.dropHighlight?.rawValue ?? ""),
            "dropZones": .string(model.dropZonePlan.name),
            "pendingLargeDropCount": .int(model.pendingLargeDrop?.count ?? 0),
            "meetingDetectedApp": model.meetingDetectedApp.map { .string($0) } ?? .null,
            "calls": Self.callsState(model),
            "runsSlowedForCall": .bool(model.runsSlowedForCall),
            "introduction": Self.introductionState(model.introduction),
            "favoriteSegments": .array(model.favoriteSegmentIDs.sorted().map { .int($0) }),
            "favoritesOnly": .bool(model.favoritesOnly),
            "transcriptPaneMode": .string(model.transcriptPaneMode.rawValue),
            "summaryOptions": Self.encode(model.settings.summaryOptions),
            "autostartSummary": .bool(model.settings.autostartSummary),
            "exportPresets": Self.encode(model.exportPresets),
            "exportSpec": model.exportSheetOpen ? Self.encode(model.exportSheetSpec) : .null,
            "translation": Self.translationState(model),
            "translationSideBySide": .bool(model.settings.translationSideBySide),
            "fullscreenVideo": Self.fullscreenVideoState(model),
            "destinations": Self.destinationsState(model),
            "aiServices": Self.aiServicesState(model),
            "languageModelSelection": Self.encode(model.languageModelSelection),
            "remoteAIAcknowledged": .bool(model.remoteAIAcknowledged),
            "automationConsent": Self.automationConsentState(model.automationConsent),
            "deletionConsent": Self.automationConsentState(model.automationConsent.deletions),
            "people": Self.peopleState(model),
            "speakerAssignments": Self.speakerAssignmentsState(model),
            "speakerNameSuggestions": Self.nameSuggestionsState(model),
            "personFilter": model.personFilter.map { .string($0.uuidString) } ?? .null,
            "showMostUsedPeople": .bool(model.settings.showMostUsedPeople),
            "openEntriesInNewWindow": .bool(model.settings.openEntriesInNewWindow),
            "openEntryWindows": .array(model.openEntryWindowIDs.map { .string($0) }),
            "retranscribing": .bool(model.retranscribeRequest != nil),
            "appVisibilityMode": .string(model.settings.appVisibilityMode.rawValue),
            "playSoundWhenFinished": .bool(model.settings.playSoundWhenFinished),
            "notifyWhenFinished": .bool(model.settings.notifyWhenFinished),
            "notifyWhenFinishedMinutes": .int(model.settings.notifyWhenFinishedMinutes),
            "models": .object(["resident": .array(residentModels.map { .string($0) })]),
            "readAloud": Self.readAloudState(model),
            "trimming": .array(model.entryTrims.running.sorted { $0.key < $1.key }.map { id, running in
                .object(["entryID": .string(id), "progress": .double(running.progress)])
            }),
        ])
    }

    /// The calls in progress and the apps keeping the microphone on; reading them never creates the detector.
    static func callsState(_ model: AppModel) -> AutomationValue {
        guard model.meetingDetectorStarted else { return .object(["inProgress": .array([]), "usingMic": .array([])]) }
        let detector = model.meetingDetector
        return .object([
            "inProgress": .array(detector.calls.map { .object(["bundleID": .string($0.bundleID), "name": .string($0.name)]) }),
            "usingMic": .array(detector.micUsers.map {
                .object([
                    "bundleID": .string($0.bundleID), "name": .string($0.name),
                    "watched": .bool($0.watched), "inCall": .bool($0.inCall),
                ])
            }),
        ])
    }

    static func automationConsentState(_ consent: AutomationConsent) -> AutomationValue {
        .object([
            "state": .string(consent.isEnforced ? consent.state.rawValue : "notAsked"),
            "asking": .bool(consent.asking),
        ])
    }

    static func translationState(_ model: AppModel) -> AutomationValue {
        if let run = model.translationCoordinator.runInProgress {
            return .object([
                "targetLanguage": .string(run.targetLanguage),
                "segmentCount": .int(run.segmentCount),
                "inProgress": .bool(true),
                "provider": .string(run.provider),
            ])
        }
        guard let translation = model.transcript?.translation else { return .null }
        return .object([
            "targetLanguage": .string(translation.targetLanguage),
            "segmentCount": .int(translation.segments.count),
            "inProgress": .bool(false),
            "provider": .string(translation.provider),
        ])
    }

    /// Round-trips a Codable value through JSON so it can travel as an `AutomationValue`.
    static func encode<T: Encodable>(_ value: T) -> AutomationValue {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return .null
        }
        return AutomationValue(object)
    }

    static func introductionState(_ introduction: IntroductionController) -> AutomationValue {
        .object([
            "visible": .bool(introduction.isPresented),
            "step": .string(introduction.step.rawValue),
            "steps": .array(IntroductionStep.allCases.map { .string($0.rawValue) }),
        ])
    }

    /// A take arming or capturing reads "recording" whatever the phase says, so a script's wait for it still matches.
    static func phaseName(for model: AppModel) -> String {
        if liveTake(of: model) != nil { return "recording" }
        return phaseName(model.phase)
    }

    /// What is coming down, in line order, then what stopped on the way.
    private static func downloadsState(_ model: AppModel) -> AutomationValue {
        let coming = model.modelDownload.lane.downloads.map { download in
            AutomationValue.object([
                "id": .string(download.id), "state": .string("\(download.state)"), "progress": .double(download.fraction),
            ])
        }
        let stopped = StoppedDownload.all(in: model).map { download in
            AutomationValue.object([
                "id": .string(download.id), "state": .string("stopped"), "error": download.failure.map { .string($0) } ?? .null,
            ])
        }
        return .array(coming + stopped)
    }

    private static func liveTake(of model: AppModel) -> RecordingSession? {
        guard let take = model.recording, take.isArming || take.isCapturing else { return nil }
        return take
    }

    private static func phaseName(_ phase: AppModel.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .downloadingModel: return "downloadingModel"
        case .loadingModel: return "loadingModel"
        case .fetchingLink: return "fetchingLink"
        case .transcribing: return "transcribing"
        case .ready: return "ready"
        case .failed: return "failed"
        }
    }

    static func phaseDetail(for model: AppModel) -> AutomationValue {
        if let take = liveTake(of: model) { return .object(["source": .string(take.source.rawValue)]) }
        return phaseDetail(model.phase, progress: TranscribeProgress(model: model))
    }

    static func phaseDetail(
        _ phase: AppModel.Phase,
        progress: TranscribeProgress = TranscribeProgress()
    ) -> AutomationValue {
        switch phase {
        case .idle, .ready:
            return .object([:])
        case .downloadingModel(let name, let progress):
            return .object(["name": .string(name), "progress": .double(progress)])
        case .loadingModel(let name):
            return .object(["name": .string(name)])
        case .fetchingLink(let title, let progress, _):
            return .object([
                "title": title.map { .string($0) } ?? .null,
                "progress": progress.map { .double($0) } ?? .null,
            ])
        case .transcribing(let file):
            return .object([
                "file": .string(file.path),
                "progress": progress.fraction.map { .double($0) } ?? .null,
                "stage": progress.stage.map { .string(Self.stageName($0)) } ?? .null,
                "hasPartialText": .bool(progress.hasPartialText),
            ])
        case .failed(let message):
            return .object(["message": .string(message)])
        }
    }

    /// The take the surfaces show, from its count-in until the next take; null when there is none.
    static func recordingState(of model: AppModel, now: Date) -> AutomationValue {
        guard let take = model.recording else { return .null }
        let run = TranscribeProgress(takeOf: model)
        return .object([
            "state": .string(recordingStateName(take.state)),
            "elapsed": .double(take.elapsed(at: now)),
            "startedAt": take.startedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
            "paused": .bool(take.isPaused),
            "markers": .array(take.markers.map { .double($0) }),
            "markerLabels": .array(take.markerLabels.map { $0.map { .string($0) } ?? .null }),
            "micMuted": .bool(model.takeMicMuted),
            "warning": TakeRemote.warning(for: take, in: model).map { .string($0.message) } ?? .null,
            "title": .string(take.title),
            "category": .string(take.category.rawValue),
            "source": .string(take.source.rawValue),
            "isStreaming": .bool(take.isStreaming),
            "hasLiveText": .bool(take.hasLiveText),
            "livePreview": .bool(take.livePreview),
            "liveBehind": .bool(take.liveBehind),
            "device": take.device.map { .string($0) } ?? .null,
            "progress": run.fraction.map { .double($0) } ?? .null,
            "stage": run.stage.map { .string(Self.stageName($0)) } ?? .null,
            "hasPartialText": .bool(run.hasPartialText),
            "macAudioStopped": .bool(model.takeMacAudioStopped),
            "pillHidden": .bool(model.recordingPillHiddenForTake),
            "callApp": model.activeTake.flatMap { $0.id == take.takeID ? $0.callApp : nil }.map { .string($0) } ?? .null,
            "callEnded": TakeRemote.callEnd(for: take, in: model).map {
                .object(["call": .string($0.callName), "countdown": .bool($0.finishes != nil)])
            } ?? .null,
            "failure": take.failureMessage.map { .string($0) } ?? .null,
            "failedWhile": take.failedWhile.map { .string(Self.failedWhileName($0)) } ?? .null,
        ])
    }

    static func livePassReading(_ state: LivePassState) -> (name: String, fraction: Double?) {
        switch state {
        case .waiting: ("waiting", nil)
        case .running(let fraction): ("running", fraction)
        case .checkingSignOffs(let fraction): ("checkingSignOffs", fraction)
        case .checkingLanguages(let fraction): ("checkingLanguages", fraction)
        case .failed: ("failed", nil)
        }
    }

    static func recordingStateName(_ state: RecordingSession.State) -> String {
        switch state {
        case .arming: return "arming"
        case .recording: return "recording"
        case .paused: return "paused"
        case .finishing: return "finishing"
        case .transcribing: return "transcribing"
        case .done: return "done"
        case .failed: return "failed"
        }
    }

    static func failedWhileName(_ failedWhile: RecordingSession.FailedWhile) -> String {
        switch failedWhile {
        case .starting: return "starting"
        case .recording: return "recording"
        case .transcribing: return "transcribing"
        }
    }

    static func burnState(_ job: BurnJob?) -> AutomationValue {
        guard let job else { return .null }
        switch job.state {
        case .running(let progress):
            return .object(["state": .string("running"), "progress": .double(progress), "output": .string(job.output.path)])
        case .finished:
            return .object(["state": .string("finished"), "output": .string(job.output.path)])
        case .failed(let message):
            return .object(["state": .string("failed"), "message": .string(message), "output": .string(job.output.path)])
        }
    }

    static func exportNoticeState(_ notice: ExportNotice?) -> AutomationValue {
        guard let notice else { return .null }
        return .object([
            "message": .string(notice.message),
            "succeeded": .bool(notice.succeeded),
            "tone": .string(noticeToneName(notice.tone)),
            "failures": .array(notice.failures.map { .object(["name": .string($0.name), "reason": .string($0.reason)]) }),
            "folder": notice.folder.map { .string($0.path) } ?? .null,
            "actions": .array(notice.actions.map { .object(["id": .string($0.id.uuidString), "title": .string($0.title)]) }),
        ])
    }

    static func noticeToneName(_ tone: ExportNotice.Tone) -> String {
        switch tone {
        case .success: return "success"
        case .info: return "info"
        case .failure: return "failure"
        }
    }

    static func stageName(_ stage: TranscribeStage) -> String {
        switch stage {
        case .preparingAudio: return "preparingAudio"
        case .transcribing: return "transcribing"
        case .checkingSignOffs: return "checkingSignOffs"
        case .checkingLanguages: return "checkingLanguages"
        case .detectingSpeakers: return "detectingSpeakers"
        case .mixingTracks: return "mixingTracks"
        }
    }
}

/// What the transcribing phase reports beyond the file: the model tracks these three for the
/// progress pane, and an agent driving the bridge needs them to tell a slow run from a wedged one.
struct TranscribeProgress {
    let fraction: Double?
    let stage: TranscribeStage?
    let hasPartialText: Bool

    init(fraction: Double? = nil, stage: TranscribeStage? = nil, hasPartialText: Bool = false) {
        self.fraction = fraction
        self.stage = stage
        self.hasPartialText = hasPartialText
    }

    /// A take's own run: its session's fraction, and the stage and words its Stage shows.
    @MainActor
    init(takeOf model: AppModel) {
        var fraction: Double?
        if case .transcribing(let progress)? = model.recording?.state { fraction = progress }
        let shown = ContentRoutes.stageTranscription(for: model) != nil
        self.init(
            fraction: fraction,
            stage: shown ? model.takeTranscribeStage : nil,
            hasPartialText: shown && !model.takePartialText.isEmpty
        )
    }

    @MainActor
    init(model: AppModel) {
        self.init(
            fraction: model.fileTranscribeFraction,
            stage: model.fileTranscribeStage,
            hasPartialText: !model.liveRun.partial.isEmpty
        )
    }
}
