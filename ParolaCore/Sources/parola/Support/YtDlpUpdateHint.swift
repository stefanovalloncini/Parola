import Foundation
import ParolaCore

struct StaleYtDlpFailure: LocalizedError, CustomStringConvertible {
    let failure: LinkDownloadFailure
    let updateHint: String

    var description: String { "\(failure.message)\n\(updateHint)" }
    var errorDescription: String? { description }
}

func addingYtDlpUpdateHint(
    to error: any Error,
    route: () -> YtDlpUpdateRoute? = { YtDlpLocator.standard.locate().map { YtDlpUpdateRoute(ytDlpPath: $0.path) } }
) -> any Error {
    guard let parolaError = error as? ParolaError,
          case .linkDownloadFailed(let failure) = parolaError,
          failure.ytDlpIsStale,
          let route = route(),
          let hint = updateHint(for: route)
    else { return error }
    return StaleYtDlpFailure(failure: failure, updateHint: hint)
}

private func updateHint(for route: YtDlpUpdateRoute) -> String? {
    if case .parola = route { return "Update it in Parola › Settings › Files and Links › Links." }
    return route.shellCommand.map { "To update yt-dlp, run: \($0)" }
}
