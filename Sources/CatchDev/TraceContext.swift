import Foundation

/// The ids of W3C Trace Context (https://www.w3.org/TR/trace-context/), and the value of its
/// `traceparent` header. The format and its names only: the SDK takes no OpenTelemetry library.
/// Foundation-only, so it is built and tested on every platform.
enum TraceContext {
    /// A new trace id: 16 random bytes, as 32 lowercase hex characters. All zeros is the one
    /// value the standard forbids: it is drawn again. A test gives its own `random`.
    static func newTraceId(random: () -> UInt64 = randomUInt64) -> String {
        while true {
            let high = random()
            let low = random()
            if high != 0 || low != 0 { return hex(high) + hex(low) }
        }
    }

    /// A new span id: 8 random bytes, as 16 lowercase hex characters, never all zeros.
    static func newSpanId(random: () -> UInt64 = randomUInt64) -> String {
        while true {
            let value = random()
            if value != 0 { return hex(value) }
        }
    }

    /// `00-<trace id>-<span id>-<flags>`: version `00`, and the flags `01` (sampled) or `00`.
    static func traceparent(traceId: String, spanId: String, sampled: Bool) -> String {
        "00-\(traceId)-\(spanId)-\(sampled ? "01" : "00")"
    }

    /// 8 bytes from the system's generator, the one `SystemRandomNumberGenerator` uses. Asked for
    /// directly: a `SystemRandomNumberGenerator` has no storage, and the thread sanitizer can take
    /// two threads' copies for one variable, which would show as a race in an app's own runs.
    static func randomUInt64() -> UInt64 {
        var value: UInt64 = 0
        arc4random_buf(&value, MemoryLayout<UInt64>.size)
        return value
    }

    /// 16 lowercase hex characters, zeros in front.
    private static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}
