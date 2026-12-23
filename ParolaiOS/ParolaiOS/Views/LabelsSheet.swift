import SwiftUI
import ParolaCore

/// The library's labels with a tick by the ones this transcript has, a colour for each, and a field for a new one.
struct LabelsSheet: View {
    let entry: LibraryEntry
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Only grows while the sheet is open: a label taken off its last transcript stays in reach.
    @State private var names: [String] = []
    @State private var carried: [String] = []
    @State private var newName = ""

    private var labels: LibraryLabels { model.labels }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    layout {
                        TextField("New Label", text: $newName)
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .disabled(cleanedName.isEmpty)
                    }
                }
                if !names.isEmpty {
                    Section {
                        ForEach(names, id: \.self) { row($0) }
                    }
                }
            }
            .buttonStyle(.borderless)
            .tint(DS.Color.accentInk)
            .navigationTitle("Labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", role: .confirm) {
                        add()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            carried = model.libraryEntries.first { $0.id == entry.id }?.labels ?? entry.labels
            names = LibraryLabel.known(in: [labels.known, carried])
        }
    }

    private func row(_ name: String) -> some View {
        let isOn = LibraryLabel.contains(name, in: carried)
        return HStack(spacing: DS.Spacing.regular) {
            colorMenu(name)
            Button { toggle(name) } label: {
                HStack {
                    Text(verbatim: name)
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: DS.Spacing.small)
                    if isOn {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private func colorMenu(_ name: String) -> some View {
        let tint = labels.tint(of: name)
        return Menu {
            Picker("Color", selection: Binding(get: { tint }, set: { labels.setTint($0, of: name) })) {
                ForEach(LibraryTint.allCases) { choice in
                    TintMenuLabel(title: Text(choice.name), tint: choice).tag(LibraryTint?.some(choice))
                }
                TintMenuLabel(title: Text("No Color"), tint: nil).tag(LibraryTint?.none)
            }
            .pickerStyle(.inline)
        } label: {
            LabelDot(tint: tint, scale: 1.6)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Color of \(name)"))
        .accessibilityValue(Text(tint?.name ?? "No Color"))
    }

    private var cleanedName: String {
        newName.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A name the list has already, in any spelling, is ticked rather than added.
    private func add() {
        let name = cleanedName
        guard !name.isEmpty else { return }
        newName = ""
        guard let listed = names.first(where: { LibraryLabel.contains($0, in: [name]) }) else {
            names.insert(name, at: 0)
            toggle(name)
            return
        }
        if !LibraryLabel.contains(listed, in: carried) { toggle(listed) }
    }

    private func toggle(_ name: String) {
        labels.colorIfNew(name)
        carried = LibraryLabel.toggling(name, in: carried)
        labels.setLabels(carried, for: entry.id)
    }
}
