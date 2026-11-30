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

/// The sections of the gear menu, in their order.
enum SourceGroup: String, CaseIterable {
    case companies = "Companies", labs = "Labs", media = "Media", analysis = "Analysis", community = "Community"
}

/// Every source's display name and its section in the gear menu, in one place.
enum Sources {
    static let all: [String: (name: String, group: SourceGroup)] = [
        "openai": ("OpenAI", .companies), "anthropic": ("Anthropic", .companies),
        "deepmind": ("DeepMind", .companies), "google_ai": ("Google AI", .companies),
        "mistral": ("Mistral", .companies), "meta_ai": ("Meta AI", .companies),
        "nvidia": ("NVIDIA", .companies), "huggingface_blog": ("Hugging Face", .companies),
        "google_research": ("Google Research", .labs), "microsoft_research": ("Microsoft Research", .labs),
        "apple_ml": ("Apple ML Research", .labs),
        "the_verge": ("The Verge", .media), "techcrunch": ("TechCrunch", .media),
        "ars_technica": ("Ars Technica", .media), "mit_tech_review": ("MIT Technology Review", .media),
        "the_decoder": ("The Decoder", .media),
        "simon_willison": ("Simon Willison", .analysis), "latent_space": ("Latent Space", .analysis),
        "import_ai": ("Import AI", .analysis),
        "hackernews": ("Hacker News", .community), "lobsters": ("Lobsters", .community),
        "reddit": ("Reddit", .community), "hf_papers": ("Hugging Face Papers", .community),
        "github_trending": ("GitHub", .community),
    ]
}

/// A community's thread about a story, read from the keys with that community's prefix.
struct Discussion {
    let community: String
    let tint: Hex
    let url: String
    let points: Int?
    let comments: Int?
    let pointsWord: String
}

extension Item {
    /// Posts of a community (Hacker News, Lobsters, Reddit): they link to an article and
    /// carry a discussion.
    var isCommunity: Bool { Item.communities.contains(source) || source == "reddit" }

    /// The first community discussing this story. Lobsters' feed has no points or counts.
    var discussion: Discussion? {
        if let url = extra["hn_url"] {
            return Discussion(community: "Hacker News", tint: Tint.hackerNews, url: url,
                              points: Int(extra["hn_points"] ?? "") ?? score, comments: Int(extra["hn_comments"] ?? ""), pointsWord: "pts")
        }
        if let url = extra["lobsters_url"] {
            return Discussion(community: "Lobsters", tint: Tint.source("lobsters"), url: url, points: nil, comments: nil, pointsWord: "pts")
        }
        if let url = extra["reddit_url"] {
            return Discussion(community: "Reddit", tint: Tint.source("reddit"), url: url,
                              points: score, comments: Int(extra["num_comments"] ?? ""), pointsWord: "upvotes")
        }
        return nil
    }

    var discussionURL: String? { discussion?.url }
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
