import SwiftUI

/// What a toast's glyph says: how the work ended, or that it is still running.
enum ToastStatus: Equatable {
    case success
    case warning
    case failure
    case info
    /// Still going; a fraction draws a determinate ring and its percent.
    case running(Double?)
}

/// A button on a toast: the primary action is the accent pill, the rest sit quietly on the glass.
struct ToastAction: Identifiable {
    enum Kind {
        case primary
        case quiet
    }

    let id: String
    let label: Text
    var kind: Kind = .quiet
    var help: LocalizedStringKey?
    let run: () -> Void

    init(id: String, title: LocalizedStringKey, kind: Kind = .quiet, help: LocalizedStringKey? = nil, run: @escaping () -> Void) {
        self.init(id: id, label: Text(title), kind: kind, help: help, run: run)
    }

    /// A title that is already in the user's language, from a notice or a failure.
    init(id: String, verbatim: String, kind: Kind = .quiet, help: LocalizedStringKey? = nil, run: @escaping () -> Void) {
        self.init(id: id, label: Text(verbatim: verbatim), kind: kind, help: help, run: run)
    }

    private init(id: String, label: Text, kind: Kind, help: LocalizedStringKey?, run: @escaping () -> Void) {
        self.id = id
        self.label = label
        self.kind = kind
        self.help = help
        self.run = run
    }
}

/// One floating glass card for a transient message: a capsule at one line, a rounded rectangle at two.
struct ToastCard: View {
    let status: ToastStatus
    let message: Text
    var detail: String?
    var actions: [ToastAction] = []
    /// The identifier prefix its buttons carry: "Arrival" gives "Arrival.Button.Open".
    let axPrefix: String
    var dismiss: (() -> Void)?

    nonisolated static let glyphFrame: CGFloat = 20

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            glyph
            text
            Spacer(minLength: DS.Spacing.medium)
            buttons
        }
        .toastSurface()
    }

    @ViewBuilder
    private var glyph: some View {
        Group {
            switch status {
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.success)
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Palette.warning)
            case .failure:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Color.danger)
            case .info:
                Image(systemName: "info.circle.fill").foregroundStyle(DS.Color.secondaryText)
            case .running(let fraction):
                if let fraction {
                    DSSpinner(fraction: fraction, size: .small)
                } else {
                    DSSpinner(size: .small)
                }
            }
        }
        .font(.system(size: 15, weight: .medium))
        .frame(width: Self.glyphFrame, height: Self.glyphFrame)
        .accessibilityLabel("Error")
        .accessibilityHidden(status != .failure)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            message
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(2)
            if let detail {
                // The detail comes from a failure, and a path in it must not be read as markdown.
                Text(verbatim: detail)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(2)
            }
            if case .running(let fraction?) = status {
                Text(verbatim: AppFormat.percent(fraction))
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .contentTransition(.numericText())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: DS.Spacing.snug) {
            ForEach(actions.prefix(2)) { action in
                Button(action: action.run) { action.label }
                    .buttonStyle(DSPillButtonStyle(kind: action.kind == .primary ? .primary : .quiet, size: .compact))
                    .help(action.help ?? "")
                    .axLeaf("\(axPrefix).Button.\(action.id)")
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.Color.secondaryText)
                }
                .buttonStyle(GlyphButtonStyle(side: 24))
                .padding(.leading, DS.Spacing.tight - DS.Spacing.snug)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
                .axLeaf("\(axPrefix).Button.Dismiss")
            }
        }
    }
}

private struct ToastSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        content
            .padding(.leading, DS.Spacing.medium)
            .padding(.trailing, DS.Spacing.small)
            .padding(.vertical, DS.Spacing.small)
            .frame(minWidth: DS.Layout.toastMinWidth, maxWidth: DS.Layout.toastMaxWidth, minHeight: DS.Layout.toastHeight)
            .fixedSize(horizontal: true, vertical: true)
            .glassEffect(.regular, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(DS.Color.separator, lineWidth: 1)
                }
            }
            .accessibilityElement(children: .contain)
    }
}

extension View {
    /// The toast card's glass: a capsule at one line, a rounded rectangle at two, 300 to 600 pt wide.
    func toastSurface() -> some View {
        modifier(ToastSurface())
    }
}

/// Where a page wants its toasts centred: the reading column rather than the whole detail area. A page that publishes nothing gets the detail column.
struct ToastAnchorValue {
    let bounds: Anchor<CGRect>
    /// The toasts stand on top of this view instead of inside its bottom edge.
    let sitsAbove: Bool
}

struct ToastAnchorKey: PreferenceKey {
    static let defaultValue: ToastAnchorValue? = nil

    static func reduce(value: inout ToastAnchorValue?, nextValue: () -> ToastAnchorValue?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Centres the page's toasts on this view, or just above it.
    func toastAnchor(above: Bool = false) -> some View {
        anchorPreference(key: ToastAnchorKey.self, value: .bounds) { ToastAnchorValue(bounds: $0, sitsAbove: above) }
    }
}

/// What the host can show; one at a time.
enum ToastItem: Equatable {
    case takeSaved(TakeSavedNotice)
    case export(ExportNotice)
    case work(SideWork.Job)
    case arrival(ArrivalNotice)
    case burn(BurnJob)
    case delivery(DeliveryNotice)

    var id: String {
        switch self {
        case .takeSaved(let notice): "saved-\(notice.id)"
        case .export(let notice): "export-\(notice.id)"
        case .work(let job): "work-\(job.id)"
        case .arrival(let notice): "arrival-\(notice.id)"
        case .burn(let job): "burn-\(job.id)"
        case .delivery(let notice): "delivery-\(notice.destinationID)-\(notice.state)"
        }
    }

    /// Needs the user: a failure, or work that stopped and waits for a Retry.
    var needsAttention: Bool {
        switch self {
        case .takeSaved, .work: false
        case .export(let notice): notice.tone == .failure
        case .arrival(let notice):
            switch notice.state {
            case .failed, .paused, .unsaved: true
            case .running, .saved, .queued, .exported: false
            }
        case .burn(let job):
            if case .failed = job.state { true } else { false }
        case .delivery(let notice):
            if case .sent = notice.state { false } else { true }
        }
    }

    /// Failures first; otherwise the one the user's own action raised last, a take that just landed before the work behind it.
    @MainActor
    static func current(in model: AppModel) -> ToastItem? {
        guard !model.noticesWaitForStage else { return nil }
        var candidates: [ToastItem] = []
        if let saved = model.takeSavedNotice, model.takeSavedToastIsOnItsTake { candidates.append(.takeSaved(saved)) }
        if let notice = model.exportNotice { candidates.append(.export(notice)) }
        if let job = model.sideWork.shown.last { candidates.append(.work(job)) }
        if let notice = model.arrivalNotice ?? model.runningArrivalNotice { candidates.append(.arrival(notice)) }
        if let job = model.burn.burnJob { candidates.append(.burn(job)) }
        if let notice = model.delivery.visibleDeliveryNotice { candidates.append(.delivery(notice)) }
        return candidates.first(where: \.needsAttention) ?? candidates.first
    }
}

/// The page's one toast, over it and never in its flow, so a card coming or going moves nothing.
struct ToastHost: View {
    var bottomInset: CGFloat = Self.bottomInset
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let bottomInset: CGFloat = DS.Spacing.medium

    var body: some View {
        let item = ToastItem.current(in: model)
        ZStack {
            if let item {
                card(for: item)
                    .id(item.id)
                    .padding(.horizontal, DS.Spacing.medium)
                    .padding(.bottom, bottomInset)
                    .transition(Self.transition(reduceMotion: reduceMotion))
            }
        }
        .animation(reduceMotion ? DS.Motion.toastOut : DS.Motion.toastIn, value: item?.id)
    }

    nonisolated static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 12)).combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .bottom))
        )
    }

    @ViewBuilder
    private func card(for item: ToastItem) -> some View {
        switch item {
        case .takeSaved(let notice): TakeSavedToast(notice: notice)
        case .export(let notice): ExportNoticeStrip(notice: notice)
        case .work(let job): SideWorkToast(job: job)
        case .arrival(let notice): ArrivalToast(notice: notice)
        case .burn(let job): BurnJobStrip(job: job)
        case .delivery(let notice): DeliveryToast(notice: notice)
        }
    }
}
