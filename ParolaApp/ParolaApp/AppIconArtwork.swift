import AppKit
import CoreGraphics

/// The app icon's drawing, shared by `scripts/build-icon.swift` (which renders the sage brand icon
/// into the asset catalog) and the menu bar. The mark's shape is `BrandMark`, which the introductions draw too.
enum AppIconArtwork {
    static var brandBackground: NSColor { NSColor(srgbRed: 0.42, green: 0.54, blue: 0.42, alpha: 1) }
    static var brandForeground: NSColor { NSColor(srgbRed: 0.99, green: 0.95, blue: 0.90, alpha: 1) }
    static var brandNib: NSColor { NSColor(srgbRed: 0.91, green: 0.72, blue: 0.38, alpha: 1) }

    static let sizes: [(name: String, pixels: Int)] = [
        ("icon_16x16.png",       16),
        ("icon_16x16@2x.png",    32),
        ("icon_32x32.png",       32),
        ("icon_32x32@2x.png",    64),
        ("icon_128x128.png",    128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png",    256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png",    512),
        ("icon_512x512@2x.png", 1024),
    ]

    static func draw(
        into context: CGContext,
        size: CGFloat,
        background: NSColor,
        foreground: NSColor,
        nib: NSColor? = nil,
        mark: BrandMark.Mark = .pennino,
        fullBleed: Bool = false
    ) {
        // Apple's macOS icon grid insets the rounded square by 100/1024 of the canvas per side; iOS masks a square that fills the canvas.
        let inset = fullBleed ? 0 : size * 100 / 1024
        let artworkSide = size - inset * 2
        let rect = CGRect(x: inset, y: inset, width: artworkSide, height: artworkSide)
        context.saveGState()
        context.translateBy(x: 0, y: size)
        context.scaleBy(x: 1, y: -1)

        // Background with macOS-style continuous corner radius (~22% of side).
        let cornerRadius = artworkSide * 0.22
        let path = fullBleed
            ? CGPath(rect: rect, transform: nil)
            : CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        fillBackground(path, in: rect, color: background, context: context)

        let layout = BrandMark.Layout(side: artworkSide, mark: mark)
        let center = CGPoint(x: size / 2, y: size / 2)
        context.setShadow(
            offset: CGSize(width: 0, height: -size * 10 / 1024),
            blur: size * 22 / 1024,
            color: NSColor.black.withAlphaComponent(0.22).cgColor
        )
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(foreground.cgColor)
        for (i, fraction) in BrandMark.barFractions.enumerated() where mark == .waveform || i != BrandMark.centerIndex {
            let height = layout.barHeight(fraction)
            let x = center.x + layout.centerOffset(of: i) - layout.barWidth / 2
            let barRect = CGRect(x: x, y: center.y - height / 2, width: layout.barWidth, height: height)
            let barPath = CGPath(
                roundedRect: barRect,
                cornerWidth: layout.barWidth / 2,
                cornerHeight: layout.barWidth / 2,
                transform: nil
            )
            context.addPath(barPath)
            context.fillPath()
        }
        if mark == .pennino {
            let frame = layout.nibFrame.offsetBy(dx: center.x, dy: center.y)
            fillNib(BrandMark.nibPath(in: frame), color: nib ?? foreground, context: context)
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func fillBackground(_ path: CGPath, in rect: CGRect, color: NSColor, context: CGContext) {
        let space = CGColorSpaceCreateDeviceRGB()
        let top = color.blended(withFraction: 0.1, of: .white) ?? color
        let bottom = color.blended(withFraction: 0.1, of: .black) ?? color
        let glow = [NSColor.white.withAlphaComponent(0.14), NSColor.white.withAlphaComponent(0)]
        context.saveGState()
        context.addPath(path)
        context.clip()
        if let shade = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(
                shade,
                start: CGPoint(x: rect.midX, y: rect.minY),
                end: CGPoint(x: rect.midX, y: rect.maxY),
                options: []
            )
        }
        if let light = CGGradient(colorsSpace: space, colors: glow.map(\.cgColor) as CFArray, locations: [0, 1]) {
            let source = CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.073)
            context.drawRadialGradient(
                light,
                startCenter: source,
                startRadius: 0,
                endCenter: source,
                endRadius: rect.height * 0.78,
                options: []
            )
        }
        context.restoreGState()
    }

    private static func fillNib(_ path: CGPath, color: NSColor, context: CGContext) {
        let bounds = path.boundingBoxOfPath
        let light = color.blended(withFraction: 0.28, of: .white) ?? color
        let dark = color.blended(withFraction: 0.16, of: .black) ?? color
        let stops = [light, color, color, dark].map(\.cgColor)
        guard let metal = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops as CFArray,
            locations: [0, 0.35, 0.6, 1]
        ) else { return }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(
            metal,
            start: CGPoint(x: bounds.minX, y: bounds.midY),
            end: CGPoint(x: bounds.maxX, y: bounds.midY),
            options: []
        )
        context.restoreGState()
    }

    static func cgImage(
        pixels: Int,
        background: NSColor,
        foreground: NSColor,
        nib: NSColor? = nil,
        mark: BrandMark.Mark = .pennino,
        fullBleed: Bool = false
    ) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (fullBleed ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue
        ) else { return nil }
        draw(
            into: context,
            size: CGFloat(pixels),
            background: background,
            foreground: foreground,
            nib: nib,
            mark: mark,
            fullBleed: fullBleed
        )
        return context.makeImage()
    }
}

extension AppIconArtwork {
    /// The brand's waveform for the menu bar: the middle seven bars at 1.5 pt, 18 × 14 pt, drawn in black for a template image.
    static func menuBarGlyph(size: CGSize = CGSize(width: 18, height: 14)) -> NSImage {
        let fractions = Array(BrandMark.barFractions[1..<(BrandMark.barFractions.count - 1)])
        let count = CGFloat(fractions.count)
        let barWidth: CGFloat = 1.5
        let spacing = (size.width - barWidth * count) / (count - 1)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            for (index, fraction) in fractions.enumerated() {
                let height = max(barWidth, size.height * fraction)
                let rect = CGRect(x: CGFloat(index) * (barWidth + spacing), y: (size.height - height) / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
