import Foundation
import Testing
@testable import ParolaCore

@Suite("Capture mute")
struct CaptureMuteTests {
    private let origin = ContinuousClock.now

    private func quiet(_ samples: [Float], _ range: Range<Int>) -> Bool {
        samples.indices.allSatisfy { range.contains($0) ? samples[$0] == 0 : samples[$0] == 1 }
    }

    @Test("exactly the samples inside the window go quiet, wherever the buffer starts")
    func zeroesTheWindowAndNothingElse() {
        let mute = CaptureMute()
        mute.mute(for: .milliseconds(100), from: origin + .milliseconds(50))

        var across = [Float](repeating: 1, count: 3200)
        let zeroed = across.withUnsafeMutableBufferPointer { mute.silence($0, startingAt: origin) }
        #expect(zeroed == 1600)
        #expect(quiet(across, 800..<2400))

        var inside = [Float](repeating: 1, count: 3200)
        _ = inside.withUnsafeMutableBufferPointer { mute.silence($0, startingAt: origin + .milliseconds(100)) }
        #expect(quiet(inside, 0..<800))
    }

    @Test("a buffer that ends where the window starts, or starts where it ends, is left as it came")
    func bufferNextToTheWindow() {
        let mute = CaptureMute()
        mute.mute(for: .milliseconds(100), from: origin)
        let buffer = [Float](repeating: 1, count: 1600)

        #expect(mute.silenced(buffer, startingAt: origin - .milliseconds(100)) == buffer)
        #expect(mute.silenced(buffer, startingAt: origin + .milliseconds(100)) == buffer)
        #expect(quiet(mute.silenced(buffer, startingAt: origin), 0..<1600))
    }

    @Test("a window still open grows to cover the next one, and an old one is replaced")
    func windowsJoin() {
        let mute = CaptureMute()
        mute.mute(for: .milliseconds(50), from: origin)
        mute.mute(for: .milliseconds(50), from: origin + .milliseconds(40))
        let buffer = [Float](repeating: 1, count: 3200)
        #expect(quiet(mute.silenced(buffer, startingAt: origin), 0..<1440))

        mute.mute(for: .milliseconds(10), from: origin + .seconds(1))
        let later = mute.silenced(buffer, startingAt: origin + .seconds(1))
        #expect(quiet(later, 0..<160))
        #expect(mute.silenced(buffer, startingAt: origin) == buffer)
    }

    @Test("a held mute silences everything from its start until it is released")
    func heldMuteRunsUntilReleased() {
        let mute = CaptureMute()
        mute.hold(from: origin + .milliseconds(50))
        #expect(mute.isHeld)
        let buffer = [Float](repeating: 1, count: 3200)
        #expect(quiet(mute.silenced(buffer, startingAt: origin), 800..<3200))
        #expect(quiet(mute.silenced(buffer, startingAt: origin + .seconds(60)), 0..<3200), "a held mute has no end of its own")

        mute.release(at: origin + .milliseconds(150))
        #expect(!mute.isHeld)
        #expect(quiet(mute.silenced(buffer, startingAt: origin), 800..<2400))
        #expect(mute.silenced(buffer, startingAt: origin + .milliseconds(150)) == buffer)
    }

    @Test("a mute held again keeps the earlier stretch quiet for the buffers still on their way, and a timed window leaves both alone")
    func earlierHeldStretchesStayQuiet() {
        let mute = CaptureMute()
        mute.hold(from: origin)
        mute.release(at: origin + .milliseconds(100))
        mute.hold(from: origin + .milliseconds(200))
        mute.hold(from: origin + .milliseconds(250))
        mute.mute(for: .milliseconds(10), from: origin + .seconds(5))

        var late = [Float](repeating: 1, count: 4800)
        let zeroed = late.withUnsafeMutableBufferPointer { mute.silence($0, startingAt: origin) }
        #expect(zeroed == 3200)
        #expect(late[0..<1600].allSatisfy { $0 == 0 })
        #expect(late[1600..<3200].allSatisfy { $0 == 1 })
        #expect(late[3200..<4800].allSatisfy { $0 == 0 })
    }
}
