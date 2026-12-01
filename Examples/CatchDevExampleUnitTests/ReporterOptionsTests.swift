import XCTest
@_spi(CatchDevTesting) import CatchDev

/// What an app's settings change in the reporter's form: `CatchDev.areas` decides what the
/// Area field offers (and with an empty list there is no field: an empty picker is worse than
/// none), and `CatchDev.isContactFieldEnabled` adds the Contact email field, which is off
/// unless the app asks for it.
final class ReporterOptionsTests: XCTestCase {
    private var window: UIWindow?
    private var savedAreas: [String] = []
    private var savedContactField = false
    private var savedScreenRecording = false

    override func setUp() {
        super.setUp()
        savedAreas = CatchDev.areas
        savedContactField = CatchDev.isContactFieldEnabled
        savedScreenRecording = CatchDev.isScreenRecordingEnabled
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        CatchDev.areas = savedAreas
        CatchDev.isContactFieldEnabled = savedContactField
        CatchDev.isScreenRecordingEnabled = savedScreenRecording
        super.tearDown()
    }

    /// A reporter on screen, built with the settings as they are now (it reads them once,
    /// when it is created).
    private func showReporter() -> UIViewController {
        let reporter = CatchDevReporterTesting.makeReporter(attachments: 0, screenshot: false)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = reporter
        window.makeKeyAndVisible()
        reporter.view.layoutIfNeeded()
        self.window = window
        return reporter
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let hit = find(id, in: subview) { return hit }
        }
        return nil
    }

    // MARK: - Areas

    func testTheAreaPickerOffersTheAppsOwnAreasInTheirOrder() throws {
        CatchDev.areas = ["Checkout", "Search", "Profile"]
        let reporter = showReporter()

        let field = try XCTUnwrap(
            find(CatchDevReporterAccessibility.area, in: reporter.view) as? UIButton, "no Area field"
        )
        field.sendActions(for: .touchUpInside)
        spin(until: { reporter.presentedViewController != nil })
        let sheet = try XCTUnwrap(reporter.presentedViewController, "tapping Area should open the picker")
        sheet.loadViewIfNeeded()

        let wheel = try XCTUnwrap(find(CatchDevReporterAccessibility.areaWheel, in: sheet.view) as? UIPickerView)
        let rows = (0..<wheel.numberOfRows(inComponent: 0)).map {
            wheel.delegate?.pickerView?(wheel, attributedTitleForRow: $0, forComponent: 0)?.string
        }
        XCTAssertEqual(rows, ["None", "Checkout", "Search", "Profile"])
    }

    func testWithNoAreasTheReporterHasNoAreaField() {
        CatchDev.areas = []
        let reporter = showReporter()
        XCTAssertNil(find(CatchDevReporterAccessibility.area, in: reporter.view))
        XCTAssertNotNil(find(CatchDevReporterAccessibility.message, in: reporter.view), "the rest of the form is there")
    }

    // MARK: - Record

    /// Record is off unless the app turns it on: until someone has run screen recording on a
    /// real iPhone, the reporter offers Screenshot and Attach, as Android's does.
    func testRecordIsNotOfferedUnlessTheAppTurnsItOn() {
        XCTAssertFalse(CatchDev.isScreenRecordingEnabled, "off is the default")
        let reporter = showReporter()
        XCTAssertNil(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view), "no Record tool")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.toolScreenshot, in: reporter.view))
        XCTAssertNotNil(find(CatchDevReporterAccessibility.toolAttach, in: reporter.view))
    }

    func testRecordIsOfferedOnceTheAppTurnsItOn() throws {
        CatchDev.isScreenRecordingEnabled = true
        let reporter = showReporter()
        let record = try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)
        XCTAssertTrue(record.isEnabled)
        XCTAssertFalse(record.isHidden)
    }

    /// The reporter reads the switch when it opens, as it does the contact field and the areas:
    /// a change shows the next time it opens, never as a tool appearing or vanishing under a
    /// finger.
    func testTheReporterReadsTheRecordSwitchWhenItOpens() {
        CatchDev.isScreenRecordingEnabled = false
        let first = showReporter()
        CatchDev.isScreenRecordingEnabled = true
        XCTAssertNil(find(CatchDevReporterAccessibility.toolRecord, in: first.view), "the open reporter keeps its tools")

        let next = showReporter()
        XCTAssertNotNil(find(CatchDevReporterAccessibility.toolRecord, in: next.view), "the next one offers Record")
    }

    // MARK: - Contact email

    func testTheContactFieldIsNotShownUnlessTheAppAsksForIt() {
        XCTAssertFalse(CatchDev.isContactFieldEnabled, "off is the default")
        let reporter = showReporter()
        XCTAssertNil(find(CatchDevReporterAccessibility.contact, in: reporter.view))
    }

    func testTheContactFieldIsShownOnceTheAppTurnsItOn() throws {
        CatchDev.isContactFieldEnabled = true
        let reporter = showReporter()
        let field = try XCTUnwrap(
            find(CatchDevReporterAccessibility.contact, in: reporter.view) as? UITextField, "no Contact email field"
        )
        XCTAssertEqual(field.keyboardType, .emailAddress)
        XCTAssertEqual(field.autocorrectionType, .no, "an address must not be autocorrected")
    }
}
