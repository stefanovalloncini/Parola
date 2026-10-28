import SwiftUI
import ParolaCore

struct SpeechRateSection: View {
    let bins: [SpeechRateBin]

    var body: some View {
        if bins.count >= 2 {
            InspectorSection(title: "Speech rate", level: .nested) {
                let values = bins.map(\.wordsPerMinute)
                let maxValue = max(values.max() ?? 1, 1)
                let minValue = (values.min() ?? 0) * 0.9
                let average = values.reduce(0, +) / Double(values.count)
                VStack(alignment: .leading, spacing: 6) {
                    SpeechRateSparkline(values: values, minValue: minValue, maxValue: maxValue, average: average)
                        .frame(height: 36)
                    HStack {
                        Text("Avg \(Int(average)) wpm")
                            .font(DS.Font.secondary)
                            .monospacedDigit()
                            .foregroundStyle(DS.Color.secondaryText)
                        Spacer()
                        Text("Peak \(Int(maxValue)) wpm")
                            .font(DS.Font.secondary)
                            .monospacedDigit()
                            .foregroundStyle(DS.Color.secondaryText)
                    }
                }
            }
        }
    }
}

private struct SpeechRateSparkline: View {
    let values: [Double]
    let minValue: Double
    let maxValue: Double
    let average: Double

    private static let lineWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let step = values.count > 1 ? width / CGFloat(values.count - 1) : 0
            ZStack {
                Path { p in
                    guard !values.isEmpty else { return }
                    for (idx, value) in values.enumerated() {
                        let point = CGPoint(x: CGFloat(idx) * step, y: y(for: value, height: height))
                        if idx == 0 {
                            p.move(to: point)
                        } else {
                            p.addLine(to: point)
                        }
                    }
                }
                .stroke(DS.Color.accent, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))

                Path { p in
                    guard !values.isEmpty else { return }
                    p.move(to: CGPoint(x: 0, y: height))
                    for (idx, value) in values.enumerated() {
                        p.addLine(to: CGPoint(x: CGFloat(idx) * step, y: y(for: value, height: height)))
                    }
                    p.addLine(to: CGPoint(x: CGFloat(values.count - 1) * step, y: height))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [DS.Color.accent.opacity(0.16), DS.Color.accent.opacity(0)], startPoint: .top, endPoint: .bottom))

                Path { p in
                    let line = y(for: average, height: height)
                    p.move(to: CGPoint(x: 0, y: line))
                    p.addLine(to: CGPoint(x: width, y: line))
                }
                .stroke(DS.Color.secondaryText.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }

    private func y(for value: Double, height: CGFloat) -> CGFloat {
        SparklineGeometry.y(value: value, minValue: minValue, maxValue: maxValue, height: height, lineWidth: Self.lineWidth)
    }
}

enum SparklineGeometry {
    /// Maps a value to a vertical position, reserving half the stroke width at the top and
    /// bottom so a peak (or zero) bin's round-capped stroke stays inside the frame instead of
    /// clipping at the edge.
    static func y(value: Double, minValue: Double = 0, maxValue: Double, height: CGFloat, lineWidth: CGFloat) -> CGFloat {
        let inset = lineWidth / 2
        let usableHeight = max(height - lineWidth, 0)
        let span = maxValue - minValue
        let fraction = span > 0 ? min(max((value - minValue) / span, 0), 1) : 0
        return inset + (1 - CGFloat(fraction)) * usableHeight
    }
}
