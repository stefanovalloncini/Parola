import SwiftUI

struct DoneScreen: View {
    var isActive: Bool = true
    let onFinish: () -> Void
    let onTryIt: () -> Void

    @State private var openPlace: RecordAnywherePlace?

    var body: some View {
        OnboardingScreen(primaryTitle: "onboarding.done.cta", primaryAction: onFinish) {
            OnboardingHeader(headline: "onboarding.done.headline", lines: ["onboarding.done.body"], isActive: isActive)
            VStack(spacing: 12) {
                FirstNoteCard(action: onTryIt)
                RecordAnywhereCard(open: { openPlace = $0 })
            }
            .padding(.top, 24)
            .onboardingEntrance(order: 2, isActive: isActive)
        }
        .sheet(item: $openPlace) { RecordAnywhereSheet(place: $0) }
    }
}

private struct FirstNoteCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Circle()
                    .fill(Color(.secondarySystemFill))
                    .frame(width: 56, height: 56)
                    .overlay {
                        Circle()
                            .fill(DS.Color.recordingFill)
                            .frame(width: 20, height: 20)
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("onboarding.done.first.title")
                        .font(.headline)
                    Text("onboarding.done.first.body")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .onboardingCard()
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("onboarding.done.try")
    }
}

private struct RecordAnywhereCard: View {
    let open: (RecordAnywherePlace) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("onboarding.done.anywhere")
                .font(.headline)
            FlowLayout(spacing: 8) {
                ForEach(RecordAnywherePlace.places(for: UIDevice.current.userInterfaceIdiom)) { place in
                    Button {
                        open(place)
                    } label: {
                        Label {
                            Text(place.title)
                        } icon: {
                            Image(systemName: place.symbol)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DS.Color.accentInk)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(DS.Color.selectionWash))
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .onboardingCard()
    }
}
