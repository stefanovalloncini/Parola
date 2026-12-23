import Foundation
import Observation

/// Work the person asked for that no page shows: a send, an export, an answer. The window's toast says it goes on.
@MainActor
@Observable
final class SideWork {
    struct Job: Equatable, Identifiable {
        let id = UUID()
        let title: String
        /// A quit would cut it short, so the quit asks first.
        let holdsQuit: Bool
        let canStop: Bool
        var fraction: Double?
    }

    /// Anything over sooner ends before a word about it could be read.
    static let patience: Duration = .seconds(1)

    /// What has lasted long enough to be told, oldest first.
    private(set) var shown: [Job] = []
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var stops: [Job.ID: @MainActor () -> Void] = [:]

    var holdingQuit: Job? { jobs.last(where: \.holdsQuit) }

    func begin(_ title: String, holdsQuit: Bool = true, stop: (@MainActor () -> Void)? = nil) -> Job.ID {
        let job = Job(title: title, holdsQuit: holdsQuit, canStop: stop != nil)
        jobs.append(job)
        stops[job.id] = stop
        Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            guard let self, let job = jobs.first(where: { $0.id == job.id }) else { return }
            shown.append(job)
        }
        return job.id
    }

    func progress(_ id: Job.ID, _ fraction: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].fraction = fraction
        if let place = shown.firstIndex(where: { $0.id == id }) { shown[place].fraction = fraction }
    }

    func end(_ id: Job.ID) {
        jobs.removeAll { $0.id == id }
        stops[id] = nil
        if shown.contains(where: { $0.id == id }) { shown.removeAll { $0.id == id } }
    }

    func stop(_ id: Job.ID) {
        let stop = stops[id]
        end(id)
        stop?()
    }
}
