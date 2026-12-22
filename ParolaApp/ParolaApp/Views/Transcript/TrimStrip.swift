import AppKit
import SwiftUI
import ParolaCore

/// The recording's loudness with flag and chapter ticks, the cut parts shaded and a handle per edge (⌥ while dragging: no snap).
struct TrimStrip: View {
    @Binding var draft: TrimDraft
    @Binding var selected: TrimDraft.Edge
    let peaks: LoudnessPeaks?
    let flags: [Double]
    let chapters: [Double]

    static let height: CGFloat = 76
    private static let barWidth: CGFloat = 2
    private static let barGap: CGFloat = 1
    private static let handleWidth: CGFloat = 12
    private static let tick: CGFloat = 6

    @State private var memo = LoudnessBarMemo()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .fill(DS.Color.surfaceElevated)
                bars(width: width)
                ForEach(Array(shaded.enumerated()), id: \.offset) { _, range in
                    ZStack {
                        Rectangle().fill(DS.Color.surfaceElevated.opacity(0.72))
                        Rectangle().fill(Color.black.opacity(colorScheme == .dark ? 0.42 : 0.12))
                    }
                    .frame(width: max(1, x(range.upperBound, width) - x(range.lowerBound, width)), height: Self.height)
                    .offset(x: x(range.lowerBound, width))
                    .allowsHitTesting(false)
                }
                ticks(width: width)
                ForEach(draft.cuts) { cut in
                    removeButton(for: cut)
                        .position(x: (x(cut.from, width) + x(cut.to, width)) / 2, y: Self.tick + 9)
                }
                ForEach(edges, id: \.self) { edge in
                    handle(edge, width: width)
                }
            }
            .coordinateSpace(.named(Self.space))
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.small))
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .axLeaf("TrimAudio.Strip")
    }

    /// What goes, with cuts that overlap drawn as one.
    private var shaded: [Range<Double>] {
        TrimPlan(removing: draft.removed, duration: draft.duration, sampleRate: 48_000)?.removed ?? draft.removed
    }

    private var edges: [TrimDraft.Edge] {
        [.start, .end] + draft.cuts.flatMap { [TrimDraft.Edge.cutFrom($0.id), .cutTo($0.id)] }
    }

    private func x(_ time: Double, _ width: CGFloat) -> CGFloat {
        guard draft.duration > 0 else { return 0 }
        return CGFloat(min(max(0, time / draft.duration), 1)) * width
    }

    private func bars(width: CGFloat) -> some View {
        let count = max(1, Int(width / (Self.barWidth + Self.barGap)))
        let heights = peaks.map { memo.heights($0, duration: draft.duration, count: count) } ?? []
        let fill = DS.Color.accent
        let barWidth = Self.barWidth
        let step = Self.barWidth + Self.barGap
        let margin = Self.tick + 4
        return Canvas { context, size in
            let tallest = size.height - 2 * margin
            for (index, height) in heights.enumerated() {
                let bar = max(barWidth, CGFloat(height) * tallest)
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - bar) / 2, width: barWidth, height: bar)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(fill))
            }
        }
        .frame(width: width, height: Self.height)
        .accessibilityHidden(true)
    }

    private func ticks(width: CGFloat) -> some View {
        let chapterXs = chapters.map { x($0, width) }
        let flagXs = flags.map { x($0, width) }
        let chapterInk = DS.Color.secondaryText
        let flagInk = DS.Color.accentInk
        let tick = Self.tick
        return Canvas { context, size in
            for center in chapterXs {
                context.fill(Path(CGRect(x: center - 0.5, y: size.height - tick, width: 1, height: tick)), with: .color(chapterInk))
            }
            for center in flagXs {
                var mark = Path()
                mark.move(to: CGPoint(x: center - 3, y: 0))
                mark.addLine(to: CGPoint(x: center + 3, y: 0))
                mark.addLine(to: CGPoint(x: center, y: tick))
                mark.closeSubpath()
                context.fill(mark, with: .color(flagInk))
            }
        }
        .frame(width: width, height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func removeButton(for cut: TrimDraft.Cut) -> some View {
        Button {
            draft.removeCut(cut.id)
            if selected == .cutFrom(cut.id) || selected == .cutTo(cut.id) { selected = .start }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.hierarchical)
                .font(DS.Font.bodyStrong)
        }
        .buttonStyle(QuietButtonStyle(reach: CGSize(width: 2, height: 2)))
        .help("Keep this part")
        .accessibilityLabel("Keep this part")
        .axLeaf("TrimAudio.Button.RemoveCut")
    }

    private func handle(_ edge: TrimDraft.Edge, width: CGFloat) -> some View {
        let time = draft.time(of: edge) ?? 0
        let isSelected = selected == edge
        return ZStack {
            Rectangle()
                .fill(isSelected ? DS.Color.accentInk : DS.Color.primaryText)
                .frame(width: isSelected ? 3 : 2)
            Capsule()
                .fill(isSelected ? DS.Color.accentInk : DS.Color.primaryText)
                .frame(width: 8, height: 22)
        }
        .frame(width: Self.handleWidth, height: Self.height)
        .contentShape(Rectangle())
        .position(x: min(max(x(time, width), Self.handleWidth / 2), width - Self.handleWidth / 2), y: Self.height / 2)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    selected = edge
                    let seconds = Double(value.location.x / width) * draft.duration
                    draft.set(edge, to: seconds, snapping: !NSEvent.modifierFlags.contains(.option))
                }
        )
        .pointerStyle(.columnResize)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: Self.name(of: edge, in: draft)))
        .accessibilityValue(Text(verbatim: TrimDraft.fieldText(time)))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            selected = edge
            draft.set(edge, to: time + step, snapping: false)
        }
    }

    static let space = "TrimStrip"

    static func name(of edge: TrimDraft.Edge, in draft: TrimDraft, bundle: Bundle = .main) -> String {
        switch edge {
        case .start: return String(localized: "Start", bundle: bundle)
        case .end: return String(localized: "End", bundle: bundle)
        case .cutFrom(let id):
            let number = (draft.cuts.firstIndex { $0.id == id } ?? 0) + 1
            return String(localized: "Cut \(number) from", bundle: bundle)
        case .cutTo(let id):
            let number = (draft.cuts.firstIndex { $0.id == id } ?? 0) + 1
            return String(localized: "Cut \(number) to", bundle: bundle)
        }
    }
}
