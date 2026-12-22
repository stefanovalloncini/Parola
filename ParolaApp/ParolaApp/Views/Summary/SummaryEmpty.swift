import SwiftUI

struct SummaryEmpty: View {
    let isWorking: Bool
    let canSummarize: Bool
    let onSummarize: () -> Void
    let onStop: () -> Void
    @State private var showsOptions = false

    var body: some View {
        OpticalCentre {
            VStack(spacing: DS.Spacing.regular) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(DS.Color.secondaryText)
                    .accessibilityHidden(true)
                if isWorking {
                    working
                } else {
                    idle
                }
            }
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)
        }
    }

    private var working: some View {
        VStack(spacing: DS.Spacing.regular) {
            HStack(spacing: DS.Spacing.small) {
                ProgressView().controlSize(.small)
                Text("Writing the summary…")
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
            }
            Button("Stop", action: onStop)
                .buttonStyle(DSPillButtonStyle(kind: .secondary))
                .axLeaf("Summary.Button.Stop")
        }
    }

    private var idle: some View {
        VStack(spacing: DS.Spacing.regular) {
            Text("No Summary Yet")
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
            Text("Choose Summarize to get a short overview with chapter markers you can jump to.")
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.small) { actions }
                VStack(spacing: DS.Spacing.small) { actions }
            }
            .padding(.top, DS.Spacing.small)
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Summarize", action: onSummarize)
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .disabled(!canSummarize)
            .axLeaf("Summary.Button.Regenerate")
        Button("Options…") { showsOptions = true }
            .buttonStyle(DSPillButtonStyle(kind: .secondary))
            .popover(isPresented: $showsOptions, arrowEdge: .bottom) { SummaryOptionsPopover() }
            .axLeaf("Summary.Button.Options")
    }
}
