import Foundation

/// The Shake to Report tile's motion: where each of its parts is at a moment, from the moment it
/// starts to appear. The tile slides in from past the trailing edge, its phone swings with the
/// slide and shakes, a report sheet comes up on the phone's screen, and the tile slides out again.
///
/// One function of time, with no state: the view draws whatever ``pose(at:hold:reducesMotion:)``
/// says, frame by frame, and tests ask it about any moment. The numbers are the design's, in
/// points and degrees: `hold` is how long the tile rests between coming in and going out (3.26 s
/// as designed, so that the whole runs 4.7 s).
struct ShakeHintMotion {
    /// Where the parts of the tile are.
    struct Pose: Equatable {
        /// How far the tile is from its resting place towards the trailing edge, in points.
        var offset: Double
        /// The phone's angle, in degrees; negative leans it back, towards the words' side.
        var angle: Double
        /// How far "Shake" is moved sideways, with the phone's shake.
        var wordOffset: Double
        /// How far the report sheet is below its place on the phone's screen; 22 is out of sight.
        var sheetOffset: Double
        /// How bright "Report" is, from 0 (dim) to 1.
        var reportBrightness: Double
        /// How opaque the whole tile is.
        var opacity: Double
    }

    /// The tile as it rests, as Reduce Motion shows it throughout.
    static let rest = Pose(offset: 0, angle: -13, wordOffset: 0, sheetOffset: 0, reportBrightness: 0, opacity: 1)

    /// How far past its resting place the tile starts and ends: fully off the screen.
    static let away = 136.0
    /// When the slide in is over.
    static let inDuration = 0.94
    /// How long the tile rests, as designed.
    static let designedHold = 3.26
    /// How long the slide out takes.
    static let outDuration = 0.5

    static func duration(hold: Double) -> Double { inDuration + max(0, hold) + outDuration }

    static func pose(at time: Double, hold: Double = designedHold, reducesMotion: Bool) -> Pose {
        let hold = max(0, hold)
        let leaving = inDuration + hold
        let end = leaving + outDuration
        let t = min(max(time, 0), end)

        if reducesMotion {
            var pose = rest
            if t < 0.4 { pose.opacity = t / 0.4 } else if t > leaving { pose.opacity = 1 - (t - leaving) / outDuration }
            return pose
        }

        return Pose(
            offset: offset(at: t, leaving: leaving),
            angle: angle(at: t, leaving: leaving),
            wordOffset: t < leaving ? linear(wordTrack, at: t) : 0,
            sheetOffset: sheet(at: t),
            reportBrightness: brightness(at: t, leaving: leaving),
            opacity: 1
        )
    }

    // MARK: - The tracks

    /// In: a spring (response 0.7 s, damping fraction 0.78) from 136 points away, at rest from
    /// 0.94 s. Out: a step back of 4 points, then away.
    private static func offset(at t: Double, leaving: Double) -> Double {
        if t >= leaving {
            let back = leaving + 0.16
            if t < back { return -4 * bezier(0.3, 0, 0.5, 1, (t - leaving) / 0.16) }
            return -4 + (away + 4) * bezier(0.6, 0.02, 0.9, 0.5, (t - back) / (outDuration - 0.16))
        }
        guard t < inDuration else { return 0 }
        let omega = 2 * Double.pi / 0.7, damping = 0.78
        let damped = omega * (1 - damping * damping).squareRoot()
        let decay = exp(-damping * omega * t)
        let spring = away * decay * (cos(damped * t) + damping * omega / damped * sin(damped * t))
        // What is left of the spring by 0.94 s (a tenth of a point) is let go over the last tenth
        // of a second, so that the tile comes to rest exactly where it rests.
        let fade = min(1, (inDuration - t) / 0.1)
        return t > inDuration - 0.1 ? spring * fade : spring
    }

    private static let angleIn: [(Double, Double)] = [
        (0, -4), (0.24, 2), (0.40, -8), (0.58, -28), (0.73, -1), (0.88, -25), (1.03, -3), (1.18, -21), (1.32, -8), (1.46, -13),
    ]
    /// After the tile starts to leave, in seconds from then.
    private static let angleOut: [(Double, Double)] = [(0.16, -7), (0.33, -27), (0.5, -24)]

    private static func angle(at t: Double, leaving: Double) -> Double {
        guard t >= leaving else { return eased(angleIn, at: t) }
        // From wherever the phone is when the tile starts to leave: as designed, at rest.
        let track = [(0.0, eased(angleIn, at: leaving))] + angleOut
        return eased(track, at: t - leaving)
    }

    private static let wordTrack: [(Double, Double)] = [
        (0.50, 0), (0.58, -0.9), (0.73, 0.9), (0.88, -0.9), (1.03, 0.8), (1.18, -0.5), (1.32, 0.3), (1.46, 0),
    ]

    private static func sheet(at t: Double) -> Double {
        if t < 1.5 { return 22 }
        if t < 1.78 { return 22 + (-1.4 - 22) * bezier(0.2, 0.9, 0.3, 1, (t - 1.5) / 0.28) }
        if t < 1.94 { return -1.4 + 1.4 * easeInOut((t - 1.78) / 0.16) }
        return 0
    }

    /// Dim until the sheet comes up, bright as it is up, dim again before the tile leaves.
    private static func brightness(at t: Double, leaving: Double) -> Double {
        let rise = t < 1.5 ? 0 : min(1, ease((t - 1.5) / 0.28))
        let fallFrom = leaving - 1.15
        let fall = t < fallFrom ? 1 : max(0, 1 - ease((t - fallFrom) / 0.6))
        return min(rise, fall)
    }

    // MARK: - Curves

    private static func linear(_ track: [(Double, Double)], at t: Double) -> Double {
        interpolate(track, at: t) { $0 }
    }

    private static func eased(_ track: [(Double, Double)], at t: Double) -> Double {
        interpolate(track, at: t, curve: easeInOut)
    }

    private static func interpolate(_ track: [(Double, Double)], at t: Double, curve: (Double) -> Double) -> Double {
        guard let first = track.first, let last = track.last else { return 0 }
        if t <= first.0 { return first.1 }
        if t >= last.0 { return last.1 }
        for (from, to) in zip(track, track.dropFirst()) where t < to.0 {
            return from.1 + (to.1 - from.1) * curve((t - from.0) / (to.0 - from.0))
        }
        return last.1
    }

    /// CSS's `ease-in-out`.
    static func easeInOut(_ x: Double) -> Double { bezier(0.42, 0, 0.58, 1, x) }
    /// CSS's `ease`.
    static func ease(_ x: Double) -> Double { bezier(0.25, 0.1, 0.25, 1, x) }

    /// A CSS `cubic-bezier(x1, y1, x2, y2)` at `x`, from 0 to 1.
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        func curve(_ a: Double, _ b: Double, _ s: Double) -> Double {
            3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s
        }
        // x(s) rises from 0 to 1: halve the interval until it gives x.
        var low = 0.0, high = 1.0, s = x
        for _ in 0..<40 {
            s = (low + high) / 2
            if curve(x1, x2, s) < x { low = s } else { high = s }
        }
        return curve(y1, y2, s)
    }
}
