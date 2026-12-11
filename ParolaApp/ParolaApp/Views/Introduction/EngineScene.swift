import SwiftUI
import ParolaCore

struct EngineScene: View {
    @Environment(AppModel.self) private var model

    /// The chip follows the rule that picked the card.
    nonisolated static func isRecommended(_ variant: ModelVariant) -> Bool {
        IntroductionEngineChoices.isRecommended(variant)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            Text("Choose how it listens.")
                .font(DS.Font.hero)
                .tracking(DS.Tracking.hero)
                .foregroundStyle(DS.Color.primaryText)
                .sceneEntrance(order: 0)
            Text("You can change this any time in Settings.")
                .font(DS.Font.title)
                .foregroundStyle(DS.Color.secondaryText)
                .sceneEntrance(order: 1)
            HStack(alignment: .top, spacing: DS.Spacing.medium) {
                ForEach(choices) { variant in
                    EngineCard(
                        variant: variant,
                        isSelected: model.introduction.ringedEngineID(current: model.settings.selectedModel) == variant.id,
                        isRecommended: Self.isRecommended(variant),
                        isInstalled: model.isModelInstalled(variant.id),
                        downloadProgress: downloadProgress(for: variant.id),
                        choose: { model.introduction.chooseEngine(variant.id) }
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, DS.Spacing.small)
            .sceneEntrance(order: 2)
            moreModelsLink
                .sceneEntrance(order: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var choices: [ModelVariant] {
        model.introduction.engineChoices.compactMap { ModelCatalog.variant(id: $0) }
    }

    private var moreModelsLink: some View {
        Button {
            model.openSettings(route: .localModels)
        } label: {
            Text("More models in Settings")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.accentInk)
        }
        .buttonStyle(.plain)
        .axLeaf("Introduction.Button.MoreModels")
    }

    private func downloadProgress(for id: String) -> Double? {
        guard case .downloadingModel(let name, let progress) = model.phase, name == id else { return nil }
        return progress
    }
}

private struct EngineCard: View {
    let variant: ModelVariant
    let isSelected: Bool
    let isRecommended: Bool
    let isInstalled: Bool
    let downloadProgress: Double?
    let choose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                header
                Text(title)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                detail
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(DS.Spacing.medium)
            // No hover: the intro's cards are chosen, not browsed.
            .introChoiceCard(selected: isSelected)
        }
        .buttonStyle(.plain)
        .focusable()
        .contentShape(.focusEffect, shape)
        .onKeyPress(.space) {
            choose()
            return .handled
        }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .axLeaf("Introduction.Button.Engine.\(variant.id)")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DS.Spacing.small) {
            TintedIconChip(
                symbol: ModelEngineIcon.symbol(for: variant.engineID),
                tint: ModelEngineIcon.tint(for: variant.engineID),
                side: DS.Intro.chipSide
            )
            Spacer(minLength: DS.Spacing.small)
            if isSelected {
                ChosenBadge()
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            }
            if isRecommended {
                Text("Recommended").accentPill(font: DS.Font.caption)
            }
        }
        .animation(reduceMotion ? DS.Motion.rowState : .spring(response: 0.3, dampingFraction: 0.8), value: isSelected)
    }

    /// The catalog's "(system)" earns its place next to nine Whispers, not next to one.
    private var title: LocalizedStringKey {
        variant.engineID == .appleSpeech ? "Apple Speech" : LocalizedStringKey(variant.displayName)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
    }

    @ViewBuilder
    private var detail: some View {
        if let downloadProgress {
            HStack(spacing: DS.Spacing.small) {
                DSProgressBar(value: downloadProgress)
                Text(AppFormat.percent(downloadProgress))
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(detailColor)
            }
        } else {
            Text(line)
                .font(DS.Font.body)
                .foregroundStyle(detailColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Secondary text lands under 4.5:1 on the accent tint, so the chosen card reads its detail in the primary colour.
    private var detailColor: Color {
        isSelected ? DS.Color.primaryText : DS.Color.secondaryText
    }

    private var line: LocalizedStringKey {
        if variant.engineID == .appleSpeech { return "Built into macOS. Ready now." }
        if isInstalled { return "More accurate. Installed." }
        return "More accurate. Downloads \(AppFormat.byteSize(variant.sizeBytes)) once."
    }
}

private struct ChosenBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: DS.Intro.choiceBadgeSide, weight: .semibold))
            .foregroundStyle(DS.Color.accentInk)
            .symbolEffect(.bounce, options: .nonRepeating, value: landed && !reduceMotion)
            .onAppear { landed = true }
            .accessibilityHidden(true)
    }
}
