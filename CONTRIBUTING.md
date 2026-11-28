# Contributing

Bug reports and pull requests are welcome. For anything larger than a small fix, open an issue first so we can agree on the approach before you write the code.

## Building and testing

The app needs macOS 26 on Apple Silicon and Xcode 27.

```sh
cd ParolaApp
xcodegen generate
open ParolaApp.xcodeproj
```

The engine and the `parola` command-line tool build with SwiftPM:

```sh
cd ParolaCore
swift test
```

Run the tests before you open a pull request, and add one when you fix a bug.

## Licence of contributions

Parola is licensed under the [GPL-3.0](LICENSE). By opening a pull request you confirm that you wrote the change or have the right to submit it, and you agree that:

- your contribution is licensed under the GPL-3.0, and
- Stefano Valloncini may also distribute it under other terms, so that Parola can keep shipping through the App Store.
