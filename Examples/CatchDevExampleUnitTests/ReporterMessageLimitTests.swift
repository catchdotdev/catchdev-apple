import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The backend takes a description of at most 5,000 UTF-16 units and answers a longer one
/// with a 400, which the SDK treats as final: the report is dropped. So the field itself
/// stops at the limit, and a paste that would go over is cut to what fits, where the user
/// can see it before sending.
final class ReporterMessageLimitTests: XCTestCase {
    private let limit = 5_000
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// The description field of a reporter that is on screen.
    private func descriptionField() throws -> UITextView {
        let reporter = CatchDevReporterTesting.makeReporter(attachments: 0, screenshot: false)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = reporter
        window.makeKeyAndVisible()
        reporter.view.layoutIfNeeded()
        self.window = window
        return try XCTUnwrap(
            find(CatchDevReporterAccessibility.message, in: reporter.view) as? UITextView, "no description field"
        )
    }

    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let hit = find(id, in: subview) { return hit }
        }
        return nil
    }

    /// What UIKit asks the field's delegate before it inserts `text` at the end.
    private func insert(_ text: String, into field: UITextView) throws -> Bool {
        let delegate = try XCTUnwrap(field.delegate, "the description field has no delegate")
        let end = NSRange(location: (field.text as NSString).length, length: 0)
        return try XCTUnwrap(delegate.textView?(field, shouldChangeTextIn: end, replacementText: text))
    }

    private func length(of field: UITextView) -> Int {
        (field.text as NSString).length
    }

    func testAPasteLongerThanTheLimitIsCutToWhatFits() throws {
        let field = try descriptionField()
        field.text = "Steps: "

        let allowed = try insert(String(repeating: "a", count: 6_000), into: field)

        XCTAssertFalse(allowed, "the reporter inserts the part that fits itself")
        XCTAssertEqual(length(of: field), limit)
        XCTAssertTrue(field.text.hasPrefix("Steps: aaa"), "what was there stays, and the paste follows it")
    }

    func testNothingMoreCanBeTypedAtTheLimit() throws {
        let field = try descriptionField()
        field.text = String(repeating: "a", count: limit)

        XCTAssertFalse(try insert("b", into: field))
        XCTAssertEqual(field.text, String(repeating: "a", count: limit))
    }

    /// An emoji is two or more UTF-16 units. With room for one, it is left out whole rather
    /// than cut in half.
    func testACharacterThatDoesNotFitWholeIsLeftOut() throws {
        let field = try descriptionField()
        field.text = String(repeating: "a", count: limit - 1)

        XCTAssertFalse(try insert("👍", into: field))
        XCTAssertEqual(field.text, String(repeating: "a", count: limit - 1))
    }

    func testTextThatFitsIsLeftToUIKit() throws {
        let field = try descriptionField()
        field.text = String(repeating: "a", count: limit - 10)

        XCTAssertTrue(try insert("0123456789", into: field), "exactly at the limit is still allowed")
    }
}
