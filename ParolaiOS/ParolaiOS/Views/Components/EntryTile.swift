import SwiftUI

extension EntrySourceKind {
    var symbol: String {
        switch self {
        case .meeting: "person.2"
        case .dictation: "keyboard"
        case .audio: "waveform"
        case .video: "film"
        case .web: "link"
        }
    }
}

struct EntryTile: View {
    let kind: EntrySourceKind
    var side: CGFloat = 36

    var body: some View {
        RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
            .fill(LinearGradient(
                colors: [DS.KindTile.top(of: kind), DS.KindTile.foot(of: kind)],
                startPoint: .top,
                endPoint: .bottom
            ))
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: kind.symbol)
                    .font(.system(size: side * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
