import AppKit
import SwiftUI

extension TipID {
    func title(bundle: Bundle = .main) -> String {
        switch self {
        case .muteMicrophone: String(localized: "Mute your microphone", bundle: bundle)
        case .markerLabels: String(localized: "Label your markers", bundle: bundle)
        case .takeMicrophone: String(localized: "Change the microphone", bundle: bundle)
        case .copyTime: String(localized: "Copy the time", bundle: bundle)
        case .libraryGrid: String(localized: "Your library as cards", bundle: bundle)
        case .speakerBand: String(localized: "Who speaks when", bundle: bundle)
        }
    }

    func message(bundle: Bundle = .main) -> String {
        switch self {
        case .muteMicrophone: String(localized: "The recording goes on, with silence while you're muted.", bundle: bundle)
        case .markerLabels: String(localized: "Hold Mark, or Control-click it, to pick a label from your list.", bundle: bundle)
        case .takeMicrophone: String(localized: "Pick another input here without stopping. The recording stays in one file.", bundle: bundle)
        case .copyTime: String(localized: "Click the time, or press ⌃⌘C. A line's menu has Copy Timestamp.", bundle: bundle)
        case .libraryGrid: String(localized: "Switch between the list and a grid here. What you selected stays selected.", bundle: bundle)
        case .speakerBand: String(localized: "The colored band under the track shows each speaker's turns. Point at it to see a name.", bundle: bundle)
        }
    }

    var symbol: String {
        switch self {
        case .muteMicrophone: "mic.slash"
        case .markerLabels: "flag"
        case .takeMicrophone: "mic"
        case .copyTime: "clock"
        case .libraryGrid: "square.grid.2x2"
        case .speakerBand: "person.2"
        }
    }
}

/// What a tip's popover holds: the feature's sign, a short title, a sentence or two, and a close button.
struct TipBubble: View {
    let tip: TipID
    var bundle: Bundle = .main
    let close: () -> Void

    static let width: CGFloat = 280

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.small) {
            Image(systemName: tip.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DS.Color.accent)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(verbatim: tip.title(bundle: bundle))
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                Text(verbatim: tip.message(bundle: bundle))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 2, height: 2)))
            .help("Close")
            .accessibilityLabel("Close")
            .axLeaf("Tip.Button.Close")
        }
        .padding(DS.Layout.popoverPadding)
        .frame(width: Self.width)
        .onAppear { announce(tip.title(bundle: bundle) + ". " + tip.message(bundle: bundle)) }
    }
}

/// Calls `reached` once its view sits in a visible window with a real frame; a popover built but never shown has neither.
private struct TipWindowProbe: NSViewRepresentable {
    let reached: @MainActor () -> Void

    func makeNSView(context: Context) -> ProbeView {
        ProbeView(reached: reached)
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.reached = reached
    }

    final class ProbeView: NSView {
        var reached: @MainActor () -> Void
        private var watching: Task<Void, Never>?

        init(reached: @escaping @MainActor () -> Void) {
            self.reached = reached
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        static func isOnScreen(_ window: NSWindow) -> Bool {
            window.isVisible && window.frame.width > 1 && window.frame.height > 1
        }

        override func viewDidMoveToWindow() {
            watching?.cancel()
            guard window != nil else { return }
            watching = Task { @MainActor [weak self] in
                for delay in [0, 100, 250, 500, 1000] as [Int] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let window = self?.window else { return }
                    if Self.isOnScreen(window) {
                        self?.reached()
                        return
                    }
                }
            }
        }
    }
}

/// Hangs a tip off a control: offered while `eligible`, at each visit of its window, and settled for good once `used`.
private struct TipAnchor: ViewModifier {
    let tip: TipID
    let eligible: Bool
    let used: Bool
    let arrowEdge: Edge
    let attachment: PopoverAttachmentAnchor

    @Environment(TipCenter.self) private var center: TipCenter?

    private struct Ask: Equatable {
        let visit: Int
        let open: Bool
    }

    func body(content: Content) -> some View {
        if let center, !center.isSuppressed {
            let _ = center.current
            content
                .popover(
                    isPresented: Binding(get: { center.current == tip && !used }, set: { if !$0 { center.close(tip) } }),
                    attachmentAnchor: attachment,
                    arrowEdge: arrowEdge
                ) {
                    TipBubble(tip: tip) { center.close(tip) }
                        .background(TipWindowProbe { center.shown(tip) })
                }
                .task(id: Ask(visit: center.visit, open: eligible && !used)) {
                    guard eligible, !used else { return }
                    await center.watch(tip)
                }
                .onChange(of: used, initial: true) { _, isUsed in
                    if isUsed { center.noteUsed(tip) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .parolaTipUsed)) { note in
                    if note.object as? String == tip.rawValue { center.close(tip) }
                }
                .onDisappear { center.close(tip) }
        } else {
            content
        }
    }
}

/// Gives a window its own tips and tells them when the window comes to the front.
private struct TipWindow: ViewModifier {
    let model: AppModel
    @State private var center: TipCenter?
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content
            .environment(center)
            .onAppear {
                guard center == nil else { return }
                let made = TipCenter.live(for: model)
                made.windowActive(activeState != .inactive)
                center = made
            }
            .onChange(of: activeState) { _, state in
                center?.windowActive(state != .inactive)
            }
    }
}

extension View {
    /// A window whose controls can carry tips.
    func tipsWindow(_ model: AppModel) -> some View {
        modifier(TipWindow(model: model))
    }

    /// The control's one-time tip, in a popover on `arrowEdge`; it comes up only while `eligible`, and never once `used`.
    func tip(
        _ tip: TipID,
        when eligible: Bool = true,
        used: Bool = false,
        arrowEdge: Edge,
        attachment: PopoverAttachmentAnchor = .rect(.bounds)
    ) -> some View {
        modifier(TipAnchor(tip: tip, eligible: eligible, used: used, arrowEdge: arrowEdge, attachment: attachment))
    }
}
