# Changelog

What each version of the SDK changed for an app that updates to it, newest first. The date beside
a version is the day it was released, in UTC. Before 1.0 a version can change the API; where one
did, its entry says how.

## 0.1.13 (2026-12-18)

### Added

- `CatchDev.traceparent()` and `CatchDev.traceparent(sampled:)`, in Swift and Objective-C
  (`traceparent`, `traceparentSampled:`), return the value of a W3C `traceparent` header for the
  requests your app makes to its server. Each screen visit has its own trace id. A report carries
  the trace id of the screen it was opened on, in a new `traceId` field (none from a reporter that
  `reset()` emptied), and each breadcrumb carries its screen's, so Catch can link a report to your
  server's errors in that trace. A new trace starts
  at `reset()`, and when the trail adds a screen, except the first after `start` or `reset()`: that
  one keeps the trace there was, which the requests it made as it appeared carried. Closing a sheet,
  a popover or anything else that leaves the screen under it in the window starts one for that
  screen only when what closed is named with `catchdevScreen`, and that screen with `catchdevScreen`
  or `setScreen`; otherwise that screen keeps the trace of what closed until the next screen, or
  until something that fills the window, such as the reporter, closes over it. See the README:
  [Linking reports to your server's errors](README.md#linking-reports-to-your-servers-errors).

### Fixed

- A screen that your app makes anew each time it opens, such as a sheet, is a new breadcrumb each
  time. It was often left out of the trail when the new view controller, or the new name given with
  `setScreen` or `catchdevScreen`, took the memory of the one that had gone.
- Setting `onFeedbackSent` lets go of the handler it replaces outside the SDK's lock. A handler that
  held the last reference to a view controller whose `deinit` called the SDK stopped the app.

## 0.1.12 (2026-12-16)

### Changed

- **The "Shake to Report" hint is an animated pill**, 92 by 36 points: a little phone beside the
  words "Shake" and "Report". It slides in, the phone shakes, a report sheet comes up on its screen,
  and it slides out after 4.7 seconds in all. With Reduce Motion on, it only fades in and out. It is
  dark in a light app and light in a dark one, and no longer uses the corner radius and colours set
  in the dashboard, which now only turns it on or off.
- **It keeps clear of your bottom bar.** It sits 16 points from the side and 12 above a tab bar or a
  toolbar, or above the safe area, so it no longer covers a bottom bar's buttons. Taps still go
  through it to your app. VoiceOver says "Shake to report".

## 0.1.11 (2026-12-14)

### Changed

- The Shake to Report hint is now a small square tile, 72 points wide: the shaking phone above the
  words, on two lines. It sits in the same corner, and grows a little with the person's text size,
  up to a cap.
- The Shake to Report hint takes no touches. A tap where it is goes to your app, to whatever is
  under it, and no longer opens the reporter. VoiceOver reads it as text, not as a button, and a
  double tap on it does nothing.

### Fixed

- The hint came beside the keyboard, and counted as seen, while a field that allows no edit menu
  (a one-time code, a PIN) was being typed in.
- A hint under a window of your app above its own (a cover for privacy), or in a window your app
  then hid, counted as seen, and stayed away for 7 days.
- The hint was drawn over a view that your app put in its window over its screens (a loading
  indicator, a dimming view). It no longer comes then. A clear view that lets touches through,
  such as a container for toasts, doesn't keep it away.
- A navigation controller presented `.overFullScreen` or `.overCurrentContext`, with an opaque
  screen in it, got no hint, as if it were a dialog.
- A damaged config on the device made the SDK forget when the hint was last seen, so it could come
  again before its interval was over.
- The screenshot of a report could be of another scene's window than the one the hint was in, on
  an iPad with two scenes in front.
- While the hint was up, the first of your window's subviews was the SDK's.
- A damaged copy of the hint's settings on the device could give it any corner radius. What is
  read back is now checked as the server's answer is.
- On an iPad with two scenes in front, the hint never came when the first scene the system listed
  wasn't the one with the key window.
- 0.1.10's notes said the reporter waits for a transition to end before its screenshot. It waits
  only while a masked view moves, for one second at most.

## 0.1.10 (2026-12-13)

**After this update your app shows a new piece of UI with no change to your code**: the Shake to
Report hint, below. It is on by default. It also appears in your own UI tests and snapshot tests,
on a fresh install with a network. To keep it out, set `CatchDev.isShakeHintEnabled = false` before
`start`.

### Added

- The **Shake to Report** hint: a small pill that slides in at the bottom trailing corner of the
  screen about a second after the app becomes active, to tell people they can shake the phone to
  report a problem. For about four seconds it covers that corner, above a tab bar, and a tap on it
  opens the reporter. It shows at most once in 7 days. Change that with
  `CatchDev.shakeHintIntervalDays` (`0`: once in every launch), or turn the hint off with
  `CatchDev.isShakeHintEnabled = false`; both are in Swift and Objective-C. Your team turns it off
  for everyone, or sets its corner radius and colours, in the dashboard under the app's Settings.
  It doesn't come while a keyboard, a bar docked in a keyboard's place, an alert or a sheet is up,
  and it is removed before a report's screenshot is taken. See the README: [The Shake to Report hint](README.md#the-shake-to-report-hint).

### Changed

- To learn how the hint should look, the SDK now sends `GET /api/v1/feedback/config` when it starts
  and when the app returns to the foreground: once a day after an answer; after a failure not again
  for an hour. Before this version the SDK sent nothing until someone sent a report. The request
  carries your access key and the SDK's version, and nothing about the device, the app or its user;
  the server sees the IP address it comes from, as with any request. It is not sent when
  `isShakeHintEnabled` or `isShakeToReportEnabled` is `false` before `start`.

### Fixed

- On iOS 26 and later, the system's drawing of a screen that is being pushed or popped lags behind
  where the screen's layers say it is. The block over a masked view now reaches along all of the
  way the view has come, for as long as its screen is in a transition. The reporter waits for a
  transition to end before it takes its screenshot, and no report from 0.1.9 was found to show a
  masked view.
- The reporter took its screenshot before a masked view had moved when the view's animation had
  not begun to move it yet: an animation with a delay, or one that a busy device was slow to
  start. The view was covered, from where it was to where it would stop, but the screenshot was
  of the screen before the move. The reporter now waits for such a view as for one that moves.
- Turning `isShakeToReportEnabled` on or off from a background thread while a shake was being
  handled on the main thread was a data race.

## 0.1.9 (2026-12-12)

### Added

- `CatchDev.mask(_:)` and `CatchDev.unmask(_:)`, in Swift and Objective-C (`maskView:`,
  `unmaskView:`), and the SwiftUI modifier `catchdevMask(_:)`. The screenshot the reporter takes has
  an opaque block over each masked view, before your user or the annotate screen sees it. A block
  hides pixels only: a screen's title still names it in a report. A view that `UIView.transition`
  hides or removes shows until the transition ends: mask the view the transition runs on as well.
  Screen recordings aren't masked. What a block covers, and what it doesn't, is in the README:
  [What a block covers](README.md#what-a-block-covers).
- `setUser(id:)`: the email of `setUser(id:email:)` is `nil` unless you pass one, so a report can
  carry your own id alone.

### Changed

- The reporter takes its screenshot once the screen has shown two more frames, about 25 ms after it
  is asked for, so that the screenshot shows what your app changed as it opened the reporter. While
  a masked view moves, it waits until every masked view has stayed where it is for a quarter of a
  second, and a second at most. A `reset()` in that time keeps the reporter from opening.

## 0.1.8 (2026-12-04)

### Added

- `CatchDev.setScreen(_:)`, in Swift and Objective-C, names the screen that is showing. In SwiftUI,
  the `catchdevScreen(_:)` modifier names the screen its view is on. With
  `isAutomaticBreadcrumbsEnabled` off, the trail of visited screens holds only the screens named
  with these.

### Changed

- Reports from a SwiftUI app name the screen they were sent from, and SwiftUI screens are in the
  trail of visited screens. A screen without a name goes by its `navigationTitle`, else by the name
  of your view's type, its tab's label, or `Unnamed SwiftUI screen`. Up to 0.1.7, every report from
  a SwiftUI app had the class name of the window's hosting controller, the same on every screen.
- In a UIKit app, a screen without a `title` goes by the title in its navigation bar before its
  class name. A report opened over a `UISplitViewController`, or a `UIPageViewController` that fills
  the screen, goes by the page that shows, unless the app names the container.
- An app that updates from 0.1.7 sends more of its titles, with no change in its code: those of its
  SwiftUI screens, and the navigation bar titles of its UIKit screens that have no `title`. If a
  title can hold personal data, such as a contact's name, name that screen yourself: with
  `catchdevScreen(_:)` in SwiftUI, and in UIKit with `CatchDevScreenNaming` or with `setScreen(_:)`
  called in `viewDidAppear`.
- The trail no longer holds the same screen twice in a row under the same name, and it cuts a
  screen's name to 200 characters.
- `CatchDevScreenNaming` is on the main actor. In the Swift 6 language mode, a view controller that
  conforms to it builds now; with 0.1.7 it didn't. A type other than a view controller that
  conforms to it, or code off the main actor that reads `catchdevScreenName`, may no longer build in
  that mode. Code in the Swift 5 language mode builds as before.

## 0.1.7 (2026-12-02)

### Added

- `CatchDev.isScreenRecordingEnabled`, in Swift and Objective-C.

### Changed

- The reporter offers **Record** only when `isScreenRecordingEnabled` is `true`, and it is `false`
  by default. Up to 0.1.6 the reporter always offered **Record**. To keep it, set
  `CatchDev.isScreenRecordingEnabled = true`.
- The privacy manifest declares Photos or Videos: the screenshot, a screen recording, and photos or
  videos a user attaches. The privacy report Xcode builds for your app now lists them: update your
  answers in App Store Connect to match.
- The podspec is gone. The SDK installs with Swift Package Manager only.

## 0.1.6 (2026-11-30)

### Fixed

- Undo in the reporter's note after switching between **Feedback** and **Bug report** ended the
  app (`NSRangeException`).
- After `reset()`, a reporter that was open kept the previous user's note, and **Send report** would
  have sent it. `reset()` now closes it without sending. If your app shows a screen over the
  reporter, the reporter is emptied under it instead.
- `reset()` left the report that a user had put aside to record the screen. The next user could
  open it, recording included. `reset()` now deletes it and stops the recording.
- While the screen was recorded for a report, taps outside the **Stop recording** button never
  reached the app, so the app couldn't be used.
- A shake, or `presentReporter()`, during a recording opened the reporter without the recording,
  and the recording was lost. Both are ignored until the user taps **Stop recording**.
- On an iPad with several windows, the **Stop recording** button could show in a window other than
  the reporter's, or nowhere.
- After an HTTP 429, the SDK tried again at the next launch, reconnect or return to the foreground.
  It now waits for the `retry-after` the server gives, at most an hour, across relaunches.
- An empty file or recording was retried for a week and never arrived. The reporter refuses one,
  and an empty attachment queued by an older version is dropped.
- When the screen couldn't be captured, the report went without a screenshot and nothing said so.
  The reporter says so now, and no longer attaches a snapshot that iOS says is incomplete.
- When the reporter dropped a recording that was too large or couldn't be read, no message showed.
  The reporter now says which it was.

## 0.1.5 (2026-11-30)

### Fixed

- A shake ended the app in every version up to 0.1.4, with shake-to-report on or off:
  `-[UIWindowScene cdv_motionEnded:with:]: unrecognized selector`. Update from any of them.
- The reporter's own **Area** picker was in the trail of visited screens.

## 0.1.4 (2026-11-28)

### Added

- `CatchDev.reset()`, for sign-out. It forgets the user, the metadata, the visited screens and the
  recorded network calls, starts a new session, and deletes the reports waiting to be sent.

### Changed

- A queued report is sent only with the access key and endpoint it was submitted under. Before,
  every waiting report was sent with the key of the latest `start`: an app that changes keys by
  account or environment could deliver one account's reports to another. Reports queued by 0.1.3
  or older go with the key of the first `start` after the update.
- The endpoint must be `https`. Plain `http` works for `localhost`, `127.0.0.1` and `::1` only. With
  any other endpoint, `start(apiKey:endpoint:)` logs why and the SDK isn't started.
- The SDK sends through its own `URLSession`, with time limits. It follows no redirects and sends no
  cookies.
- A report that still can't be delivered 30 days after it was submitted is dropped, and
  `onFeedbackSent` gets `CatchDevReportExpired`. When the report itself had arrived and only its
  attachments were still waiting, `onFeedbackSent` gets `CatchDevAttachmentsNotDelivered` instead,
  with `CatchDevReportExpired` as its `underlyingError`. While the server can't be reached, the
  reports for the key and endpoint the app runs with are kept, however old.
- The annotate screen's hide tool paints an opaque block. Up to 0.1.3 it pixelated what it covered,
  which can leave text readable.
- The message stops at 5,000 characters, the server's limit. The server refused a longer one, and
  the queued report was deleted.

### Fixed

- The keyboard covered **Send report**.
- The sending screen couldn't be left until the report was sent. Once the report is saved, it
  offers **Send in background**.
- A mark on the annotate screen, a hidden area included, could move off what it covered when the
  device rotated or the window was resized before **Done**.
- In an app that ran while the device was locked, before the first unlock after a restart or with
  complete file protection, the SDK deleted every queued report: it took the files it couldn't read
  for damaged ones. It now leaves a report it can't read for later, and writes queued reports with
  `completeUntilFirstUserAuthentication` protection.
- An upload's error given to `onFeedbackSent` held the upload's URL. The SDK's log lines name an
  error by its kind and code now, never by its description.
- `recordFailedRequest` could keep a password, a fragment or the query string of a URL that wasn't
  well formed, and a session id in the path (`;jsessionid=…`). It keeps the scheme, host and path of
  any string now, without the values of secret-looking path parameters.

## 0.1.3 (2026-11-27)

### Added

- `CatchDevOutboxFull`: `onFeedbackSent` gets it for a report that the outbox dropped to stay within
  its limits. Before, the app wasn't told. When the report itself had arrived and only its
  attachments were still waiting, `onFeedbackSent` gets `CatchDevAttachmentsNotDelivered` instead,
  with `CatchDevOutboxFull` as its `underlyingError`.

### Changed

- A report carries at most 10 attachments, the screenshot included. At 10, the reporter turns off
  **Attach** and **Record**. Anything over 10 is dropped, with a log line.
- A report whose attachments are still missing waits before it is tried again: a minute after the
  first try, then twice as long after each one, at most 6 hours.
- The privacy manifest declares the file timestamp API, with reason `C617.1`.

## 0.1.2 (2026-11-27)

### Added

- `CatchDevAttachmentsNotDelivered`: the report arrived, and the SDK gave up on an attachment after
  5 tries over at least 7 days.

### Changed

- `onFeedbackSent` is called once per report, with its final outcome, which can come days later.
  It gets `.success` only when the report and every attachment arrived.

### Fixed

- An attachment whose upload was refused was dropped, and the report was called sent. A failed
  upload is kept and tried again now, and the report is posted at once.

## 0.1.1 (2026-11-25)

### Changed

- `LICENSE` names The catch.dev authors as the copyright holder. No change to the code.

## 0.1.0 (2026-08-01)

The first release, for iOS and iPadOS 15 and later.

### Added

- A shake, or `presentReporter()`, opens the reporter: a screenshot of the screen, a message,
  **Feedback** and **Bug report** tabs, a severity, an area, a screen recording and attached files.
- An annotate screen to mark up the screenshot: box, arrow, pen and a tool that pixelates what it
  covers.
- `isShakeToReportEnabled`, `isScreenshotAttachmentEnabled`, `isContactFieldEnabled` and `areas`,
  to choose what the reporter offers.
- `setUser(id:email:)`, `setUserEmail(_:)`, `setMetadata(_:)` and `setEnvironment(_:)`, for what
  goes with each report.
- The screen a report was sent from, and the last 20 screens visited (`CatchDevScreenNaming`,
  `isAutomaticBreadcrumbsEnabled`).
- Failed network calls that your app records (`isNetworkCaptureEnabled`, `recordFailedRequest`).
- Reports are saved on the device before they are sent, and sent later if the device is offline.
- `isDebugLoggingEnabled`, off by default, prints the SDK's diagnostics to the console.
- `onFeedbackSent`, and every call but that one in Objective-C, as `CDVCatchDev`.
