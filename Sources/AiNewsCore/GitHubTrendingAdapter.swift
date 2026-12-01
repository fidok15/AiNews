import Foundation

/// GitHub trending repositories, all languages. There is no API: the three server-rendered
/// pages github.com/trending?since=daily|weekly|monthly are read with regular expressions.
///
/// Trending is a snapshot, not an archive. Every fetch that returns anything returns the
/// whole snapshot (all three pages) with one shared `fetchedAt`, and `extra` holds
/// `stars_daily` / `stars_weekly` / `stars_monthly` only for the pages a repository is on.
/// The store relies on both: rows of the newest `fetchedAt` are the current snapshot
/// (`Store.repos`), older unsaved ones are removed by cleanup.
public struct GitHubTrendingAdapter: SourceAdapter {
    static let name = "github_trending"
    public let source = name
    private let now: @Sendable () -> Date

    /// `now` is injectable so tests are deterministic.
    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    static func url(_ period: Period) -> URL {
        URL(string: "https://github.com/trending?since=\(period.rawValue)")!
    }

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let periods = Period.allCases
        // Conditional GET over three pages with one etag per source: `state.etag` is the
        // three ETags joined with a space, in `Period.allCases` order ("" for a page that
        // sent none). An ETag cannot contain a space (RFC 9110), so the split is exact.
        var etags = (state?.etag ?? "").components(separatedBy: " ")
        if etags.count != periods.count { etags = periods.map { _ in "" } }

        var pages: [HTTPResponse] = []
        for (period, etag) in zip(periods, etags) {
            pages.append(try await http.get(Self.url(period), etag: etag.isEmpty ? nil : etag, lastModified: nil))
        }
        // Nothing changed anywhere: the stored snapshot is still current.
        if pages.allSatisfy(\.notModified) {
            return FetchResult(items: [], etag: state?.etag)
        }
        // Something changed. A repository's keys come from all three pages, so the pages
        // that answered 304 are needed too and are requested again without a validator.
        for (index, period) in periods.enumerated() where pages[index].notModified {
            pages[index] = try await http.get(Self.url(period))
        }

        // `since` needs no check: `publishedAt` is the time of this fetch.
        let now = now()
        var items: [Item] = []
        var position: [String: Int] = [:]
        for (period, page) in zip(periods, pages) {
            guard page.status == 200 else {
                throw ScrapeError("the \(period.rawValue) page answered HTTP \(page.status)")
            }
            let repos = Self.repos(html: String(decoding: page.body, as: UTF8.self))
            guard !repos.isEmpty else {
                throw ScrapeError(
                    "no repositories found on the \(period.rawValue) page; its layout probably changed")
            }
            for repo in repos {
                if position[repo.name] == nil {
                    position[repo.name] = items.count
                    let url = "https://github.com/\(repo.name)"
                    var extra: [String: String] = [:]
                    extra["language"] = repo.language
                    extra["stars_total"] = repo.stars.map(String.init)
                    extra["forks"] = repo.forks.map(String.init)
                    items.append(Item(
                        id: Item.makeID(canonicalKey: url),
                        kind: .repo,
                        source: source,
                        title: repo.name,
                        url: url,
                        summary: repo.description,
                        // First seen trending: the store never updates it on later fetches.
                        publishedAt: now,
                        score: repo.stars,
                        extra: extra,
                        fetchedAt: now
                    ))
                }
                items[position[repo.name]!].extra["stars_\(period.rawValue)"] = String(repo.gained)
            }
        }
        return FetchResult(items: items, etag: pages.map { $0.etag ?? "" }.joined(separator: " "))
    }

    struct Repo: Equatable {
        var name: String  // "owner/name"
        var description: String?
        var language: String?
        var stars: Int?
        var forks: Int?
        var gained: Int  // stars gained in the page's period
    }

    /// `owner/name` as GitHub allows it, without a dot segment: the name becomes a GitHub
    /// url, so `..` or `.` would point somewhere else. Shared with `TrendshiftAdapter`.
    static func isRepoName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/) != nil
            && !name.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    /// The repositories of one trending page, in page order. Each is an
    /// `<article class="Box-row">`; description and language are optional on the page.
    /// A page is one clean ranking or nothing: a row without a valid name or without its
    /// "N stars today / this week / this month" line, or a repository twice, empties the
    /// list, so a changed layout ends as an error of the fetch and a partial page never
    /// replaces a whole snapshot.
    static func repos(html: String) -> [Repo] {
        let rows = rows(html: html)
        guard rows.allSatisfy({ $0 != nil }), Set(rows.map { $0?.name }).count == rows.count else { return [] }
        return rows.compactMap { $0 }
    }

    private static func rows(html: String) -> [Repo?] {
        ScrapedHTML.matches(#"<article[^>]*class="[^"]*\bBox-row\b[^"]*"[^>]*>(.*?)</article>"#, in: html).map { row in
            let row = row[0]
            let first = { (pattern: String) in ScrapedHTML.matches(pattern, in: row).first }
            let number = { (text: String?) in text.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) } }
            let counter = { (path: String) in
                number(first(#"href="/[^"]+/\#(path)"[^>]*>(?:\s|<svg.*?</svg>)*([\d,]+)\s*</a>"#)?[0])
            }
            guard let name = first(#"<h2[^>]*>\s*<a[^>]*\shref="/([^"/]+/[^"/]+)""#)?[0], isRepoName(name),
                let gained = number(first(#"([\d,]+)\s+stars?\s+(?:today|this week|this month)"#)?[0])
            else { return nil }
            // `<p `, not `<path`. The description can hold links: drop the tags, keep the text.
            let description = first(#"<p(?:\s[^>]*)?>(.*?)</p>"#).map {
                ScrapedHTML.clean($0[0].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            }
            let language = first(#"itemprop="programmingLanguage"[^>]*>([^<]+)<"#).map { ScrapedHTML.clean($0[0]) }
            return Repo(
                name: name,
                description: description?.isEmpty == false ? description : nil,
                language: language?.isEmpty == false ? language : nil,
                stars: counter("stargazers"),
                forks: counter("forks"),
                gained: gained
            )
        }
    }
}
