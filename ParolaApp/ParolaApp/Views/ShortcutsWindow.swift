import SwiftUI
import ParolaCore

struct ShortcutCatalog {
    struct Entry: Hashable, Identifiable {
        let id = UUID()
        let label: String
        let keys: String
        /// Shown when any of these is on; none means always.
        var requires: [ParolaFeature]

        init(label: String, keys: String, requires: ParolaFeature...) {
            self.label = label
            self.keys = keys
            self.requires = requires
        }
    }

    struct Section: Hashable, Identifiable {
        let id = UUID()
        let title: String
        let entries: [Entry]
    }

    /// `systemWide` are the shortcuts that work in every app and are switched on; with none, their section is left out.
    static func sections(
        features: FeatureSet, exportPreset: ExportPreset? = ExportPreset.builtIns.first,
        systemWide: [Entry] = [], bundle: Bundle = .main
    ) -> [Section] {
        let menus = allSections(exportPreset: exportPreset, bundle: bundle).compactMap { section in
            let entries = section.entries.filter { entry in
                entry.requires.isEmpty || entry.requires.contains(where: features.isEnabled)
            }
            return entries.isEmpty ? nil : Section(title: section.title, entries: entries)
        }
        guard !systemWide.isEmpty else { return menus }
        return [Section(title: String(localized: "Anywhere on Your Mac", bundle: bundle), entries: systemWide)] + menus
    }

    /// A built-in preset's name is a catalog key; a name the user typed is shown as typed.
    private static func presetName(_ preset: ExportPreset, bundle: Bundle) -> String {
        preset.isBuiltIn ? bundle.localizedString(forKey: preset.name, value: nil, table: nil) : preset.name
    }

    private static func allSections(exportPreset: ExportPreset?, bundle: Bundle) -> [Section] {
        func text(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: bundle) }
        let space = text("Space")
        // ⌘E runs whichever preset tops Export As, so the line is named for that one.
        let exportOnE = exportPreset.map { Entry(label: text("Export as \(presetName($0, bundle: bundle))"), keys: "⌘ E") }
        return [
            Section(title: text("Capture"), entries: [
                Entry(label: text("New Recording"),              keys: "⌘ N", requires: .micRecording),
                Entry(label: text("New System Audio Recording"), keys: "⌘ ⌥ N", requires: .meetings),
                Entry(label: text("Toggle Live Captions"),       keys: "⌘ ⇧ L", requires: .liveCaptions),
                Entry(label: text("Enter Presenter Mode"),       keys: "⌘ ⇧ P", requires: .liveCaptions),
                Entry(label: text("Show Scratchpad"),            keys: "⌘ ⇧ K", requires: .dictation),
            ]),
            Section(title: text("Recording"), entries: [
                Entry(label: text("Pause or Resume Recording"),  keys: space, requires: .micRecording, .meetings),
                Entry(label: text("Add Marker"),                 keys: "⌘ B", requires: .micRecording, .meetings),
                Entry(label: text("Stop Recording"),             keys: "⌘ ↩", requires: .micRecording, .meetings),
                Entry(label: text("Cancel a Starting Recording"), keys: "Esc", requires: .micRecording, .meetings),
            ]),
            Section(title: text("Transcript"), entries: [
                Entry(label: text("Show Transcript"),            keys: "⌘ ⌥ 1"),
                Entry(label: text("Show Summary"),               keys: "⌘ ⌥ 2", requires: .ai),
                Entry(label: text("Show Chat"),                  keys: "⌘ ⌥ 3", requires: .ai),
                Entry(label: text("Show Notes"),                 keys: "⌘ ⌥ 4"),
                Entry(label: text("Paragraphs"),                 keys: "⌘ ⌃ 1"),
                Entry(label: text("Segments"),                   keys: "⌘ ⌃ 2"),
                Entry(label: text("Next Segment"),               keys: "⌘ ⌥ ↓"),
                Entry(label: text("Previous Segment"),           keys: "⌘ ⌥ ↑"),
                Entry(label: text("Jump to Next Speaker"),       keys: "⌘ ⇧ J"),
                Entry(label: text("Jump to Next Unnamed Speaker"), keys: "⌘ ⌥ J"),
                Entry(label: text("Jump to Time…"),              keys: "⌘ J"),
                Entry(label: text("Show Chapters"),              keys: "⌘ ⇧ O"),
                Entry(label: text("Favorite Segment"),           keys: "⌘ D"),
                Entry(label: text("Auto-Detect Language"),       keys: "⌘ ⇧ D"),
                Entry(label: text("Show or Hide Inspector"),     keys: "⌘ ⇧ I"),
                Entry(label: text("Bigger"),                     keys: "⌘ +"),
                Entry(label: text("Smaller"),                    keys: "⌘ −"),
                Entry(label: text("Actual Size"),                keys: "⌘ 0"),
                Entry(label: text("Focus Chat Composer"),        keys: "⌘ L", requires: .ai),
                Entry(label: text("Open in New Window"),         keys: "⌘ ⇧ N"),
            ]),
            Section(title: text("Find"), entries: [
                Entry(label: text("Find"),                       keys: "⌘ F"),
                Entry(label: text("Find Next"),                  keys: "⌘ G"),
                Entry(label: text("Find Previous"),              keys: "⌘ ⇧ G"),
                Entry(label: text("Replace"),                    keys: "⌘ ="),
                Entry(label: text("Replace All"),                keys: "⌘ ⌥ E"),
            ]),
            Section(title: text("Copy and Export"), entries: [
                Entry(label: text("Copy Transcript"),            keys: "⌘ ⇧ C"),
                Entry(label: text("Copy with Timestamps"),       keys: "⌘ ⌥ C"),
                Entry(label: text("Copy Time"),                  keys: "⌘ ⌃ C"),
                Entry(label: text("Export…"),                    keys: "⌘ ⇧ E"),
            ] + [exportOnE].compactMap { $0 } + [
                Entry(label: text("Send via Mail…"),             keys: "⌘ ⇧ M"),
                Entry(label: text("Print Transcript"),           keys: "⌘ P"),
                Entry(label: text("Save As Parola Document…"),   keys: "⌘ S"),
            ]),
            Section(title: text("Playback"), entries: [
                Entry(label: text("Play / Pause"),               keys: space),
                Entry(label: text("Skip Back 5 Seconds"),        keys: "⌘ ←"),
                Entry(label: text("Skip Forward 5 Seconds"),     keys: "⌘ →"),
                Entry(label: text("Faster"),                     keys: ">"),
                Entry(label: text("Slower"),                     keys: "<"),
                Entry(label: text("Add Flag"),                   keys: "M"),
                Entry(label: text("Previous Flag"),              keys: "⌘ ⌥ ←"),
                Entry(label: text("Next Flag"),                  keys: "⌘ ⌥ →"),
                Entry(label: text("Show Mini Player"),           keys: "⌘ ⌥ M"),
                Entry(label: text("Show or Hide Video"),         keys: "⌘ ⇧ V"),
                Entry(label: text("Full Screen Video"),          keys: "⌘ ⌃ F"),
                Entry(label: text("Read Aloud"),                 keys: "⌘ ⌥ R"),
            ]),
            Section(title: text("Full Screen Video"), entries: [
                Entry(label: text("Play / Pause"),               keys: space),
                Entry(label: text("Skip Back 5 Seconds"),        keys: "←"),
                Entry(label: text("Skip Forward 5 Seconds"),     keys: "→"),
                Entry(label: text("Show or Hide Captions"),      keys: "C"),
                Entry(label: text("Add Flag"),                   keys: "M"),
                Entry(label: text("Copy Time"),                  keys: "⌘ ⌃ C"),
                Entry(label: text("Exit Full Screen"),           keys: "Esc"),
            ]),
            Section(title: text("Navigation"), entries: [
                Entry(label: text("Back to the List"),           keys: "⌘ ["),
                Entry(label: text("Open Settings"),              keys: "⌘ ,"),
                Entry(label: text("Open Files…"),                keys: "⌘ O"),
                Entry(label: text("Search Library"),             keys: "⌘ ⌥ F"),
                Entry(label: text("Search Everything"),          keys: "⌘ K"),
                Entry(label: text("Ask Library"),                keys: "⌘ ⇧ A", requires: .ai),
            ]),
            Section(title: text("Go"), entries: [
                Entry(label: text("Library"),                    keys: "⌘ 1"),
                Entry(label: text("Transcriptions"),             keys: "⌘ 2"),
                Entry(label: text("Meetings"),                   keys: "⌘ 3", requires: .meetings),
                Entry(label: text("Dictations"),                 keys: "⌘ 4", requires: .dictation),
                Entry(label: text("Queue"),                      keys: "⌘ 5"),
                Entry(label: text("Recently Deleted"),           keys: "⌘ 6"),
                Entry(label: text("Statistics"),                 keys: "⌘ 7"),
                Entry(label: text("Show or Hide Sidebar"),       keys: "⌘ ⌃ S"),
            ]),
            Section(title: text("Library"), entries: [
                Entry(label: text("Move to Recently Deleted"),   keys: "⌘ ⌫"),
            ]),
            Section(title: text("Help"), entries: [
                Entry(label: text("Keyboard Shortcuts"),         keys: "⌘ /"),
            ]),
        ]
    }
}

enum ShortcutsWindowScene {
    static let id = "keyboard-shortcuts"
}

struct ShortcutsWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Spacing.medium) {
                ForEach(ShortcutCatalog.sections(
                    features: model.features, exportPreset: model.exportPresets.first, systemWide: model.systemWideShortcutEntries()
                )) { section in
                    sectionView(section)
                }
            }
            .padding(DS.Spacing.medium)
        }
        .frame(width: 420, height: 520)
    }

    private func sectionView(_ section: ShortcutCatalog.Section) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            SectionCaption(Text(verbatim: section.title))
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                ForEach(section.entries) { entry in
                    HStack {
                        Text(entry.label)
                            .font(DS.Font.body)
                        Spacer()
                        Text(entry.keys)
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .padding(.horizontal, DS.Spacing.small)
                            .padding(.vertical, DS.Spacing.hair)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                    .fill(DS.Palette.subtleFill)
                            )
                    }
                }
            }
        }
    }
}
