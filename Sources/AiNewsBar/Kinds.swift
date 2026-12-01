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
        "github_trending": ("GitHub", .community), "trendshift": ("Trendshift", .community),
    ]
}

/// A community's thread about a story, read from the keys with that community's prefix.
struct Discussion {
    /// The community's source id: `hackernews`, `lobsters`, `reddit`.
    let source: String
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

    /// Every community discussing this story, Hacker News first. Lobsters' feed has no
    /// points or counts.
    var discussions: [Discussion] {
        [
            extra["hn_url"].map {
                Discussion(source: "hackernews", community: "Hacker News", tint: Tint.hackerNews, url: $0,
                           points: Int(extra["hn_points"] ?? "") ?? score, comments: Int(extra["hn_comments"] ?? ""), pointsWord: "pts")
            },
            extra["lobsters_url"].map {
                Discussion(source: "lobsters", community: "Lobsters", tint: Tint.source("lobsters"), url: $0,
                           points: nil, comments: nil, pointsWord: "pts")
            },
            extra["reddit_url"].map {
                Discussion(source: "reddit", community: "Reddit", tint: Tint.source("reddit"), url: $0,
                           points: score, comments: Int(extra["num_comments"] ?? ""), pointsWord: "upvotes")
            },
        ].compactMap { $0 }
    }

    /// The first community discussing this story.
    var discussion: Discussion? { discussions.first }
}

extension Kind {
    /// The SF Symbol for a kind: on its tab, and on its section in Saved.
    var symbol: String {
        switch self {
        case .news: "newspaper"
        case .paper: "doc.text"
        case .repo: "chevron.left.forwardslash.chevron.right"
        }
    }
}
