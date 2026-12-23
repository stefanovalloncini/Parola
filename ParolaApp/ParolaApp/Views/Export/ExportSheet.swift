import SwiftUI
import ParolaCore

struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @State private var namingPreset = false
    @State private var presetName = ""
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?
    @State private var takeNotes: [TakeNote]?
    @State private var personalData = PersonalDataReview()
    @State private var reviewsPersonalData = false

    var body: some View {
        SheetFrame(
            title: "Export",
            onClose: { model.closeExportSheet() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetSize(width: 820, minHeight: 480, maxHeight: 620)
        .footerHasCancel()
        .task { takeNotes = await model.storedTakeNotes(of: model.selectedEntryID) }
        .task(id: personalDataKey) {
            let whole = spec.options.favoritesOnly ? model.transcript : nil
            let hider = hider
            await personalData.search(for: personalDataKey, with: hider.finder) {
                if let whole { await hider.found(in: whole) } else { nil }
            }
        }
        .onDisappear { copiedReset?.cancel() }
        .sheet(isPresented: $reviewsPersonalData) { PersonalDataReviewSheet(review: personalData) }
        .alert("Save as Preset", isPresented: $namingPreset) {
            TextField("Preset name", text: $presetName)
                .axLeaf("Export.TextField.PresetName")
            Button(nameProblem == .duplicate ? LocalizedStringKey("Name in use") : LocalizedStringKey("Save")) {
                model.saveExportSheetSpecAsPreset(name: presetName)
                presetName = ""
            }
            .disabled(nameProblem != nil)
            .axLeaf("Export.Button.SavePresetConfirm")
            Button("Cancel", role: .cancel) { presetName = "" }
        } message: {
            Text("The preset keeps this style, format and options.")
        }
    }

    private var nameProblem: ExportPresetNameProblem? {
        model.exportPresetNameProblem(presetName)
    }

    private var spec: ExportSpec { model.exportSheetSpec }

    private var previewSpec: ExportSpec {
        var titled = spec
        titled.options.documentTitle = model.currentTranscriptTitle
        titled.options.takeNotes = takeNotes ?? model.selectedEntryTakeNotes
        return titled
    }

    private var hider: PersonalDataHider { PersonalDataHider(model) }

    /// What the search reads; nil while nothing is to be hidden.
    private var personalDataKey: PersonalDataReview.Key? {
        guard hider.isOn, let transcript = model.exportSource(for: spec), let takeNotes else { return nil }
        var titled = ExportSpec.standard(for: spec.format)
        titled.options.content = spec.options.content
        titled.options.favoritesOnly = spec.options.favoritesOnly
        titled.options.documentTitle = model.currentTranscriptTitle
        titled.options.takeNotes = takeNotes
        return PersonalDataReview.Key(
            spec: titled, transcript: transcript, words: model.settings.personalDataWords, leftKinds: model.settings.personalDataLeftKindsRaw
        )
    }

    private var contentBody: some View {
        HStack(alignment: .top, spacing: 0) {
            SettingsForm {
                fileSection
                textSection
                timesSection
            }
            .frame(width: 380)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    SectionCaption("Preview")
                    preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding([.horizontal, .top], SheetFrame<EmptyView, EmptyView>.margin)
                personalDataSection
            }
        }
        .scrollContentBackground(.hidden)
        .padding(.horizontal, DS.Spacing.regular - SheetFrame<EmptyView, EmptyView>.margin)
    }

    @ViewBuilder
    private var preview: some View {
        if hider.isOn, model.hasTranscript {
            if let copy = personalData.copy {
                ExportPreview(spec: copy.titling(spec), transcript: copy.transcript, revision: copy.revision)
            } else {
                InlineEmptyText("Looking for personal data…")
            }
        } else if let transcript = model.exportSource(for: spec) {
            ExportPreview(spec: previewSpec, transcript: transcript)
        } else {
            InlineEmptyText("No transcript loaded")
        }
    }

    private var fileSection: some View {
        SettingsSection {
            SettingRow("Style") {
                Picker("", selection: Binding(get: { spec.style }, set: { model.setExportSpec(spec.changing(style: $0)) })) {
                    ForEach(ExportStyle.allCases) { style in
                        Text(LocalizedStringKey(style.displayName)).tag(style)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .axLeaf("Export.Picker.Style")
            }
            pickerRow("Format", leaf: "Format") {
                Picker("", selection: Binding(get: { spec.format }, set: { model.setExportSpec(spec.changing(format: $0)) })) {
                    ForEach(spec.style.formats, id: \.self) { format in
                        Text(LocalizedStringKey(format.displayName)).tag(format)
                    }
                }
            }
            optionRows([.htmlTheme])
        }
    }

    private var textSection: some View {
        SettingsSection("Text") {
            if model.hasTranslation { contentRow }
            if model.selectedEntryHasFavorites || spec.options.favoritesOnly { favoritesRow }
            optionRows([.speakers, .captionLength, .grouping])
        }
    }

    /// The preview shows what an option does; the rows that only move times are there once times are written.
    @ViewBuilder
    private var timesSection: some View {
        let fields: [ExportOptionField] = timesAreOff
            ? [.timestamps] : [.timestamps, .endTimestamps, .milliseconds, .frameRate, .mediaTimecode, .startOffset]
        if fields.contains(where: spec.format.optionFields.contains) {
            SettingsSection("Times") { optionRows(fields) }
        }
    }

    private func optionRows(_ fields: [ExportOptionField]) -> some View {
        ForEach(fields.filter(spec.format.optionFields.contains)) { optionRow($0) }
    }

    /// The app's one switch, under the preview that shows what it does.
    private var personalDataSection: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection {
                SettingRow(
                    "Hide personal data",
                    description: "Also in Copy, Share, Print and Send To. Names, addresses and numbers can be missed. Look it over before you send it."
                ) {
                    Toggle("", isOn: hider.isManaged ? .constant(true) : $settings.hidesPersonalData)
                        .labelsHidden()
                        .disabled(hider.isManaged)
                        .axLeaf("Export.Toggle.HidePersonalData")
                }
                if hider.isOn {
                    LabeledContent {
                        Button("Review…") { reviewsPersonalData = true }
                            .disabled(personalData.count == nil)
                            .help("See what was found, and leave some of it as it is")
                            .axLeaf("Export.Button.ReviewPersonalData")
                    } label: {
                        Text(verbatim: personalData.count.map { PersonalDataText.found($0) } ?? String(localized: "Looking for personal data…"))
                            .axLeaf("Export.Text.PersonalDataFound")
                        if let count = personalData.count, !count.looksUpNames {
                            Text(verbatim: PersonalDataText.caution(count))
                                .axLeaf("Export.Text.PersonalDataCaution")
                        }
                    }
                }
            }
        }
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var favoritesRow: some View {
        toggleRow("Favorites only", detail: "Write only the segments you marked as favorites.", leaf: "FavoritesOnly") {
            spec.options.favoritesOnly
        } set: { options, isOn in
            options.favoritesOnly = isOn
        }
    }

    /// Only worth a row when the transcript has a translation to choose from.
    private var contentRow: some View {
        pickerRow("Language", detail: "Write the original, the translation, or both.", leaf: "Content") {
            Picker("", selection: contentBinding) {
                ForEach(spec.format.contentChoices) { content in
                    Text(LocalizedStringKey(content.displayName)).tag(content)
                }
            }
        }
    }

    @ViewBuilder
    private func optionRow(_ field: ExportOptionField) -> some View {
        switch field {
        case .timestamps:
            toggleRow("Timestamps", detail: "Prefix each line with its start time.", leaf: "Timestamps") {
                spec.options.timestamps
            } set: { options, isOn in
                options.timestamps = isOn
            }
        case .endTimestamps:
            toggleRow("End times", detail: "Show the end of each segment too.", leaf: "EndTimestamps") {
                spec.options.endTimestamps
            } set: { options, isOn in
                options.endTimestamps = isOn
            }
        case .milliseconds:
            toggleRow("Milliseconds", detail: "Write times down to the millisecond.", leaf: "Milliseconds") {
                spec.options.milliseconds
            } set: { options, isOn in
                options.milliseconds = isOn
            }
        case .speakers:
            toggleRow("Speakers", detail: "Label each line with who is speaking.", leaf: "Speakers") {
                spec.options.speakers
            } set: { options, isOn in
                options.speakers = isOn
            }
        case .captionLength:
            pickerRow("Caption length", detail: "Wraps long segments into shorter cues.", leaf: "CaptionLength") {
                Picker("", selection: captionLengthBinding) {
                    ForEach(CaptionLength.allCases) { length in
                        Text(LocalizedStringKey(length.displayName)).tag(length)
                    }
                }
            }
        case .htmlTheme:
            pickerRow("Theme", detail: "Color scheme of the exported page.", leaf: "HtmlTheme") {
                Picker("", selection: htmlThemeBinding) {
                    ForEach(HtmlExportTheme.allCases) { theme in
                        Text(LocalizedStringKey(theme.displayName)).tag(theme)
                    }
                }
            }
        case .grouping:
            pickerRow("Grouping", detail: "Regroup segments by speaker, sentence or word.", leaf: "Grouping") {
                Picker("", selection: groupingBinding) {
                    ForEach(ExportGrouping.allCases) { grouping in
                        Text(LocalizedStringKey(grouping.displayName)).tag(grouping)
                    }
                }
            }
        case .frameRate:
            pickerRow("Frame rate", detail: "Match the frame rate of the video the captions go with.", leaf: "FrameRate") {
                Picker("", selection: optionBinding(\.frameRate)) {
                    ForEach(ExportOptions.frameRates, id: \.self) { rate in
                        Text(verbatim: Self.frameRateLabel(rate)).tag(rate)
                    }
                }
            }
        case .mediaTimecode:
            toggleRow(
                "Start at the video's timecode", detail: "Count times from the timecode stored in the video, when it has one.",
                leaf: "MediaTimecode"
            ) {
                spec.options.startsAtMediaTimecode
            } set: { options, isOn in
                options.startsAtMediaTimecode = isOn
            }
        case .startOffset:
            SettingRow("Offset") {
                ExportOffsetField(seconds: spec.options.startOffset) { seconds in
                    var options = spec.options
                    options.startOffset = seconds
                    model.setExportSpec(ExportSpec(style: spec.style, format: spec.format, options: options))
                }
            }
            .help("Add this to every time, as hours:minutes:seconds.")
        }
    }

    /// A text format writes no times with its timestamps off, so the options that move them have nothing to move.
    private var timesAreOff: Bool {
        spec.format.optionFields.contains(.timestamps) && !spec.options.timestamps
    }

    static func frameRateLabel(_ rate: Double) -> String {
        if abs(rate.rounded() - rate) < 0.01 { return "\(Int(rate.rounded())) fps" }
        return String(format: "%.3f fps", rate)
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Button("Save as Preset…") {
                presetName = model.defaultExportPresetName()
                namingPreset = true
            }
            .sheetSecondaryAction()
            .axLeaf("Export.Button.SavePreset")

            Button(action: copyToClipboard) {
                ZStack {
                    Text("Copy to Clipboard").hidden()
                    Text(copied ? "Copied" : "Copy to Clipboard")
                }
            }
            .sheetSecondaryAction()
            .disabled(!model.hasTranscript)
            .axLeaf("Export.Button.Copy")

            Spacer()

            Button("Close") { model.closeExportSheet() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Export.Button.Close")

            Button("Export…") { model.exportFromSheet(leaving: personalData.left) }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(!model.hasTranscript)
                .axLeaf("Export.Button.Export")
        }
    }

    private func copyToClipboard() {
        Task {
            if await model.copyExportToPasteboard(pasteboard: .general, leaving: personalData.left)?.value == true { showCopied() }
        }
    }

    private func showCopied() {
        copied = true
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func toggleRow(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey,
        leaf: String,
        get: @escaping @MainActor @Sendable () -> Bool,
        set: @escaping @MainActor @Sendable (inout ExportOptions, Bool) -> Void
    ) -> some View {
        SettingRow(title) {
            Toggle("", isOn: Binding(get: get, set: { isOn in
                var options = spec.options
                set(&options, isOn)
                model.setExportSpec(ExportSpec(style: spec.style, format: spec.format, options: options))
            }))
            .labelsHidden()
            .axLeaf("Export.Toggle.\(leaf)")
        }
        .help(detail)
    }

    private func pickerRow(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey? = nil,
        leaf: String,
        @ViewBuilder control: () -> some View
    ) -> some View {
        SettingRow(title) {
            control()
                .labelsHidden()
                .pickerStyle(.menu)
                .axLeaf("Export.Picker.\(leaf)")
        }
        .help(detail.map { Text($0) } ?? Text(verbatim: ""))
    }

    private var captionLengthBinding: Binding<CaptionLength> {
        optionBinding(\.captionLength)
    }

    private var htmlThemeBinding: Binding<HtmlExportTheme> {
        optionBinding(\.htmlTheme)
    }

    private var contentBinding: Binding<ExportContent> {
        optionBinding(\.content)
    }

    private var groupingBinding: Binding<ExportGrouping> {
        optionBinding(\.grouping)
    }

    private func optionBinding<Value>(_ keyPath: WritableKeyPath<ExportOptions, Value>) -> Binding<Value> {
        Binding(
            get: { spec.options[keyPath: keyPath] },
            set: { newValue in
                var options = spec.options
                options[keyPath: keyPath] = newValue
                model.setExportSpec(ExportSpec(style: spec.style, format: spec.format, options: options))
            }
        )
    }
}

/// A time typed as hours:minutes:seconds, or as seconds; it applies as soon as it reads as one.
struct ExportOffsetField: View {
    let seconds: Double
    let apply: (Double) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Offset", text: $draft, prompt: Text(verbatim: "00:00:00"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .font(DS.Font.bodyDigits)
            .frame(width: 120)
            .focused($focused)
            .onAppear { draft = Self.text(seconds) }
            .onChange(of: seconds) { _, new in if !focused { draft = Self.text(new) } }
            .onChange(of: draft) { _, new in
                if let parsed = Self.seconds(new), parsed != seconds { apply(parsed) }
            }
            .onChange(of: focused) { _, isFocused in if !isFocused { draft = Self.text(seconds) } }
            .axLeaf("Export.TextField.Offset")
    }

    static func seconds(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 0 }
        if let plain = Double(trimmed), plain.isFinite, plain >= 0, trimmed.allSatisfy({ $0.isNumber || $0 == "." }) { return plain }
        return Format.parseClockTimestamp(trimmed)
    }

    static func text(_ seconds: Double) -> String {
        seconds.rounded() == seconds
            ? Format.timestampHHMMSS(seconds)
            : Format.subtitleTimestamp(seconds, msSeparator: ".")
    }
}
