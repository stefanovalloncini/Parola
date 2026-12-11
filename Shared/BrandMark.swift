import CoreGraphics

/// The mark's geometry: nine bars at fixed heights, the middle one a nib. Both apps and `scripts/build-icon.sh` draw from it, each in its own colours.
enum BrandMark {
    enum Mark: Sendable {
        case pennino
        case waveform
    }

    struct Layout: Sendable {
        let mark: Mark
        let barWidth: CGFloat
        let spacing: CGFloat
        let height: CGFloat

        init(side: CGFloat, mark: Mark) {
            let count = CGFloat(BrandMark.barFractions.count)
            let usableWidth = side * 0.56
            self.mark = mark
            spacing = usableWidth / (count * 2)
            barWidth = (usableWidth - spacing * (count - 1)) / count
            height = side * 0.72
        }

        var centerWidth: CGFloat { mark == .pennino ? barWidth * 4 : barWidth }

        var width: CGFloat {
            CGFloat(BrandMark.barFractions.count - 1) * (barWidth + spacing) + centerWidth
        }

        func barHeight(_ fraction: CGFloat) -> CGFloat {
            max(barWidth * 1.1, height * fraction)
        }

        func centerOffset(of index: Int) -> CGFloat {
            let steps = abs(index - BrandMark.centerIndex)
            guard steps > 0 else { return 0 }
            let offset = centerWidth / 2 + spacing + barWidth / 2 + CGFloat(steps - 1) * (barWidth + spacing)
            return index < BrandMark.centerIndex ? -offset : offset
        }

        var nibFrame: CGRect {
            CGRect(x: -centerWidth / 2, y: -height * 0.465, width: centerWidth, height: height * 0.955)
        }
    }

    /// Bar heights as fractions of the mark's height.
    static let barFractions: [CGFloat] = [0.32, 0.62, 0.84, 0.50, 0.92, 0.50, 0.84, 0.62, 0.32]
    static let centerIndex = barFractions.count / 2

    static func nibPath(in rect: CGRect) -> CGPath {
        let halfWidth = rect.width / 2
        let lower = halfWidth - rect.width * 0.086
        let corner = rect.width * 0.155
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x, y: rect.minY + y)
        }
        func point(_ x: CGFloat, along fraction: CGFloat) -> CGPoint {
            point(x, rect.height * fraction)
        }

        let outline = CGMutablePath()
        outline.move(to: point(-halfWidth + corner, 0))
        outline.addLine(to: point(halfWidth - corner, 0))
        outline.addQuadCurve(to: point(halfWidth, corner), control: point(halfWidth, 0))
        outline.addLine(to: point(halfWidth, along: 0.23))
        outline.addCurve(
            to: point(lower, along: 0.353),
            control1: point(halfWidth, along: 0.30),
            control2: point(lower, along: 0.30)
        )
        outline.addCurve(
            to: point(0, along: 1),
            control1: point(lower, along: 0.644),
            control2: point(lower * 0.18, along: 0.922)
        )
        outline.addCurve(
            to: point(-lower, along: 0.353),
            control1: point(-lower * 0.18, along: 0.922),
            control2: point(-lower, along: 0.644)
        )
        outline.addCurve(
            to: point(-halfWidth, along: 0.23),
            control1: point(-lower, along: 0.30),
            control2: point(-halfWidth, along: 0.30)
        )
        outline.addLine(to: point(-halfWidth, corner))
        outline.addQuadCurve(to: point(-halfWidth + corner, 0), control: point(-halfWidth, 0))
        outline.closeSubpath()

        let holeCenter = point(0, along: 0.42)
        let holeRadius = rect.width * 0.15
        let slitWidth = rect.width * 0.086
        let cutout = CGMutablePath()
        cutout.addEllipse(in: CGRect(
            x: holeCenter.x - holeRadius,
            y: holeCenter.y - holeRadius,
            width: holeRadius * 2,
            height: holeRadius * 2
        ))
        cutout.addRect(CGRect(
            x: holeCenter.x - slitWidth / 2,
            y: holeCenter.y,
            width: slitWidth,
            height: rect.maxY - holeCenter.y + slitWidth
        ))
        return outline.subtracting(cutout)
    }
}
