# CatchDev — Apple SDK

Shake-to-report **user feedback** for iOS apps, by [catch.dev](https://catch.dev).

Your users shake their device → a sheet appears with a screenshot of the current
screen → they annotate it and add a note → it lands in your catch.dev dashboard
under **App → Feedback**.

- 📸 Automatic screenshot capture on shake
- ✏️ On-image annotation: box, arrow, pen, and a block that hides what it covers
- 💬 A short message + optional user identity
- 🪶 ~Zero config — one line to start
- 🧩 Swift + Objective-C

> **Scope:** v1 is **user feedback only** — it is *not* a crash reporter. iOS / iPadOS 15+.

## Installation

> **Early access**: the SDK is in early access — the API may change before 1.0.
> [CHANGELOG.md](CHANGELOG.md) says what each version changed, and when one changes the API.
> Read it before you update. Questions and issues: support@catch.dev.

### Swift Package Manager

In Xcode: **File → Add Package Dependencies…** and enter:

```
https://github.com/catchdotdev/catchdev-apple.git
```

Or in `Package.swift`:

```swift
.package(url: "https://github.com/catchdotdev/catchdev-apple.git", from: "0.1.13")
```

Swift Package Manager is the only way to install the SDK; there is no CocoaPods pod. An app
that uses CocoaPods can still add it: add the package in Xcode as above, in the same project
as your Podfile. The SDK has no dependencies, so nothing in your Podfile can clash with it.

## Quick start

Get your **App access key** from the catch.dev dashboard (**App → API Keys**), then
start the SDK once at launch.

**SwiftUI**

```swift
import SwiftUI
import CatchDev

@main
struct MyApp: App {
    init() {
        CatchDev.start(apiKey: "ck_your_key")
    }
    var body: some Scene { WindowGroup { ContentView() } }
}
```

**UIKit**

```swift
import UIKit
import CatchDev

func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    CatchDev.start(apiKey: "ck_your_key")
    return true
}
```

**Objective-C**

```objc
@import CatchDev;
[CDVCatchDev startWithApiKey:@"ck_your_key"];
```

That's it — shake the device (Simulator: **⌃⌘Z**) to open the reporter.

## API

```swift
CatchDev.start(apiKey: "ck_your_key")   // start against api.catch.dev
CatchDev.start(apiKey: "ck_your_key",   // custom / self-hosted endpoint (https, see "Network")
               endpoint: URL(string: "https://feedback.example.com"))
CatchDev.setUser(id: "123", email: "user@example.com") // attach an end-user identity
CatchDev.reset()                        // on sign-out: forget the user, delete unsent reports
CatchDev.setMetadata(["plan": "pro"])   // arbitrary custom key/values
CatchDev.setScreen("Cart")              // name the screen that is showing: see "Screen name & breadcrumbs"
CatchDev.traceparent()                  // a traceparent header for your own requests: see "Linking reports to your server's errors"
CatchDev.mask(messageList)              // hide a view in screenshots: see "Masking views in screenshots"
CatchDev.setEnvironment("production")   // tag reports with an environment
CatchDev.isShakeToReportEnabled = false // disable the shake trigger
CatchDev.isShakeHintEnabled = false     // never show the "Shake to Report" hint: see "The Shake to Report hint"
CatchDev.shakeHintIntervalDays = 30     // show the hint at most once in this many days (default 7)
CatchDev.isScreenRecordingEnabled = true // offer Record: a screen recording with the report (off by default)

// The areas offered by the reporter's "Area" picker. Defaults to
// CatchDev.defaultAreas (Login / Payments / Performance / Other). The picker is a
// scrolling wheel, so a long list is fine. Area stays optional — the wheel has a
// "None" row. Set an empty array to hide the Area field entirely.
CatchDev.areas = ["Checkout", "Search", "Profile", "Notifications", "Billing"]
CatchDev.presentReporter()              // open the reporter manually (e.g. a button)
CatchDev.isDebugLoggingEnabled = true   // print SDK diagnostics while integrating

// Confirm delivery / instrument analytics (Swift only). Called on the main thread,
// once per submission, with its final outcome.
CatchDev.onFeedbackSent = { result in
    switch result {
    case .success(let id):
        print("sent:", id)                        // the report and every attachment arrived
    case .failure(let error as CatchDevAttachmentsNotDelivered):
        print("sent without attachments:", error.reportId, error.missingCount)
    case .failure(let error):
        print("failed:", error)                   // the report was not delivered
    }
}
```

`setUser(id:email:)` takes either value as `nil`. To name people by your own id only, call
`setUser(id: user.id)`: reports then carry no email address, unless the person types one in the
reporter's **Contact email** field (`isContactFieldEnabled`, off by default). The email is what lets
your team answer the person: a report that has one shows **Reply by email** in the dashboard. With
the id alone, look the person up in your own records. Each call sets both values, so `setUser(id:)`
also clears an email set before. `setUserEmail(_:)` changes the email and keeps the id.

All of the above except `onFeedbackSent` are available to Objective-C via the
`CDVCatchDev` class.

## The Shake to Report hint

People shake a phone to report a problem only if they know they can. So the SDK tells them: a small
pill, 92 by 36 points, with a little phone beside the words **Shake** and **Report**, slides in at
the bottom trailing corner of the screen (the bottom left in a language read from right to left)
about a second after the app becomes active. The phone shakes, a report sheet comes up on its
screen, and after 4.7 seconds in all the pill slides out. With Reduce Motion on, nothing moves: the
pill fades in and out. It is dark in a light app and light in a dark one. Its size and its words
stay the same at every text size.

**The hint is a notice only. It takes no touches**: a tap where it is goes to your app, to whatever
is under it. It rests 12 points above a tab bar or a toolbar, and 16 points from the trailing edge.
A button of yours in that corner, above the bar, is drawn under it for those few seconds and still
works. VoiceOver reads it as text.

**The hint is on by default, also after an update from a version without it.** You change no code,
and the hint appears in your app. That includes your own UI tests and snapshot tests: on a fresh
install with a network, a hint slides into the first screen. To keep it out of them, or out of the
app, turn it off before `start`:

```swift
CatchDev.isShakeHintEnabled = false   // never show the hint
CatchDev.start(apiKey: "ck_your_access_key")
```

The hint shows when all of this is true:

- The SDK is started, and `isShakeToReportEnabled` and `isShakeHintEnabled` are both `true`.
- The hint is on in the dashboard, and the SDK has downloaded that setting at least once. The first
  launch after install shows the hint as soon as the download ends. A device that has never reached
  the server shows no hint.
- The hint was last seen at least `shakeHintIntervalDays` days ago (7 by default), or never.
- The app is active, the reporter is closed, and no screen recording for a report is running.
- Nothing is in its way at the bottom of the screen: no keyboard, and no bar that the app docks in
  a keyboard's place (the first responder's `inputAccessoryView` or `inputView`, as on a chat
  screen). Then the hint waits, and comes when the keyboard is gone or the next time the app
  becomes active.
- Nothing is presented over your screen that doesn't fill the window (an alert, an action sheet, a
  popover, a page or form sheet), and nothing is on its way in or out. A view controller that is
  presented and fills the window is a screen like any other when it hides what is under it: it is
  presented `.fullScreen` or `.currentContext`, or its view's background colour is opaque, or that
  of the screen it shows across the whole of it (a navigation controller's). One
  that is see-through (a dialog of your own, presented `.overFullScreen` on a dimmed or clear
  background) gets no hint, as an alert gets none.
- Nothing of your app's lies over that corner: no view you added to the window over your screens
  (a loading indicator, a dimming view), and no window of yours above the app's (a cover for
  privacy). A bar you add straight to the window over the bottom of your screens, such as a mini
  player, keeps the hint away while it is there. A view or window that is clear there and lets
  touches through, such as a container you keep up for toasts, is not in the way.

```swift
CatchDev.shakeHintIntervalDays = 30   // at most once in 30 days
CatchDev.shakeHintIntervalDays = 0    // once in every launch
```

Set the options before `start`. With `0`, the hint shows once each time the app is launched, and not
again when the app returns to the foreground. A negative number counts as `0`.

A hint counts as seen once it has been on screen, in sight, for a second. One that is cut short
before that (the app is left, a keyboard comes up, the reporter opens) comes again the next time
the app becomes active, at most three times in one launch.

**Turn it off in the dashboard**, under your app's **Settings**, for everyone. The change reaches a
device within a day, with no release of your app. (Versions before 0.1.12 also used a corner radius
and colours set there. This version draws its own look, and ignores them.)

To learn that setting, the SDK sends one request when it starts and when the app returns to the
foreground: once a day after an answer, and after a request that failed not again for an hour.

```
GET <endpoint>/api/v1/feedback/config
x-access-token: <apiKey>
User-Agent: catchdev-apple/<the SDK's version>
Accept-Language: en
X-CatchDev-Internal: 1
```

It carries your access key and the SDK's version, and nothing about the device, the app or its
user: no body, no query, and none of the headers that would name your app, its build, the system or
the device's languages. As with any request, the server sees the IP address it comes from. The
answer is kept in a file in the app's Application Support directory, which is left out of backups.
If the request fails (no network, an error from the server), the SDK keeps the answer it has and
waits an hour before it asks again, or as long as the server's `429` asks, up to a day. With
`isShakeHintEnabled = false` or `isShakeToReportEnabled = false` set before `start`, the request is
not sent.

The hint is never in a report: the SDK removes it before it takes the screenshot. It is a view in
your app's key window, and doesn't change the status bar, the keyboard or rotation. If your app
puts another root view controller in its window while the hint is up, the hint goes. VoiceOver
reads it as text, **Shake to report**, and announces it when it appears. A double tap on it does
nothing.

## How it works

On `start`, the SDK installs a lightweight shake detector (by swizzling
`UIWindow.motionEnded`). On shake it waits for the screen to show two more frames, so that the
screenshot shows what your app changed just before. While a masked view moves, or has an animation
that is still to begin, it waits until every masked view has stopped, a second at most. Then it captures the key window to a `UIImage`,
paints a block over each view you mask, and presents the reporter. If the screen can't be
captured, the reporter says so and the report goes without a screenshot. Marks drawn
on the annotate screen are flattened into the image when the user taps Done there. On **Send**
the SDK saves the report to its outbox and delivers it in two steps.

Each attachment (the screenshot, a recording, a file) goes straight to storage: the SDK
asks your endpoint for a one-time upload URL and `PUT`s the bytes there.

```
POST <endpoint>/api/v1/feedback/upload-url
Header: x-access-token: <apiKey>
```

Then the report itself is sent as `multipart/form-data`, naming the attachments that
arrived:

```
POST <endpoint>/api/v1/feedback/report
Header: x-access-token: <apiKey>
Fields: message, type, severity?, area?, attachments? (JSON), email?, userId?,
        appVersion, appBuild, osVersion, device, platform=ios, environment?,
        screenName?, locale, timezone, sdk, sdkVersion, time, reportId, traceId?,
        meta? (JSON)
```

`meta` holds your metadata, the breadcrumbs with their trace ids, the session id and the failed
requests. Catch keeps it only while it is under 16 KB, and the breadcrumbs and failed requests can
take about 13 KB of it. Keep what you pass to `setMetadata` under 3 KB: above that, a report can
arrive without its metadata, breadcrumbs and failed requests.

## Screen name & breadcrumbs

A report says which screen it was sent from (`screenName`), and which screens the user visited
before it: the last 20, sent inside `meta` under the key `catchdev.breadcrumbs`. (Keys that start
with `catchdev.` are the SDK's. It never touches yours.)

On `start`, the SDK installs a small screen tracker, by swizzling `UIViewController.viewDidAppear`.
It calls a screen by the first of these that isn't blank:

1. The name you gave the screen, with `catchdevScreen` in SwiftUI or `setScreen` in UIKit.
2. The `catchdevScreenName` of a view controller that conforms to `CatchDevScreenNaming`.
3. The view controller's `title`.
4. The title in the navigation bar: `navigationItem.title`, which is what SwiftUI's
   `navigationTitle` sets.
5. In SwiftUI, the name of your view (`CartView`). The first screen of a tab goes by the tab's label
   instead, and the first one of a `NavigationStack` by the view that the stack is in. A screen where
   iOS tells none of these is `Unnamed SwiftUI screen`: when one `navigationDestination` chooses
   between several views, for example, or when a sheet has several of your views under each other.
6. In UIKit, the name of the view controller's class.

A title is sent as your user sees it, in their language. Name a screen yourself when it has no
title, when its title can hold personal data (a contact's name), or when one view controller shows
several screens.

**In SwiftUI**, put `catchdevScreen` where you put `navigationTitle`: on each view you push, on the
content of each tab, on what a sheet shows.

```swift
OrderView(order: order)
    .navigationTitle(order.customerName)
    .catchdevScreen("Order")
```

If a view of yours switches between screens or pages, put it on each of them:

```swift
if isSignedIn {
    HomeView().catchdevScreen("Home")
} else {
    SignInView().catchdevScreen("Sign in")
}
```

It names the page that its view is on, for as long as that view shows there, and the name can change
meanwhile. Put it on the whole screen, not on a part that can scroll away: the name goes when the part
does. If the whole screen is transparent until it has loaded, put the name after the `opacity`: until
then the title is sent. Of two nested ones, the inner one counts. The modifier changes nothing that your
users see, tap or hear from VoiceOver.

What you lay over a whole `NavigationStack` or `TabView`, in a `ZStack` or an `.overlay`, is on none
of its pages: a player, a lock screen, an open side menu. A report can then still have the name of the
page under it. Present it as a sheet or a full-screen cover, or let the page's own name change along:
`.catchdevScreen(isPlayerOpen ? "Player" : "Album")`.

What stays there while it doesn't show keeps its name, and can give it to the screen that does show:
a side menu or a panel that is closed (moved out, transparent, empty or behind the page), and tabs of
your own that you keep behind each other. Let the name come and go:

```swift
HomeView()
    .opacity(tab == .home ? 1 : 0)
    .catchdevScreen(tab == .home ? "Home" : nil)

SideMenu(isOpen: isMenuOpen)
    .catchdevScreen(isMenuOpen ? "Menu" : nil)
```

**In UIKit**, a screen whose name never changes conforms to `CatchDevScreenNaming`:

```swift
extension CheckoutViewController: CatchDevScreenNaming {
    var catchdevScreenName: String? { "Checkout" }
}
```

For a name that changes while the screen is up, or for a view controller that isn't yours, call
`setScreen`. It names the screen that is showing when you call it, so call it in `viewDidAppear` or
later. Before that, the user is still on the screen they are leaving.

```swift
override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    CatchDev.setScreen("Checkout: \(step)")
}
```

The name stays with that view controller until you set another, also while the user goes elsewhere
and comes back. If it shows several screens, such as tabs of your own, call `setScreen` each time
another one shows. `nil` or a blank name goes back to the automatic one. In Objective-C:
`[CDVCatchDev setScreen:@"Checkout"];`.

Two kinds of view controller share a name when you call `setScreen` in their `viewDidAppear`:
- The pages of a `UIPageViewController` that is inside a view controller of yours: the name is that
  view controller's. Name all of the pages or none.
- The columns of a `UISplitViewController` on an iPad: the name is the detail column's, so a sidebar
  that is hidden and shown again gives the message its own name. Let the columns conform to
  `CatchDevScreenNaming` instead.

Notes:
- A new name adds the screen to the trail. Giving the name it already has doesn't.
- A name is cut to 200 characters. Don't put personal data in it.
- `CatchDev.isAutomaticBreadcrumbsEnabled = false` leaves only the screens you name with
  `catchdevScreen` or `setScreen` in the trail. A report still names the screen it was sent from.
- A subclass that overrides `viewDidAppear(_:)` **must call `super`** to be recorded.
- Container controllers (navigation, tab, split, page) and the system's own (the keyboard, alerts)
  aren't screens. The trail leaves them out.
- The trail doesn't notice a new screen when no view comes or goes: when you keep several behind
  each other and change their `opacity` or `zIndex`, when pages scroll by, when the top page is
  replaced by another of the same kind, or when another selection in a `NavigationSplitView` only
  changes the title. Use one `catchdevScreen` whose name changes along: `.catchdevScreen(tab.name)`.
- With two windows side by side on an iPad, a report is named after the one it opens in.

## Linking reports to your server's errors

Each visit to a screen has a trace id, in the format of
[W3C Trace Context](https://www.w3.org/TR/trace-context/). A report carries the trace id of the
screen the reporter opened on, and each screen in its trail carries its own. A report sent from a
reporter that `reset()` emptied carries none of its own. Send the same id with the
requests your app makes to your server, and Catch's dashboard links a report to the errors your
server had while that screen showed.

`CatchDev.traceparent()` returns the value of a `traceparent` header, such as
`00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01`: the trace id of the screen that is
showing, and a new span id each time. Set it on each request to your server:

```swift
var request = URLRequest(url: URL(string: "https://api.example.com/cart")!)
request.setValue(CatchDev.traceparent(), forHTTPHeaderField: "traceparent")
let (data, response) = try await URLSession.shared.data(for: request)
```

If your app builds its requests in one place, such as a client that every call to your API goes
through, set the header there, on each request as it is made. Not in a `URLSessionConfiguration`'s
`httpAdditionalHeaders`: those are fixed when the session is made, so every request would carry the
same trace.

On your server, Catch's server SDKs read the header, and so does OpenTelemetry: the errors they
send to Catch carry its trace id.

The flags at the end say whether the trace is sampled. `traceparent()` sends `01`, sampled.
`CatchDev.traceparent(sampled: false)` sends `00`, and tracing on your server that follows the
caller's choice, as OpenTelemetry's default sampler does, then doesn't record the trace.

A new trace starts each time the trail of visited screens adds a screen (see
[Screen name & breadcrumbs](#screen-name--breadcrumbs)), except the first screen after `start` or
`reset()`, and when you call `reset()`. A screen the trail leaves out, such as the same screen again
or the reporter, starts none. A sheet that your app
makes anew each time it opens is a new visit each time. A view controller that your app keeps and
presents again, with no other screen added in between, is the same screen: it keeps its trace. With
`isAutomaticBreadcrumbsEnabled = false`, only the screens you name start one.

A screen doesn't appear again when what was presented over it closes, if that left it in the window:
a page or form sheet, a popover, a presentation `.overFullScreen` or `.overCurrentContext`, most
custom presentations (bottom sheets among them), and SwiftUI's `sheet`, `popover` and
`fullScreenCover`. The trail records the screen under it again only when what closed is named with
`catchdevScreen`, and the screen under it with `catchdevScreen` or `setScreen`. Otherwise that
screen's requests and reports carry the trace of what closed until the next screen, or until
something that fills the window closes over it, such as the reporter: the screen then appears again,
and the trail records it.

The trail adds a screen a turn of the main queue after it appears, and later for a SwiftUI view that
fades in. So the requests a screen makes as it appears, in `viewDidLoad`, `viewWillAppear(_:)` or
`viewDidAppear(_:)`, carry the trace of the screen before it, and so do most that SwiftUI's
`onAppear` and `task` make. A report's trail carries that screen's trace too, so Catch still links
the report to your server's errors from those requests. The first screen the trail adds after `start`
or `reset()` has no screen before it, so it starts no trace: it keeps the one there was, which those
requests carried. That trace started when your app first called CatchDev, usually with `start`, or
at `reset()`. So the requests your app made before its first screen appeared carry it too, such as
those it made while iOS ran it in the background before the user opened it.

With two windows side by side on an iPad, both have one trace: that of the screen the trail added
last, in either window.

`traceparent()` is safe from any thread, and works before `start`. In Objective-C:
`[CDVCatchDev traceparent]` and `[CDVCatchDev traceparentSampled:NO]`.

## Reliability & offline delivery

Submissions are durable. On **Send**, the report (and its screenshot) is written to an
on-disk outbox in Application Support *before* the upload is attempted, so it survives
being offline or the app being killed mid-send. The report carries a stable `reportId`
that the server dedupes on, so replaying a "sent-but-unacknowledged" report is safe.

The outbox is drained automatically when:
- the SDK starts (`start`),
- connectivity is restored (watched with `NWPathMonitor`), and
- the app returns to the foreground.

Delivered reports are removed; a report the server *rejects* (e.g. a bad key) is dropped
rather than retried forever; a report that can't be sent because the device is offline
stays queued. The outbox is bounded, so a long offline period can't grow it without limit.
(This is an in-process outbox — it uploads while the app is running, not while
suspended/terminated, which keeps the SDK self-contained with no host AppDelegate wiring
required.)

If the server answers that the app is sending too much (HTTP 429), the delivery stops there
and the reports stay queued. When the answer's `retry-after` header gives a number of seconds,
the SDK sends nothing more to that key and endpoint, attachments included, until they have
passed, even across a relaunch; without one, the next drain tries again. The wait is kept on
the device's clock and never holds more than about an hour from now, whatever the header
says: moving the clock while a wait runs can stretch it up to that, or end it early.

Attachments (screenshots, recordings, files) upload straight to storage. If an attachment
upload fails — for any reason, including a 4xx from storage — the report is still sent, so
it appears in the dashboard right away, and the attachment stays queued. Each drain of the
outbox retries it and re-sends the report under the same `reportId`; the server keeps the
attachments it already has and adds the rest. The SDK gives up on an attachment after at
least 5 failed attempts that reached the server **and** 7 days since the report was
submitted, or when the report reaches the 30-day limit below. It then logs a line saying so (even with debug logging off) and removes the
report from the outbox. An empty attachment (0 bytes), which the server never takes, is
dropped instead of retried, with a log line, and the report is sent without it.

A report waits for at most 30 days, counted from when it was submitted. A drain that reaches
the server and still can't deliver it after that removes it from the outbox, whatever state
it is in, and logs a line saying so (even with debug logging off). A report that can be
delivered is, however old it is: a drain only runs while your app does, and a user who opens
it again after five weeks doesn't lose what they wrote. A drain that can't reach the server
(offline, or the server is down) keeps the reports for the key it runs with, and removes only
expired ones queued under another key.

`onFeedbackSent` fires once per submission, with its final outcome: `.success(id)` when the
report and every attachment arrived, or
`.failure(CatchDevAttachmentsNotDelivered)` — carrying the report's `reportId` and how many
attachments are missing — when the SDK gave up on attachments. A report that was dropped
because it still could not be sent after 30 days fails with `CatchDevReportExpired`. A submission
still waiting in the outbox has no outcome yet.

While a report is being sent the reporter shows "Sending report…". As soon as the report is
saved to the outbox, that screen offers **Send in background**: the user can close the
reporter and keep using the app while the uploads finish. Every request has a time limit
(60 seconds without progress, 15 minutes in all), so a send on a bad connection ends and
the report stays queued for the next drain.

## Signing out and switching accounts

Call `CatchDev.reset()` when your user signs out:

```swift
func signOut() {
    CatchDev.reset()
    // ...
}
```

It clears the user set with `setUser` / `setUserEmail`, the metadata set with `setMetadata`,
the breadcrumb trail and the captured failed network calls, starts a new session id and a new
trace, and it deletes every report
waiting in the outbox before it returns. The deleted reports are not sent and
`onFeedbackSent` is not called for them; a request that is already in flight at that moment
may still complete. The SDK stays started with the same key, so the reporter keeps working
on your sign-in screen. Your screens keep the names you gave them, and the views you masked
stay masked. Objective-C:
`[CDVCatchDev reset];`.

It also closes the reporter if it is open, without an animation and without sending what is
in it, and drops a report the user left open to record the screen: the note and what was
attached go, a recording still running is stopped and deleted, and the reporter doesn't come
back for it. The next reporter opens empty. If your app has already shown a screen over the
reporter when it calls `reset()` (a sign-in, a "signed out" alert), that screen stays: the
reporter is emptied under it rather than closed with it. An annotate screen the user had open
stays too, without the screenshot, until they tap Done or Cancel. A reporter still sliding in
is emptied once it is in. One that was asked for before `reset()` and isn't up yet doesn't open,
even if it was asked for in the same turn of the main thread. If you present your sign-in screen
right after `reset()`, find the view controller to present it on as UIKit-aware lookups do,
skipping one that `isBeingDismissed`: UIKit can still list the closing reporter as presented for
a moment.

If your app uses a different access key (or endpoint) per account or environment, call
`start` again with the new one. A queued report is only ever sent with the key and endpoint
it was submitted under. Reports queued under another key stay in the outbox until the SDK
is started with that key again, and are removed once they are 30 days old (or by `reset()`).
So shipping a new key in an app update leaves the reports queued under the old one waiting
until they expire. The access key itself is not written to disk; the outbox stores its
SHA-256 to tell keys apart.

A report queued by version 0.1.3 or older has no key recorded. The first time a newer
version drains the outbox, such a report is tied to the key and endpoint in use then, and
sent with them.

## Network

- **HTTPS only.** The endpoint must be an `https` URL. Plain `http` is accepted only for a
  backend on the same device (`localhost`, `127.0.0.1`, `::1`), which covers a server on
  your Mac when you run in the Simulator. To test on a real device against a local backend,
  put it behind an `https` tunnel. If `start(apiKey:endpoint:)` is given any other endpoint,
  it logs the reason to the console (even with debug logging off) and the SDK is **not
  started**: the reporter does not open and nothing is sent. The upload URLs the API hands
  out for attachments are held to the same rule.
- **No redirects.** The SDK does not follow HTTP redirects, for API calls or uploads. A
  redirect counts as a failed request, and the report stays queued.
- **Its own `URLSession`.** The SDK does not use `URLSession.shared`. It sends no cookies
  and stores none.

## Masking views in screenshots

A screenshot shows whatever is on the screen. Mask the views that show what must not leave your
app in a report, such as messages, an account number or a card. The SDK paints an opaque block
over each masked view as it takes the screenshot, before your user or the annotate screen sees
it. Your user can't remove the block, and the image that is uploaded has the block in place of
the view.

**In UIKit**, mask the view when you create it:

```swift
override func viewDidLoad() {
    super.viewDidLoad()
    view.addSubview(messageList)
    CatchDev.mask(messageList)
}
```

`CatchDev.unmask(messageList)` shows the view in screenshots again. The SDK holds a masked view
weakly, so a view that is deallocated needs no `unmask`. Call both on the main thread. Called on
another thread, they take effect at once all the same, and with `isDebugLoggingEnabled` on, the
console says so.

**In SwiftUI**, use the `catchdevMask()` modifier:

```swift
MessageList(messages: messages)
    .catchdevMask()
```

`catchdevMask(false)` leaves the view in the screenshot, so the block can follow your state:
`.catchdevMask(isPrivate)`. The modifier changes nothing that your users see, tap or hear from
VoiceOver.

**In Objective-C**: `[CDVCatchDev maskView:self.messageList];` and
`[CDVCatchDev unmaskView:self.messageList];`.

### What a block covers

- In UIKit, the view, and what it draws outside its bounds when it doesn't clip to them: its
  subviews, a picture larger than an image view (as `.center` and `.scaleAspectFill` show one),
  the path of a `CAShapeLayer`, and shadows.
- In SwiftUI, the frame the view is laid out in. Where that frame meets the edge of the safe area,
  the block goes on to the edge of the window, because a `List` or a `ScrollView` draws its rows
  under the bars too. There the block covers the bars as well. `offset`, `scaleEffect` and
  `rotationEffect` move what is drawn and leave the frame where it is: write `catchdevMask()`
  before them, as in `.catchdevMask().offset(y: drag)`, and the block moves with the view.
- The view where the screen shows it while an animation moves it, resizes it or fades it out: in a
  navigation push or pop, in a sheet, and while it shrinks to nothing on its way out.
- A view that moves as the reporter opens: in an animation, a push, a pop or a sheet, in a scroll
  view that is scrolling, or moved by your own code in every frame. The screen can show a view that
  moves some frames behind where it is. So the reporter waits until every masked view has stayed
  where it is for a quarter of a second, and a second at most, before it takes its screenshot. The
  block covers wherever the view was in that quarter of a second: where it stopped, or its way in
  that time if it is still moving after a second. It waits as well for a view whose animation has
  not begun to move it yet, such as one with a delay. A view that an animation has left away from
  its frame is not waited for: one that has ended and is kept (`fillMode` of `.forwards` with
  `isRemovedOnCompletion` of `false`), or one that is paused. The block covers such a view where
  the screen shows it and where its frame puts it. A masked view that moves all the time, or an
  animation that repeats in what it draws outside its bounds, makes every report wait the whole
  second: mask a view around it that clips to its bounds and stays where it is instead. The rest of
  the screen goes on meanwhile, and the screenshot shows it as it is when it is taken.
- A view that your app hides, removes or moves as the reporter opens, such as in the action that
  calls `presentReporter()`: the screenshot is taken once the screen shows the change, two frames
  later at the earliest.
- All of the view, also a part that a scroll view, or another view that clips to its bounds, hides.
  Near such an edge, a block can reach over what is beside it, such as a bar.
- Only a view that is drawn. A view that is hidden or fully transparent, or is in a view that is,
  gets no block, unless the reporter saw it drawn in the last quarter of a second as it waited.
  The screenshot is of the key window, so a view in another window isn't in it.
- A view inside a masked view is covered with it, also when you unmask the inner view.
- A window that you mask, all of it.

### What a block doesn't cover

- **Titles.** A block hides pixels only. A report names the screen it was sent from, and the
  screens before it, by their titles: a view controller's `title`, the title in its navigation bar
  and its tab's, and `navigationTitle` in SwiftUI. When a title shows what you mask, name the
  screen yourself: `catchdevScreen(_:)` in SwiftUI, and in UIKit `CatchDevScreenNaming`, or
  `setScreen(_:)` called in `viewDidAppear` (see
  [Screen name & breadcrumbs](#screen-name--breadcrumbs)).
- **A copy of a view.** A snapshot of a view (`snapshotView(afterScreenUpdates:)`), such as a
  custom transition makes, a drag preview and a context menu's preview are views of their own, and
  aren't masked. Mask a copy that you make yourself, too.
- **A view that a UIKit transition hides or removes.** A transition with
  `UIView.transition(with:duration:options:animations:)`, such as a cross-dissolve or a flip, goes
  on showing a view that its animations hide or remove until it ends, and
  `transition(from:to:duration:options:)` shows the view that it takes away. That view has no block
  meanwhile, as it is hidden or gone, so a screenshot taken during the transition shows all of it.
  Mask the view that the transition runs on as well: the view you pass to `transition(with:)`, or
  the superview of the two views that `transition(from:to:)` swaps. That view stays on the screen,
  and its block covers all of it, the transition included.
- In SwiftUI, what is drawn outside the frame, such as a shadow. Mask a view around it that is as
  large as what it draws.
- On iOS 26 and later, the colour of a masked view that lies under a navigation bar, or under the
  top edge of a scroll view, where the system blurs what scrolls under it. The blur spreads the
  view's colour past its block, so the screenshot shows a soft tint of that colour beside the
  block, strongest within about 20 points of it. No shape, text or digit of the view can be made
  out in the tint.
- In UIKit, what a particle emitter (`CAEmitterLayer`) or a replicator layer (`CAReplicatorLayer`)
  draws outside the view. Mask a view around it that clips to its bounds (`clipsToBounds`), or set
  `clipsToBounds` on the view itself.
- A view inside a `drawingGroup()`. SwiftUI draws the group as one image, with no views in it for
  the SDK to find. Put `catchdevMask()` on the group instead: `.drawingGroup().catchdevMask()`.
- A view that is still moving a second after the reporter was asked for, and turns back at speed
  while the screenshot is taken, such as one that bounces. Taking a screenshot takes a few
  hundredths of a second. The block covers where the view was in the quarter of a second before,
  the way it went while the screenshot was taken, and as far as it goes in a frame of the screen
  around that, or in three while an animation moves it. A view that went further and came back in
  between can show beside its block.

**Screen recordings aren't masked.** A recording shows the screen as it is, masked views
included. In an app that shows what must not leave it, leave Record off, as it is by default
(`isScreenRecordingEnabled`). To send no screenshots at all, set
`CatchDev.isScreenshotAttachmentEnabled = false`.

## Privacy

Screenshots are taken on-device and can contain whatever is on screen (including
personal data), except the views you mask: see
[Masking views in screenshots](#masking-views-in-screenshots). They are uploaded only when the
user taps **Send**. Use `isShakeToReportEnabled = false` and `presentReporter()` if you want to
gate when the reporter can appear.

Before anyone sends a report, the SDK makes one kind of request by itself: it asks the server whether
the **Shake to Report** hint is on. It asks once a day after an answer, and after a request
that failed not again for an hour. The request carries your access key
and the SDK's version, and nothing about the device, the app or its user; the server sees the IP
address it comes from, as with any request. Turn it off with `isShakeHintEnabled = false` before
`start`: see [The Shake to Report hint](#the-shake-to-report-hint).

The reporter offers **Record**, a recording of the app's screen, only when the app turns it on
with `isScreenRecordingEnabled = true`. It is off by default. A recording is made on-device and,
like a screenshot, uploaded only when the user taps **Send**. Masked views are not hidden in a
recording.

Before sending, the user can cover parts of a screenshot with the annotate screen's hide
tool (the drop icon). It paints an opaque block: the pixels under it are replaced in the
image that is uploaded, not blurred, so what was there cannot be recovered from it.

Reports waiting in the outbox are stored in the app's Application Support directory,
excluded from backups, in files protected until the device is first unlocked after a
restart (`completeUntilFirstUserAuthentication`).

Screen names come from your app's titles, and from the names of its view controllers and
SwiftUI views. If a title can hold personal data, name that screen yourself: see
[Screen name & breadcrumbs](#screen-name--breadcrumbs). With
`isAutomaticBreadcrumbsEnabled = false` the trail holds only the screens you name, and a report
still names the screen it was sent from. The SDK declares screen names as product-interaction
data in its `PrivacyInfo.xcprivacy`.

A trace id is a random number drawn for each screen visit. It comes from nothing on the device and
nothing about the user. The SDK keeps the current one in memory only, and a report waiting in the
outbox keeps its own. It reaches your server only in the requests you add it to: see
[Linking reports to your server's errors](#linking-reports-to-your-servers-errors).

## Platform support

| Platform | Status |
|---|---|
| iOS / iPadOS 15+ | ✅ |
| macOS / tvOS / visionOS | ⏳ planned (manual `presentReporter()` only) |

## Development

```bash
swift build      # builds the Foundation-only core for the host (macOS)
swift test       # runs the core unit tests (requires Xcode for XCTest)
```

The UI layer (`Sources/CatchDev/UI/`) is gated behind `#if canImport(UIKit)` and is
exercised on the iOS Simulator in CI. See `Examples/` for a runnable sample app.

## Releasing

A release is a version bump. In one commit, change the version in its two places,
`Sources/CatchDev/SDKInfo.swift` (`version`) and the `from:` line under
[Installation](#installation), and add the version's entry at the top of
[CHANGELOG.md](CHANGELOG.md), headed `## X.Y.Z (YYYY-MM-DD)` with the day of the release in
UTC. Once CI passes on that commit on `main`, the Release workflow
(`.github/workflows/release.yml`) makes the tag. The tag is the whole release: the SDK ships
only through Swift Package Manager, so there is nothing else to publish. Before pushing the
tag, the workflow resolves it in a new package with `exact:` and builds it for the iOS
Simulator. Then it pushes the tag and resolves it again from GitHub. A change that leaves the
version alone releases nothing.

- The version must come next: after 0.1.10, that is 0.1.11, 0.2.0 or 1.0.0. To skip ahead on
  purpose, run the workflow by hand on `main` with `dry_run` off and `allow_version_jump` on.
- The workflow fails, and tags nothing, when the two places disagree, when the version isn't
  newer than the newest tag, or when the commit isn't on `main`.
- Don't tag by hand: a version that has a tag, `0.1.11` or `v0.1.11`, is skipped, unchecked.
- If a newer push cancels the bump's CI run, the newer commit's green run releases the version.
- GitHub doesn't let the workflow tag a commit whose `.github/workflows` files differ from
  `main`'s. If a newer commit changed them before the release ran, the run goes red and tags
  nothing; the next green run on `main` releases the version.
- A tag is never moved or deleted. To fix a release, release a new version.
- To see what a release would do: **Actions → Release → Run workflow** (a dry run unless you
  untick it), or `gh workflow run release.yml --ref <branch> -f dry_run=true`.

`scripts/release/test.sh` tests what the workflow decides, how it tags and how it checks a tag;
CI runs it.

## License

Apache-2.0 — see [LICENSE](LICENSE).
