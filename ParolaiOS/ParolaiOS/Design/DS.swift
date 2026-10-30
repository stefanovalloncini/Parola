import SwiftUI
import UIKit

enum DS {
    enum Spacing {
        static let hair: CGFloat = 2
        static let tight: CGFloat = 4
        static let snug: CGFloat = 6
        static let small: CGFloat = 8
        static let regular: CGFloat = 12
        static let medium: CGFloat = 16
        static let large: CGFloat = 24
        static let xlarge: CGFloat = 36
        static let transcriptLeading: CGFloat = 5
    }

    enum Radius {
        static let tile: CGFloat = 9
        static let control: CGFloat = 12
        static let card: CGFloat = 20
        static let settingsTile: CGFloat = 7
        static let bubble: CGFloat = 18
    }

    enum Motion {
        static let route = SwiftUI.Animation.easeInOut(duration: 0.2)
        static let rowState = SwiftUI.Animation.easeOut(duration: 0.12)
        static let listRows = SwiftUI.Animation.easeOut(duration: 0.22)
        static let takeEntry = SwiftUI.Animation.spring(duration: 0.35, bounce: 0.12)
        static let controlsMorph = SwiftUI.Animation.spring(duration: 0.45, bounce: 0.15)
        static let crossfade = SwiftUI.Animation.easeInOut(duration: 0.25)
        static let chipSelect = SwiftUI.Animation.snappy(duration: 0.2)
    }

    enum Opacity {
        static let disabled = 0.4
    }

    enum Layout {
        static let screenMargin: CGFloat = 16
        static let chipHeight: CGFloat = 34
        static let chipTarget: CGFloat = 44

        static func readingMeasure(_ size: DynamicTypeSize) -> CGFloat {
            switch size {
            case .xSmall, .small: 530
            case .medium, .large: 600
            case .xLarge: 670
            default: 776
            }
        }
    }

    enum Color {
        static let accentFill = SwiftUI.Color("AccentColor")
        static let onAccent = SwiftUI.Color.white
        static let accentInk = dynamic(BrandPalette.accentInk)
        static let brand = dynamic(BrandPalette.accent)
        static let selectionWash = brand.opacity(0.12)
        static let liveTail = dynamic(BrandPalette.liveTail)
        static let recordingFill = dynamic(BrandPalette.recordingFill)
        static let highlightInk = dynamic(BrandPalette.highlightInk)
        static let nowWash = dynamic(BrandPalette.nowWash)
        static let nowWordWash = dynamic(BrandPalette.nowWordWash)
        static let findInk = SwiftUI.Color(shade: BrandPalette.findInk)
        static let findCurrent = dynamic(BrandPalette.findYellow)
        static let findMatch = dynamic(BrandPalette.findYellow, opacity: 0.4)

        static func dynamic(_ pair: BrandPalette.Pair, opacity: Double = 1) -> SwiftUI.Color {
            SwiftUI.Color(uiColor: UIColor { traits in
                let shade = traits.userInterfaceStyle == .dark ? pair.dark : pair.light
                return UIColor(red: shade.r, green: shade.g, blue: shade.b, alpha: shade.a * opacity)
            })
        }
    }

    enum KindTile {
        static func foot(of kind: EntrySourceKind) -> SwiftUI.Color {
            Color.dynamic(pair(of: kind))
        }

        static func top(of kind: EntrySourceKind) -> SwiftUI.Color {
            let pair = pair(of: kind)
            func lightened(_ shade: BrandPalette.Shade) -> UIColor {
                let amount = BrandPalette.KindTile.highlight
                return UIColor(
                    red: shade.r + (1 - shade.r) * amount,
                    green: shade.g + (1 - shade.g) * amount,
                    blue: shade.b + (1 - shade.b) * amount,
                    alpha: shade.a
                )
            }
            return SwiftUI.Color(uiColor: UIColor { traits in
                lightened(traits.userInterfaceStyle == .dark ? pair.dark : pair.light)
            })
        }

        private static func pair(of kind: EntrySourceKind) -> BrandPalette.Pair {
            switch kind {
            case .audio: BrandPalette.KindTile.audio
            case .meeting: BrandPalette.KindTile.meeting
            case .dictation: BrandPalette.KindTile.dictation
            case .video: BrandPalette.KindTile.video
            case .web: BrandPalette.KindTile.web
            }
        }
    }

    static func speakerSlots(labels: [String]) -> [String: Int] {
        SpeakerColorSlots.indices(labels: labels, assigned: [:])
    }

    static func speakerColor(for label: String, slots: [String: Int]) -> SwiftUI.Color {
        let index = slots[label] ?? speakerHashIndex(for: label)
        return Color.dynamic(BrandPalette.speakerTints[index])
    }

    private static func speakerHashIndex(for label: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for scalar in label.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            hash = (hash ^ UInt64(scalar.value)) &* 0x100000001b3
        }
        return Int(hash % UInt64(BrandPalette.speakerTints.count))
    }
}

extension SwiftUI.Color {
    init(shade: BrandPalette.Shade) {
        self.init(.sRGB, red: shade.r, green: shade.g, blue: shade.b, opacity: shade.a)
    }
}
