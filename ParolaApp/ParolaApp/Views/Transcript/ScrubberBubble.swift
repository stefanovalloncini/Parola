import AVFoundation
import SwiftUI
import ParolaCore

/// What the bubble over the scrubber says about one moment of the recording.
struct ScrubberHover: Equatable {
    var time: Double
    var chapter: String?
    var speaker: String?
    var words: String?
    /// Who the speaker band shows here when the words don't open with their name, as in a pause inside their turn.
    var talking: String?

    init(time: Double, chapters: [Chapter], segments: [TranscriptSegment], speakers: [SpeakerSpan] = []) {
        self.time = time
        chapter = ScrubberTrack.chapterTitle(at: time, in: chapters)
        let band = SpeakerTimeline.speaker(at: time, in: speakers)
        var line = Self.segment(at: time, in: segments)
        if let band, line?.speaker != band, let own = Self.segment(at: time, in: segments, spokenBy: band) {
            line = own
        }
        speaker = line?.speaker.flatMap { $0.isEmpty ? nil : $0 }
        let text = line?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        words = text.flatMap { $0.isEmpty ? nil : $0 }
        talking = words != nil && band == speaker ? nil : band
    }

    /// The line spoken at `time`; nil in a gap between lines, and before the first or after the last.
    static func segment(at time: Double, in segments: [TranscriptSegment]) -> TranscriptSegment? {
        segments.binarySearchSegmentIndex(coveringTime: time).map { segments[$0] }
    }

    /// `speaker`'s line at `time` where two people talk at once, among the 32 lines that start last before it.
    static func segment(at time: Double, in segments: [TranscriptSegment], spokenBy speaker: String) -> TranscriptSegment? {
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start > time { high = mid } else { low = mid + 1 }
        }
        for index in stride(from: low - 1, through: max(0, low - 32), by: -1) {
            if segments[index].speaker == speaker, segments[index].end >= time { return segments[index] }
        }
        return nil
    }
}

enum BubbleFrame {
    static let size = CGSize(width: 160, height: 90)
}

/// The card over the scrubber: the time, the chapter, the words spoken there and, for a video, its frame; a notch points at the spot.
struct ScrubberBubble: View {
    let hover: ScrubberHover
    let frame: CGImage?
    let showsFrame: Bool
    let notchX: CGFloat
    /// The speaker band's colours, so a name here wears the colour it has there; nil without the band.
    var paint: SpeakerBandPaint?

    static let padding: CGFloat = 12
    static let notch = CGSize(width: 14, height: 6)
    private static let corner: CGFloat = 12

    static func width(for hover: ScrubberHover, showsFrame: Bool) -> CGFloat {
        if hover.words != nil { return 260 }
        return showsFrame ? BubbleFrame.size.width + 2 * padding : 168
    }

    var body: some View {
        let width = Self.width(for: hover, showsFrame: showsFrame)
        VStack(alignment: .leading, spacing: 4) {
            if showsFrame { preview }
            if let chapter = hover.chapter {
                Text(verbatim: chapter)
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: PlaybackProgressView.format(hover.time))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DS.Color.primaryText)
                if let talking = hover.talking {
                    Text(verbatim: talking)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(paint?.color(for: talking) ?? DS.Color.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if let words = hover.words {
                Text(line(words))
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Self.padding)
        .frame(width: width, alignment: .leading)
        .background {
            let shape = BubbleShape(notchX: notchX, corner: Self.corner, notch: Self.notch)
            shape
                .fill(DS.Palette.surfaceElevated)
                .overlay { shape.stroke(Color.primary.opacity(0.22), lineWidth: 1) }
                .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: 3)
        }
    }

    @ViewBuilder
    private var preview: some View {
        let size = BubbleFrame.size
        Group {
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(DS.Palette.subtleFill)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
    }

    private func line(_ words: String) -> AttributedString {
        guard let speaker = hover.speaker else { return AttributedString(words) }
        var name = AttributedString(speaker + "  ")
        name.font = .system(size: 12, weight: .semibold)
        if let paint { name.foregroundColor = paint.color(for: speaker) }
        return name + AttributedString(words)
    }
}

/// A rounded card with a notch in its bottom edge, drawn as one outline so the border runs round the notch.
private struct BubbleShape: Shape {
    let notchX: CGFloat
    let corner: CGFloat
    let notch: CGSize

    func path(in rect: CGRect) -> Path {
        let r = corner
        let x = min(max(notchX, r + notch.width / 2 + 2), max(r + notch.width / 2 + 2, rect.width - r - notch.width / 2 - 2))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + x + notch.width / 2, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + x, y: rect.maxY + notch.height))
        path.addLine(to: CGPoint(x: rect.minX + x - notch.width / 2, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// The media a bubble's frames come from, and which install of it: a trim leaves new frames under the same name.
struct FramePreviewSource: Equatable {
    let url: URL?
    let install: Int
}

/// Frames for the bubble: one request at a time, the newest position winning, kept by whole second.
@MainActor
@Observable
final class FramePreviewer {
    private(set) var image: CGImage?
    @ObservationIgnored private var source: FrameSource?
    @ObservationIgnored private var cache: [Int: CGImage] = [:]
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private var running = false

    func attach(url: URL?) {
        source = url.map { FrameSource(url: $0) }
        cache = [:]
        image = nil
        wanted = nil
    }

    func request(at seconds: Double) {
        guard source != nil, seconds.isFinite else { return }
        let second = max(0, Int(seconds))
        wanted = second
        if let hit = cache[second] {
            image = hit
        } else {
            pump()
        }
    }

    func release() {
        wanted = nil
    }

    private func pump() {
        guard !running, let second = wanted, let source else { return }
        running = true
        Task {
            let frame = await source.frame(at: Double(second))
            running = false
            guard self.source === source else { return }
            if let frame {
                if cache.count > 300 { cache.removeAll(keepingCapacity: true) }
                cache[second] = frame
            }
            guard let next = wanted else { return }
            if next == second {
                if let frame { image = frame }
            } else if let hit = cache[next] {
                image = hit
            } else {
                pump()
            }
        }
    }
}

/// Makes every frame off the main thread; the asset stays loaded between requests.
actor FrameSource {
    private let asset: AVURLAsset

    init(url: URL) {
        asset = AVURLAsset(url: url)
    }

    func frame(at seconds: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2 * BubbleFrame.size.width, height: 2 * BubbleFrame.size.height)
        let loose = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = loose
        generator.requestedTimeToleranceAfter = loose
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
}
