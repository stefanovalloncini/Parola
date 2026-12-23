import SwiftUI

/// The captions panel's controls, which show while the pointer is over it: where to listen, the spoken language, what to translate into, the caption's look, and Stop.
struct LiveCaptionsControls: View {
    @Bindable var controller: LiveCaptionsController
    let model: AppModel

    var body: some View {
        HStack(spacing: DS.Spacing.snug) {
            listenTo
            spokenLanguage
            translate
            Spacer(minLength: 0)
            menu("Appearance", symbol: "textformat.size", id: "Menu.Size") { CaptionAppearanceItems() }
            menu("More", symbol: "ellipsis", id: "Menu.More") { moreItems }
            Button(action: stop) { glyph("xmark") }
                .buttonStyle(WashOverButtonStyle(tinted: true))
                .help("Stop Live Captions")
                .accessibilityLabel("Stop Live Captions")
                .axLeaf("Button.Stop")
        }
        .padding(10)
    }

    private var listenTo: some View {
        Menu {
            Picker("Listen To", selection: sourceBinding) {
                Text("Microphone").tag("microphone")
                Text("System Audio").tag("systemAudio")
                let choices = model.captionApps.choices(saved: model.settings.liveCaptionsSourceRaw)
                if !choices.isEmpty { Divider() }
                ForEach(choices) { Text(verbatim: $0.title).tag($0.setting) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            chip(symbol: sourceSymbol, title: sourceName)
        }
        .menuStyle(.button)
        .buttonStyle(WashOverButtonStyle(tinted: true))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Listen To")
        .accessibilityLabel("Listen To")
        .accessibilityValue(Text(verbatim: sourceName))
        .axLeaf("Menu.ListenTo")
    }

    private var spokenLanguage: some View {
        let scope = LanguageChoices.liveScope(model: model)
        let sections = LanguageChoices.sections(
            scope: scope, leading: LanguageChoices.leading(model: model), query: "", name: SupportedLanguages.displayName(for:)
        )
        return Menu {
            Picker("Spoken Language", selection: languageBinding) {
                Text(LanguagePickerPopover.autoLabel).tag(String?.none)
                Divider()
                ForEach(sections.top, id: \.self) { Text(verbatim: SupportedLanguages.displayName(for: $0)).tag(Optional($0)) }
                if !sections.top.isEmpty, !sections.rest.isEmpty { Divider() }
                ForEach(sections.rest, id: \.self) { Text(verbatim: SupportedLanguages.displayName(for: $0)).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            chip(symbol: "globe", title: languageName)
        }
        .menuStyle(.button)
        .buttonStyle(WashOverButtonStyle(tinted: true))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Spoken Language")
        .accessibilityLabel("Spoken Language")
        .accessibilityValue(Text(verbatim: languageName))
        .axLeaf("Menu.SpokenLanguage")
    }

    private var translate: some View {
        let translating = controller.translateTarget != .off
        return Menu {
            Picker("Translate To", selection: translateBinding) {
                CaptionTranslateChoices(model: model)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: DS.Symbol.translation)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(translating ? DS.Color.onAccent : .white)
                .frame(width: 28, height: 28)
                .background(Capsule().fill(translating ? DS.Color.accentFill : Color.white.opacity(0.16)))
        }
        .menuStyle(.button)
        .buttonStyle(WashOverButtonStyle(tinted: true))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Translate To")
        .accessibilityLabel("Translate To")
        .accessibilityValue(Text(verbatim: translateName))
        .axLeaf("Menu.TranslateTo")
    }

    @ViewBuilder
    private var moreItems: some View {
        Button(controller.isPresenterOpen ? "Exit Presenter Mode" : "Enter Presenter Mode") { controller.togglePresenter() }
        Button("Save Captions…") { Task { await controller.saveCaptionsHistory(using: model.filePicker) } }
            .disabled(!controller.hasHistory)
    }

    private func menu<Items: View>(_ title: LocalizedStringKey, symbol: String, id: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) { glyph(symbol) }
            .menuStyle(.button)
            .buttonStyle(WashOverButtonStyle(tinted: true))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(title)
            .accessibilityLabel(title)
            .axLeaf(id)
    }

    private func chip(symbol: String, title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 12))
                .accessibilityHidden(true)
            Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(.white.opacity(0.16)))
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Capsule().fill(.white.opacity(0.16)))
    }

    private func stop() {
        Task {
            if controller.state.isActive { await controller.stop() } else { controller.closeFailure() }
        }
    }

    private var sourceSymbol: String {
        switch controller.source {
        case .microphone: "mic.fill"
        case .systemAudio: "speaker.wave.2.fill"
        case .app: "macwindow"
        }
    }

    private var sourceName: String {
        switch controller.source {
        case .microphone: String(localized: "Microphone")
        case .systemAudio: String(localized: "System Audio")
        case .app(let bundleID): controller.appName(bundleID)
        }
    }

    private var languageName: String {
        model.settings.selectedLanguage.map { SupportedLanguages.displayName(for: $0) } ?? LanguagePickerPopover.autoLabel
    }

    private var translateName: String {
        switch controller.translateTarget {
        case .off: String(localized: "Off")
        case .whisperEnglish: SupportedLanguages.displayName(for: "en")
        case .language(let code): SupportedLanguages.displayName(for: code)
        }
    }

    private var languageBinding: Binding<String?> {
        Binding(get: { model.settings.selectedLanguage }, set: { code in Task { await model.chooseLiveCaptionsLanguage(code) } })
    }

    private var sourceBinding: Binding<String> {
        Binding(get: { model.settings.liveCaptionsSourceRaw }, set: { model.settings.liveCaptionsSourceRaw = $0 })
    }

    private var translateBinding: Binding<String> {
        Binding(
            get: { model.shownLiveCaptionsTranslateTarget },
            set: { raw in Task { await model.chooseLiveCaptionsTranslateTarget(raw) } }
        )
    }
}

/// Caption size, style and opacity: in the panel's controls and on its right-click menu.
struct CaptionAppearanceItems: View {
    @AppStorage(SettingKey.liveCaptionsOpacity.rawValue, store: DefaultsStore.current) private var opacity: Double = SettingKey.liveCaptionsOpacity.defaultDouble
    @AppStorage(SettingKey.liveCaptionsFontSize.rawValue, store: DefaultsStore.current) private var fontSize: Double = SettingKey.liveCaptionsFontSize.defaultDouble

    var body: some View {
        Section("Caption Size") {
            Button("Small") { fontSize = 18 }
                .axLeaf("ContextMenu.MenuItem.SizeSmall")
            Button("Medium") { fontSize = 22 }
                .axLeaf("ContextMenu.MenuItem.SizeMedium")
            Button("Large") { fontSize = 28 }
                .axLeaf("ContextMenu.MenuItem.SizeLarge")
            Button("Huge") { fontSize = 36 }
                .axLeaf("ContextMenu.MenuItem.SizeHuge")
        }
        Section("Style") {
            Button("Cinema") { apply(.cinema) }
                .axLeaf("ContextMenu.MenuItem.StyleCinema")
            Button("Compact") { apply(.compact) }
                .axLeaf("ContextMenu.MenuItem.StyleCompact")
            Button("Subtle") { apply(.subtle) }
                .axLeaf("ContextMenu.MenuItem.StyleSubtle")
        }
        Section("Opacity") {
            Button("100%") { opacity = 1.0 }
                .axLeaf("ContextMenu.MenuItem.Opacity100")
            Button("85%") { opacity = 0.85 }
                .axLeaf("ContextMenu.MenuItem.Opacity85")
            Button("70%") { opacity = 0.7 }
                .axLeaf("ContextMenu.MenuItem.Opacity70")
            Button("50%") { opacity = 0.5 }
                .axLeaf("ContextMenu.MenuItem.Opacity50")
        }
    }

    private func apply(_ preset: LiveCaptionStylePreset) {
        opacity = preset.opacity
        fontSize = preset.fontSize
    }
}
