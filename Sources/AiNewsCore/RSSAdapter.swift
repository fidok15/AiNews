import Foundation

/// A feed answered with something other than 200 or 304.
public struct RSSError: Error, Equatable, CustomStringConvertible {
    public var source: String
    public var status: Int

    public var description: String { "\(source): feed returned HTTP \(status)" }
}

/// A company blog read from its RSS 2.0 or Atom feed.
public struct RSSAdapter: SourceAdapter {
    public let source: String
    public let feedURL: URL

    public init(source: String, feedURL: URL) {
        self.source = source
        self.feedURL = feedURL
    }

    /// The configured company blogs, to be appended to `Adapters.all`.
    public static let all: [RSSAdapter] = [
        ("openai", "https://openai.com/news/rss.xml"),
        ("deepmind", "https://deepmind.google/blog/rss.xml"),
        ("google_ai", "https://blog.google/technology/ai/rss/"),
        ("mistral", "https://mistral.ai/rss.xml"),
        ("huggingface_blog", "https://huggingface.co/blog/feed.xml"),
        ("nvidia", "https://blogs.nvidia.com/feed/"),
    ].map { RSSAdapter(source: $0, feedURL: URL(string: $1)!) }

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let response = try await http.get(feedURL, etag: state?.etag, lastModified: state?.lastModified)
        if response.notModified {
            return FetchResult(items: [], etag: state?.etag, lastModified: state?.lastModified)
        }
        guard response.status == 200 else { throw RSSError(source: source, status: response.status) }

        let now = Date()
        let items = try RSSParser.parse(response.body).compactMap { entry -> Item? in
            guard let date = entry.date, date >= since, !entry.link.isEmpty else { return nil }
            let summary = RSSParser.summary(entry.summary)
            return Item(
                // The link as given: URL normalisation happens later, in one shared place.
                id: Item.makeID(canonicalKey: entry.link),
                kind: .news,
                source: source,
                title: RSSParser.clean(entry.title),
                url: entry.link,
                summary: summary.isEmpty ? nil : summary,
                publishedAt: date,
                fetchedAt: now
            )
        }
        return FetchResult(items: items, etag: response.etag, lastModified: response.lastModified)
    }
}
