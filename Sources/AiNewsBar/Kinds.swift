import AiNewsCore
import Foundation

extension Period {
    var title: String { rawValue.capitalized }
    /// How a row says "in this period".
    var phrase: String {
        switch self {
        case .daily: "today"
        case .weekly: "this week"
        case .monthly: "this month"
        }
    }
}

/// What an item is, as the UI sees it.
typealias Sort = Kind

extension Item {
    var sort: Sort { kind }
}

extension Item {
    /// Hacker News and Reddit posts: news with a score and a discussion.
    var isCommunity: Bool { source == "hackernews" || source == "reddit" }
    var discussionURL: String? { extra["hn_url"] ?? extra["reddit_url"] }
}
