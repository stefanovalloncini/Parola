import SwiftUI

/// The items of the "Translate to" menus: off, the speech model's English, then the languages Apple
/// Translation offers for the captions' language, installed ones first.
struct CaptionTranslateChoices: View {
    let model: AppModel

    var body: some View {
        Text("Off").tag("")
        if CaptionTranslateMenu.offersEnglish(from: model.captionSourceLanguage) {
            Text("English").tag(CaptionTranslateTarget.whisperEnglishSetting)
        }
        let languages = listed
        if !languages.isEmpty { Divider() }
        ForEach(languages) { language in
            let name = SupportedLanguages.displayName(for: language.code)
            if language.installed {
                Text(verbatim: name).tag(language.code)
            } else {
                Text("\(name) (Download…)").tag(language.code)
            }
        }
    }

    /// The saved language joins the list while the list is still loading, so the menu never shows a blank pick.
    private var listed: [CaptionTranslateLanguage] {
        var languages = model.captionTranslateLanguages
        if let code = CaptionTranslateTarget(setting: model.shownLiveCaptionsTranslateTarget).appleLanguage,
           !languages.contains(where: { $0.code == code }) {
            languages.insert(CaptionTranslateLanguage(code: code, installed: true), at: 0)
        }
        return languages
    }
}
