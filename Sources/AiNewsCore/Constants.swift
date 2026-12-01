import Foundation

public enum Constants {
    /// The version of the app and the CLI. scripts/release.sh reads it from this line for
    /// the bundle's Info.plist and the release tag, so keep it on one line.
    public static let version = "0.1.0"

    /// Items older than this are outside the window: adapters drop them, cleanup deletes them.
    /// Must cover the longest period.
    public static let windowDays = 30
    /// The largest count (stars, points, comments, upvotes, forks, rank) a source may give;
    /// a larger or negative one is dropped (`Canonical.items`). The most starred repository
    /// has under a million.
    public static let maxCount = 1_000_000_000
    /// Each Papers list (daily, weekly, monthly) shows at most this many papers.
    public static let paperListLimit = 30
    /// Each News list shows at most this many stories. A story is a cluster with its
    /// other sources folded beneath it, so a list can hold more items than this.
    public static let newsListLimit = 20
    /// Each Repos list shows at most this many repositories: 10 daily, 20 weekly, 30 monthly.
    /// GitHub's trending page of a period lists only 15 to 25 repositories and Trendshift's
    /// 25, so weekly and monthly often show fewer; the view only caps what the snapshot holds.
    public static func repoListLimit(_ period: Period) -> Int {
        switch period {
        case .daily: 10
        case .weekly: 20
        case .monthly: 30
        }
    }
    /// How far back the weekly and monthly lists reach.
    public static let weekDays = 7
    public static let monthDays = 30

    /// Background refresh runs at most this often, unless the user picks another
    /// `RefreshSettings.backgroundChoices` value in Settings.
    public static let backgroundRefreshInterval: TimeInterval = 3600
    /// Opening the app refreshes only when the last fetch is older than this, unless the
    /// user picks another `RefreshSettings.openAgeChoices` value in Settings.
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

/// How the app refreshes by itself, as the user set it in Settings (`Store.refreshSettings`).
/// The defaults are the constants above. The CLI does not read it: `ainews refresh` always
/// refreshes.
public struct RefreshSettings: Sendable, Equatable {
    /// Seconds between background refreshes; 0 is off.
    public var background: TimeInterval
    /// Whether opening the popover refreshes when the data is older than `openAge`.
    public var onOpen: Bool
    public var openAge: TimeInterval
    /// Only when the user clicks Refresh: no background refresh and none on open. The two
    /// automatic settings keep their values for when the user switches back.
    public var manual: Bool

    /// 30 minutes is the shortest on purpose: more often would only repeat requests that
    /// return nothing new (CLAUDE.md, "Being a polite, cheap client"). A day and a week are
    /// for quiet use: papers and Hacker News fetch the days they missed, feeds only what
    /// they still list.
    public static let backgroundChoices: [TimeInterval] = [30 * 60, 3600, 3 * 3600, 6 * 3600, 86_400, 7 * 86_400, 0]
    public static let openAgeChoices: [TimeInterval] = [
        5 * 60, 15 * 60, 30 * 60, 3600, 3 * 3600, 6 * 3600, 12 * 3600, 86_400,
    ]
    public static let defaults = RefreshSettings(
        background: Constants.backgroundRefreshInterval, onOpen: true, openAge: Constants.openRefreshMinimumAge
    )

    public init(background: TimeInterval, onOpen: Bool, openAge: TimeInterval, manual: Bool = false) {
        self.background = background
        self.onOpen = onOpen
        self.openAge = openAge
        self.manual = manual
    }

    /// Seconds between background refreshes as they run: 0 when off or manual.
    public var backgroundInterval: TimeInterval { manual ? 0 : background }
    /// The age that makes opening the popover refresh, nil when opening does not.
    public var openRefreshAge: TimeInterval? { onOpen && !manual ? openAge : nil }
}

/// How the app looks, as the user set it in Settings (`Store.appearance`). The defaults
/// are today's look: the system's theme, the popover's own glass, the system accent.
/// Each value is stored as its integer raw value in `settings`.
public struct Appearance: Sendable, Equatable {
    public enum Scheme: Int, Sendable, CaseIterable { case system, light, dark }
    /// The popover's ground. The popover's Liquid Glass has no public style or tint
    /// (NSPopover offers only `appearance`), so there is no Clear: only the system's glass
    /// or an opaque system ground.
    public enum Glass: Int, Sendable, CaseIterable { case regular, solid }
    public enum Accent: Int, Sendable, CaseIterable { case system, blue, purple, pink, orange, green, graphite }

    public var scheme: Scheme
    public var glass: Glass
    public var accent: Accent

    public static let defaults = Appearance(scheme: .system, glass: .regular, accent: .system)

    public init(scheme: Scheme, glass: Glass, accent: Accent) {
        self.scheme = scheme
        self.glass = glass
        self.accent = accent
    }
}

/// Where the GitHub tab's ranking comes from, as the user set it in Settings
/// (`Store.repoRanking`). Only the chosen source is fetched; the other gets no request, as
/// if it were off. Stored as its integer raw value in `settings` (`repo_ranking`).
public enum RepoRanking: Int, Sendable, CaseIterable {
    case github, trendshift

    public static let defaults = RepoRanking.github

    /// The source whose snapshot the GitHub tab shows.
    public var source: String {
        switch self {
        case .github: GitHubTrendingAdapter.name
        case .trendshift: TrendshiftAdapter.name
        }
    }

    /// The source that is not chosen: never requested.
    public var other: RepoRanking { self == .github ? .trendshift : .github }
}
