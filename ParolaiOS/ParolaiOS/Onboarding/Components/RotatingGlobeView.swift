import SwiftUI

struct RotatingGlobeView: View {
    var isActive: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let greetings: [Greeting] = [
        Greeting(text: "ciao", offsetX: -112, offsetY: -58, phase: 0),
        Greeting(text: "hello", offsetX: 108, offsetY: -66, phase: 1.3),
        Greeting(text: "hola", offsetX: -124, offsetY: 30, phase: 2.6),
        Greeting(text: "salut", offsetX: 116, offsetY: 26, phase: 3.9),
        Greeting(text: "hallo", offsetX: -6, offsetY: 92, phase: 5.2)
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isActive || reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            content(time: t)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func content(time: TimeInterval) -> some View {
        ZStack {
            ForEach(greetings) { greeting in
                greetingBubble(greeting, time: time)
            }

            Image(systemName: "globe")
                .font(.system(size: 76, weight: .light))
                .foregroundStyle(DS.Color.brand)
                .shadow(color: DS.Color.brand.opacity(0.2), radius: 14, x: 0, y: 5)
        }
    }

    private func greetingBubble(_ greeting: Greeting, time: TimeInterval) -> some View {
        let floatY = CGFloat(sin(time * 0.9 + greeting.phase) * 5)
        return Text(verbatim: greeting.text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                Capsule().stroke(DS.Color.brand.opacity(0.22), lineWidth: 0.5)
            )
            .offset(x: greeting.offsetX, y: greeting.offsetY + floatY)
    }
}

private struct Greeting: Identifiable {
    let id = UUID()
    let text: String
    let offsetX: CGFloat
    let offsetY: CGFloat
    let phase: Double
}
