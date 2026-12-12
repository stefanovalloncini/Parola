# Adding a feature to Parola

When you add a user-visible feature, follow these steps.

## 1. The feature's own type

A feature keeps its state and its actions in a type of its own: a `@MainActor @Observable final class` in the feature's folder, or a struct or an actor where that fits better. `AppModel` holds one `let` reference to it and nothing else of the feature. Do not add a stored property to `AppModel` and do not add an `AppModel+X.swift` file; `AppModelGrowthGuardTests` fails when either number rises.

- Keep the state `private` or `private(set)` wherever its callers allow.
- An action that starts work which must outlive its caller, or which another control can cancel, starts a task and returns it: `@discardableResult func update() -> Task<Void, Never>?`. A view calls it and ignores the result. A test or another caller waits with `await feature.update()?.value`. It returns `nil` when it starts nothing, for example because the same work is already running. The returned task ends after the work's last state change, and the feature lives until then. Cancelling the caller does not stop the work; cancelling the returned task does. Work that needs neither is a plain `async` function.
- Pass in what the feature needs from the rest of the app through its initializer. A test builds the feature with its own stand-ins; the feature never asks whether it runs under a test. A feature with stand-ins for tests takes them as one value with the real ones as defaults, and builds itself from the app's bootstrap in one factory, as `ReadAloudEnvironment.make(for:)` does.
- Mark a method `// @AutomationSkip` if it is intentionally not exposed to the agent, for example a helper exposed only for testing.

`LinkToolsController` in `ParolaApp/ParolaApp/Links/` is the example to read, with `YtDlpUpdateTests`, which builds it alone.

A feature that needs state `AppModel` still holds takes what has a type of its own (the `LibraryStore`, `UserSettings`, the defaults, the clock, a feature that has moved) through its initializer, as the very objects `AppModel` holds rather than new ones read from the bootstrap. Everything else is one protocol in the feature's file that lists the existing `AppModel` members it uses, grouped by owner. `AppModel` conforms with an empty extension and connects the feature once in `init`, right after `settings.reportChanges`. The feature keeps the host as a weak reference:

- Only entry points read it: each starts with `guard let host else { return }` and passes `host` to the private helpers it calls.
- An entry point that returns a value says what it returns when the host is gone, such as `nil` for a task.
- The initializer does no work that needs the host; loading happens in an action called after `connect`.

`AudioRemovalController` in `ParolaApp/ParolaApp/Library/` works this way. `AudioRemovalControllerTests` builds it with a fake host, which each test keeps alive with `withExtendedLifetime(host) {}` because the feature holds it weakly.

```swift
@MainActor protocol FeatureHost: AnyObject { var selectedEntryID: LibraryEntry.ID? { get } }
extension AppModel: FeatureHost {}
// In AppModel.init: built with the objects AppModel holds, connected after settings.reportChanges.
self.feature = FeatureController.make(for: bootstrap, library: library, settings: settings, defaults: defaults)
feature.connect(to: self)
```

Older areas still live on `AppModel` and its extensions. They move out one at a time; until an area has moved, fix it where it is and add nothing new to it.

## 2. UI element

Add the `Button` / `Toggle` / `MenuItem` / `TextField` / `Picker` / `Slider` / `Menu`. Apply `.axLeaf("Screen.Group.Component.Element")` next to it, using the four-part naming convention.

## 3. Automation command

Scaffold the command from a terminal:

```
scripts/gen-command.sh --name <method> --area <area> --args <list>
```

The script appends a fresh `AutomationCommand` value to `ParolaApp/ParolaApp/Bridge/Commands/<Area>Commands.swift` with a TODO inside the handler. Fill in the TODO so the handler calls the feature's method, reached through `AppModel`.

Use `--dry-run` to print the block to stdout without touching files.

## 4. Snapshot state (if you added an `@Observable` property)

If an observable property the feature added belongs in the bridge's state snapshot, add it to `snapshotState()` in `Bridge/ParolaAutomationServer.swift` by hand, reached through its new path.

## 5. Mock (if your feature has an engine seam)

If the feature plugs into `Transcriber`, `LanguageModel`, or `AudioSource`, the mock registries already handle it.

## 6. Tests

- The feature's type — a unit test in `<Feature>Tests.swift` that builds the type alone, with stand-ins for what it needs.
- Automation command — integration test in `AutomationCommand<Area>Tests.swift` that dispatches the command through a test-mode bridge and verifies the resulting state slice.
- Logging — capture with a `CapturingDiagnosticsSink` inside `ParolaLog.withSink(sink) { }`, not `ParolaLog.install`. The scope follows the task tree, so a record emitted from a `Task.detached` or a GCD hop goes to the installed sink instead: a test that asserts on one of those installs the sink itself and takes `.logFacade`.

## Coverage check

`scripts/check-feature-coverage.sh` compares UI elements, `.axLeaf` identifiers, and the command catalog. If a `docs/agent-coverage.md` table mapping leaf ids to commands exists, it checks that too; the repo has none yet, so that part is skipped. It runs strict by default and exits non-zero on any miss; pass `--soft` to log warnings without failing (the optional `.githooks/pre-commit` invocation uses that).

## Adding a setting

Every persisted setting is a case of `SettingKey` in `ParolaApp/ParolaApp/Settings/SettingKey.swift`; its value lives on `UserSettings` beside it, reached as `model.settings`.

1. Add the case in its pane's place and its line in `descriptor`: the value an absent key reads as, the pane that shows it (or `.noPane`, `.dragSpot`, `.notBackedUp`), whether the pane's Reset leaves it alone, and a bridge write (`$0.settings.key = …`) when `setSetting` should reach it. The backup, the Reset lists and the bridge's key list follow from that line.
2. Add the property to `UserSettings`: start it from `SettingKey.key.defaultBool` (or `defaultInt`, `defaultDouble`, `defaultString`), store it in the didSet with `defaults.set(value, for: .key)`, and read it in `read()` with `defaults.bool(.key)` and its siblings, beside the settings it belongs with.
3. If a change must do something elsewhere, add a case to `UserSettings.Change` named after the key, call `report(.key)` in the didSet where that work belongs (with `differs: oldValue != value` when only a real change counts), and put the work in that case of `settingChanged(_:)`. When the work must wait for a reload, check `isReloadingSettings` there and apply it once at the end of `reloadSettings()`. Add the case's row to the test in `UserSettingsTests` that ties each report to its setting.
4. Views read `model.settings.key` and bind with `@Bindable var settings = model.settings`.
5. Add the key to the golden lists in `SettingsTableTests`: its pane's keys, the writable keys when it has a bridge write, and the launch defaults.
