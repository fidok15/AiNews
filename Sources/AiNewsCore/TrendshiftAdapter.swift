import Foundation

/// Trendshift's trending repositories (trendshift.io), the other choice of `RepoRanking`.
/// Three server-rendered pages, `/` (today), `/weekly` (this calendar week, from Monday) and
/// `/monthly` (this calendar month), 25 repositories each, no paging, no `ETag` or
/// `Last-Modified`. Each page is a Next.js app whose list is in the React Server Components
/// payload (`self.__next_f.push([1,"..."])` strings) as `"initialData":[{...}]`, JSON with
/// `rank`, `full_name`, `repository_language`, `repository_description`,
/// `repository_stars`, `repository_forks` and `repository_stars_gained` (in the page's
/// period). That JSON is read rather than the markup, which shows only the stars gained.
///
/// A snapshot like GitHub trending (`GitHubTrendingAdapter`): one fetch returns all three
/// pages with one `fetchedAt`, `stars_<period>` and `rank_<period>` only for the pages a
/// repository is on. `rank_<period>` is Trendshift's own order, which `Store.repos` keeps.
public struct TrendshiftAdapter: SourceAdapter {
    static let name = "trendshift"
    public let source = name
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    static func url(_ period: Period) -> URL {
        switch period {
        case .daily: URL(string: "https://trendshift.io/")!
        case .weekly: URL(string: "https://trendshift.io/weekly")!
        case .monthly: URL(string: "https://trendshift.io/monthly")!
        }
    }

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        // `since` needs no check: `publishedAt` is the time of this fetch.
        let now = now()
        var items: [Item] = []
        var position: [String: Int] = [:]
        for period in Period.allCases {
            let page = try await http.get(Self.url(period))
            guard page.status == 200 else {
                throw ScrapeError("the \(period.rawValue) page answered HTTP \(page.status)")
            }
            let repos = Self.repos(html: String(decoding: page.body, as: UTF8.self))
            guard !repos.isEmpty else {
                throw ScrapeError("no repositories found on the \(period.rawValue) page; its layout probably changed")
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
                        id: Item.makeID(canonicalKey: url), kind: .repo, source: source, title: repo.name, url: url,
                        summary: repo.description, publishedAt: now, score: repo.stars, extra: extra, fetchedAt: now
                    ))
                }
                let index = position[repo.name]!
                items[index].extra["rank_\(period.rawValue)"] = String(repo.rank)
                items[index].extra["stars_\(period.rawValue)"] = repo.gained.map(String.init)
            }
        }
        return FetchResult(items: items)
    }

    struct Repo: Equatable, Decodable {
        var rank: Int
        var name: String  // "owner/name"
        var description: String?
        var language: String?
        var stars: Int?
        var forks: Int?
        var gained: Int?  // stars gained in the page's period

        enum CodingKeys: String, CodingKey {
            case rank, name = "full_name", description = "repository_description", language = "repository_language"
            case stars = "repository_stars", forks = "repository_forks", gained = "repository_stars_gained"
        }
    }

    /// The repositories of one page, in Trendshift's rank order. Empty when the payload is
    /// missing or unreadable, so a changed site ends as an error of the fetch, and empty too
    /// when the rows are not one clean ranking: a name that is not `owner/name`
    /// (`GitHubTrendingAdapter.isRepoName`; the name becomes a GitHub url), a rank under 1,
    /// or a repository or a rank twice. A partial page never replaces a whole snapshot.
    static func repos(html: String) -> [Repo] {
        // The payload is JavaScript string literals in JSON's escaping; joined, they are the stream.
        let stream = ScrapedHTML.matches(#"self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)"#, in: html)
            .compactMap { try? JSONDecoder().decode(String.self, from: Data("\"\($0[0])\"".utf8)) }
            .joined()
        guard let start = stream.range(of: #""initialData":["#)?.upperBound,
              let array = jsonArray(in: stream[stream.index(before: start)...]),
              let rows = try? JSONDecoder().decode([Repo].self, from: Data(array.utf8))
        else { return [] }
        guard rows.allSatisfy({ GitHubTrendingAdapter.isRepoName($0.name) && $0.rank > 0 }),
              Set(rows.map(\.name)).count == rows.count, Set(rows.map(\.rank)).count == rows.count
        else { return [] }
        return rows.map { row in
            var row = row
            row.description = row.description.map(ScrapedHTML.clean).flatMap { $0.isEmpty ? nil : $0 }
            row.language = row.language.flatMap { $0.isEmpty ? nil : $0 }
            return row
        }.sorted { $0.rank < $1.rank }
    }

    /// The JSON array that `text` starts with, up to its closing bracket; nil when it does
    /// not close. Brackets inside strings do not count.
    static func jsonArray(in text: Substring) -> Substring? {
        var depth = 0, inString = false, escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == "[" || character == "{" {
                depth += 1
            } else if character == "]" || character == "}" {
                depth -= 1
                if depth == 0 { return text[...index] }
            }
        }
        return nil
    }
}
