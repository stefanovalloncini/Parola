import Foundation

/// The reason a model download stopped, as a fixed sentence front ends word in their own language, never an NSError dump.
public enum ModelDownloadFailure {
    /// What a downloader throws for `error`: its own `modelDownloadFailed` renamed for `model`, any other `ParolaError` as it is,
    /// and everything else as `modelDownloadFailed` with a fixed reason for the network or a full disk.
    public static func wrapping(_ error: any Error, model: String) -> any Error {
        switch error {
        case ParolaError.modelDownloadFailed(_, let underlying):
            return ParolaError.modelDownloadFailed(model, underlying: underlying)
        case let error as ParolaError:
            return error
        default:
            return ParolaError.modelDownloadFailed(model, underlying: reason(for: error))
        }
    }

    public static func reason(for error: any Error) -> String {
        let chain = causes(of: error)
        if chain.contains(where: isOfflineCode) { return FixedFailureText.downloadOffline }
        if chain.contains(where: isDiskFullCode) { return FixedFailureText.downloadDiskFull }
        return error.localizedDescription
    }

    /// Whether `error` says the connection went, so the same download is worth another try once it is back.
    public static func isConnectionLoss(_ error: any Error) -> Bool {
        if case ParolaError.modelDownloadFailed(_, let underlying) = error { return underlying == FixedFailureText.downloadOffline }
        return causes(of: error).contains(where: isOfflineCode)
    }

    private static let offlineCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
        NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorCallIsActive,
    ]

    /// Whether `error`, or one it wraps, says the disk is full; a capture's writer asks too.
    static func isDiskFull(_ error: any Error) -> Bool {
        causes(of: error).contains(where: isDiskFullCode)
    }

    private static func isOfflineCode(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain && offlineCodes.contains(error.code)
    }

    private static func isDiskFullCode(_ error: NSError) -> Bool {
        (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
            || (error.domain == "com.apple.coreaudio.avfaudio" && error.code == avAudioFileDiskFull)
    }

    /// What `AVAudioFile` answers to a write on a full disk, in every format, with no underlying error.
    private static let avAudioFileDiskFull = -40

    /// The error, the errors it wraps as `NSUnderlyingErrorKey`, and those a Swift enum carries as associated values, as a
    /// downloader's `networkError(URLError)` does.
    static func causes(of error: any Error, depth: Int = 0) -> [NSError] {
        guard depth < 4 else { return [] }
        var found = [error as NSError]
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error {
            found += causes(of: underlying, depth: depth + 1)
        }
        for child in Mirror(reflecting: error).children {
            if let inner = child.value as? any Error { found += causes(of: inner, depth: depth + 1) }
        }
        return found
    }
}
