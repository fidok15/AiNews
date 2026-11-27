import Foundation

/// Popular Hacker News stories about AI, from the official Algolia search API: one request
/// per refresh. Hacker News covers all of tech, so the search itself is the AI filter.
public struct HackerNewsAdapter: SourceAdapter {
    /// Stories with fewer points are not news here. Tuned on live data (2026-11-27, 30 days):
    /// 199 stories at 150 points, 158 at 200, 116 at 300. The topic precision is the same at
    /// every level; the threshold only sets how many stories the News view gets per day.
    public static let minPoints = 200
    /// Points still move on the most recent days, so these are asked for on every refresh.
    /// Ceiling: a story that only reaches `minPoints` when it is older than this is missed.
    public static let refetchDays = 3

    /// A story is about AI when its title has one of these words (singular or plural).
    /// Ceiling: a title heuristic. It misses AI stories whose title names none of these
    /// (a new lab, a new model family: add the name here), and it keeps anything that
    /// merely mentions AI, which on Hacker News is as often opinion as news. "agent",
    /// "nvidia", "meta" and "open source" were tried and left out: mostly not AI news.
    /// Upgrade path if this is not good enough: classify titles with a model.
    static let terms = [
        "ai", "llm", "openai", "anthropic", "claude", "gpt", "chatgpt", "gemini", "codex",
        "copilot", "deepmind", "mistral", "llama", "qwen", "deepseek", "grok", "agi",
        "transformer", "inference", "model", "weight", "agentic",
    ]

    public let source = "hackernews"
    private let now: @Sendable () -> Date

    /// `now` is injectable so tests are deterministic.
    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let now = now()
        let url = Self.url(createdFrom: Self.createdFrom(since: since, now: now, lastFetch: state?.lastFetch))
        // The API sends no ETag or Last-Modified (checked live), so this is a full GET in
        // practice; the validators are passed anyway in case that changes.
        let response = try await http.get(url, etag: state?.etag, lastModified: state?.lastModified)
        if response.notModified {
            return FetchResult(items: [], etag: state?.etag, lastModified: state?.lastModified)
        }
        guard response.status == 200 else {
            throw ScrapeError("hackernews: search returned HTTP \(response.status)")
        }
        guard let hits = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any])?["hits"]
            as? [[String: Any]]
        else { throw ScrapeError("hackernews: search response has no hits; the API probably changed") }

        // The server already applied the window, the threshold and the terms; they are
        // checked again here so a change in how Algolia matches cannot let noise in.
        var seen = Set<String>()
        let items = hits.compactMap { Self.item($0, fetchedAt: now) }
            .filter { $0.publishedAt >= since && ($0.score ?? 0) >= Self.minPoints && Self.isAboutAI($0.title) }
            // The same link is often submitted more than once: the most upvoted one wins.
            .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
            .filter { seen.insert($0.url).inserted }
        return FetchResult(items: items, etag: response.etag, lastModified: response.lastModified)
    }

    // MARK: Request

    /// Oldest creation time to ask for: the whole window on the first fetch, afterwards the
    /// last `refetchDays` days plus any earlier days since `lastFetch`. Rounded to the UTC day.
    static func createdFrom(since: Date, now: Date, lastFetch: Date?) -> Date {
        guard let lastFetch else { return since }
        let refetchStart = Constants.dayStart(daysBefore: refetchDays - 1, now: now)
        return max(since, min(Constants.dayStart(daysBefore: 0, now: lastFetch), refetchStart))
    }

    static func url(createdFrom: Date) -> URL {
        let words = terms.joined(separator: " ")
        var parts = URLComponents(string: "https://hn.algolia.com/api/v1/search_by_date")!
        parts.queryItems = [
            URLQueryItem(name: "tags", value: "story"),
            // Every word optional makes the query an OR over the terms: one request, not one per term.
            URLQueryItem(name: "query", value: words),
            URLQueryItem(name: "optionalWords", value: words),
            // Title only, whole words, no typos: by default "ai" also matches "airline".
            URLQueryItem(name: "restrictSearchableAttributes", value: "title"),
            URLQueryItem(name: "queryType", value: "prefixNone"),
            URLQueryItem(name: "typoTolerance", value: "false"),
            URLQueryItem(
                name: "numericFilters",
                value: "points>=\(minPoints),created_at_i>=\(Int(createdFrom.timeIntervalSince1970))"),
            // Ceiling: 1000 is the API maximum and there is no paging here. A 30 day window
            // has about 160 matching stories, so this holds until that grows sixfold.
            URLQueryItem(name: "hitsPerPage", value: "1000"),
            URLQueryItem(name: "attributesToRetrieve", value: "title,url,points,num_comments,author,created_at_i"),
            // Without this every hit carries a highlighted copy of its title and text.
            URLQueryItem(name: "attributesToHighlight", value: "none"),
        ]
        return parts.url!
    }

    // MARK: Mapping

    static func isAboutAI(_ title: String) -> Bool {
        title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { word in
            terms.contains(String(word)) || (word.last == "s" && terms.contains(String(word.dropLast())))
        }
    }

    private static func item(_ hit: [String: Any], fetchedAt: Date) -> Item? {
        guard let id = hit["objectID"] as? String, !id.isEmpty,
            let title = (hit["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
            let created = hit["created_at_i"] as? Int
        else { return nil }

        let discussion = "https://news.ycombinator.com/item?id=\(id)"
        // Text posts (Ask HN, Tell HN) have no link: the discussion is the article.
        let link = (hit["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? discussion
        // Keyed by community (`hn_`), so the numbers survive on a row that a company source
        // owns and that another community may attach to as well (see `Store.upsert`).
        var extra = ["hn_url": discussion]
        extra["hn_points"] = (hit["points"] as? Int).map(String.init)
        extra["hn_comments"] = (hit["num_comments"] as? Int).map(String.init)
        extra["hn_author"] = hit["author"] as? String

        return Item(
            // The link as given: URL normalisation happens later, in one shared place.
            id: Item.makeID(canonicalKey: link),
            kind: .news,
            source: "hackernews",
            title: title,
            url: link,
            publishedAt: Date(timeIntervalSince1970: TimeInterval(created)),
            score: hit["points"] as? Int,
            extra: extra,
            fetchedAt: fetchedAt
        )
    }
}
