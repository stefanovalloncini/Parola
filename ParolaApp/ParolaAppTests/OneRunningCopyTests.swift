import Foundation
import Testing
@testable import Parola

@Suite("One running copy")
struct OneRunningCopyTests {
    private let launch = Date(timeIntervalSince1970: 1_800_000_000)

    private func copy(pid: pid_t, startedAt: Date?, terminated: Bool = false, matches: Bool = true) -> OneRunningCopy.Copy {
        OneRunningCopy.Copy(pid: pid, startedAt: startedAt, isTerminated: terminated, matchesThisBuild: matches)
    }

    @Test("an older copy that matches this build's signature gets the hand-off")
    func olderCopyGetsTheHandOff() {
        let older = copy(pid: 200, startedAt: launch.addingTimeInterval(-60))
        let itself = copy(pid: 300, startedAt: launch)
        #expect(OneRunningCopy.copyToHandOverTo(startedAt: launch, pid: 300, among: [itself, older]) == older)
    }

    @Test("a newer copy, a copy that fails the requirement and a terminated one never get it")
    func otherCopiesDoNot() {
        let newer = copy(pid: 400, startedAt: launch.addingTimeInterval(60))
        let stranger = copy(pid: 200, startedAt: launch.addingTimeInterval(-60), matches: false)
        let gone = copy(pid: 201, startedAt: launch.addingTimeInterval(-60), terminated: true)
        let unknown = copy(pid: 202, startedAt: nil)
        #expect(OneRunningCopy.copyToHandOverTo(startedAt: launch, pid: 300, among: [newer, stranger, gone, unknown]) == nil)
        #expect(OneRunningCopy.copyToHandOverTo(startedAt: nil, pid: 300, among: [copy(pid: 200, startedAt: launch)]) == nil)
    }

    @Test("two copies started together: the lower pid stays and the higher one hands over")
    func lowerPidStays() {
        let low = copy(pid: 100, startedAt: launch)
        let high = copy(pid: 300, startedAt: launch)
        #expect(OneRunningCopy.copyToHandOverTo(startedAt: launch, pid: 300, among: [low]) == low)
        #expect(OneRunningCopy.copyToHandOverTo(startedAt: launch, pid: 100, among: [high]) == nil)
    }
}
