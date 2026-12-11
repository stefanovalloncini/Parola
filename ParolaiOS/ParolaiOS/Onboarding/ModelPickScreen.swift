import SwiftUI
import ParolaCore

struct ModelPickScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    @Environment(AppModel.self) private var model
    @State private var isConfirming = false

    private let groups = Self.offeredGroups(from: ModelCatalog.groupedForPicker())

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
            modelGroups
                .frame(height: 320)
                .padding(.top, 20)
                .onboardingEntrance(order: 2, isActive: isActive)
            Text("onboarding.model.footer")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .onboardingEntrance(order: 3, isActive: isActive)
        }
    }

    private var modelGroups: some View {
        ScrollViewReader { proxy in
            modelList
                .onAppear {
                    model.settings.preselectFirstRunModel()
                    proxy.scrollTo(model.settings.modelName, anchor: .center)
                }
                .onChange(of: isActive) { _, active in
                    if active { proxy.scrollTo(model.settings.modelName, anchor: .center) }
                }
        }
    }

    private var modelList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 18) {
                ForEach(groups, id: \.0) { category, variants in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(category.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        VStack(spacing: 8) {
                            ForEach(variants, id: \.id) { variant in
                                ModelVariantRow(
                                    variant: variant,
                                    isSelected: model.settings.modelName == variant.id
                                ) {
                                    model.settings.modelName = variant.id
                                    applyDefaultLanguageIfNeeded(for: variant.id)
                                }
                                .id(variant.id)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .scrollIndicatorsFlash(onAppear: true)
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func applyDefaultLanguageIfNeeded(for variantID: String) {
        guard let variant = ModelCatalog.variant(id: variantID) else { return }
        if case .some(.only(let codes)) = variant.languageScope, codes == ["en"] {
            model.settings.language = "en"
        }
    }

    private func confirm() {
        guard !isConfirming else { return }
        isConfirming = true
        model.settings.confirmModelChoice()
        let variant = model.settings.modelName
        applyDefaultLanguageIfNeeded(for: variant)
        Task {
            await FirstModelDownload.confirm(variant, gate: model.downloadGate, advance: onContinue, download: download)
            isConfirming = false
        }
    }

    private func download(_ variant: String) async {
        guard !ModelStore.shared.isInstalled(variant) else { return }
        do {
            _ = try await ModelStore.shared.download(variant: variant)
            model.refreshModelList()
        } catch {
            model.lastError = FailureText.message(for: error)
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
        download: @escaping @MainActor (String) async -> Void
    ) async {
        let allowed = await gate.allowsDownload(of: variant)
        advance()
        guard allowed else { return }
        Task { await download(variant) }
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
