import SwiftUI
import ParolaCore

/// The take's title, centred in the toolbar over the Stage's clock; the category goes with it only when the Stage's facts line has no room.
struct TakeTitleBar: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model

    nonisolated static let fieldWidth: CGFloat = 320

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            if Self.isEditable(take) {
                TakeTitleField(take: take)
                    .frame(maxWidth: Self.fieldWidth)
                    .id(take.takeID)
            } else {
                Text(verbatim: take.title)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: Self.fieldWidth)
                    .accessibilityLabel("Title")
                    .axLeaf("Stage.Label.Title")
            }
            if Self.categoryShows(model: model, take: take) {
                TakeCategoryPicker(take: take)
            }
        }
    }

    /// The category picker stays out of the toolbar while the Stage's facts line holds the category.
    static func categoryShows(model: AppModel, take: RecordingSession) -> Bool {
        model.features.isEnabled(.meetings) && model.takeCategoryInToolbar && isEditable(take)
    }

    /// The take the Stage shows from Record until its transcription ends; nil on every other page.
    static func take(on model: AppModel) -> RecordingSession? {
        guard model.route == .recording, let take = model.recording else { return nil }
        switch take.state {
        case .arming, .recording, .paused, .finishing: return take
        case .transcribing: return ContentRoutes.stageShows(take, model: model) ? take : nil
        case .done, .failed: return nil
        }
    }

    /// Until Stop the name and the category are the user's to change; after it they are what the take is saved with.
    nonisolated static func isEditable(_ take: RecordingSession) -> Bool {
        take.isArming || take.isCapturing
    }
}

struct TakeTitleField: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model
    @State private var draft: String?
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Title", text: Binding(
            get: { draft ?? take.title },
            set: { text in
                draft = text
                Self.commit(text, to: take.takeID, model: model)
            }
        ))
        .textFieldStyle(.plain)
        .font(DS.Font.heading)
        .foregroundStyle(DS.Color.primaryText)
        .multilineTextAlignment(.center)
        .lineLimit(1)
        .padding(.horizontal, DS.Spacing.small)
        .padding(.vertical, DS.Spacing.tight)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(focused ? DS.Palette.fieldFill : (hovering ? DS.Palette.surfaceHover : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .strokeBorder(focused ? DS.Color.accent : .clear, lineWidth: 2)
        )
        .overlay(alignment: .trailing) {
            Image(systemName: "pencil")
                .font(.system(size: 11))
                .foregroundStyle(DS.Color.secondaryText)
                .padding(.trailing, DS.Spacing.small)
                .opacity(hovering && !focused ? 1 : 0)
                .accessibilityHidden(true)
        }
        .onHover { hovering = $0 }
        .animation(DS.Motion.rowState, value: hovering)
        .focused($focused)
        .onSubmit { focused = false }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { draft = nil }
            if model.takeTitleHasFocus != isFocused { model.takeTitleHasFocus = isFocused }
        }
        .onDisappear {
            if model.takeTitleHasFocus { model.takeTitleHasFocus = false }
        }
        .accessibilityLabel("Title")
        .axLeaf("Stage.TextField.Title")
    }

    /// Every keystroke lands, so Stop (⌘⏎ included) saves what the field shows, and only on the take it was typed for.
    static func commit(_ text: String, to takeID: Int, model: AppModel) {
        guard model.recording?.takeID == takeID else { return }
        model.renameTake(text)
    }
}

struct TakeCategoryPicker: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker("Category", selection: Binding(
            get: { take.category },
            set: { Self.choose($0, for: take.takeID, model: model) }
        )) {
            ForEach(Self.choices, id: \.self) { category in
                Text(Self.title(for: category)).tag(category)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .axLeaf("Stage.Picker.Category")
    }

    static let choices: [EntryCategory] = [.transcription, .meeting]

    /// Singular of the sidebar's section names, so the picker, the saved notice and the sidebar agree.
    nonisolated static func title(for category: EntryCategory, bundle: Bundle = .main) -> String {
        switch category {
        case .transcription: String(localized: "Transcription", bundle: bundle)
        case .meeting: String(localized: "Meeting", bundle: bundle)
        case .dictation: String(localized: "Dictation", bundle: bundle)
        }
    }

    static func choose(_ category: EntryCategory, for takeID: Int, model: AppModel) {
        guard model.recording?.takeID == takeID else { return }
        model.setTakeCategory(category)
    }
}
