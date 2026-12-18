#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

/// Navigation container for the feedback reporter. Also a marker type so the SDK never
/// presents the reporter on top of itself. The reporter draws its own top bar, so the
/// navigation bar is hidden.
final class ReporterContainer: UINavigationController {
    /// Whether closing the reporter would take nothing of the host's along: nothing is shown
    /// over it, or only one of its own screens (an alert, the annotate screen, a picker) with
    /// nothing over that. A screen the host put on top (its sign-in, a "signed out" alert) is
    /// not the reporter's, and neither is anything shown over one of the reporter's own.
    var showsOnlyItsOwnScreensOnTop: Bool {
        // Asked of the reporter too: UIKit can make the reporter, not this container, the
        // presenter of what goes over it.
        guard let above = presentedViewController ?? reporter?.presentedViewController else { return true }
        return reporter?.isOwnPresentation(above) == true && above.presentedViewController == nil
    }

    var reporter: ReporterViewController? { viewControllers.first as? ReporterViewController }
}

/// The shake-to-report sheet: report-type tabs, a description, optional severity/area,
/// multiple attachments (screenshot/recording/file) with annotation, an auto-attached
/// diagnostics disclosure, and a sticky Send. Built in UIKit so it presents identically
/// from UIKit, SwiftUI and Objective-C hosts.
final class ReporterViewController: UIViewController {
    /// The capture of the app's screen when the reporter opened. `reset()` forgets it.
    private(set) var originalScreenshot: UIImage?
    /// The app wants the screen attached (``CatchDev/isScreenshotAttachmentEnabled``). When no
    /// screenshot could be attached, the reporter says so.
    private let screenshotWanted: Bool
    /// The screen couldn't be captured when this reporter (or the one it restores) opened.
    private var screenshotUnavailable = false
    /// The screen the reporter was opened on, which goes with the report. `reset()` forgets it.
    private var screenName: String?
    /// The trace that was current when the reporter opened (``CatchDev/traceparent()``), taken
    /// with the screenshot and the screen's name. It goes with the report: the trace moves on as
    /// soon as the app shows another screen. `reset()` forgets it.
    private var traceId: String?
    /// The draft this reporter restores, let go of once it is in the form. Its attachments, a
    /// recording included, are the form's: kept here, they outlived a removal and `reset()`.
    private var restoreState: ReporterRestoreState?
    private var reportId: String
    /// Whether the note's and the contact field's undo histories are to be forgotten when
    /// editing next begins. See ``forgetUndoHistory(of:)``.
    private var noteUndoIsStale = false
    private var contactUndoIsStale = false

    var onClose: (() -> Void)?
    private var closeNotified = false

    // Form state
    private var reportType: ReportType = .feedback
    private var drafts: [String: String] = [:]
    private var severity: Severity?
    private var area: String?
    private var attachments: [PendingAttachment] = []
    /// Picked files still being read off disk. They count toward the attachment limit, so a
    /// second pick made during a slow (iCloud) read can't take the report past it.
    private var fileReadsInFlight = 0
    /// Moved on by ``emptyForReset()``: work under way when the form was emptied (a file being
    /// read, a send) sees that the form it belonged to is gone, and drops its result.
    private var formGeneration = 0
    private var excluded: Set<DiagnosticID> = []
    private var isStartingRecording = false
    // Snapshot the global toggle once per presentation so `buildBody` (shows the field) and
    // `send` (reads it) always agree, even if a host flips the flag while the reporter is up.
    private let contactFieldEnabled = CatchDev.isContactFieldEnabled
    // Snapshotted for the same reason: `buildBody` decides whether the Area field exists, and
    // `presentAreaPicker` fills the wheel. A host mutating the list mid-presentation must not
    // leave a field whose picker has nothing in it.
    private let areas = CatchDev.areas
    // Read once, like the two above: whether this reporter offers Record. A reporter that comes
    // back from a recording is a new presentation and reads it again, so a recording the app
    // switched off mid-flow keeps its clip, and nothing offers another.
    private let screenRecordingEnabled = CatchDev.isScreenRecordingEnabled

    // Views
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let tabsView = SegmentedTabsView()
    private let descriptionTextView = UITextView()
    private let placeholderLabel = UILabel()
    private let severityView = SeverityView()
    private var severitySection: UIView!
    private let areaDropdown = AreaDropdownView()
    private lazy var attachmentsView = AttachmentsView(offersRecording: screenRecordingEnabled)
    private let contactField = UITextField()
    private let footerView = UIView()
    private let sendButton = UIButton(type: .system)
    /// Send's distance from the bottom. The keyboard handlers move it up so Send stays above
    /// the keyboard; the form scrolls in the space above the footer, so it shrinks to match.
    private var sendButtonBottom: NSLayoutConstraint?
    private static let sendButtonBottomPadding: CGFloat = 10

    private var sendingOverlay: UIView?
    /// The user left the "Sending report…" overlay with "Send in background". The send carries
    /// on; its outcome is no longer this screen's to show.
    private var leftWhileSending = false
    /// Why the recording the reporter came back from was dropped, to say once it is on screen.
    private var alertOnAppear: String?
    /// The last screen the reporter put over itself: an alert, the annotate screen, the area or
    /// file picker (``ReporterContainer/showsOnlyItsOwnScreensOnTop``).
    private weak var ownPresentation: UIViewController?

    init(screenshot: UIImage?, screenName: String? = nil, traceId: String? = nil, screenshotWanted: Bool = false) {
        self.originalScreenshot = screenshot
        self.screenshotWanted = screenshotWanted
        self.screenName = screenName
        self.traceId = traceId
        self.restoreState = nil
        self.reportId = UUID().uuidString.lowercased()
        super.init(nibName: nil, bundle: nil)
    }

    init(restoring state: ReporterRestoreState) {
        self.originalScreenshot = state.attachments.first(where: { $0.kind == .screenshot })?.thumbnail
        self.screenshotWanted = false
        self.screenName = state.screenName
        self.traceId = state.traceId
        self.restoreState = state
        self.reportId = state.reportId
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        notifyClose()
    }

    private func notifyClose() {
        guard !closeNotified else { return }
        closeNotified = true
        onClose?()
    }

    /// For `reset()` when the reporter can't be closed without taking the host's screens along:
    /// empty it where it is. The note on every tab, the choices made, the contact, the
    /// attachments, the capture of the screen, and the name and the trace of the screen it was
    /// opened on go, unsent, and a send under way is no longer this screen's to report. A report
    /// sent from the emptied form carries no trace: it is about no screen, and the trace current
    /// then is the next user's, linked to requests the report says nothing of. Done in place, not by
    /// putting another reporter in its stead: UIKit can keep a view controller that is
    /// presenting something (the app's alert) where it is.
    func emptyForReset() {
        formGeneration += 1
        drafts = [:]
        reportType = .feedback
        severity = nil
        area = nil
        excluded = []
        attachments = []
        fileReadsInFlight = 0
        originalScreenshot = nil
        screenshotUnavailable = false
        isStartingRecording = false
        leftWhileSending = false
        alertOnAppear = nil
        screenName = nil
        traceId = nil
        restoreState = nil
        reportId = UUID().uuidString.lowercased()
        // The annotate screen keeps its own copy of the screenshot. It can be open under one of
        // the app's screens, where it can't be closed: it lets go of the image instead.
        (ownPresentation as? AnnotateViewController)?.discardImage()
        guard isViewLoaded else { return }
        hideOverlay()
        setContact("")
        severityView.setSelected(nil)
        areaDropdown.setSelected(nil)
        attachmentsView.showsScreenshotUnavailable = false
        refreshForTab(animated: false)
        refreshAttachments()
    }

    /// Every screen the reporter shows over itself goes through here, so that `reset()` can tell
    /// its own screens from the host's.
    private func presentOwn(_ viewController: UIViewController) {
        ownPresentation = viewController
        present(viewController, animated: true)
    }

    func isOwnPresentation(_ viewController: UIViewController) -> Bool {
        viewController === ownPresentation
    }

    /// For tests (``CatchDevReporterTesting``).
    var openedOnScreen: String? { screenName }
    var openedInTrace: String? { traceId }
    var holdsRestoredDraft: Bool { restoreState != nil }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationController?.setNavigationBarHidden(true, animated: false)
        view.backgroundColor = ReporterTheme.bg

        buildTopBar()
        buildTabs()
        buildBody()
        buildFooter()
        observeKeyboard()

        if let restoreState {
            apply(restoreState)
            self.restoreState = nil
        } else {
            if let screenshot = originalScreenshot { seedScreenshot(screenshot) }
            // The capture failed (no window to draw, an incomplete snapshot, or an image that
            // couldn't be encoded). Say so, or the user takes the report to carry what they saw.
            // Decided once, here: a screenshot the user removes later is not a failed capture.
            screenshotUnavailable = screenshotWanted && !attachments.contains { $0.kind == .screenshot }
        }
        attachmentsView.showsScreenshotUnavailable = screenshotUnavailable
        refreshForTab(animated: false)
        refreshAttachments()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let message = alertOnAppear {
            alertOnAppear = nil
            presentAttachmentAlert(message)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || (navigationController?.isBeingDismissed ?? false) {
            notifyClose()
        }
    }

    /// Borders are `CGColor` snapshots of dynamic colours (see ``UIView/cdvSetBorder(_:width:)``),
    /// so they are the one thing that does NOT follow a light↔dark switch made while the
    /// reporter is open. Re-resolve them; every other colour updates itself.
    ///
    /// Resolved against **this view controller's** traits, never the subviews' own: when this
    /// callback fires, UIKit has updated the VC's `traitCollection` but not yet the view subtree's
    /// (they still report the appearance the user just left), so a per-view refresh writes the
    /// stale colour straight back — see ``UIView/cdvRefreshBorders(with:)``.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previous) else { return }
        view.cdvRefreshBorders(with: traitCollection)
        // Belt and braces: resolve once more after the current run-loop turn, when EVERY trait
        // environment in the hierarchy has settled on the new appearance. It makes the refresh
        // independent of who UIKit updates first (the pass above assumes the VC — which is what
        // it observably does), and it is ~30 layer writes with nothing else to do.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.view.cdvRefreshBorders(with: self.traitCollection)
        }
    }

    /// The reporter can be built (and its borders first resolved) before it is in a window — and
    /// a detached view inherits whatever traits happened to be current, not the window's. Resolve
    /// them once more now that the hierarchy is real, so a reporter opened in dark mode never
    /// shows a light border.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.cdvRefreshBorders(with: traitCollection)
    }

    // MARK: - Build UI

    private func buildTopBar() {
        let title = UILabel()
        title.text = "Send report"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = ReporterTheme.text

        let close = UIButton(type: .system)
        close.setImage(ReporterStyle.symbolImage("xmark", pointSize: 16, weight: .medium), for: .normal)
        close.tintColor = ReporterTheme.textSoft
        close.accessibilityIdentifier = CatchDevReporterAccessibility.close
        close.accessibilityLabel = "Close"
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        // A low-hugging spacer absorbs the slack so the close button sits at the trailing edge.
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bar = UIStackView(arrangedSubviews: [title, spacer, close])
        bar.axis = .horizontal
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        topBar = bar
    }
    private var topBar: UIStackView!

    private func buildTabs() {
        tabsView.translatesAutoresizingMaskIntoConstraints = false
        tabsView.onChange = { [weak self] type in self?.switchTab(to: type) }
        view.addSubview(tabsView)
        NSLayoutConstraint.activate([
            tabsView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            tabsView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            tabsView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
    }

    private func buildBody() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: 16, right: 16)
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: tabsView.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])

        contentStack.addArrangedSubview(makeDescriptionSection())
        severitySection = makeSeveritySection()
        contentStack.addArrangedSubview(severitySection)
        // A host that supplies no areas gets no Area field — an empty picker is worse than none.
        if !areas.isEmpty {
            contentStack.addArrangedSubview(makeAreaSection())
        }
        contentStack.addArrangedSubview(makeAttachmentsSection())
        if contactFieldEnabled {
            contentStack.addArrangedSubview(makeContactSection())
        }
    }

    private func makeDescriptionSection() -> UIView {
        let box = UIView()
        box.backgroundColor = ReporterTheme.fieldBg
        box.layer.cornerRadius = 13
        box.cdvSetBorder(ReporterTheme.border)

        descriptionTextView.backgroundColor = .clear
        descriptionTextView.font = .systemFont(ofSize: 16)
        descriptionTextView.textColor = ReporterTheme.text
        descriptionTextView.delegate = self
        descriptionTextView.translatesAutoresizingMaskIntoConstraints = false
        descriptionTextView.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        descriptionTextView.accessibilityIdentifier = CatchDevReporterAccessibility.message
        descriptionTextView.accessibilityLabel = "Description"
        box.addSubview(descriptionTextView)

        placeholderLabel.font = .systemFont(ofSize: 16)
        placeholderLabel.textColor = ReporterTheme.textFaint
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(placeholderLabel)

        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            descriptionTextView.topAnchor.constraint(equalTo: box.topAnchor),
            descriptionTextView.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            descriptionTextView.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            descriptionTextView.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            descriptionTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            placeholderLabel.topAnchor.constraint(equalTo: box.topAnchor, constant: 16),
            placeholderLabel.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
        ])

        return box
    }

    private func makeSeveritySection() -> UIView {
        severityView.onChange = { [weak self] value in self?.severity = value }
        let column = UIStackView(arrangedSubviews: [
            ReporterStyle.sectionLabel("How bad is this?", optional: true),
            severityView,
        ])
        column.axis = .vertical
        column.spacing = 9
        return column
    }

    private func makeAreaSection() -> UIView {
        areaDropdown.onChange = { [weak self] value in self?.area = value }
        areaDropdown.onOpen = { [weak self] in self?.presentAreaPicker() }
        let column = UIStackView(arrangedSubviews: [
            ReporterStyle.sectionLabel("Area", optional: true),
            areaDropdown,
        ])
        column.axis = .vertical
        column.spacing = 9
        return column
    }

    private func makeAttachmentsSection() -> UIView {
        attachmentsView.onScreenshot = { [weak self] in self?.annotatePrimaryScreenshot() }
        attachmentsView.onRecord = { [weak self] in self?.startRecording() }
        attachmentsView.onAttach = { [weak self] in self?.pickFile() }
        attachmentsView.onRemove = { [weak self] id in self?.removeAttachment(id) }
        attachmentsView.onAnnotate = { [weak self] id in self?.annotateAttachment(id) }
        let column = UIStackView(arrangedSubviews: [
            ReporterStyle.sectionLabel("Add more", optional: true),
            attachmentsView,
        ])
        column.axis = .vertical
        column.spacing = 9
        return column
    }

    private func makeContactSection() -> UIView {
        contactField.placeholder = "you@email.com"
        contactField.font = .systemFont(ofSize: 15)
        contactField.textColor = ReporterTheme.text
        contactField.backgroundColor = ReporterTheme.fieldBg
        contactField.layer.cornerRadius = 12
        contactField.cdvSetBorder(ReporterTheme.border)
        contactField.keyboardType = .emailAddress
        contactField.autocapitalizationType = .none
        contactField.autocorrectionType = .no
        contactField.accessibilityIdentifier = CatchDevReporterAccessibility.contact
        contactField.translatesAutoresizingMaskIntoConstraints = false
        contactField.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let inset = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        contactField.leftView = inset
        contactField.leftViewMode = .always
        contactField.addAction(UIAction { [weak self] _ in
            guard let self, self.contactUndoIsStale else { return }
            self.contactUndoIsStale = false
            self.contactField.undoManager?.removeAllActions()
        }, for: .editingDidBegin)

        let column = UIStackView(arrangedSubviews: [
            ReporterStyle.sectionLabel("Contact email", optional: true),
            contactField,
        ])
        column.axis = .vertical
        column.spacing = 9
        return column
    }

    private func buildFooter() {
        footerView.backgroundColor = ReporterTheme.bg
        footerView.translatesAutoresizingMaskIntoConstraints = false
        let separator = UIView()
        separator.backgroundColor = ReporterTheme.borderSoft
        separator.translatesAutoresizingMaskIntoConstraints = false

        var config = UIButton.Configuration.filled()
        config.title = "Send report"
        config.image = ReporterStyle.symbolImage("paperplane.fill", pointSize: 15)
        config.imagePadding = 9
        config.baseBackgroundColor = ReporterTheme.actionBg
        config.baseForegroundColor = ReporterTheme.actionFg
        config.cornerStyle = .large
        config.titleTextAttributesTransformer = .init { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15.5, weight: .semibold)
            return out
        }
        sendButton.configuration = config
        sendButton.accessibilityIdentifier = CatchDevReporterAccessibility.send
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .touchUpInside)

        view.addSubview(footerView)
        footerView.addSubview(separator)
        footerView.addSubview(sendButton)
        let sendBottom = sendButton.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Self.sendButtonBottomPadding
        )
        sendButtonBottom = sendBottom
        NSLayoutConstraint.activate([
            footerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            footerView.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            separator.topAnchor.constraint(equalTo: footerView.topAnchor),
            separator.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            sendButton.topAnchor.constraint(equalTo: footerView.topAnchor, constant: 12),
            sendButton.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            sendButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -16),
            sendBottom,
            sendButton.heightAnchor.constraint(equalToConstant: 52),
        ])
    }

    // MARK: - State sync

    private var currentDraft: String {
        get { drafts[reportType.rawValue] ?? "" }
        set { drafts[reportType.rawValue] = newValue }
    }

    private func switchTab(to type: ReportType) {
        currentDraft = descriptionTextView.text ?? ""
        reportType = type
        refreshForTab(animated: true)
    }

    /// Put `text` in the note from code: a tab switch, emptying, a restored draft.
    private func setNote(_ text: String) {
        descriptionTextView.text = text
        noteUndoIsStale = forgetUndoHistory(of: descriptionTextView)
    }

    private func setContact(_ text: String) {
        contactField.text = text
        contactUndoIsStale = forgetUndoHistory(of: contactField)
    }

    /// Code replaced `field`'s text: forget its undo history, which describes text that is gone.
    /// Undoing it (shake, a three-finger swipe, ⌘Z) threw NSRangeException and ended the app.
    /// A field being edited has it emptied in the undo manager it uses now, the one Undo asks.
    /// A field that isn't may answer `undoManager` with nil or another responder's (the app's
    /// to keep) and get its own back when editing begins: its own is emptied now if it is at
    /// hand, and again when editing begins. Returns whether that is still to do.
    private func forgetUndoHistory(of field: UIResponder) -> Bool {
        if field.isFirstResponder {
            field.undoManager?.removeAllActions()
            return false
        }
        if let manager = field.undoManager, manager !== field.next?.undoManager {
            manager.removeAllActions()
        }
        return true
    }

    private func refreshForTab(animated: Bool) {
        setNote(currentDraft)
        placeholderLabel.text = reportType == .bug
            ? "What happened? What did you expect?"
            : "What would make this better?"
        placeholderLabel.isHidden = !currentDraft.isEmpty
        tabsView.setSelected(reportType, animated: animated)
        let show = reportType == .bug
        UIView.animate(withDuration: animated ? 0.2 : 0) {
            self.severitySection.isHidden = !show
        }
    }

    private func presentAreaPicker() {
        descriptionTextView.resignFirstResponder()
        let picker = AreaPickerSheetViewController(
            areas: areas,
            selected: areaDropdown.selected,
            bottomInset: view.safeAreaInsets.bottom
        ) { [weak self] area in
            self?.areaDropdown.choose(area)
        }
        presentOwn(picker)
    }

    /// Whether the report already holds as many attachments as it can carry
    /// (``AttachmentLimits/maxPerReport``, the screenshot included).
    private var isAttachmentLimitReached: Bool {
        attachments.count + fileReadsInFlight >= AttachmentLimits.maxPerReport
    }

    private func refreshAttachments() {
        attachmentsView.setAttachments(attachments, limitReached: isAttachmentLimitReached)
    }

    // MARK: - Attachments

    private func seedScreenshot(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return }
        attachments.append(PendingAttachment(
            kind: .screenshot, data: data, contentType: "image/jpeg",
            filename: "screenshot.jpg", annotated: false, thumbnail: image
        ))
    }

    private func annotatePrimaryScreenshot() {
        if let index = attachments.firstIndex(where: { $0.kind == .screenshot }) {
            annotate(at: index)
        } else if let original = originalScreenshot, !isAttachmentLimitReached {
            seedScreenshot(original)
            refreshAttachments()
            if let index = attachments.firstIndex(where: { $0.kind == .screenshot }) { annotate(at: index) }
        }
    }

    private func annotateAttachment(_ id: String) {
        guard let index = attachments.firstIndex(where: { $0.id == id }),
              attachments[index].kind == .screenshot else { return }
        annotate(at: index)
    }

    private func annotate(at index: Int) {
        let image = attachments[index].thumbnail ?? UIImage()
        // By id: the form can be emptied (`reset()`) while the annotate screen is up.
        let id = attachments[index].id
        let annotator = AnnotateViewController(image: image, onDone: { [weak self] flattened in
            guard let self else { return }
            self.dismiss(animated: true)
            if let data = flattened.jpegData(compressionQuality: 0.8),
               let index = self.attachments.firstIndex(where: { $0.id == id }) {
                self.attachments[index].data = data
                self.attachments[index].thumbnail = flattened
                self.attachments[index].annotated = true
                self.refreshAttachments()
            }
        }, onCancel: { [weak self] in self?.dismiss(animated: true) })
        presentOwn(annotator)
    }

    private func removeAttachment(_ id: String) {
        attachments.removeAll { $0.id == id }
        refreshAttachments()
    }

    private func pickFile() {
        guard !isAttachmentLimitReached else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presentOwn(picker)
    }

    // MARK: - Send

    private func send() {
        let message = (descriptionTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            shake(descriptionTextView)
            descriptionTextView.becomeFirstResponder()
            return
        }
        view.endEditing(true)
        let contact = contactFieldEnabled ? contactField.text : nil
        // Hand the RAW bytes to the SDK: it persists the report + these blobs to the durable
        // outbox BEFORE any network call, then uploads and posts. Uploading here first would
        // fail offline before anything was saved — which is exactly the bug this replaces.
        let pending = attachments.map {
            PendingBlob(
                kind: $0.kind, data: $0.data, contentType: $0.contentType,
                filename: $0.filename, annotated: $0.annotated
            )
        }

        let overlay = showSendingOverlay()
        let generation = formGeneration

        // `submit` persists the report and every attachment's bytes to disk SYNCHRONOUSLY, on the
        // thread that calls it, before it returns — that is what makes a submission survive the
        // process dying (see the persist comment in `CatchDev.submit`). A screen recording is
        // 25–40 MB, so that write must not happen on the main thread: run it on a background
        // queue and come back to main for the UI. The reporter's "Sending report…" overlay is
        // already up, so there is nothing for the user to interact with while it lands.
        //
        // Mirrors the Android reporter, which submits on its `uploadExecutor` for the same reason.
        let submitState = (
            type: reportType,
            severity: reportType == .bug ? severity : nil,
            area: area,
            screenName: screenName,
            traceId: traceId,
            excluded: excluded,
            reportId: reportId
        )
        // Backgrounding the app the instant you tap Send (home gesture, an incoming call) is an
        // ordinary thing to do, and iOS will suspend — later jetsam — the process part-way through
        // the write. Hold an assertion across it so the entry lands whole. Taken here, on the main
        // thread, because that is where UIApplication may be touched.
        var assertion: UIBackgroundTaskIdentifier = .invalid
        let endAssertion = {
            guard assertion != .invalid else { return }
            UIApplication.shared.endBackgroundTask(assertion)
            assertion = .invalid
        }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "dev.catch.send") {
            // Expired: iOS wants the time back. Must end it or the host app is killed.
            DispatchQueue.main.async(execute: endAssertion)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak overlay] in
            CatchDev.shared.submit(
                message: message,
                imageData: nil,
                type: submitState.type,
                severity: submitState.severity,
                area: submitState.area,
                contactEmail: contact,
                pendingAttachments: pending,
                reportId: submitState.reportId,
                screenName: submitState.screenName,
                traceId: submitState.traceId,
                excludedDiagnostics: submitState.excluded,
                onPersisted: { [weak overlay] in
                    // On disk. The uploads that follow can take minutes, and the outbox finishes
                    // them with or without this screen, so stop making the user wait for them.
                    DispatchQueue.main.async { overlay?.allowSendingInBackground() }
                }
            ) { [weak self] result in
                DispatchQueue.main.async {
                    endAssertion()
                    guard let self, !self.leftWhileSending, self.formGeneration == generation else { return }
                    switch result {
                    case .success(.delivered(let id)):
                        self.showSuccess(reportId: id.isEmpty ? self.reportId : id, queued: false)
                    case .success(.attachmentsPending(let id)):
                        // The report is on the server; an attachment upload failed and stays
                        // queued for the next flush. Say so rather than imply it all arrived.
                        self.showSuccess(reportId: id, queued: false, attachmentsPending: true)
                    case .success(.queued(let id)):
                        // Durably saved, just not sent yet — a success, not an error. Distinguish
                        // "you're offline" from "the server was briefly unreachable" by the device's
                        // current reachability, so we don't claim offline to an online user.
                        self.showSuccess(reportId: id, queued: true, offline: CatchDev.shared.isCurrentlyOffline())
                    case .failure(let error):
                        self.hideOverlay()
                        self.presentError(error)
                    }
                }
            }
        }
    }

    /// Cover the reporter with the "Sending report…" overlay, wired so that its "Send in
    /// background" button closes the reporter.
    @discardableResult
    fileprivate func showSendingOverlay() -> SendingOverlayView {
        let overlay = SendingOverlayView(steps: [
            "Bundling breadcrumbs", "Attaching context", "Uploading attachments", "Posting to Catch",
        ])
        overlay.onSendInBackground = { [weak self] in
            self?.leftWhileSending = true
            self?.dismiss(animated: true)
        }
        showOverlay(overlay)
        return overlay
    }

    private func showSuccess(
        reportId: String, queued: Bool, offline: Bool = false, attachmentsPending: Bool = false
    ) {
        let success = SuccessOverlayView(
            type: reportType, reportId: reportId, queued: queued, offline: offline,
            attachmentsPending: attachmentsPending
        )
        success.onDone = { [weak self] in self?.dismiss(animated: true) }
        showOverlay(success)
    }

    private func showOverlay(_ overlay: UIView) {
        sendingOverlay?.removeFromSuperview()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        sendingOverlay = overlay
    }

    private func hideOverlay() {
        sendingOverlay?.removeFromSuperview()
        sendingOverlay = nil
    }

    private func presentError(_ error: Error) {
        var title = "Couldn’t send report"
        let message: String
        switch error {
        case is CatchDevAttachmentsNotDelivered:
            // The report itself landed; Send again re-uploads under the same report id.
            title = "Attachments not sent"
            message = "Your report was sent, but its attachments couldn’t be uploaded. Send again to retry them."
        case CatchDevError.transport:
            message = "Couldn’t reach the server. Check your connection and try again."
        case CatchDevError.server(let status) where status == 401 || status == 403:
            message = "Feedback isn’t set up correctly for this app. Please contact the developer."
        default:
            message = "Something went wrong. Please try again."
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOwn(alert)
    }

    // MARK: - Record

    private func startRecording() {
        // Debounce: the reporter stays up during ReplayKit's async start, so a second tap
        // could double-start the recorder (→ two Stop pills, or a lost draft when the second
        // start fails and drops the held draft mid-recording). And never without the app's
        // say-so: with Record off there is no button, so nothing should reach here.
        guard screenRecordingEnabled, !isStartingRecording, !isAttachmentLimitReached else { return }
        isStartingRecording = true
        currentDraft = descriptionTextView.text ?? ""
        let draft = ReporterRestoreState(
            drafts: drafts, tab: reportType, severity: severity, area: area,
            contact: contactField.text ?? "", excluded: excluded,
            attachments: attachments, screenName: screenName, traceId: traceId, reportId: reportId,
            droppedRecordingReason: nil, screenshotUnavailable: screenshotUnavailable
        )
        // Only tear the reporter down once recording is actually rolling. If it can't start
        // (Simulator, denied permission, ReplayKit error), keep the reporter up and tell the
        // user — never leave them dismissed-but-frozen. The reporter deallocates on dismiss,
        // so the recording flow, and the draft it comes back to, are owned by a surviving
        // singleton.
        ReporterRecordingSession.shared.begin(
            holding: draft,
            in: view.window?.windowScene,
            onStarted: { [weak self] in self?.dismiss(animated: true) },
            onUnavailable: { [weak self] in
                self?.isStartingRecording = false // let the user try again
                self?.presentRecordingUnavailable()
            }
        )
    }

    private func presentRecordingUnavailable() {
        let alert = UIAlertController(
            title: "Recording unavailable",
            message: "Screen recording isn’t available on this device.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOwn(alert)
    }

    private func apply(_ state: ReporterRestoreState) {
        drafts = state.drafts
        reportType = state.tab
        severity = state.severity
        area = state.area
        attachments = state.attachments
        excluded = state.excluded
        setContact(state.contact)
        severityView.setSelected(state.severity)
        areaDropdown.setSelected(state.area)
        screenshotUnavailable = state.screenshotUnavailable
        // Shown once the reporter is on screen (`viewDidAppear`): the draft survived, only the
        // clip was dropped. Not one main-queue turn after `viewDidLoad`, when the reporter is
        // still being presented and UIKit refuses to present anything over it.
        alertOnAppear = state.droppedRecordingReason
    }

    // MARK: - Keyboard

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil
        )
    }

    /// Lifts the footer, and Send with it, above the keyboard. Before 0.1.4 only the form's
    /// inset changed, so the keyboard covered Send and a user had to swipe the form down to
    /// reach it.
    @objc private func keyboardWillChange(_ note: Notification) {
        guard let info = note.userInfo,
              let frame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let screen = view.window?.windowScene?.screen else { return }
        // A floating or undocked keyboard (iPad) doesn't reach the bottom of the screen and
        // covers nothing the footer can get out from under, so the footer stays put.
        let docked = frame.maxY >= screen.bounds.maxY - 1
        let keyboard = view.convert(frame, from: screen.coordinateSpace)
        let overlap = docked ? max(0, view.bounds.maxY - keyboard.minY) : 0
        moveFooter(aboveKeyboardOverlap: overlap, info: info)
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        moveFooter(aboveKeyboardOverlap: 0, info: note.userInfo ?? [:])
    }

    private func moveFooter(aboveKeyboardOverlap overlap: CGFloat, info: [AnyHashable: Any]) {
        // The safe-area inset the button already clears sits under the keyboard too.
        let lift = max(0, overlap - view.safeAreaInsets.bottom)
        let constant = -(Self.sendButtonBottomPadding + lift)
        guard let sendButtonBottom, sendButtonBottom.constant != constant else { return }
        sendButtonBottom.constant = constant
        let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
            ?? UIView.AnimationCurve.easeInOut.rawValue
        guard duration > 0, view.window != nil else {
            view.layoutIfNeeded()
            return
        }
        UIView.animate(
            withDuration: duration, delay: 0,
            options: [UIView.AnimationOptions(rawValue: UInt(curve) << 16), .beginFromCurrentState],
            animations: { self.view.layoutIfNeeded() }
        )
    }

    private func shake(_ target: UIView) {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [-8, 8, -6, 6, -3, 3, 0]
        animation.duration = 0.4
        target.layer.add(animation, forKey: "cdv.shake")
    }
}

extension ReporterViewController: UITextViewDelegate {
    func textViewDidBeginEditing(_ textView: UITextView) {
        guard noteUndoIsStale else { return }
        noteUndoIsStale = false
        textView.undoManager?.removeAllActions()
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty
    }

    /// Stops at the backend's limit (``FeedbackReport/maxMessageLength``); a paste that would
    /// go over is cut to fit, so the user sees what will be sent.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = (textView.text ?? "") as NSString
        let room = FeedbackReport.maxMessageLength - (current.length - range.length)
        if (text as NSString).length <= room { return true }
        guard room > 0 else { return false }
        var fitted = ""
        var length = 0
        for character in text {
            let size = character.utf16.count
            if length + size > room { break }
            fitted.append(character)
            length += size
        }
        guard !fitted.isEmpty, let target = textView.textRange(for: range) else { return false }
        textView.replace(target, withText: fitted)
        return false
    }
}

private extension UITextView {
    func textRange(for range: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length) else { return nil }
        return textRange(from: start, to: end)
    }
}

extension ReporterViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let cap = AttachmentLimits.maxFileBytes
        let contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        let filename = url.lastPathComponent

        // Reject on the declared size first, so an oversized pick costs no bytes.
        let scopedForSize = url.startAccessingSecurityScopedResource()
        let declared = AttachmentLimits.declaredSize(of: url)
        if scopedForSize { url.stopAccessingSecurityScopedResource() }
        if let declared, declared > cap {
            showAttachmentTooLarge(cap: cap)
            return
        }

        // Read off the main thread and bounded: the picker allows any item, and
        // an un-materialised iCloud file blocks on a network fetch. Reading one
        // byte past the cap is what detects a file whose declared size lied.
        // Until it lands, the read holds its place toward the attachment limit.
        fileReadsInFlight += 1
        refreshAttachments()
        let generation = formGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            let data = AttachmentLimits.readCapped(url: url, limit: cap + 1)
            if scoped { url.stopAccessingSecurityScopedResource() }

            DispatchQueue.main.async {
                guard let self, self.formGeneration == generation else { return }
                self.fileReadsInFlight -= 1
                defer { self.refreshAttachments() }
                guard let data else {
                    self.showAttachmentUnreadable()
                    return
                }
                // The server refuses to take an empty upload, so an empty file would wait in the
                // outbox, retried for a week, and never arrive.
                guard !data.isEmpty else {
                    self.presentAttachmentAlert(Self.emptyFileMessage)
                    return
                }
                guard data.count <= cap else {
                    self.showAttachmentTooLarge(cap: cap)
                    return
                }
                self.attachments.append(PendingAttachment(
                    kind: .file, data: data, contentType: contentType, filename: filename
                ))
            }
        }
    }

    private func showAttachmentTooLarge(cap: Int) {
        presentAttachmentAlert(
            "That file is too large (max \(AttachmentLimits.humanReadable(cap)))."
        )
    }

    private func showAttachmentUnreadable() {
        presentAttachmentAlert("That file couldn’t be read. Try a different one.")
    }

    static let emptyFileMessage = "That file is empty. Try a different one."
    static let emptyRecordingMessage = "That recording is empty. Try recording again."
    static let unreadableRecordingMessage = "That recording couldn’t be read. Try recording again."

    private func presentAttachmentAlert(_ message: String) {
        let alert = UIAlertController(
            title: "Couldn’t attach", message: message, preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOwn(alert)
    }
}

/// Test seam for the app-hosted unit tests: the package's own `swift test` target is
/// Foundation-only (macOS) and cannot see UIKit, so the reporter's attachment limit is only
/// reachable from the example app's unit tests.
@_spi(CatchDevTesting)
public enum CatchDevReporterTesting {
    /// A reporter reopened with `count` attachments, as after a recording: a screenshot first
    /// when `screenshot` is set, then files.
    public static func makeReporter(attachments count: Int, screenshot: Bool) -> UIViewController {
        let attachments = (0..<count).map { index in
            screenshot && index == 0
                ? PendingAttachment(
                    kind: .screenshot, data: Data([0xFF, 0xD8]), contentType: "image/jpeg",
                    filename: "screenshot.jpg", thumbnail: UIImage()
                )
                : PendingAttachment(
                    kind: .file, data: Data([UInt8(index)]), contentType: "text/plain",
                    filename: "file-\(index).txt"
                )
        }
        return ReporterViewController(restoring: ReporterRestoreState(
            drafts: [:], tab: .feedback, severity: nil, area: nil, contact: "", excluded: [],
            attachments: attachments, screenName: nil, reportId: "reporter-testing",
            droppedRecordingReason: nil
        ))
    }

    /// Hand `reporter` (from ``makeReporter(attachments:screenshot:)``) a file, as the document
    /// picker does. Its bytes are read in the background, as for a real pick.
    public static func pick(_ url: URL, in reporter: UIViewController) {
        (reporter as? ReporterViewController)?.documentPicker(
            UIDocumentPickerViewController(forOpeningContentTypes: [.item]), didPickDocumentsAt: [url]
        )
    }

    /// Put `reporter` behind its "Sending report…" overlay, as tapping Send does, without
    /// sending anything. With `persisted`, the report counts as safely in the outbox, which is
    /// when the reporter lets its user leave.
    public static func showSending(in reporter: UIViewController, persisted: Bool) {
        let overlay = (reporter as? ReporterViewController)?.showSendingOverlay()
        if persisted { overlay?.allowSendingInBackground() }
    }

    /// Record without ReplayKit, which the simulator lacks, as the example app does under
    /// `-CatchDevUITest`: recording starts at once and stops with a small stand-in file.
    public static var stubsScreenRecording: Bool {
        get { ScreenRecorder.isStubbedForTesting }
        set { ScreenRecorder.isStubbedForTesting = newValue }
    }

    /// The stand-in recording (``stubsScreenRecording``) comes out empty: 0 bytes.
    public static var stubRecordsNothing: Bool {
        get { ScreenRecorder.stubRecordsNothing }
        set { ScreenRecorder.stubRecordsNothing = newValue }
    }

    /// The stand-in recorder (``stubsScreenRecording``) hands back a file that can't be read.
    public static var stubRecordingCannotBeRead: Bool {
        get { ScreenRecorder.stubRecordingCannotBeRead }
        set { ScreenRecorder.stubRecordingCannotBeRead = newValue }
    }

    /// The name of the screen `reporter` was opened on, which goes with the report it sends.
    public static func screenName(of reporter: UIViewController) -> String? {
        reporterViewController(reporter)?.openedOnScreen
    }

    /// The trace that was current when `reporter` opened, which goes with the report it sends.
    public static func traceId(of reporter: UIViewController) -> String? {
        reporterViewController(reporter)?.openedInTrace
    }

    /// The names of the screens in the breadcrumb trail, oldest first.
    public static var breadcrumbs: [String] { CatchDev.shared.breadcrumbScreens }

    /// Whether `reporter` still holds the draft it was restored from.
    public static func holdsRestoredDraft(_ reporter: UIViewController) -> Bool {
        reporterViewController(reporter)?.holdsRestoredDraft ?? false
    }

    private static func reporterViewController(_ viewController: UIViewController) -> ReporterViewController? {
        (viewController as? ReporterViewController)
            ?? ((viewController as? UINavigationController)?.viewControllers.first as? ReporterViewController)
    }

    /// Every screen capture fails: drawing the window reports that part of the screen couldn't
    /// be drawn, as `drawHierarchy` does.
    public static var screenshotsFail: Bool {
        get { ScreenshotCapturer.failsForTesting }
        set { ScreenshotCapturer.failsForTesting = newValue }
    }

    /// How long the Shake to Report hint rests once it is in, in seconds (3.26 as shipped), so
    /// that a UI test can turn the device while it is there.
    public static var shakeHintStay: TimeInterval {
        get { ShakeHintPresenter.shared.stay }
        set { ShakeHintPresenter.shared.stay = newValue }
    }

    /// The screenshot the reporter would attach now, or `nil` when the screen couldn't be
    /// captured.
    public static func captureScreen() -> UIImage? {
        ScreenshotCapturer.capture()
    }

    /// The screenshot the reporter takes as it opens, in `done` on the main thread: a few frames
    /// of the screen from now, and once the masked views have stopped moving, a second at most.
    public static func captureScreenOnceShown(_ done: @escaping (UIImage?) -> Void) {
        ScreenshotCapturer.captureOnceShown(done)
    }

    /// Whether the Record flow is recording the screen: its Stop control is up.
    public static var isRecordingScreen: Bool { ReporterRecordingSession.shared.isRecording }

    /// Whether a Record flow is under way, from Record until the reporter is asked back. Nothing
    /// else opens the reporter meanwhile.
    public static var isRecordFlowInProgress: Bool { ReporterRecordingSession.shared.isInProgress }

    /// The note in the draft the Record flow holds for the reporter (the text on the tab it was
    /// left on), or `nil` when it holds none.
    public static var heldDraftNote: String? {
        ReporterRecordingSession.shared.heldDraft.map { $0.drafts[$0.tab.rawValue] ?? "" }
    }

    /// Have the Record flow hold a draft with `note`, a screenshot and the recording
    /// `recording`, as it does once a recording is in and the reporter hasn't come back for it.
    public static func holdDraft(note: String, recording: Data) {
        ReporterRecordingSession.shared.holdForTesting(ReporterRestoreState(
            drafts: [ReportType.feedback.rawValue: note], tab: .feedback, severity: nil, area: nil,
            contact: "", excluded: [],
            attachments: [
                PendingAttachment(
                    kind: .screenshot, data: Data([0xFF, 0xD8]), contentType: "image/jpeg",
                    filename: "screenshot.jpg", thumbnail: UIImage()
                ),
                PendingAttachment(
                    kind: .recording, data: recording, contentType: "video/mp4", filename: "recording.mp4"
                ),
            ],
            screenName: nil, reportId: "reporter-testing", droppedRecordingReason: nil
        ))
    }
}
#endif
