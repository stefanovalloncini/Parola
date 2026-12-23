import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// While a drag is over the window, the content area becomes the two things a file can be:
/// transcribed now, or parked in the queue. This modifier sits on the window root, so a drop
/// lands wherever it is let go; the cards are drawn by `DropOverlay` over the content column only.
struct SplitDropZone: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var column: CGRect = .zero
    @State private var mix: String?

    static let space = "splitDropRoot"

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(DropColumnKey.self) { column = $0 }
            .environment(\.dropMixSummary, mix)
            .onDrop(of: DragPasteboard.dropTypes, delegate: SplitDropDelegate(model: model, column: column) { mix = $0 })
    }
}

private struct DropColumnKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private extension EnvironmentValues {
    @Entry var dropMixSummary: String?
}

struct SplitDropDelegate: DropDelegate {
    let model: AppModel
    /// The content column's frame in the window root's space: the cards sit in it, so its middle splits the halves.
    let column: CGRect
    /// What happens to the rest of a mixed drop, told when a drag arrives and cleared when it leaves.
    var onMix: (String?) -> Void = { _ in }

    func validateDrop(info: DropInfo) -> Bool {
        guard !info.hasItemsConforming(to: [.parolaRowDrag, .parolaFolderDrag]) else { return false }
        if model.dropDragPayload == nil {
            let intake = Self.intake(on: NSPasteboard(name: .drag))
            model.dropDragPayload = intake.kind
            onMix(intake.mix)
        }
        guard model.dropZonePlan != .none else {
            let pasteboard = NSPasteboard(name: .drag)
            let urls = DragPasteboard.urls(on: pasteboard)
            if urls.isEmpty { DragPasteboard.logUnreadable(pasteboard) }
            // Files Parola can't open keep the drag alive, so the card can say so; dropUpdated refuses them.
            let skipsFiles = model.dropShowsUnsupported && urls.contains(where: \.isFileURL)
            if !skipsFiles {
                model.dropDragPayload = nil
                onMix(nil)
            }
            return skipsFiles
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        model.dropHighlight = half(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.dropShowsUnsupported { return DropProposal(operation: .forbidden) }
        let target = half(at: info.location)
        if model.dropHighlight != target { model.dropHighlight = target }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        model.dropDragPayload = nil
        model.dropHighlight = nil
        onMix(nil)
    }

    func performDrop(info: DropInfo) -> Bool {
        let target = half(at: info.location)
        model.dropDragPayload = nil
        model.dropHighlight = nil
        onMix(nil)
        let pasteboard = NSPasteboard(name: .drag)
        let urls = DragPasteboard.urls(on: pasteboard)
        if !urls.isEmpty {
            model.drop(urls, on: target)
            return true
        }
        let promises = DragPasteboard.mediaPromises(on: pasteboard)
        guard !promises.isEmpty else { return false }
        DragPasteboard.receive(promises) { [model] file in model.drop([file], on: target) }
        return true
    }

    private func half(at location: CGPoint) -> AppModel.DropHalf {
        switch model.dropZonePlan {
        case .split:
            return location.y < column.midY ? .now : .queue
        case .queueOnly:
            return .queue
        default:
            return .now
        }
    }

    /// The drag pasteboard is readable straight through, which keeps the payload synchronous —
    /// item providers only hand a URL back asynchronously, long after the zones must be drawn.
    static func payload(on pasteboard: NSPasteboard) -> DroppedFiles.Kind? {
        intake(on: pasteboard).kind
    }

    static func intake(on pasteboard: NSPasteboard) -> (kind: DroppedFiles.Kind?, mix: String?) {
        guard !RowDrag.isFromThisApp(pasteboard) else { return (nil, nil) }
        let urls = DragPasteboard.urls(on: pasteboard)
        guard urls.isEmpty else {
            let files = DroppedFiles.classify(urls, folders: .shallow)
            return (files.kind, files.mixSummary)
        }
        let promised = DragPasteboard.mediaPromises(on: pasteboard).count
        return (promised > 0 ? .media(count: promised) : .unsupported, nil)
    }
}

/// Draws the drop cards over the content column, and reports where that column is.
struct DropOverlay: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dropMixSummary) private var mix

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: DropColumnKey.self, value: proxy.frame(in: .named(SplitDropZone.space)))
                }
            }
            .overlay {
                ZStack {
                    if model.dropZonePlan != .none || model.dropShowsUnsupported {
                        DropCards(
                            plan: model.dropZonePlan, payload: model.dropDragPayload, unsupported: model.dropShowsUnsupported,
                            highlight: model.dropHighlight, mix: mix,
                            folderName: model.windowIntakeFolder.flatMap { model.libraryFolders.folder(id: $0)?.name }
                        )
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.dropDragPayload)
            }
    }
}

private struct DropCards: View {
    let plan: DroppedFiles.ZonePlan
    let payload: DroppedFiles.Kind?
    let unsupported: Bool
    let highlight: AppModel.DropHalf?
    let mix: String?
    /// The folder the drop lands in, named on the count line.
    var folderName: String?

    private static let maxCardWidth: CGFloat = 640

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width - 2 * DS.Spacing.large, Self.maxCardWidth)
            ZStack {
                Rectangle().fill(.regularMaterial)
                if unsupported {
                    unsupportedCard.frame(width: width, height: 200)
                } else if case .split = plan {
                    VStack(spacing: 0) {
                        transcribeCard.frame(width: width, height: 200).counted(countLabel, folder: folderName)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        queueCard.frame(width: width, height: 200)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    singleCard.frame(width: width, height: 260).counted(countLabel, folder: folderName)
                }
            }
        }
        .axBranch("SplitDrop")
    }

    @ViewBuilder
    private var singleCard: some View {
        switch plan {
        case .queueOnly:
            queueCard
        case .importSubtitles:
            card("captions.bubble", "Import Subtitles", Text("Open them as a transcript"), hot: highlight == .now, id: "SplitDrop.Zone.Now")
        case .openProjects:
            card("doc.richtext", "Open Project", Text("Load the saved transcript"), hot: highlight == .now, id: "SplitDrop.Zone.Now")
        case .transcribeLinks(let count):
            card("link", count == 1 ? "Transcribe Link" : "Transcribe Links", Text("Downloads the audio first"), hot: highlight == .now, id: "SplitDrop.Zone.Now")
        default:
            card("waveform", "Drop to Transcribe", transcribeSubtitle, hot: highlight == .now, id: "SplitDrop.Zone.Now")
        }
    }

    private var transcribeCard: some View {
        card("waveform", "Transcribe Now", transcribeSubtitle, hot: highlight == .now, dimmed: highlight == .queue, id: "SplitDrop.Zone.Now")
    }

    private var queueCard: some View {
        card(DS.Symbol.queue, "Add to Queue", queueSubtitle, hot: highlight == .queue, dimmed: highlight == .now && isSplit, id: "SplitDrop.Zone.Queue")
    }

    private var unsupportedCard: some View {
        card("nosign", "Parola can't open these files", Text("Drop audio, video, subtitle or Parola project files."), hot: false, id: "SplitDrop.Zone.Unsupported")
    }

    private var isSplit: Bool {
        if case .split = plan { return true }
        return false
    }

    private var transcribeSubtitle: Text {
        if let mix { return Text(verbatim: mix) }
        return Text("Starts right away")
    }

    private var queueSubtitle: Text {
        if case .queueOnly = plan { return Text("Starts when the current job finishes") }
        return Text("Transcribe later")
    }

    private func card(_ symbol: String, _ title: LocalizedStringKey, _ subtitle: Text, hot: Bool, dimmed: Bool = false, id: String) -> some View {
        DropCard(symbol: symbol, title: title, subtitle: subtitle, isHot: hot, isDimmed: dimmed)
            .axLeaf(id)
    }

    private var count: Int? {
        switch plan {
        case .split(let n), .transcribeOnly(let n), .queueOnly(let n),
             .importSubtitles(let n), .openProjects(let n):
            return n
        case .transcribeLinks, .none:
            return nil
        }
    }

    private var countLabel: LocalizedStringKey? {
        if case .links(let count) = payload { return count == 1 ? "1 link" : "\(count) links" }
        guard let count else { return nil }
        return count == 1 ? "1 file" : "\(count) files"
    }
}

private extension View {
    /// A quiet line over the card, so the card itself stays centred.
    func counted(_ label: LocalizedStringKey?, folder: String? = nil) -> some View {
        overlay(alignment: .top) {
            if let label {
                HStack(spacing: DS.Spacing.snug) {
                    Image(systemName: "doc.on.doc").font(.system(size: 12))
                    HStack(spacing: 0) {
                        Text(label)
                        if let folder { Text(verbatim: " · \(folder)") }
                    }
                    .font(DS.Font.caption)
                }
                .foregroundStyle(.secondary)
                .offset(y: -DS.Spacing.xlarge + DS.Spacing.snug)
            }
        }
    }
}

private struct DropCard: View {
    let symbol: String
    let title: LocalizedStringKey
    let subtitle: Text
    let isHot: Bool
    let isDimmed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 28
    @State private var bounces = 0

    private static let shape = RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)

    var body: some View {
        VStack(spacing: DS.Spacing.small) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundStyle(isHot ? DS.Color.accentInk : DS.Color.secondaryText)
                .symbolEffect(.bounce, value: bounces)
                .onChange(of: isHot, initial: true) { _, hot in
                    if hot, !reduceMotion { bounces += 1 }
                }
            Text(title)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
            subtitle
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, DS.Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.shape.fill(isHot ? DS.Color.selectionWash : DS.Color.surfaceElevated))
        .overlay(
            Self.shape.strokeBorder(
                isHot ? DS.Color.accent : DS.Palette.divider,
                style: isHot ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 1.5, dash: [6, 5])
            )
        )
        .scaleEffect(isHot && !reduceMotion ? 1.015 : 1)
        .opacity(isDimmed ? 0.55 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHot)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDimmed)
    }
}
