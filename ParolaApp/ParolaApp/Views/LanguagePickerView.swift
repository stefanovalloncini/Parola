import SwiftUI
import ParolaCore

struct LanguagePickerView: View {
    @Environment(AppModel.self) private var model
    var leaf: String? = nil
    @State private var searchText = ""

    var body: some View {
        PillPickerButton(icon: "globe", caption: String(localized: "Language"), value: currentLabel, popoverWidth: 300, leaf: leaf) {
            LanguagePickerPopover(searchText: $searchText)
        }
    }

    private var currentLabel: String {
        guard let code = model.settings.selectedLanguage else {
            // Auto on an English-only model runs as English regardless (TranscriptionSession pins
            // it); showing that here beats a label that's true about the setting but not the run.
            return model.selectedModelCapabilities.supportedLanguages.isEnglishOnly
                ? SupportedLanguages.displayName(for: "en") : LanguagePickerPopover.autoLabel
        }
        return SupportedLanguages.displayName(for: code)
    }
}

/// The default language as a native pop-up: Auto-detect, then the languages the language popover leads with, then the rest.
struct DefaultLanguagePicker: View {
    @Environment(AppModel.self) private var model
    let leaf: String

    var body: some View {
        let scope = LanguageChoices.scope(model: model)
        let sections = LanguageChoices.sections(
            scope: scope,
            leading: LanguageChoices.leading(model: model),
            query: "",
            name: SupportedLanguages.displayName(for:)
        )
        Picker("Default language", selection: selection) {
            Text(LanguagePickerPopover.autoLabel).tag(String?.none)
            Divider()
            ForEach(sections.top, id: \.self) { code in
                Text(verbatim: title(code, scope: scope)).tag(Optional(code))
            }
            if !sections.top.isEmpty, !sections.rest.isEmpty {
                Divider()
            }
            ForEach(sections.rest, id: \.self) { code in
                Text(verbatim: title(code, scope: scope)).tag(Optional(code))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .task(id: model.settings.selectedModel) {
            guard LanguageChoices.engine(of: model.settings.selectedModel) == .appleSpeech else { return }
            await model.loadAppleSpeechLanguages()
        }
        .axLeaf(leaf)
    }

    /// Auto on an English-only model runs as English, so that is what the pop-up shows.
    private var selection: Binding<String?> {
        Binding(
            get: {
                guard model.settings.selectedLanguage == nil,
                      model.selectedModelCapabilities.supportedLanguages.isEnglishOnly else { return model.settings.selectedLanguage }
                return "en"
            },
            set: { model.settings.selectedLanguage = $0 }
        )
    }

    private func title(_ code: String, scope: ParolaCore.SupportedLanguages) -> String {
        let name = SupportedLanguages.displayName(for: code)
        guard let note = LanguagePickerPopover.supportNote(for: code, scope: scope, modelName: modelName) else { return name }
        return "\(name) — \(note)"
    }

    private var modelName: String {
        guard let variant = ModelCatalog.variant(id: model.settings.selectedModel) else { return model.settings.selectedModel }
        return ModelPickerView.shortLabel(for: variant.displayName)
    }
}

/// The model's own languages, led by the Mac's and the library's recent ones, with a search field as the model popover has.
struct LanguagePickerPopover: View {
    @Environment(AppModel.self) private var model
    @Binding var searchText: String

    static var autoLabel: String { String(localized: "Auto-detect") }

    var body: some View {
        LanguageSearchList(
            current: model.settings.selectedLanguage,
            scope: LanguageChoices.scope(model: model),
            leading: LanguageChoices.leading(model: model),
            noLanguage: .init(
                title: Self.autoLabel,
                subtitle: String(localized: "Identified from the audio"),
                symbol: "waveform.badge.magnifyingglass"
            ),
            modelName: Self.modelName(for: model.settings.selectedModel),
            allowsUnsupported: true,
            pick: { model.settings.selectedLanguage = $0 },
            searchText: $searchText
        )
        .task(id: model.settings.selectedModel) {
            guard LanguageChoices.engine(of: model.settings.selectedModel) == .appleSpeech else { return }
            await model.loadAppleSpeechLanguages()
        }
    }

    /// A pick the model can't honour still goes through (the intake popover warns), but the row says so first.
    static func supportNote(for code: String, scope: ParolaCore.SupportedLanguages, modelName: String) -> String? {
        scope.allows(code) ? nil : String(localized: "Not supported by \(modelName)")
    }

    static func modelName(for modelID: String) -> String {
        guard let variant = ModelCatalog.variant(id: modelID) else { return modelID }
        return ModelPickerView.shortLabel(for: variant.displayName)
    }
}

/// What a language picker lists for the model in use, and in what order.
enum LanguageChoices {
    static func engine(of modelID: String) -> EngineID {
        ModelCatalog.variant(id: modelID)?.engineID ?? .whisperKit
    }

    /// Only Whisper takes Whisper's whole list; Apple Speech takes the locales it reports, and the short list until then.
    static func scope(
        _ scope: ParolaCore.SupportedLanguages, engine: EngineID, appleSpeech: Set<String>?
    ) -> ParolaCore.SupportedLanguages {
        guard case .all = scope, engine != .whisperKit else { return scope }
        if engine == .appleSpeech, let appleSpeech, !appleSpeech.isEmpty { return .only(appleSpeech) }
        return .only(Set(SupportedLanguages.codes))
    }

    @MainActor
    static func scope(model: AppModel) -> ParolaCore.SupportedLanguages {
        scope(
            model.selectedModelCapabilities.supportedLanguages,
            engine: engine(of: model.settings.selectedModel),
            appleSpeech: model.appleSpeechLanguageCodes
        )
    }

    /// The languages the live text model takes, for the captions panel.
    @MainActor
    static func liveScope(model: AppModel) -> ParolaCore.SupportedLanguages {
        let id = model.liveTextModel
        return scope(
            ModelCatalog.staticCapabilities(forID: id)?.supportedLanguages ?? .all,
            engine: engine(of: id),
            appleSpeech: model.appleSpeechLanguageCodes
        )
    }

    /// The languages a dictation take can run in: the selected model's, Whisper's when the selected Parakeet can hand a take to an installed Whisper, or for a model that reads files only, each language the model dictation runs on in it can take.
    @MainActor
    static func dictationScope(model: AppModel) -> ParolaCore.SupportedLanguages {
        let selected = model.settings.selectedModel
        if ModelCatalog.readsFilesOnly(id: selected) {
            let residency = model.modelResidency
            var checked: [String: Bool] = [:]
            func installed(_ id: String) -> Bool {
                if let known = checked[id] { return known }
                let found = residency.isInstalled(id)
                checked[id] = found
                return found
            }
            let apple = model.appleSpeechLanguageCodes
            let candidates = WhisperLanguages.codes.union(ParakeetLanguages.v3).union(apple ?? Set(SupportedLanguages.codes))
            return .only(candidates.filter { code in
                let standIn = ModelCatalog.dictationModel(picked: selected, language: code, isInstalled: installed).model
                let own = ModelCatalog.staticCapabilities(forID: standIn)?.supportedLanguages ?? .all
                return scope(own, engine: engine(of: standIn), appleSpeech: apple).allows(code)
            })
        }
        let own = scope(model: model)
        guard engine(of: model.settings.selectedModel) == .parakeet else { return own }
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        let whisper = ManagedConfiguration.shared.filterAllowed(ModelCatalog.all)
            .contains { $0.engineID == .whisperKit && installed.contains($0.id) }
        return whisper ? .all : own
    }

    /// A Whisper model, which takes any language, is offered every one Whisper was trained on.
    static func supported(by scope: ParolaCore.SupportedLanguages) -> Set<String> {
        switch scope {
        case .all: WhisperLanguages.codes
        case .only(let codes): codes
        }
    }

    /// `leading` comes first whether or not the model takes it, so a pick it can't honour still shows with its note.
    static func sections(
        scope: ParolaCore.SupportedLanguages, leading: [String], query: String, name: (String) -> String
    ) -> (top: [String], rest: [String]) {
        var seen = Set<String>()
        let top = leading.filter { seen.insert($0).inserted }
        let rest = supported(by: scope).subtracting(seen).sorted {
            name($0).localizedStandardCompare(name($1)) == .orderedAscending
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return (top, rest) }
        let matches = { (code: String) in
            code.caseInsensitiveCompare(query) == .orderedSame || name(code).localizedStandardContains(query)
        }
        return (top.filter(matches), rest.filter(matches))
    }

    /// The pick in use, the Mac's own languages, then the last few the library was transcribed in.
    @MainActor
    static func leading(model: AppModel) -> [String] {
        leading(first: model.settings.selectedLanguage, recent: model.recentLanguages)
    }

    static func leading(first: String?, recent: [String]) -> [String] {
        let system = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return [first].compactMap { $0 } + system + recent
    }

    static func unique(_ codes: [String]) -> [String] {
        var seen = Set<String>()
        return codes.filter { seen.insert($0).inserted }
    }

    /// The last few languages the entries were transcribed in, newest first, from one pass over them.
    static func recent(in entries: [LibraryEntry]) -> [String] {
        var latest: [String: Date] = [:]
        var codes: [String: String?] = [:]
        for entry in entries {
            let code: String?
            if let known = codes[entry.language] {
                code = known
            } else {
                code = LanguageDisplay.code(for: entry.language)?.lowercased()
                codes[entry.language] = code
            }
            guard let code, latest[code].map({ $0 < entry.createdAt }) ?? true else { continue }
            latest[code] = entry.createdAt
        }
        return latest.sorted { $0.value > $1.value }.prefix(recentLimit).map(\.key)
    }

    static let recentLimit = 3
}
