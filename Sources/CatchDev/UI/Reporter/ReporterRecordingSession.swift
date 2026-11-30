#if canImport(UIKit)
import UIKit

/// Drives the Record flow, which must OUTLIVE the reporter: tapping Record dismisses the
/// reporter (so the host app is recordable), and the reporter is then deallocated — so the
/// recorder, the floating Stop control and the reporter's draft are owned here, by a singleton,
/// not by the reporter. On stop, the recording is added to the draft and the reporter is
/// re-presented restoring it.
///
/// ``discard()`` ends the flow wherever it is, for `CatchDev.reset()`: the draft goes with its
/// clip, a recording still running is stopped and its file deleted, and the reporter does not
/// come back. A sign-out must not leave one person's note waiting for the next.
final class ReporterRecordingSession {
    static let shared = ReporterRecordingSession()

    // Main thread only.
    private let recorder = ScreenRecorder()
    private var window: RecordingStopWindow?
    /// Watches the scene the Stop control is in (``showStopControl(for:in:)``).
    private var sceneObserver: NSObjectProtocol?

    /// Guards `draft` and `flow`. ``discard()`` runs on whatever thread `reset()` is called on,
    /// and what it drops must be gone when it returns, not after a hop to the main queue that a
    /// reporter reopening with the draft could beat.
    private let lock = NSLock()
    /// The reporter's form, held while the reporter is away for the recording.
    private var draft: ReporterRestoreState?
    /// Counts the Record flows. What comes back later (the recorder starting or stopping, the
    /// clip read off disk) belongs to the flow that asked for it, and does nothing once
    /// ``discard()`` has moved this on: an ended flow can't add its clip to a draft or bring the
    /// reporter back.
    private var flow = 0
    /// The flow from Record until it asks for the reporter back (or can't record, or is
    /// discarded). Meanwhile the reporter is away on purpose (``isInProgress``).
    private var activeFlow: Int?

    private init() {}

    var isAvailable: Bool { recorder.isAvailable }

    /// Whether the screen is being recorded: the Stop control is up. Main thread.
    var isRecording: Bool { window != nil }

    /// Whether a Record flow is under way: from Record until Stop has brought the reporter back.
    /// Nothing else may open the reporter meanwhile (`CatchDev.presentReporter`): a shake would
    /// reopen the draft without the recording, and the clip would have no draft to join.
    var isInProgress: Bool { withLock { activeFlow != nil } }

    /// The draft held for the reporter, left where it is. For tests.
    var heldDraft: ReporterRestoreState? { withLock { draft } }

    /// Hold `draft` and start the capture. `onStarted` fires only once recording is actually
    /// rolling (the caller dismisses the reporter there); `onUnavailable` fires if it can't
    /// start, so the caller can keep the reporter up and inform the user instead of leaving them
    /// on a dismissed-but-frozen screen, and nothing stays held. Main thread.
    ///
    /// When ``discard()`` ends the flow while the recorder is starting, whatever started is
    /// stopped again and neither callback fires: `reset()` has closed the reporter, or emptied it
    /// where it is, and nothing brings it back.
    ///
    /// `scene` is the reporter's own: the Stop control goes there, the scene the user is in,
    /// whether or not it is frontmost this moment. Without one there would be no way to stop the
    /// recording, so it doesn't start.
    func begin(
        holding draft: ReporterRestoreState,
        in scene: UIWindowScene?,
        onStarted: @escaping () -> Void,
        onUnavailable: @escaping () -> Void
    ) {
        guard recorder.isAvailable, let scene, scene.activationState != .unattached else {
            onUnavailable()
            return
        }
        let flow = withLock { () -> Int in
            self.draft = draft
            self.flow += 1
            self.activeFlow = self.flow
            return self.flow
        }
        recorder.startRecording { [weak scene] result in
            DispatchQueue.main.async {
                guard self.isCurrent(flow) else {
                    if case .success = result { self.stopRecordingAndDeleteIt() }
                    return
                }
                switch result {
                case .success:
                    // The scene went while recording started: undo the start, keep the reporter.
                    guard let scene, scene.activationState != .unattached else {
                        self.stopRecordingAndDeleteIt()
                        self.endFlow(flow, keepingDraft: false)
                        onUnavailable()
                        return
                    }
                    onStarted()
                    self.showStopControl(for: flow, in: scene)
                case .failure:
                    self.endFlow(flow, keepingDraft: false)
                    onUnavailable()
                }
            }
        }
    }

    /// Take the held draft, for the reporter that reopens with it.
    func takeDraft() -> ReporterRestoreState? {
        withLock {
            defer { draft = nil }
            return draft
        }
    }

    /// End the Record flow wherever it is, for `CatchDev.reset()`. The draft, and any clip in
    /// it, are gone when this returns, on any thread. The Stop control goes and a recording still
    /// running is stopped and its file deleted, on the main thread: at once when called there.
    func discard() {
        withLock {
            draft = nil
            flow += 1
            activeFlow = nil
        }
        if Thread.isMainThread {
            endRecording()
        } else {
            DispatchQueue.main.async { self.endRecording() }
        }
    }

    /// Hold `draft` as the Record flow does once its recording is in. A reporter that can't come
    /// back for it (no screen to present over) leaves it held like this. For tests.
    func holdForTesting(_ draft: ReporterRestoreState) {
        withLock { self.draft = draft }
    }

    private func showStopControl(for flow: Int, in scene: UIWindowScene) {
        let window = RecordingStopWindow()
        window.onStop = { [weak self] in self?.finish(flow) }
        window.show(in: scene)
        self.window = window
        // The scene can go while the screen is recorded: an iPad window the user closes, a scene
        // the system disconnects. The Stop control goes with it, and without this the flow would
        // never end: the reporter could not open again until `reset()`. End it then, keeping the
        // recording for the draft: the next reporter opens with both.
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification, object: scene, queue: .main
        ) { [weak self] _ in
            self?.finish(flow, reopen: false)
        }
    }

    /// Take the Stop control down, and stop watching its scene.
    private func removeStopControl() {
        window?.hide()
        window = nil
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
        sceneObserver = nil
    }

    /// The user tapped Stop: add the clip to the draft and bring the reporter back with both.
    /// Without `reopen` (the Stop control's scene went) the flow just ends, and the draft waits,
    /// with the clip, for the next reporter to open.
    private func finish(_ flow: Int, reopen: Bool = true) {
        removeStopControl()
        let end = {
            if reopen { self.reopenReporter(for: flow) } else { self.endFlow(flow, keepingDraft: true) }
        }
        recorder.stopRecording { result in
            guard case .success(let url) = result else {
                DispatchQueue.main.async(execute: end)
                return
            }
            // Read bounded and off the main queue: nothing limits how long the
            // user records, so a few minutes of 1080p is hundreds of megabytes
            // and reading it whole on the main thread hangs the host app.
            DispatchQueue.global(qos: .userInitiated).async {
                let cap = AttachmentLimits.maxRecordingBytes
                let declaredTooLarge = AttachmentLimits.declaredSize(of: url).map { $0 > cap } ?? false
                let data: Data? = declaredTooLarge
                    ? nil
                    : AttachmentLimits.readCapped(url: url, limit: cap + 1)
                try? FileManager.default.removeItem(at: url) // don't leak the temp .mp4

                DispatchQueue.main.async {
                    // Whatever happens to the clip, the draft survives: the reporter still
                    // reopens with the note intact, and says why the clip was dropped.
                    self.updateDraft(of: flow) { draft in
                        if let data, !data.isEmpty, data.count <= cap {
                            draft.attachments.append(PendingAttachment(
                                kind: .recording, data: data,
                                contentType: "video/mp4", filename: "recording.mp4"
                            ))
                        } else if data?.isEmpty == true {
                            // The server refuses to take an empty upload: it would wait in the
                            // outbox, retried for a week, and never arrive.
                            draft.droppedRecordingReason = ReporterViewController.emptyRecordingMessage
                        } else if data == nil, !declaredTooLarge {
                            // The file the recorder wrote couldn't be opened.
                            draft.droppedRecordingReason = ReporterViewController.unreadableRecordingMessage
                        } else {
                            draft.droppedRecordingReason =
                                "That recording is too large (max \(AttachmentLimits.humanReadable(cap))). Try a shorter one."
                        }
                    }
                    end()
                }
            }
        }
    }

    /// Bring the reporter back with the draft, unless ``discard()`` ended `flow`. The flow ends
    /// here: from now on the reporter may be opened by anything again.
    private func reopenReporter(for flow: Int) {
        let current = withLock { () -> Bool in
            guard flow == self.flow else { return false }
            activeFlow = nil
            return true
        }
        guard current else { return }
        CatchDev.shared.presentReporter(afterRecording: true)
    }

    /// End `flow`, if it is still the current one, without bringing the reporter back. With
    /// `keepingDraft` the draft stays held for the next reporter to open with.
    private func endFlow(_ flow: Int, keepingDraft: Bool) {
        withLock {
            guard flow == self.flow else { return }
            activeFlow = nil
            if !keepingDraft { draft = nil }
        }
    }

    /// For ``discard()``: take the Stop control down, stop the recorder and delete its file.
    private func endRecording() {
        guard window != nil else { return } // not recording: not started yet, or already stopping
        removeStopControl()
        stopRecordingAndDeleteIt()
    }

    private func stopRecordingAndDeleteIt() {
        recorder.stopRecording { result in
            if case .success(let url) = result { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func isCurrent(_ flow: Int) -> Bool {
        withLock { flow == self.flow }
    }

    /// Change the draft, if `flow` is still the current flow and its draft is still held.
    private func updateDraft(of flow: Int, _ change: (inout ReporterRestoreState) -> Void) {
        withLock {
            guard flow == self.flow, var draft = self.draft else { return }
            change(&draft)
            self.draft = draft
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
#endif
