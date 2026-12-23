import AppKit
import SwiftUI

/// What a version brought, in a few lines, with a quiet way to the whole list.
struct WhatsNewSheet: View {
    let page: WhatsNewPage
    let onClose: () -> Void

    var body: some View {
        SheetFrame(title: "What's New in Parola", onClose: onClose) {
            VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                ForEach(page.lines) { line in
                    WhatsNewRow(line: line)
                }
            }
            .padding(DS.Spacing.regular)
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Button("All Changes") { NSWorkspace.shared.open(SupportLinks.changelog) }
                    .buttonStyle(.quiet)
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .help(SupportLinks.changelog.absoluteString)
                    .axLeaf("Button.AllChanges")
                Spacer(minLength: DS.Spacing.small)
                Button("Continue", action: onClose)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("Button.Continue")
            }
        }
        .sheetDescription(Text("Version \(page.version)"))
        .sheetSize(width: 440, minHeight: 200, maxHeight: 560)
        .axBranch("WhatsNew")
    }
}

private struct WhatsNewRow: View {
    let line: WhatsNewLine

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.regular) {
            Image(systemName: line.symbol)
                .font(.system(size: 17))
                .foregroundStyle(DS.Color.accentInk)
                .frame(width: 24, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(line.title)
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                Text(line.text)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
