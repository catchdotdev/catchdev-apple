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
        trail.record(crumb("Home"), of: ObjectIdentifier(home))
        trail.record(crumb("Home"), of: ObjectIdentifier(home))
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Home"])
    }

    func testAScreenIsAddedAgainUnderANewName() {
        var trail = BreadcrumbTrail(capacity: 5)
        ["Fights", "Profile", "Fights"].forEach { trail.record(crumb($0), of: ObjectIdentifier(home)) }
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Fights", "Profile", "Fights"])
    }

    func testAScreenIsAddedAgainAfterAnother() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Home"), of: ObjectIdentifier(home))
        trail.record(crumb("Detail"), of: ObjectIdentifier(detail))
        trail.record(crumb("Home"), of: ObjectIdentifier(home))
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Home", "Detail", "Home"])
    }

    /// A category inside a category: two screens, though both are called "Category".
    func testTwoScreensWithOneNameAreBothAdded() {
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Category"), of: ObjectIdentifier(home))
        trail.record(crumb("Category"), of: ObjectIdentifier(detail))
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Category", "Category"])
    }

    /// A name around tabs that changed a moment before the tab did: one of both, and one screen.
    func testOneNameGivenToTwoInARowIsAddedOnce() {
        let given = NSObject()
        var trail = BreadcrumbTrail(capacity: 5)
        trail.record(crumb("Round 1"), of: ObjectIdentifier(home), given: ObjectIdentifier(given))
        trail.record(crumb("Round 1"), of: ObjectIdentifier(detail), given: ObjectIdentifier(given))
        XCTAssertEqual(trail.snapshot().map(\.screen), ["Round 1"])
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
