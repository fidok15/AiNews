import Foundation

public enum Constants {
    /// The version of the app and the CLI. scripts/release.sh reads it from this line for
    /// the bundle's Info.plist and the release tag, so keep it on one line.
    public static let version = "0.1.0"

    /// Items older than this are outside the window: adapters drop them, cleanup deletes them.
    /// Must cover the longest period.
    public static let windowDays = 30
    /// Each Papers list (daily, weekly, monthly) shows at most this many papers.
    public static let paperListLimit = 30
    /// Each News list shows at most this many stories. A story is a cluster with its
    /// other sources folded beneath it, so a list can hold more items than this.
    public static let newsListLimit = 20
    /// Each Repos list shows at most this many repositories.
    public static let repoListLimit = 10
    /// How far back the weekly and monthly lists reach.
    public static let weekDays = 7
    public static let monthDays = 30

    /// Background refresh runs at most this often.
    public static let backgroundRefreshInterval: TimeInterval = 3600
    /// Opening the app refreshes only when the last fetch is older than this.
    public static let openRefreshMinimumAge: TimeInterval = 15 * 60

    /// News titles from different sources with at least this rarity-weighted token
    /// similarity (`Dedupe.similarity`) are one story. Picked from labelled real pairs
    /// (`DedupeTests`): the highest recall at a precision of 0.95 or better.
    public static let clusterSimilarityThreshold = 0.25
    /// Only items published within this many days of each other are compared.
    public static let clusterMaxDaySpan = 2

    /// Start of the window relative to `now`. The refresh's `since`, the cleanup cutoff and
    /// the views all use this one value, so nothing is deleted and then fetched again.
    public static func windowStart(now: Date = Date()) -> Date {
        dayStart(daysBefore: windowDays, now: now)
    }

    /// Midnight UTC of the day `days` days before `now`. Rounded down to the day because
    /// several sources stamp items at midnight UTC: an unrounded cutoff would drop the
    /// part of its day that came before the time of day of `now`.
    public static func dayStart(daysBefore days: Int, now: Date = Date()) -> Date {
        // UTC has no daylight saving, so a day is always 86 400 s.
        let cutoff = now.timeIntervalSince1970 - TimeInterval(days) * 86_400
        return Date(timeIntervalSince1970: (cutoff / 86_400).rounded(.down) * 86_400)
    }
}

/// The three lists of every content view. An item can be in more than one.
public enum Period: String, Sendable, CaseIterable {
    case daily, weekly, monthly

    /// How many days back the period reaches.
    var days: Int {
        switch self {
        case .daily: 1
        case .weekly: Constants.weekDays
        case .monthly: Constants.monthDays
        }
    }
}
