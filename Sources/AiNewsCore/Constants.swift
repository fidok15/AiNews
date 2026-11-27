import Foundation

public enum Constants {
    /// Items older than this are outside the window: adapters drop them, cleanup deletes them.
    public static let windowDays = 7
    public static let window: TimeInterval = TimeInterval(windowDays) * 86_400
    /// A paper shows in the Papers view only with strictly more upvotes than this.
    public static let paperUpvoteThreshold = 100

    /// Start of the window relative to `now`.
    public static func windowStart(now: Date = Date()) -> Date {
        now.addingTimeInterval(-window)
    }
}
