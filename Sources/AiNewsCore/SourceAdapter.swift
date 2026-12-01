import Foundation

/// One row of `source_state`: what the last successful fetch of a source left behind.
public struct SourceState: Sendable, Codable, Equatable {
    public var source: String
    public var etag: String?
    public var lastModified: String?
    public var lastFetch: Date?
    /// What the source still owes from earlier fetches: requests that failed and are
    /// tried again (Hugging Face days, Anthropic article URLs). Empty for most sources.
    public var owed: [String]

    public init(
        source: String, etag: String? = nil, lastModified: String? = nil, lastFetch: Date? = nil, owed: [String] = []
    ) {
        self.source = source
        self.etag = etag
        self.lastModified = lastModified
        self.lastFetch = lastFetch
        self.owed = owed
    }
}

/// What an adapter hands back: the items plus the validators to remember for the next
/// conditional GET. On a 304 return no items and the validators from the `state` it was given.
public struct FetchResult: Sendable, Equatable {
    public var items: [Item]
    public var etag: String?
    public var lastModified: String?
    /// Requests that failed in this fetch and in earlier ones and are still worth asking
    /// again; stored as `SourceState.owed` and handed back on the next fetch.
    public var owed: [String]

    public init(items: [Item], etag: String? = nil, lastModified: String? = nil, owed: [String] = []) {
        self.items = items
        self.etag = etag
        self.lastModified = lastModified
        self.owed = owed
    }
}

public protocol SourceAdapter: Sendable {
    var source: String { get }
    /// Returns items no older than `since`. Must not return older items.
    ///
    /// `state` is this source's `source_state` row, nil on the first fetch. Adapters never
    /// touch the store: the refresh reads the row, passes it in, and after a successful
    /// fetch writes back the returned validators with `lastFetch` set to now.
    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult
}

/// The one place adapters are registered. Add a company: write its adapter, append it here.
public enum Adapters {
    public static let all: [any SourceAdapter] =
        [HFPapersAdapter()] + RSSAdapter.all
        + [AnthropicAdapter(), MetaAIAdapter(), GitHubTrendingAdapter(), TrendshiftAdapter(), HackerNewsAdapter()]
}
