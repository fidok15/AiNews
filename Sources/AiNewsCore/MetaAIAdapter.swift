import Foundation

/// Meta AI has no feed and no sitemap, only the HTML listing at ai.meta.com/blog/. The listing
/// itself carries title, link and date for every post it shows, so one request is enough.
/// The most fragile source: the markup has obfuscated class names, so parsing leans on tag
/// structure and on the date text only.
public struct MetaAIAdapter: SourceAdapter {
    public let source = "meta_ai"

    static let listingURL = URL(string: "https://ai.meta.com/blog/")!

    public init() {}

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        // The server sends no ETag or Last-Modified (checked live), so this is a full GET
        // in practice; the validators are passed anyway in case that changes.
        let listing = try await http.get(Self.listingURL, etag: state?.etag, lastModified: state?.lastModified)
        if listing.notModified {
            return FetchResult(items: [], etag: state?.etag, lastModified: state?.lastModified)
        }
        guard listing.status == 200 else {
            throw ScrapeError("meta_ai: blog listing returned HTTP \(listing.status)")
        }
        let posts = Self.posts(html: String(decoding: listing.body, as: UTF8.self))
        guard !posts.isEmpty else {
            throw ScrapeError("meta_ai: no posts found in the blog listing; its layout probably changed")
        }
        let now = Date()
        let items = posts.filter { $0.publishedAt >= since }.map { post in
            Item(
                // The listing links end in "/"; the canonical key does not (see Dedupe).
                id: Item.makeID(canonicalKey: String(post.url.dropLast())),
                kind: .news,
                source: source,
                title: post.title,
                url: post.url,
                publishedAt: post.publishedAt,
                fetchedAt: now
            )
        }
        return FetchResult(items: items, etag: listing.etag, lastModified: listing.lastModified)
    }

    private static let link = #"https://ai\.meta\.com/blog/[A-Za-z0-9_-]+/"#
    private static let date = #"[A-Z][a-z]+ \d{1,2}, \d{4}"#
    private static let tags = #"(?:<[^>]+>|\s)*"#

    /// Posts of the listing, each URL once. The page shows a post in up to two shapes:
    /// a card (`<a href>Title</a>` then the date) and a `<noscript>` grid row (`<h4>Title</h4>`,
    /// the date, then a "Learn More" link). Both are read, so one can vanish without loss.
    /// Ceiling: a post whose markup fits neither shape is dropped silently as long as any
    /// other post still parses; only a listing with no parsable post at all throws.
    static func posts(html: String) -> [(url: String, title: String, publishedAt: Date)] {
        let cards = ScrapedHTML.matches(#"href="(\#(link))"[^>]*>([^<]+)</a>\#(tags)(\#(date))<"#, in: html)
            .map { (url: $0[0], title: $0[1], date: $0[2]) }
        let rows = ScrapedHTML.matches(
            #"<h4[^>]*>([^<]+)</h4>(?:(?!<h4).)*?>(\#(date))</p>\#(tags)<a[^>]*href="(\#(link))""#, in: html
        ).map { (url: $0[2], title: $0[0], date: $0[1]) }

        // Ceiling: the page gives a day, not a time, so publishedAt is midnight UTC of that day.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d, yyyy"  // also parses full month names and "09"

        var seen = Set<String>()
        return (cards + rows).compactMap { post in
            let title = ScrapedHTML.clean(post.title)
            guard !title.isEmpty, let published = formatter.date(from: post.date), seen.insert(post.url).inserted
            else { return nil }
            return (post.url, title, published)
        }
    }
}
