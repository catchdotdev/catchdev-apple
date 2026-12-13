import XCTest
@_spi(CatchDevTesting) import CatchDev

final class ShakeDetectorTests: XCTestCase {
    func testShakeFiresHandlerOnlyWhenEnabled() {
        let detector = ShakeDetector.shared
        // The app under test has already wired this singleton — save and restore it.
        let savedEnabled = detector.isEnabled
        let savedHandler = detector.onShake
        defer {
            detector.isEnabled = savedEnabled
            detector.onShake = savedHandler
        }

        var fired = false
        detector.onShake = { fired = true }

        detector.isEnabled = false
        detector.handleShake()
        XCTAssertFalse(fired, "Shake must be ignored when disabled")

        detector.isEnabled = true
        detector.handleShake()
        XCTAssertTrue(fired, "Shake must fire when enabled")
    }

    /// An app may turn shake-to-report on and off from any thread, while the main thread reads
    /// the setting at every shake. Under Thread Sanitizer this is the test of it.
    func testTheSettingIsSetFromAnyThreadWhileShakesAreHandled() {
        let detector = ShakeDetector.shared
        let savedHandler = detector.onShake
        addTeardownBlock {
            CatchDev.isShakeToReportEnabled = true
            detector.onShake = savedHandler
        }
        var shakes = 0
        detector.onShake = { shakes += 1 }

        let done = expectation(description: "set from eight threads")
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: 8) { thread in
                for round in 0..<500 { CatchDev.isShakeToReportEnabled = (thread + round) % 2 == 0 }
            }
            done.fulfill()
        }
        for _ in 0..<2000 { detector.handleShake() }
        wait(for: [done], timeout: 30)

        CatchDev.isShakeToReportEnabled = false
        XCTAssertFalse(detector.isEnabled)
        let before = shakes
        detector.handleShake()
        XCTAssertEqual(shakes, before, "off: a shake does nothing")
        CatchDev.isShakeToReportEnabled = true
        detector.handleShake()
        XCTAssertEqual(shakes, before + 1, "on again")
    }
}
