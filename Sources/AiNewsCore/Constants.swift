import Foundation

public enum Constants {
    /// Items older than this are outside the window: adapters drop them, cleanup deletes them.
    public static let windowDays = 7
    public static let window: TimeInterval = TimeInterval(windowDays) * 86_400
    /// A paper shows in the Papers view only with strictly more upvotes than this.
    public static let paperUpvoteThreshold = 100

    /// Background refresh runs at most this often.
    public static let backgroundRefreshInterval: TimeInterval = 3600
    /// Opening the app refreshes only when the last fetch is older than this.
    public static let openRefreshMinimumAge: TimeInterval = 15 * 60

    /// Titles with at least this token Jaccard similarity are about the same thing.
    public static let clusterSimilarityThreshold = 0.6
    /// Only items published within this many days of each other are compared.
    public static let clusterMaxDaySpan = 3

    /// Start of the window relative to `now`.
    public static func windowStart(now: Date = Date()) -> Date {
        now.addingTimeInterval(-window)
    }
}
