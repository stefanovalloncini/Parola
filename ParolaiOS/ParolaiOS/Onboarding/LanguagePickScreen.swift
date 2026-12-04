import SwiftUI

struct LanguagePickScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    @Environment(AppModel.self) private var model
    @State private var showingFullList = false

    var body: some View {
        @Bindable var settings = model.settings
        return OnboardingScreen(
            headline: "onboarding.language.headline",
            body: ["onboarding.language.subhead"],
            primaryTitle: "onboarding.cta.continue",
            primaryAction: onContinue,
            hero: { RotatingGlobeView(isActive: isActive) },
            footer: {
                Button {
                    showingFullList = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "globe")
                            .font(.body.weight(.medium))
                            .foregroundStyle(DS.Color.accentInk)
                        Text(LanguageCatalog.label(for: settings.language))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(DS.Color.brand.opacity(0.18), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
        )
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
    }
}
