import Foundation
import ParolaCore

/// Catch Me Up's card: still thinking, the bullet points, or why there are none.
enum CatchUpState: Equatable {
    case working
    case ready(String)
    case failed(AIFailure)

    var spoken: String {
        switch self {
        case .working: String(localized: "Catching up…")
        case .ready(let text): ChatMarkdown.spoken(ChatMarkdown.blocks(text))
        case .failed(let failure): failure.message
        }
    }
}

extension AppModel {
    /// A take with live words, on a build with AI, can be caught up on.
    var canCatchUp: Bool {
        features.isEnabled(.ai) && recording != nil && !liveSegments.isEmpty
    }

    /// Summarises the take's live words so far on the model Library Questions uses: on this Mac unless a service was picked.
    func catchMeUp() {
        guard canCatchUp, catchUp != .working else { return }
        let segments = liveSegments
        let budget = tokenBudget(for: .libraryQuestions)
        let makeModel = libraryQuestionModelMaker(about: Transcript(segments: segments, language: "", modelName: ""))
        catchUpTask?.cancel()
        catchUp = .working
        catchUpTask = Task { [weak self] in
            let state: CatchUpState
            do {
                let summary = try await CatchMeUp.summarise(segments, budget: budget, makeModel: makeModel)
                state = summary.map(CatchUpState.ready) ?? .failed(AIFailure(message: String(localized: "Nothing has been said yet.")))
            } catch is CancellationError {
                return
            } catch {
                state = .failed(AIFailure(FailureText.message(for: error), from: error))
            }
            guard !Task.isCancelled, let self else { return }
            self.catchUp = state
            announce(state.spoken)
        }
    }

    func dismissCatchUp() {
        catchUpTask?.cancel()
        catchUpTask = nil
        catchUp = nil
    }
}
