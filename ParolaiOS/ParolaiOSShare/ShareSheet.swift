import SwiftUI

struct ShareSheet: View {
    let model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                content
                Spacer(minLength: 0)
                actions
            }
            .padding(20)
            .navigationTitle("Parola")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.state == .ready || model.state == .failed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: model.cancel)
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.state == .saving)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .ready, .saving:
            List(model.candidates) { candidate in
                HStack {
                    Text(candidate.name).lineLimit(2)
                    Spacer(minLength: 12)
                    if let seconds = candidate.seconds {
                        Text(Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .listStyle(.plain)
        case .saved(let count):
            message(count == 1 ? "Parola will transcribe it when you open it." : "Parola will transcribe them next time you open it.", symbol: "checkmark.circle.fill")
        case .unsupported:
            message("Parola can only transcribe audio and video files.", symbol: "exclamationmark.circle")
        case .unavailable:
            message("Sharing to Parola isn't available right now.", symbol: "exclamationmark.circle")
        case .failed:
            message("Couldn't save the file. Try again.", symbol: "exclamationmark.circle")
        }
    }

    @ViewBuilder private var actions: some View {
        switch model.state {
        case .ready:
            Button { Task { await model.save() } } label: {
                Text("Transcribe in Parola").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        case .saving:
            ProgressView("Saving…")
        case .saved, .unsupported, .unavailable:
            Button { model.finish() } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        case .failed:
            Button { model.retry() } label: {
                Text("Try again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func message(_ text: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.tint)
            Text(text).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }
}
