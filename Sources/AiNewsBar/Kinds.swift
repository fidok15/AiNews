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

extension Kind {
    /// The SF Symbol for a kind: on its tab, and on its rows in Saved.
    var symbol: String {
        switch self {
        case .news: "newspaper"
        case .paper: "doc.text"
        case .repo: "chevron.left.forwardslash.chevron.right"
        }
    }

    var name: String {
        switch self {
        case .news: "News"
        case .paper: "Paper"
        case .repo: "Repository"
        }
    }
}

/// Topic labels of a paper: `extra["topics"]`, a comma-separated list of stable keys, at
/// most three shown.
enum Topics {
    static func keys(_ item: Item) -> [String] {
        Array((item.extra["topics"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.prefix(3))
    }

    /// STAND-IN: the core is getting a public function that turns a topic key into its
    /// display name. Until it is on main this is the one place that knows the names, and
    /// the demo data is the only thing that writes `extra["topics"]`. Replace the body
    /// with a call to the core's function and delete the table.
    static func name(_ key: String) -> String {
        let names = [
            "llm": "LLM", "vision": "Vision", "audio": "Audio and speech", "robotics": "Robotics",
            "efficiency": "Edge and efficiency",
        ]
        return names[key] ?? key.replacingOccurrences(of: "_", with: " ").capitalized
    }
}
