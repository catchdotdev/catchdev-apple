import XCTest
@testable import CatchDev

final class BreadcrumbTrailTests: XCTestCase {
    private func crumb(_ name: String) -> Breadcrumb {
        Breadcrumb(screen: name, time: "t-\(name)")
    }

    func testRecordsInChronologicalOrderBelowCapacity() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("A"))
        trail.record(crumb("B"))
        trail.record(crumb("C"))
        XCTAssertEqual(trail.snapshot().map(\.screen), ["A", "B", "C"])
    }

    func testBoundsToCapacityDroppingOldest() {
        var trail = BreadcrumbTrail(capacity: 3)
        ["A", "B", "C", "D", "E"].forEach { trail.record(crumb($0)) }
        XCTAssertEqual(trail.snapshot().count, 3)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["C", "D", "E"])
    }

    func testCapacityZeroRecordsNothing() {
        var trail = BreadcrumbTrail(capacity: 0)
        trail.record(crumb("A"))
        XCTAssertTrue(trail.snapshot().isEmpty)
    }

    func testNegativeCapacityClampsToZero() {
        var trail = BreadcrumbTrail(capacity: -5)
        XCTAssertEqual(trail.capacity, 0)
        trail.record(crumb("A"))
        XCTAssertTrue(trail.snapshot().isEmpty)
    }

    func testCapacityOfOneKeepsOnlyTheMostRecent() {
        var trail = BreadcrumbTrail(capacity: 1)
        ["A", "B", "C"].forEach { trail.record(crumb($0)) }
        XCTAssertEqual(trail.snapshot().map(\.screen), ["C"])
    }

    func testRepeatedScreenNamesAreAllKeptInOrder() {
        var trail = BreadcrumbTrail(capacity: 5)
        ["Home", "Detail", "Home"].forEach { trail.record(crumb($0)) }
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Home", "Detail", "Home"])
    }

    // MARK: - One screen, twice in a row

    /// What the crumbs are about: any two objects will do for two view controllers.
    private let home = NSObject()
    private let detail = NSObject()

    func testTheSameScreenUnderTheSameNameIsNotAddedTwiceInARow() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Home"), of: home)
        trail.record(crumb("Home"), of: home)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Home"])
    }

    func testAScreenIsAddedAgainUnderANewName() {
        var trail = BreadcrumbTrail(capacity: 5)
        ["Fights", "Profile", "Fights"].forEach { trail.record(crumb($0), of: home) }
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Fights", "Profile", "Fights"])
    }

    func testAScreenIsAddedAgainAfterAnother() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Home"), of: home)
        trail.record(crumb("Detail"), of: detail)
        trail.record(crumb("Home"), of: home)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Home", "Detail", "Home"])
    }

    /// A category inside a category: two screens, though both are called "Category".
    func testTwoScreensWithOneNameAreBothAdded() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Category"), of: home)
        trail.record(crumb("Category"), of: detail)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Category", "Category"])
    }

    /// A name around tabs that changed a moment before the tab did: one of both, and one screen.
    func testOneNameGivenToTwoInARowIsAddedOnce() {
        let given = NSObject()
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Round 1"), of: home, given: given)
        trail.record(crumb("Round 1"), of: detail, given: given)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Round 1"])
    }

    /// A sheet closed and opened again is a new view controller, which the allocator often puts
    /// where the closed one was. Taken by its address, it was the same screen, and its visit was
    /// left out with the trace of the first.
    func testAScreenOpenedAgainAfterItWentIsAddedAgain() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Cart"), of: home)
        var closed: NSObject? = NSObject()
        trail.record(crumb("Filters"), of: closed)
        let firstVisit = trail.traceId
        closed = nil

        XCTAssertTrue(trail.record(crumb("Filters"), of: NSObject()), "opened again")
        XCTAssertNotEqual(trail.traceId, firstVisit)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Cart", "Filters", "Filters"])
    }

    /// The same for a name: `setScreen` and `catchdevScreen` give a screen a new one each time.
    func testANameGivenAgainAfterTheFirstWentIsAddedAgain() {
        var trail = BreadcrumbTrail(capacity: 5)
        var first: NSObject? = NSObject()
        trail.record(crumb("Compose"), of: home, given: first)
        let firstVisit = trail.traceId
        first = nil

        XCTAssertTrue(trail.record(crumb("Compose"), of: detail, given: NSObject()), "named again")
        XCTAssertNotEqual(trail.traceId, firstVisit)
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Compose", "Compose"])
    }

    // MARK: - The trace of the screen that is showing

    func testANewTrailHasATraceOfItsOwn() {
        let trail = BreadcrumbTrail(capacity: 5)
        XCTAssertNotNil(trail.traceId.range(of: "^[0-9a-f]{32}$", options: .regularExpression), trail.traceId)
        XCTAssertNotEqual(trail.traceId, BreadcrumbTrail(capacity: 5).traceId, "each trail starts its own")
    }

    func testACrumbThatIsAddedStartsATraceAndCarriesIt() {
        var trail = BreadcrumbTrail(capacity: 5)
        let before = trail.traceId

        XCTAssertTrue(trail.record(crumb("Home"), of: home))

        XCTAssertNotEqual(trail.traceId, before)
        XCTAssertEqual(trail.snapshot().last?.traceId, trail.traceId)
    }

    func testACrumbThatIsLeftOutStartsNoTrace() {
        let given = NSObject()
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Home"), of: home)
        let homeTrace = trail.traceId

        XCTAssertFalse(trail.record(crumb("Home"), of: home), "the same screen again")
        XCTAssertEqual(trail.traceId, homeTrace)

        trail.record(crumb("Round 1"), of: detail, given: given)
        let roundTrace = trail.traceId
        let another = NSObject()
        XCTAssertFalse(
            trail.record(crumb("Round 1"), of: another, given: given),
            "one name given to two in a row"
        )
        XCTAssertEqual(trail.traceId, roundTrace)
        XCTAssertEqual(trail.snapshot().map(\.traceId), [homeTrace, roundTrace])
    }

    func testSnapshotIsAnIndependentValueCopy() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("A"))
        let snapshot = trail.snapshot()
        trail.record(crumb("B"))
        // The earlier snapshot must not see the later mutation.
        XCTAssertEqual(snapshot.map(\.screen), ["A"])
        XCTAssertEqual(trail.snapshot().map(\.screen), ["A", "B"])
    }
}
