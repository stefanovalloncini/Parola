import SwiftUI
import UIKit
import ParolaCore

struct CrashReportSheet: View {
    let report: CrashReport
    let file: URL?
    let dismiss: () -> Void
    @State private var isSharing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.large) {
                    Text("Parola quit unexpectedly last time. Send the report so it can be fixed?")
                        .font(.title3.weight(.semibold))
                    Text("Nothing is sent until you choose where it goes.")
                        .foregroundStyle(.secondary)
                    DisclosureGroup("Show report") {
                        Text(report.payload.prefix(20_000))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: DS.Spacing.regular) {
                    if file != nil {
                        Button { isSharing = true } label: {
                            Text("Send").font(.headline).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button { dismiss() } label: {
                        Text("Don’t Send").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .background(.bar)
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $isSharing) {
                if let file { CrashReportShare(url: file, finished: dismiss) }
            }
        }
    }
}

private struct CrashReportShare: UIViewControllerRepresentable {
    let url: URL
    let finished: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed { finished() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
