import SwiftUI

struct LanguagePickScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    @Environment(AppModel.self) private var model
    @State private var showingFullList = false

    var body: some View {
        @Bindable var settings = model.settings
        return OnboardingScreen(primaryTitle: "onboarding.cta.continue", primaryAction: onContinue) {
            OnboardingHeader(
                headline: "onboarding.language.headline",
                lines: ["onboarding.language.subhead"],
                isActive: isActive
            )
            languageRow(settings.language)
                .padding(.top, 24)
                .onboardingEntrance(order: 2, isActive: isActive)
            RotatingGlobeView(isActive: isActive)
                .frame(maxWidth: .infinity)
                .frame(height: 210)
                .padding(.top, 28)
                .onboardingEntrance(order: 3, isActive: isActive)
        }
        .sheet(isPresented: $showingFullList) {
            NavigationStack {
                LanguagePicker(selection: $settings.language, compact: false)
                    .navigationTitle(Text("language.choose"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: { showingFullList = false }) {
                                Text("Done")
                            }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            if OnboardingPreview.current == .languageList, isActive { showingFullList = true }
        }
    }

    private func languageRow(_ language: String?) -> some View {
        Button {
            showingFullList = true
        } label: {
            HStack(spacing: 12) {
                OnboardingIconChip(symbol: "globe")
                Text(LanguageCatalog.label(for: language))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .onboardingCard()
        }
        .buttonStyle(.plain)
    }
}
