import SwiftUI
import ParolaCore

struct ModelPickScreen: View {
    var isActive: Bool = true
    let firstRun: FirstRunDownload
    let onContinue: () -> Void

    @Environment(AppModel.self) private var model
    @State private var isConfirming = false
    @State private var showingAll = false
    @State private var lightPick: String?
    @State private var languageHold = OnboardingModelChoices.LanguageHold()

    /// A take records through the live session, so the first model has to be one that can stream it.
    static func offeredGroups(from groups: [(ModelCategory, [ModelVariant])]) -> [(ModelCategory, [ModelVariant])] {
        groups.compactMap { category, variants in
            let recordable = variants.filter { ModelCatalog.canStream(id: $0.id, for: .take) }
            return recordable.isEmpty ? nil : (category, recordable)
        }
    }

    var body: some View {
        OnboardingScreen(primaryTitle: "onboarding.cta.continue", primaryAction: confirm) {
            OnboardingHeader(
                headline: "onboarding.model.headline",
                lines: ["onboarding.model.subhead"],
                isActive: isActive
            )
            cards
                .padding(.top, 24)
                .onboardingEntrance(order: 2, isActive: isActive)
            Button {
                showingAll = true
            } label: {
                Text("onboarding.model.more")
                    .font(.body.weight(.medium))
                    .foregroundStyle(DS.Color.accentInk)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .onboardingEntrance(order: 3, isActive: isActive)
            Text("onboarding.model.footer")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .onboardingEntrance(order: 3, isActive: isActive)
        }
        .sheet(isPresented: $showingAll) {
            MoreModelsSheet(selection: model.settings.modelName) { id in
                choose(id)
                showingAll = false
            }
        }
        .onAppear {
            model.settings.preselectFirstRunModel()
            if lightPick == nil { lightPick = model.settings.modelName }
            if OnboardingPreview.current == .moreModels, isActive { showingAll = true }
        }
        .onChange(of: isActive, initial: true) { _, active in
            if active { languageHold.arrive(finding: model.settings.language) }
        }
        .onChange(of: model.settings.modelName) { _, id in
            if id != OnboardingModelChoices.recommended(in: catalog)?.id { lightPick = id }
        }
    }

    private var catalog: [ModelVariant] {
        ManagedConfiguration.shared.filterAllowed(ModelCatalog.all + ModelCatalog.added)
    }

    private var cards: some View {
        let selected = model.settings.modelName
        let choices = OnboardingModelChoices.cards(
            selected: selected,
            firstRunPick: lightPick ?? selected,
            catalog: catalog
        )
        let recommendedID = OnboardingModelChoices.recommended(in: catalog)?.id
        return ChoiceStack {
            ForEach(choices, id: \.id) { variant in
                ModelChoiceCard(
                    variant: variant,
                    isSelected: variant.id == selected,
                    isRecommended: variant.id == recommendedID,
                    isInstalled: ModelStore.shared.isInstalled(variant.id),
                    choose: { choose(variant.id) }
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.snappy(duration: 0.25), value: selected)
    }

    private func choose(_ id: String) {
        model.settings.modelName = id
        applyLanguage(for: id)
    }

    private func applyLanguage(for id: String) {
        model.settings.language = languageHold.language(afterPicking: id, current: model.settings.language)
    }

    private func confirm() {
        guard !isConfirming else { return }
        isConfirming = true
        model.settings.confirmModelChoice()
        let variant = model.settings.modelName
        applyLanguage(for: variant)
        let appModel = model
        let download = firstRun
        Task {
            await FirstModelDownload.confirm(
                variant,
                gate: appModel.downloadGate,
                advance: onContinue,
                decline: { download.decline(variant) },
                download: { id in await download.run(id, for: appModel) }
            )
            isConfirming = false
        }
    }
}

enum FirstModelDownload {
    /// The limited-connection question is answered before `advance` runs, so it stays on the page that raised it.
    @MainActor
    static func confirm(
        _ variant: String,
        gate: CellularDownloadGate,
        advance: () -> Void,
        decline: () -> Void = {},
        download: @escaping @MainActor (String) async -> Void
    ) async {
        let allowed = await gate.allowsDownload(of: variant)
        advance()
        guard allowed else { return decline() }
        Task { await download(variant) }
    }
}

private struct ChoiceStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.onboardingIsWide) private var isWide
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = isWide && !typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            : AnyLayout(VStackLayout(spacing: 12))
        layout { content() }
    }
}

private struct ModelChoiceCard: View {
    let variant: ModelVariant
    let isSelected: Bool
    let isRecommended: Bool
    let isInstalled: Bool
    let choose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    OnboardingIconChip(symbol: "waveform")
                    Spacer(minLength: 8)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(DS.Color.onAccent, DS.Color.accentFill)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                            .accessibilityHidden(true)
                    }
                    if isRecommended {
                        Text(ModelCategory.recommended.title).onboardingPill()
                    }
                }
                .accessibilityHidden(true)
                Text(variant.displayName)
                    .font(.headline)
                    .padding(.top, 10)
                if ModelCatalog.canStream(id: variant.id, for: .take) {
                    Text(String(localized: String.LocalizationValue(variant.tagline)))
                        .font(.subheadline)
                        .foregroundStyle(lineColor)
                        .padding(.top, 2)
                }
                sizeLine
                    .font(.subheadline)
            }
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .onboardingCard(selected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRecommended ? ModelCategory.recommended.title : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Grey under 4.5:1 on the accent wash, so the chosen card reads its lines in the primary colour.
    private var lineColor: Color { isSelected ? .primary : .secondary }

    @ViewBuilder
    private var sizeLine: some View {
        if isInstalled {
            Text("onboarding.model.card.installed").foregroundStyle(lineColor)
        } else if variant.sizeBytes > 0 {
            Text("onboarding.model.card.size \(AppFormat.byteSize(Int64(variant.sizeBytes)))").foregroundStyle(lineColor)
        }
    }
}

private struct MoreModelsSheet: View {
    let selection: String
    let choose: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private let groups = ModelPickScreen.offeredGroups(from: ModelCatalog.groupedForPicker())

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(groups, id: \.0) { category, variants in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(category.title)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                ForEach(variants, id: \.id) { variant in
                                    ModelVariantRow(variant: variant, isSelected: selection == variant.id) {
                                        choose(variant.id)
                                    }
                                    .id(variant.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
            }
            .navigationTitle(Text("onboarding.model.more"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { dismiss() }) {
                        Text("Done")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct ModelVariantRow: View {
    let variant: ModelVariant
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: DS.Spacing.regular) {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    Text(variant.displayName).font(.body.weight(.semibold))
                    Text(meta)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? DS.Color.accentFill : Color.secondary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(isSelected ? DS.Color.accentFill.opacity(0.08) : Color.secondary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(isSelected ? DS.Color.accentFill : Color.secondary.opacity(0.15),
                                  lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var meta: String {
        let tagline = String(localized: String.LocalizationValue(variant.tagline))
        guard variant.sizeBytes > 0 else { return tagline }
        return "\(tagline) · \(AppFormat.byteSize(Int64(variant.sizeBytes)))"
    }
}
