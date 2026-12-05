import SwiftUI

struct DoneScreen: View {
    var isActive: Bool = true
    let onFinish: () -> Void
    let onTryIt: () -> Void

    var body: some View {
        OnboardingScreen(
            headline: "onboarding.done.headline",
            body: ["onboarding.done.body"],
            primaryTitle: "onboarding.done.cta",
            primaryAction: onFinish,
            compactHero: true,
            hero: { DoneHero(isActive: isActive) },
            footer: {
                VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                    TryItRow(action: onTryIt)
                    RecordAnywhereSteps()
                }
            }
        )
    }
}

private struct TryItRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.regular) {
                Image(systemName: "mic.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DS.Color.onAccent)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(DS.Color.accentFill))
                Text("onboarding.done.try")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(DS.Spacing.regular)
            .background(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(.quaternary.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("onboarding.done.try")
    }
}

private struct RecordAnywhereSteps: View {
    private struct Step: Identifiable {
        let symbol: String
        let text: LocalizedStringKey
        var id: String { symbol }
    }

    private var steps: [Step] {
        var steps = [
            Step(symbol: "switch.2", text: "onboarding.done.anywhere.control"),
            Step(symbol: "lock.iphone", text: "onboarding.done.anywhere.lock")
        ]
        if UIDevice.current.userInterfaceIdiom == .phone {
            steps.insert(Step(symbol: "button.programmable", text: "onboarding.done.anywhere.action"), at: 0)
        }
        return steps
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Text("onboarding.done.anywhere")
                .font(.subheadline.weight(.semibold))
            ForEach(steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.regular) {
                    Image(systemName: step.symbol)
                        .foregroundStyle(DS.Color.accentInk)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(step.text)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DoneHero: View {
    let isActive: Bool
    @State private var bounced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                ConfettiBurstView()
            }
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 88, weight: .regular))
                .foregroundStyle(DS.Color.onAccent, DS.Color.accentFill)
                .symbolEffect(.bounce, value: bounced)
                .shadow(color: DS.Color.brand.opacity(0.3), radius: 24, x: 0, y: 8)
        }
        .accessibilityHidden(true)
        .onChange(of: isActive) { _, active in
            if active && !reduceMotion { bounced.toggle() }
        }
    }
}
