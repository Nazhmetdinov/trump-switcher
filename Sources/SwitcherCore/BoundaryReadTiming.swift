import Foundation

/// A verified text field may start its read on the next turn. Keep the
/// existing settling interval for opaque editors and identity retries.
public struct BoundaryReadTiming {
    private static let settle: TimeInterval = 0.002
    private let earliestOpaque: TimeInterval
    public let initialDelay: TimeInterval

    public init(start: TimeInterval, knownTextField: Bool, retry: Bool) {
        initialDelay = knownTextField && !retry ? 0 : Self.settle
        earliestOpaque = start + Self.settle
    }

    /// A known field can turn out to lack range APIs. Its keyboard fallback
    /// must still wait for the rest of the original settling interval.
    public func completionDelay(opaque: Bool, at now: TimeInterval) -> TimeInterval {
        opaque ? max(0, earliestOpaque - now) : 0
    }

    /// A final focus or range read may use only what remains of this same
    /// transaction. Returning zero means no IPC can be started.
    public static func budget(until deadline: TimeInterval, at now: TimeInterval,
                              limit: TimeInterval) -> TimeInterval {
        guard deadline.isFinite, now.isFinite, limit.isFinite, limit > 0 else { return 0 }
        return max(0, min(limit, deadline - now))
    }
}
