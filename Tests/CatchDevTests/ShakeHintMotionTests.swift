import XCTest
@testable import CatchDev

/// The Shake to Report tile's motion, held to the design's tables: where the tile, its phone,
/// "Shake", the report sheet and the colour of "Report" are at each moment the design names.
final class ShakeHintMotionTests: XCTestCase {
    private func pose(_ t: Double) -> ShakeHintMotion.Pose { ShakeHintMotion.pose(at: t, reducesMotion: false) }

    func testItRuns4Point7SecondsAsDesigned() {
        XCTAssertEqual(ShakeHintMotion.duration(hold: ShakeHintMotion.designedHold), 4.7, accuracy: 1e-9)
    }

    /// In on a spring that overshoots, at rest, a step back, then away.
    func testTheTileSlidesInOnASpringRestsAndSlidesOut() {
        XCTAssertEqual(pose(0).offset, 136, accuracy: 1e-9, "fully off the screen")
        XCTAssertEqual(pose(0.44).offset, 0, accuracy: 1.5, "reaches its place at about 0.44 s")
        XCTAssertEqual(pose(0.56).offset, -2.7, accuracy: 0.3, "and overshoots to -2.7 at 0.56 s")
        for t in stride(from: 0.94, through: 4.2, by: 0.1) { XCTAssertEqual(pose(t).offset, 0, accuracy: 1e-9, "at rest at \(t)") }
        XCTAssertEqual(pose(4.36).offset, -4, accuracy: 1e-6, "a step back")
        XCTAssertEqual(pose(4.7).offset, 136, accuracy: 1e-6, "and away")
        XCTAssertEqual(pose(9).offset, 136, accuracy: 1e-6, "and stays away")
        // Smooth: no jump between frames. It leaves faster and faster, as designed, and is
        // nearly off the screen by its fastest frames.
        var last = pose(0).offset
        for frame in 1...282 {
            let now = pose(Double(frame) / 60).offset
            XCTAssertLessThan(abs(now - last), frame < 276 ? 12 : 30, "frame \(frame)")
            last = now
        }
    }

    func testThePhoneSwingsShakesAndSettlesOnTheDesignsAngles() {
        let table: [(Double, Double)] = [
            (0, -4), (0.24, 2), (0.40, -8), (0.58, -28), (0.73, -1), (0.88, -25), (1.03, -3), (1.18, -21), (1.32, -8), (1.46, -13),
            (4.20, -13), (4.36, -7), (4.53, -27), (4.70, -24),
        ]
        for (t, angle) in table { XCTAssertEqual(pose(t).angle, angle, accuracy: 1e-6, "at \(t) s") }
        XCTAssertEqual(pose(3).angle, -13, accuracy: 1e-9, "at rest, leaning back")
        // Eased between: halfway in time is halfway in angle, and the ends are slow.
        XCTAssertEqual(pose(0.12).angle, -1, accuracy: 1e-6)
        XCTAssertLessThan(abs(pose(0.01).angle - -4), 0.05)
    }

    func testShakeMovesWithThePhone() {
        let table: [(Double, Double)] = [(0.5, 0), (0.58, -0.9), (0.73, 0.9), (0.88, -0.9), (1.03, 0.8), (1.18, -0.5), (1.32, 0.3), (1.46, 0)]
        for (t, x) in table { XCTAssertEqual(pose(t).wordOffset, x, accuracy: 1e-9, "at \(t) s") }
        XCTAssertEqual(pose(0.2).wordOffset, 0)
        XCTAssertEqual(pose(3).wordOffset, 0)
        XCTAssertEqual(pose(0.655).wordOffset, 0, accuracy: 1e-9, "linear between")
    }

    func testTheReportSheetComesUpOnThePhonesScreen() {
        XCTAssertEqual(pose(0).sheetOffset, 22)
        XCTAssertEqual(pose(1.49).sheetOffset, 22, "hidden below the screen")
        XCTAssertEqual(pose(1.78).sheetOffset, -1.4, accuracy: 1e-6, "a little past its place")
        XCTAssertEqual(pose(1.94).sheetOffset, 0, accuracy: 1e-9)
        XCTAssertEqual(pose(4.6).sheetOffset, 0, "up until the tile is gone")
        XCTAssertLessThan(pose(1.6).sheetOffset, 10, "quick at first")
    }

    func testReportBrightensWithTheSheetAndDimsBeforeTheTileLeaves() {
        XCTAssertEqual(pose(1.4).reportBrightness, 0)
        XCTAssertEqual(pose(1.78).reportBrightness, 1, accuracy: 1e-6)
        XCTAssertEqual(pose(3.05).reportBrightness, 1, accuracy: 1e-6)
        XCTAssertEqual(pose(3.65).reportBrightness, 0, accuracy: 1e-6)
        XCTAssertEqual(pose(4.5).reportBrightness, 0)
        let between = pose(3.35).reportBrightness
        XCTAssertTrue(between > 0 && between < 1, "\(between)")
    }

    /// Nothing moves: the tile rests, fades in over 0.4 s, and fades out from 4.2 to 4.7 s.
    func testWithReduceMotionNothingMovesAndTheTileFades() {
        for t in stride(from: 0.0, through: 4.7, by: 0.05) {
            let still = ShakeHintMotion.pose(at: t, reducesMotion: true)
            XCTAssertEqual(still.offset, 0)
            XCTAssertEqual(still.angle, -13)
            XCTAssertEqual(still.wordOffset, 0)
            XCTAssertEqual(still.sheetOffset, 0)
        }
        XCTAssertEqual(ShakeHintMotion.pose(at: 0, reducesMotion: true).opacity, 0)
        XCTAssertEqual(ShakeHintMotion.pose(at: 0.2, reducesMotion: true).opacity, 0.5, accuracy: 1e-9)
        XCTAssertEqual(ShakeHintMotion.pose(at: 0.4, reducesMotion: true).opacity, 1)
        XCTAssertEqual(ShakeHintMotion.pose(at: 4.2, reducesMotion: true).opacity, 1, accuracy: 1e-9)
        XCTAssertEqual(ShakeHintMotion.pose(at: 4.45, reducesMotion: true).opacity, 0.5, accuracy: 1e-9)
        XCTAssertEqual(ShakeHintMotion.pose(at: 4.7, reducesMotion: true).opacity, 0, accuracy: 1e-9)
    }

    /// A shorter rest (tests use one) moves the leaving earlier, and the tile still ends away.
    func testAShorterRestStillEndsAway() {
        let end = ShakeHintMotion.duration(hold: 0.2)
        XCTAssertEqual(end, 1.64, accuracy: 1e-9)
        let last = ShakeHintMotion.pose(at: end, hold: 0.2, reducesMotion: false)
        XCTAssertEqual(last.offset, 136, accuracy: 1e-6)
        XCTAssertEqual(ShakeHintMotion.pose(at: end, hold: 0.2, reducesMotion: true).opacity, 0, accuracy: 1e-9)
    }

    func testTheCurvesAreCSSs() {
        XCTAssertEqual(ShakeHintMotion.easeInOut(0.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(ShakeHintMotion.ease(0.5), 0.8024, accuracy: 1e-3)
        XCTAssertEqual(ShakeHintMotion.bezier(0.3, 0, 0.5, 1, 0), 0, accuracy: 1e-9)
        XCTAssertEqual(ShakeHintMotion.bezier(0.3, 0, 0.5, 1, 1), 1, accuracy: 1e-9)
    }
}
