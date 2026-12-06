# CafeFinder: the example app and its UI tests

CafeFinder finds cafés near you. It is the SDK's example app, and the app the UI tests drive.

- Three tabs, written in UIKit: **Nearby** (a café, then directions to it), **Areas** and
  **Account** (Ana's favourites). Every screen has a **Send feedback** button in its navigation
  bar, which calls `CatchDev.presentReporter()`.
- The same app written in SwiftUI, when it is launched with `-CatchDevSwiftUIHost`: a
  hosting controller and nothing of UIKit's around it.
- It runs on iOS 15 and later, as the SDK does.

> Requires **full Xcode** (not just the Command Line Tools) and an iOS Simulator runtime.
> `swift build` works with the Command Line Tools, but running unit or UI tests needs Xcode.

## Quick start (XcodeGen)

The `.xcodeproj` is generated, not checked in. With [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
cd Examples
make test-ui        # xcodegen generate + xcodebuild test on a simulator
```

`make test-ui` generates `CatchDevExample.xcodeproj` (wired to the local `CatchDev`
package) and runs every test in its scheme, the UI tests and the unit tests the app hosts, on an
auto-detected iPhone simulator (override with
`make test-ui DESTINATION='platform=iOS Simulator,name=iPhone 17'`).

For one iOS version, `make test-ui IOS_VERSION=16.4` uses that runtime, and installs it if this
Xcode can. If it can't, the tests run on the oldest runtime installed, and the log says so; with
`CATCHDEV_EXACT_RUNTIME=1` they stop instead. `make test-ui` can't install iOS 15.5: CI installs
it from Apple's package (`.github/workflows/ci.yml`).

`make unit` runs the library's unit tests from the package root.

> Requires `xcode-select` to point at Xcode (`sudo xcode-select -s
> /Applications/Xcode.app/Contents/Developer`), or prefix commands with
> `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

To run the app: `make generate`, open `CatchDevExample.xcodeproj`, set your access key in
`AppDelegate.swift`, and Run (⌘R). Shake with **⌃⌘Z** in the simulator, or tap **Send
feedback**.

## Without XcodeGen

`project.yml` lists every setting the app needs. Two matter to a project made by hand: the
scene manifest (`UIApplicationSceneManifest`, with `SceneDelegate`), which apps built with the
iOS 27 SDK must have, and `NSAppTransportSecurity → NSAllowsLocalNetworking = YES`, for the
UI tests' local server.

## How the UI tests work

XCUITest is **black-box**: it sees only the screen. That drives three choices.

- **Opening the reporter:** the tests tap the **Send feedback** button, tagged
  `example.sendFeedback` (`example.swiftui.sendFeedback` in the SwiftUI version).
  `ShakeUITests` shakes the simulator itself.
- **Finding controls:** the reporter exposes stable identifiers in
  `CatchDevReporterAccessibility`, such as `catchdev.reporter.message`,
  `catchdev.reporter.send` and `catchdev.reporter.cancel`.
- **Sending without a backend:** under `-CatchDevUITest` the app starts a loopback HTTP
  server in its own process (`MockFeedbackServer`) and points `CatchDev` at it, so Send runs
  the same way every time. It is a real server rather than a `URLProtocol` stub because the
  SDK sends through its own `URLSession`, which ignores `URLProtocol` subclasses registered
  globally.

What each file covers:

| File | What it checks |
| --- | --- |
| `CatchDevExampleUITests` | The reporter's controls: tabs, severity, area, screenshot, annotation, recording, cancel |
| `ReporterSendUITests` | What a sent report carries, and what happens when the server can't take it |
| `ShakeUITests` | A shake opens the reporter, and opens nothing when shake-to-report is off |
| `SwiftUIScreenUITests` | The screen names a report gives in the SwiftUI version |
| `RealBackendUITests` | Reports sent to a real Catch backend, the offline queue included |

`RealBackendUITests` skips unless it is given a backend. xcodebuild passes any
`TEST_RUNNER_<NAME>` variable to the test runner as `<NAME>`, so set
`TEST_RUNNER_CATCH_E2E_ENDPOINT` and `TEST_RUNNER_CATCH_E2E_KEY`, and optionally
`TEST_RUNNER_CATCH_E2E_RUN`. Each test's `// check:` line says what the backend should have
stored.
