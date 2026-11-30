import Foundation

/// Anthropic has no feed. The sitemap lists every page with a `lastmod`; the article pages
/// carry the real publication date, a clean title and a description in their meta tags.
public struct AnthropicAdapter: SourceAdapter {
    public let source = "anthropic"

    static let sitemapURL = URL(string: "https://www.anthropic.com/sitemap.xml")!
    /// Ceiling: a bulk edit can touch dozens of old articles at once (seen live). Only the
    /// most recently modified ones are opened per refresh; the rest are skipped, which loses
    /// an article only if more than this many change between two refreshes. Sized for the
    /// first fetch, which sees every article modified in the 30 day window (54 seen live,
    /// 4 of them published in the window); later fetches open only what changed since.
    static let maxArticleFetches = 60
    /// The sitemap is served from a cache, so an entry can show up a while after its `lastmod`.
    /// Ceiling: an entry that appears later than this after its `lastmod` is missed.
    static let lastmodSlack: TimeInterval = 2 * 3600

    public init() {}

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let owed = state?.owed ?? []
        let sitemap = try await http.get(Self.sitemapURL, etag: state?.etag, lastModified: state?.lastModified)
        // Unchanged, but articles that failed before are still owed.
        if sitemap.notModified {
            let (items, stillOwed) = await open(owed.compactMap(URL.init(string:)), since: since, http: http)
            return FetchResult(items: items, etag: state?.etag, lastModified: state?.lastModified, owed: stillOwed)
        }
        guard sitemap.status == 200 else {
            throw ScrapeError("the sitemap answered HTTP \(sitemap.status)")
        }
        let entries = Self.newsEntries(sitemap: String(decoding: sitemap.body, as: UTF8.self))
        guard !entries.isEmpty else {
            throw ScrapeError("the sitemap has no /news/ entries; its layout probably changed")
        }

        // The server sends no ETag or Last-Modified (checked live), so a 304 never comes.
        // `lastFetch` stands in: pages not modified since the previous fetch are not reopened.
        var cutoff = since
        if let lastFetch = state?.lastFetch { cutoff = max(since, lastFetch - Self.lastmodSlack) }
        let changed = entries.filter { $0.lastmod >= cutoff }.sorted { $0.lastmod > $1.lastmod }.map(\.url)
        // Owed articles first, while the sitemap lists them in the window; then what changed.
        let listed = Set(entries.filter { $0.lastmod >= since }.map(\.url.absoluteString))
        var seen = Set<URL>()
        let urls = (owed.filter(listed.contains).compactMap(URL.init(string:)) + changed)
            .filter { seen.insert($0).inserted }
            .prefix(Self.maxArticleFetches)
        let (items, stillOwed) = await open(Array(urls), since: since, http: http)
        return FetchResult(items: items, etag: sitemap.etag, lastModified: sitemap.lastModified, owed: stillOwed)
    }

    /// Opens the article pages. A page that is gone (404, 410) or has no publication date
    /// (an index page) is skipped; one that failed otherwise (no answer, 429, 5xx) is owed.
    private func open(_ urls: [URL], since: Date, http: HTTPClient) async -> (items: [Item], owed: [String]) {
        let now = Date()
        var items: [Item] = []
        var owed: [String] = []
        for url in urls {
            guard let page = try? await http.get(url), page.status == 200 || page.status == 404 || page.status == 410 else {
                owed.append(url.absoluteString)
                continue
            }
            guard page.status == 200,
                let item = Self.item(url: url, html: String(decoding: page.body, as: UTF8.self), fetchedAt: now),
                item.publishedAt >= since
            else { continue }
            items.append(item)
        }
        return (items, owed)
    }

    /// Article entries: `/news/<slug>` with a `lastmod`. Index pages (`/news`,
    /// `/news/announcements`, ...) are listed without `lastmod` or without a slug.
    /// Ceiling: an index page that gains a `lastmod` costs one wasted request, then `item`
    /// rejects it for having no publication date.
    static func newsEntries(sitemap: String) -> [(url: URL, lastmod: Date)] {
        ScrapedHTML.matches(
            #"<loc>\s*(https://www\.anthropic\.com/news/[^/<\s]+)\s*</loc>\s*<lastmod>\s*([^<\s]+)\s*</lastmod>"#,
            in: sitemap
        ).compactMap { groups in
            guard let url = URL(string: groups[0]), let lastmod = ScrapedHTML.isoDate(groups[1]) else { return nil }
            return (url, lastmod)
        }
    }

    /// Nil when the page has no `article:published_time` or no title.
    static func item(url: URL, html: String, fetchedAt: Date) -> Item? {
        guard let published = ScrapedHTML.meta("article:published_time", in: html).flatMap(ScrapedHTML.isoDate) else {
            return nil
        }
        // og:title is usually the bare headline; <title> has a site suffix (" \ Anthropic"
        // today), and a few og:titles carry " | Anthropic" too.
        let rawTitle = ScrapedHTML.meta("og:title", in: html)
            ?? ScrapedHTML.matches("<title[^>]*>([^<]*)</title>", in: html).first.map { ScrapedHTML.clean($0[0]) }
        let title = rawTitle?.replacingOccurrences(
            of: #"\s*[|\\–—-]\s*Anthropic\s*$"#, with: "", options: .regularExpression)
        guard let title, !title.isEmpty else { return nil }
        return Item(
            id: Item.makeID(canonicalKey: url.absoluteString),
            kind: .news,
            source: "anthropic",
            title: title,
            url: url.absoluteString,
            summary: ScrapedHTML.meta("description", in: html) ?? ScrapedHTML.meta("og:description", in: html),
            // Ceiling: the site publishes a day, not a time, so this is midnight UTC of that day.
            publishedAt: published,
            fetchedAt: fetchedAt
        )
    }
}

/// Thrown by the scraping adapters (Anthropic, Meta AI, GitHub trending) when a page is not what they expect.
public struct ScrapeError: Error, CustomStringConvertible, LocalizedError, Equatable {
    public let description: String
    public var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}

/// Regex helpers shared by the scraping adapters.
enum ScrapedHTML {
    /// The capture groups of every match of `pattern`, in document order.
    static func matches(_ pattern: String, in text: String) -> [[String]] {
        // The patterns are literals in this module, so a bad one is a programmer error.
        let regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
        }
    }

    /// `content` of `<meta property|name="key" content="...">`, nil when missing or empty.
    /// Ceiling: expects double quotes and the key before `content`, as both sites emit today.
    static func meta(_ key: String, in html: String) -> String? {
        let pattern = "<meta[^>]*\\s(?:property|name)=\"\(NSRegularExpression.escapedPattern(for: key))\"[^>]*\\scontent=\"([^\"]*)\""
        guard let value = matches(pattern, in: html).first.map({ clean($0[0]) }), !value.isEmpty else { return nil }
        return value
    }

    /// Unescapes entities and trims.
    /// Ceiling: numeric entities and the five XML ones only; `&nbsp;` and friends stay as is.
    static func clean(_ text: String) -> String {
        (CFXMLCreateStringByUnescapingEntities(nil, text as CFString, nil) as String)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ISO 8601 with or without fractional seconds.
    static func isoDate(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
