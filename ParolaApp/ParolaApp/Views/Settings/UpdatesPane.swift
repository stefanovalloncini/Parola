import SwiftUI
import AppKit

struct UpdatesPane: View {
    @Environment(AppModel.self) private var model
    /// Read live: Sparkle's update window has a checkbox for the same setting.
    @AppStorage(SettingKey.sparkleInstallsUpdates.rawValue, store: DefaultsStore.current)
    private var installsUpdates = SettingKey.sparkleInstallsUpdates.defaultBool
    @State private var feedConfigured: Bool = SparkleUpdater.shared.feedURLConfigured

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            if feedConfigured {
                SettingsSection {
                    SettingRowGroup {
                        SettingRow("Check automatically",
                                   description: "Looks for updates in the background once a day.") {
                            Toggle("", isOn: $settings.sparkleAutomatic).labelsHidden()
                                .axLeaf("Updates.Toggle.Automatic")
                        }
                    } children: {
                        SettingRow("Install updates automatically",
                                   description: "Downloads an update in the background and installs it when you quit Parola.") {
                            Toggle("", isOn: installsAutomatically).labelsHidden()
                                .disabled(!settings.sparkleAutomatic)
                                .help(settings.sparkleAutomatic ? "" : String(localized: "Turn on Check automatically first."))
                                .axLeaf("Updates.Toggle.InstallAutomatically")
                        }
                    }
                    SettingRow("Check now",
                               description: "Looks for a new version right away.") {
                        Button("Check for Updates…") {
                            SparkleUpdater.shared.checkForUpdates()
                        }
                        .axLeaf("Updates.Button.CheckNow")
                    }
                }
                SettingHelper(text: "Parola checks that an update really comes from its developer before installing it.")
                ResetPaneButton(scope: .updates)
            } else {
                SettingsSection {
                    SettingRow("New versions",
                               description: "Automatic updates aren't available in this build.") {
                        Button("Open Releases Page") {
                            NSWorkspace.shared.open(SupportLinks.releases)
                        }
                        .axLeaf("Updates.Button.Releases")
                    }
                }
                #if DEBUG
                SettingHelper(text: "Set the SUFeedURL and SUPublicEDKey keys in project.yml before shipping. Generate the keypair once with Sparkle's generate_keys tool.")
                #endif
            }
        }
        .onAppear {
            feedConfigured = SparkleUpdater.shared.feedURLConfigured
        }
    }

    /// Sparkle installs nothing by itself while the checks are off, so the switch reads off then and keeps its choice.
    private var installsAutomatically: Binding<Bool> {
        Binding(get: { installsUpdates && model.settings.sparkleAutomatic }, set: { installsUpdates = $0 })
    }
}
