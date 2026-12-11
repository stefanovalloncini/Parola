import SwiftUI

struct MicRippleView: View {
    var isActive: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive || reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            ZStack {
                if !reduceMotion {
                    Canvas { canvas, size in
                        drawRipples(canvas: canvas, size: size, time: t)
                    }
                }

                Circle()
                    .fill(DS.Color.brand.opacity(0.22))
                    .frame(width: 112, height: 112)

                Image(systemName: "mic.fill")
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(DS.Color.brand)
                    .symbolEffect(.breathe, isActive: isActive && !reduceMotion)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func drawRipples(canvas: GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let minRadius: CGFloat = 56
        let maxRadius = min(size.width, size.height) / 2
        let cycleLength: Double = 2.4

        for i in 0..<3 {
            let phaseOffset = Double(i) * (cycleLength / 3.0)
            let progress = ((time + phaseOffset).truncatingRemainder(dividingBy: cycleLength)) / cycleLength
            let radius = minRadius + CGFloat(progress) * (maxRadius - minRadius)
            let fade = max(1.0 - progress, 0)
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let path = Path(ellipseIn: rect)
            canvas.fill(path, with: .color(DS.Color.brand.opacity(fade * 0.10)))
            canvas.stroke(path, with: .color(DS.Color.brand.opacity(fade * 0.75)), lineWidth: 3)
        }
    }
}
