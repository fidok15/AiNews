import CryptoKit
import Foundation

public enum Kind: String, Sendable, Codable {
    case paper
    case news
    case repo
}

public struct Item: Sendable, Codable, Equatable {
    public var id: String            // stable hash of canonicalKey
    public var kind: Kind            // .paper | .news | .repo
    public var source: String        // "hf_papers", "openai", "anthropic", ...
    public var title: String
    public var url: String           // canonical URL
    public var summary: String?      // abstract or feed description
    public var publishedAt: Date
    public var score: Int?           // HF upvotes, GitHub stars, HN points; nil for company news
    public var extra: [String: String] // arxiv_id, github_url, github_stars, authors...
    public var fetchedAt: Date
    public var saved: Bool
    public var clusterID: String?    // items about the same thing share this

    public init(
        id: String,
        kind: Kind,
        source: String,
        title: String,
        url: String,
        summary: String? = nil,
        publishedAt: Date,
        score: Int? = nil,
        extra: [String: String] = [:],
        fetchedAt: Date = Date(),
        saved: Bool = false,
        clusterID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.title = title
        self.url = url
        self.summary = summary
        self.publishedAt = publishedAt
        self.score = score
        self.extra = extra
        self.fetchedAt = fetchedAt
        self.saved = saved
        self.clusterID = clusterID
    }

    /// The sources that link to other people's articles and discuss them. When one of them
    /// and a publisher store the same url, the row is the publisher's (Store.upsert).
    public static var communities: Set<String> { Set(discussionKeys.keys) }

    /// The companies and labs: they publish the original that media, analysis and the
    /// communities write about, so a story they are in is led by them (`Dedupe.cluster`).
    /// The app's gear menu lists the same sources under Companies and Labs.
    public static let publishers: Set<String> = [
        "openai", "anthropic", "deepmind", "google_ai", "mistral", "meta_ai", "nvidia", "huggingface_blog",
        "google_research", "microsoft_research", "apple_ml",
    ]

    /// Each community's key in `extra` for its discussion. A publisher's row that a
    /// community links to carries that key, so the community counts as one of its sources.
    public static let discussionKeys = ["hackernews": "hn_url", "lobsters": "lobsters_url"]

    /// Each community's key in `extra` for when its post was made (seconds since 1970). The
    /// store adds it, so a row a publisher owns keeps the post's date (`Store.cleanup`).
    public static let postedKeys = ["hackernews": "hn_posted_at", "lobsters": "lobsters_posted_at"]

    /// Stable id for a canonical key (arXiv id for papers, normalised URL for news and
    /// repositories):
    /// the first 16 hex characters of its SHA-256.
    public static func makeID(canonicalKey: String) -> String {
        SHA256.hash(data: Data(canonicalKey.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// One News story: the item that leads it and the other items about the same thing
/// (its cluster), oldest first.
public struct Story: Sendable, Equatable, Identifiable {
    public let item: Item
    public let others: [Item]
    public var id: String { item.id }

    public init(item: Item, others: [Item]) {
        self.item = item
        self.others = others
    }
}
