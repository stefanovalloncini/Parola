#if os(macOS)
import Foundation

/// Both ends of the helper's XPC connection take one JSON message at a time: `HelperRequest`s one way, `HelperEvent`s the other.
@objc protocol EngineHelperXPC {
    func deliver(_ message: Data)
    /// A job's start. The helper calls `whenDone` once the job has ended; until then XPC keeps it at the app's priority.
    func start(_ message: Data, whenDone: @escaping @Sendable () -> Void)
}

/// Hands each message that arrives on an XPC connection to `handle`, on the connection's queue and in order.
final class HelperMessageInbox: NSObject, EngineHelperXPC, Sendable {
    private let handle: @Sendable (Data, (@Sendable () -> Void)?) -> Void

    init(_ handle: @escaping @Sendable (Data, (@Sendable () -> Void)?) -> Void) {
        self.handle = handle
    }

    func deliver(_ message: Data) {
        handle(message, nil)
    }

    func start(_ message: Data, whenDone: @escaping @Sendable () -> Void) {
        handle(message, whenDone)
    }
}

/// `@unchecked Sendable`: NSXPCConnection is thread-safe, and the connection is the only state.
final class XPCHelperChannel: HelperChannel, @unchecked Sendable {
    private let connection: NSXPCConnection
    private let ended: @Sendable () -> Void

    init(serviceName: String, receive: @escaping @Sendable (HelperEvent) -> Void, ended: @escaping @Sendable () -> Void) {
        let connection = NSXPCConnection(serviceName: serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: EngineHelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: EngineHelperXPC.self)
        connection.exportedObject = HelperMessageInbox { data, whenDone in
            if let event = HelperCoding.decode(HelperEvent.self, from: data) { receive(event) }
            whenDone?()
        }
        // One connection is one helper process: once it is interrupted the next job opens a new one.
        connection.interruptionHandler = { [weak connection] in
            ended()
            connection?.invalidate()
        }
        connection.invalidationHandler = { ended() }
        self.connection = connection
        self.ended = ended
        connection.resume()
    }

    func send(_ request: HelperRequest) {
        guard let data = HelperCoding.encode(request) else { return }
        let ended = ended
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in ended() } as? EngineHelperXPC
        if case .start = request {
            proxy?.start(data) {}
        } else {
            proxy?.deliver(data)
        }
    }

    func terminate() {
        let process = connection.processIdentifier
        if process > 0 { kill(process, SIGKILL) }
        connection.invalidate()
    }
}

extension EngineHelperLink {
    /// The helper in the app's own bundle, or nil when the bundle carries none.
    public static func bundled(in bundle: Bundle = .main) -> EngineHelperLink? {
        let service = bundle.bundleURL.appending(path: "Contents/XPCServices/ParolaHelper.xpc", directoryHint: .isDirectory)
        guard let appID = bundle.bundleIdentifier, FileManager.default.fileExists(atPath: service.path) else {
            ParolaLog.error(.models, "the app has no helper process; file transcription and the downloaded model run in the app")
            return nil
        }
        let serviceName = appID + ".Helper"
        let audio = DiagnosticsBootstrap.defaultDirectory.deletingLastPathComponent().appending(path: "helper-audio", directoryHint: .isDirectory)
        // Copies a crash left behind; no job runs yet.
        try? FileManager.default.removeItem(at: audio)
        return EngineHelperLink(audioFolder: audio) { receive, ended in
            XPCHelperChannel(serviceName: serviceName, receive: receive, ended: ended)
        }
    }
}

/// The helper process: takes the app's connection and runs what arrives on it until the app goes or the helper idles out.
public final class EngineHelperListener: NSObject, NSXPCListenerDelegate, Sendable {
    private let languageEngine: (any LocalModelEngine)?
    private let registry = EngineRegistry()

    private init(languageEngine: (any LocalModelEngine)?) {
        self.languageEngine = languageEngine
    }

    /// Serves the app's connection; never returns.
    public static func serve(languageEngine: (any LocalModelEngine)?) -> Never {
        let delegate = EngineHelperListener(languageEngine: languageEngine)
        let listener = NSXPCListener.service()
        listener.delegate = delegate
        // The service listener's resume never returns, so the delegate lives as long as the process.
        withExtendedLifetime(delegate) { listener.resume() }
        dispatchMain()
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.remoteObjectInterface = NSXPCInterface(with: EngineHelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: EngineHelperXPC.self)
        let outbox = HelperOutbox(connection: connection)
        let service = EngineHelperService(
            makeTranscriber: EngineHelperService.builtInTranscriber(registry: registry),
            languageEngine: languageEngine,
            send: { outbox.send($0) },
            exit: { Foundation.exit(0) }
        )
        connection.exportedObject = HelperMessageInbox { data, whenDone in
            guard let request = HelperCoding.decode(HelperRequest.self, from: data) else {
                whenDone?()
                return
            }
            service.receive(request, whenDone: whenDone)
        }
        connection.interruptionHandler = { Task { await service.shutdown() } }
        connection.invalidationHandler = { Task { await service.shutdown() } }
        connection.resume()
        return true
    }
}

/// `@unchecked Sendable`: NSXPCConnection is thread-safe, and the connection is the only state.
private final class HelperOutbox: @unchecked Sendable {
    private let connection: NSXPCConnection

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func send(_ event: HelperEvent) -> Bool {
        guard let data = HelperCoding.encode(event),
              let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? EngineHelperXPC
        else { return false }
        proxy.deliver(data)
        return true
    }
}
#endif
