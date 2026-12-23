import SwiftUI
import ParolaCore

struct DownloadedEmpty: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray")
                .foregroundStyle(DS.Color.secondaryText)
            Text("No models on disk yet. Switch the filter to All to download one.")
                .foregroundStyle(DS.Color.secondaryText)
            Spacer()
        }
    }
}
