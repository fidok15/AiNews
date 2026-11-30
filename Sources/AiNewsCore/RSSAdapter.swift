import Foundation

/// A feed answered with something other than 200 or 304.
public struct RSSError: Error, Equatable, CustomStringConvertible {
    public var source: String
    public var status: Int

    public var description: String { "\(source): feed returned HTTP \(status)" }
}

/// A blog, publication or community read from its RSS 2.0 or Atom feed.
public struct RSSAdapter: SourceAdapter {
    public let source: String
    public let feedURL: URL
    /// For a community feed: the `extra` key that keeps the item's `<comments>` link, named
    /// with the community's prefix like the `hn_*` keys (Dedupe rule 1). Such a feed's
    /// description is only that link, so it is not kept as a summary.
    public let discussionKey: String?

    public init(source: String, feedURL: URL, discussionKey: String? = nil) {
        self.source = source
        self.feedURL = feedURL
        self.discussionKey = discussionKey
    }

    /// The configured feeds, registered in `Adapters.all`.
    public static let all: [RSSAdapter] = [
        // Companies
        ("openai", "https://openai.com/news/rss.xml"),
        ("deepmind", "https://deepmind.google/blog/rss.xml"),
        ("google_ai", "https://blog.google/technology/ai/rss/"),
        ("mistral", "https://mistral.ai/rss.xml"),
        ("huggingface_blog", "https://huggingface.co/blog/feed.xml"),
        ("nvidia", "https://blogs.nvidia.com/feed/"),
        // Labs
        ("google_research", "https://research.google/blog/rss/"),
        ("microsoft_research", "https://www.microsoft.com/en-us/research/feed/"),
        ("apple_ml", "https://machinelearning.apple.com/rss.xml"),
        // Media
        ("the_verge", "https://www.theverge.com/rss/ai-artificial-intelligence/index.xml"),
        ("techcrunch", "https://techcrunch.com/category/artificial-intelligence/feed/"),
        ("ars_technica", "https://arstechnica.com/ai/feed/"),
        ("mit_tech_review", "https://www.technologyreview.com/topic/artificial-intelligence/feed"),
        ("the_decoder", "https://the-decoder.com/feed/"),
        // Analysis
        ("simon_willison", "https://simonwillison.net/atom/everything/"),
        ("latent_space", "https://www.latent.space/feed"),
        ("import_ai", "https://importai.substack.com/feed"),
    ].map { RSSAdapter(source: $0, feedURL: URL(string: $1)!) }
        + [RSSAdapter(source: "lobsters", feedURL: URL(string: "https://lobste.rs/t/ai.rss")!, discussionKey: "lobsters_url")]

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let response = try await http.get(feedURL, etag: state?.etag, lastModified: state?.lastModified)
        if response.notModified {
            return FetchResult(items: [], etag: state?.etag, lastModified: state?.lastModified)
        }
        guard response.status == 200 else { throw RSSError(source: source, status: response.status) }

        let now = Date()
        let items = try RSSParser.parse(response.body).compactMap { entry -> Item? in
            guard let date = entry.date, date >= since, !entry.link.isEmpty else { return nil }
            let summary = discussionKey == nil ? RSSParser.summary(entry.summary) : ""
            var extra: [String: String] = [:]
            if let discussionKey, !entry.comments.isEmpty { extra[discussionKey] = entry.comments }
            return Item(
                // The link as given: URL normalisation happens later, in one shared place.
                id: Item.makeID(canonicalKey: entry.link),
                kind: .news,
                source: source,
                title: RSSParser.clean(entry.title),
                url: entry.link,
                summary: summary.isEmpty ? nil : summary,
                publishedAt: date,
                extra: extra,
                fetchedAt: now
            )
        }
        return FetchResult(items: items, etag: response.etag, lastModified: response.lastModified)
    }
}
