import Foundation
import Testing
@testable import ParolaCore

@Suite("ETA replay of a recorded run")
struct ETAReplayTests {
    /// (seconds since the run started, voiced-audio progress) of the public 50-minute fixture through the app, chunked decode, 16 workers.
    private static let longFile: [(Double, Double)] = [
        (19.7, 0.006), (20.8, 0.012), (21.8, 0.024), (22.1, 0.039), (22.8, 0.046), (24.2, 0.052), (24.7, 0.069),
        (25.3, 0.077), (25.6, 0.085), (26.7, 0.102), (28.1, 0.110), (28.9, 0.120), (41.7, 0.127), (49.5, 0.138),
        (51.0, 0.151), (52.1, 0.158), (52.6, 0.181), (53.8, 0.199), (54.1, 0.231), (54.9, 0.240), (74.0, 0.247),
        (77.1, 0.260), (77.6, 0.273), (78.3, 0.278), (79.7, 0.294), (80.9, 0.303), (81.2, 0.312), (82.3, 0.321),
        (83.0, 0.329), (83.4, 0.339), (84.0, 0.359), (96.7, 0.377), (100.1, 0.385), (106.3, 0.393), (107.5, 0.413),
        (109.8, 0.422), (110.4, 0.431), (111.2, 0.438), (111.8, 0.453), (113.5, 0.461), (114.3, 0.470), (114.6,
        0.486), (132.8, 0.499), (134.4, 0.519), (134.7, 0.527), (136.2, 0.541), (136.4, 0.563), (137.2, 0.570),
        (138.1, 0.581), (138.9, 0.588), (139.7, 0.603), (150.2, 0.606), (157.5, 0.612), (161.8, 0.626), (162.6,
        0.641), (165.0, 0.657), (165.3, 0.679), (165.7, 0.696), (166.2, 0.705), (167.0, 0.723), (178.2, 0.738),
        (184.3, 0.746), (187.4, 0.759), (187.7, 0.766), (188.6, 0.776), (190.3, 0.799), (190.9, 0.803), (191.5,
        0.808), (191.8, 0.818), (192.6, 0.827), (193.9, 0.845), (212.3, 0.851), (213.1, 0.857), (214.6, 0.868),
        (215.4, 0.887), (216.4, 0.901), (217.0, 0.909), (217.3, 0.918), (219.1, 0.934), (219.6, 0.941), (219.9,
        0.960), (226.8, 0.975), (227.3, 0.982), (228.0, 1.000)
    ]
    private static let runEnd = 234.4

    private func replay(_ calculator: ETACalculator) -> [(progress: Double, error: Double)] {
        var calculator = calculator
        let start = Date(timeIntervalSince1970: 0)
        var rows: [(Double, Double)] = []
        for (seconds, progress) in Self.longFile {
            let now = start.addingTimeInterval(seconds)
            calculator.observe(progress: progress, at: now)
            guard let finish = calculator.projectedFinish() else { continue }
            let actual = Self.runEnd - seconds
            rows.append((progress, (finish.timeIntervalSince(now) - actual) / actual))
        }
        return rows
    }

    @Test("the decoding estimate stays within a quarter of the time left from 25 % to 85 %")
    func staysCloseThroughTheMiddle() {
        let middle = replay(.decoding).filter { $0.progress >= 0.25 && $0.progress <= 0.85 }
        #expect(!middle.isEmpty)
        #expect(middle.allSatisfy { abs($0.error) <= 0.25 })
    }

    @Test("the decoding estimate waits out the first turn instead of reading a burst")
    func noEstimateInsideTheFirstBurst() {
        let early = replay(.decoding).first
        #expect((early?.progress ?? 0) >= 0.12)
        let burst = replay(ETACalculator(rateWindow: 90)).first { $0.progress >= 0.10 }
        #expect(abs(burst?.error ?? 0) > 0.5)
    }
}
