import Foundation
import SwitcherCore

func boundaryReadTimingChecks() -> Int {
    var count = 0
    func expect(_ result: Bool, _ why: String) {
        precondition(result, "Boundary read scheduling: " + why)
        count += 1
    }
    for known in [false, true] {
        for retry in [false, true] {
            let timing = BoundaryReadTiming(start: 10, knownTextField: known, retry: retry)
            let fast = known && !retry
            expect(timing.initialDelay == (fast ? 0 : 0.002), "settle only on unknown editor or retry")
            for elapsed in [0.0, 0.0001, 0.001, 0.002, 0.003, 0.05, 0.75] {
                let ready = 10 + timing.initialDelay + elapsed
                expect(timing.completionDelay(opaque: false, at: ready) == 0, "no timer after proved text")
                let allowed = ready + timing.completionDelay(opaque: true, at: ready)
                expect(abs(allowed - max(ready, 10.002)) < 0.0000001, "opaque fallback never runs early")
            }
        }
    }
    // A worker completion and a queued key can arrive in either order. The
    // synchronous reads must share whatever is left, without sliding expiry.
    for left in [0.0, 0.001, 0.006, 0.025, 0.045, 0.055, 0.12, 1.0] {
        let start = 1 - left
        let first = BoundaryReadTiming.budget(until: 1, at: start, limit: 0.025)
        let second = BoundaryReadTiming.budget(until: 1, at: start + first, limit: 0.030)
        expect(abs(first + second - min(left, 0.055)) < 0.0000001, "fresh focus and text share time")
        expect(first <= 0.025 && second <= 0.030, "individual IPC ceilings preserved")
    }
    for cutoff: TimeInterval in [-1, 1, .nan, .infinity] {
        expect(BoundaryReadTiming.budget(until: cutoff, at: 1, limit: 0.025) == 0, "no read after expiry")
    }
    print("Passed \(count) boundary scheduling and synchronous budget checks")
    return count
}
