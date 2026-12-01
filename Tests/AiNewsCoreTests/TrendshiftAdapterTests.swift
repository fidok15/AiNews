import Foundation
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func fixture(_ name: String, filePath: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

private func page(_ name: String) throws -> String { String(decoding: try fixture(name), as: UTF8.self) }

/// Serves canned pages by URL and records every URL asked for.
private actor FakeHTTP: HTTPClient {
    var pages: [String: HTTPResponse]
    private(set) var requests: [String] = []

    init(_ pages: [String: HTTPResponse]) { self.pages = pages }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        requests.append(url.absoluteString)
        let page = pages[url.absoluteString] ?? HTTPResponse(status: 404)
        return etag != nil && etag == page.etag ? HTTPResponse(status: 304, etag: etag) : page
    }

    func set(_ url: String, _ page: HTTPResponse) { pages[url] = page }
    func clearRequests() { requests = [] }
}

/// The captured pages of both rankings: GitHub trending's and Trendshift's.
private func bothRankings() throws -> FakeHTTP {
    var pages: [String: HTTPResponse] = [:]
    for period in Period.allCases {
        pages[GitHubTrendingAdapter.url(period).absoluteString] =
            HTTPResponse(status: 200, body: try fixture("github_trending_\(period.rawValue).html"), etag: "W/\"\(period.rawValue)\"")
        pages[TrendshiftAdapter.url(period).absoluteString] =
            HTTPResponse(status: 200, body: try fixture("trendshift_\(period.rawValue).html"))
    }
    return FakeHTTP(pages)
}

/// Both rankings, fetching at `time`: one refresh, one snapshot time.
private func rankings(at time: Date) -> [any SourceAdapter] {
    [GitHubTrendingAdapter(now: { time }), TrendshiftAdapter(now: { time })]
}

private func withStore(_ body: (Store) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(try Store(path: directory.appending(path: "ainews.sqlite").path))
}

@Suite struct TrendshiftAdapterTests {
    // MARK: Parsing

    @Test func eachPageGivesItsTwentyFiveRepositoriesInRankOrder() throws {
        for period in Period.allCases {
            let repos = TrendshiftAdapter.repos(html: try page("trendshift_\(period.rawValue).html"))
            #expect(repos.map(\.rank) == Array(1...25))
            #expect(repos.allSatisfy { $0.gained != nil && $0.stars != nil && $0.forks != nil })
            // GitHub shows no language for some repositories; neither does Trendshift.
            #expect(repos.filter { $0.language == nil }.map(\.rank) == (period == .monthly ? [9] : []))
        }
    }

    @Test func aRowGivesNameLanguageDescriptionStarsForksAndStarsGained() throws {
        let daily = TrendshiftAdapter.repos(html: try page("trendshift_daily.html"))
        // An empty description is none.
        #expect(daily[0] == TrendshiftAdapter.Repo(
            rank: 1, name: "QuixiAI/nvdriver", description: nil, language: "Rust", stars: 2_271, forks: 54, gained: 833))
        #expect(daily[1] == TrendshiftAdapter.Repo(
            rank: 2, name: "bex-co/bex",
            description: "The open-source Render alternative — AI-native. Git push → build → deploy on your own "
                + "infrastructure; agents are first-class users.",
            language: "Go", stars: 1_546, forks: 73, gained: 525))
        #expect(daily[24].name == "Moth34342/openjk-star-wars-jedi-engine")
        // Stars gained are the page's period: the same repository gained more this week.
        let weekly = TrendshiftAdapter.repos(html: try page("trendshift_weekly.html"))
        #expect(weekly[0].name == "QuixiAI/nvdriver" && weekly[0].gained == 2_194)
        #expect(weekly[1].name == "readmet3xt-lab/foxhound" && weekly[1].gained == 1_818)
        let monthly = TrendshiftAdapter.repos(html: try page("trendshift_monthly.html"))
        #expect(monthly[0].name == "baidu/Unlimited-SVG" && monthly[0].gained == 461)
    }

    @Test func aPageWithoutThePayloadOrWithABadNameGivesNothing() {
        #expect(TrendshiftAdapter.repos(html: "<html><body>Trending</body></html>").isEmpty)
        let row = #"{\"rank\":1,\"full_name\":\"a/b/c\",\"repository_stars\":1}"#
        #expect(TrendshiftAdapter.repos(html: #"<script>self.__next_f.push([1,"x:{\"initialData\":[\#(row)]}"])</script>"#).isEmpty)
        // Brackets inside strings do not end the array.
        let good = #"{\"rank\":1,\"full_name\":\"a/b\",\"repository_description\":\"[x] {y}\"}"#
        #expect(TrendshiftAdapter.repos(html: #"<script>self.__next_f.push([1,"x:{\"initialData\":[\#(good)]}"])</script>"#)
            .map(\.description) == ["[x] {y}"])
    }

    /// A page whose rows are not one clean ranking is no ranking: a repository twice, a rank
    /// twice, a row that fails validation or a dot segment in a name rejects the whole page,
    /// so a partial snapshot never replaces a complete one.
    @Test func aMalformedPageIsRejectedWhole() {
        func page(_ rows: [String]) -> String {
            #"<script>self.__next_f.push([1,"x:{\"initialData\":[\#(rows.joined(separator: ","))]}"])</script>"#
        }
        func row(_ rank: Int, _ name: String) -> String { #"{\"rank\":\#(rank),\"full_name\":\"\#(name)\"}"# }
        #expect(TrendshiftAdapter.repos(html: page([row(1, "a/b"), row(2, "c/d")])).map(\.name) == ["a/b", "c/d"])
        #expect(TrendshiftAdapter.repos(html: page([row(1, "a/b"), row(2, "a/b")])).isEmpty)
        #expect(TrendshiftAdapter.repos(html: page([row(1, "a/b"), row(1, "c/d")])).isEmpty)
        #expect(TrendshiftAdapter.repos(html: page([row(1, "a/b"), row(2, "c/d/e")])).isEmpty)
        #expect(TrendshiftAdapter.repos(html: page([row(1, "a/b"), row(0, "c/d")])).isEmpty)
        for name in ["../b", "a/..", "./b", "a/."] {
            #expect(TrendshiftAdapter.repos(html: page([row(1, "x/y"), row(2, name)])).isEmpty, "\(name)")
        }
    }

    // MARK: Fetching

    @Test func aFetchIsThreeRequestsAndOneSnapshot() async throws {
        let http = try bothRankings()
        let result = try await TrendshiftAdapter(now: { now }).fetch(since: .distantPast, http: http, state: nil)
        #expect(await http.requests == ["https://trendshift.io/", "https://trendshift.io/weekly", "https://trendshift.io/monthly"])
        #expect(result.etag == nil && result.lastModified == nil)
        #expect(Set(result.items.map(\.url)).count == result.items.count)
        #expect(result.items.allSatisfy { $0.kind == .repo && $0.source == "trendshift" && $0.fetchedAt == now })
        let nvdriver = try #require(result.items.first { $0.title == "QuixiAI/nvdriver" })
        #expect(nvdriver.url == "https://github.com/QuixiAI/nvdriver")
        #expect(nvdriver.id == Item.makeID(canonicalKey: "https://github.com/QuixiAI/nvdriver"))
        #expect(nvdriver.score == 2_271)
        #expect(nvdriver.extra == [
            "language": "Rust", "stars_total": "2271", "forks": "54",
            "rank_daily": "1", "stars_daily": "833", "rank_weekly": "1", "stars_weekly": "2194",
            "rank_monthly": "2", "stars_monthly": "833",
        ])
    }

    @Test func aPageWithNoRepositoriesOrAnErrorFailsTheFetch() async throws {
        let http = try bothRankings()
        await http.set("https://trendshift.io/weekly", HTTPResponse(status: 200, body: Data("<html></html>".utf8)))
        await #expect(throws: ScrapeError.self) {
            try await TrendshiftAdapter(now: { now }).fetch(since: .distantPast, http: http, state: nil)
        }
        await http.set("https://trendshift.io/weekly", HTTPResponse(status: 503))
        await #expect(throws: ScrapeError.self) {
            try await TrendshiftAdapter(now: { now }).fetch(since: .distantPast, http: http, state: nil)
        }
    }

    // MARK: The setting

    @Test func theRankingIsGitHubUntilChosenAndAnUnknownValueReadsAsGitHub() async throws {
        try await withStore { store in
            #expect(try await store.repoRanking() == .github)
            try await store.setRepoRanking(.trendshift)
            #expect(try await store.repoRanking() == .trendshift)
            try await store.setRepoRanking(.github)
            #expect(try await store.repoRanking() == .github)
            try await store.run("UPDATE settings SET value = 7 WHERE key = 'repo_ranking'")
            #expect(try await store.repoRanking() == .github)
            try await store.run("UPDATE settings SET value = 'trendshift' WHERE key = 'repo_ranking'")
            #expect(try await store.repoRanking() == .github)
        }
    }

    @Test func theChosenRankingTakesOverWhetherGitHubIsOff() async throws {
        try await withStore { store in
            try await store.setEnabled(false, source: "github_trending")
            try await store.setRepoRanking(.trendshift)
            #expect(try await store.disabledSources().contains("trendshift"))
            // Choosing the same again changes nothing.
            try await store.setEnabled(true, source: "trendshift")
            try await store.setRepoRanking(.trendshift)
            #expect(try await !store.disabledSources().contains("trendshift"))
            try await store.setRepoRanking(.github)
            #expect(try await !store.disabledSources().contains("github_trending"))
        }
    }

    // MARK: Refresh and the snapshot

    @Test func onlyTheChosenRankingIsRequested() async throws {
        try await withStore { store in
            let http = try bothRankings()
            let first = try await Refresh.run(store: store, http: http, adapters: rankings(at: now), now: now)
            #expect(first.sources.map(\.source) == ["github_trending"])
            #expect(await http.requests.allSatisfy { $0.hasPrefix("https://github.com/trending") })

            await http.clearRequests()
            try await store.setRepoRanking(.trendshift)
            let second = try await Refresh.run(store: store, http: http, adapters: rankings(at: now.addingTimeInterval(60)), now: now.addingTimeInterval(60))
            #expect(second.sources.map(\.source) == ["trendshift"])
            #expect(await http.requests.allSatisfy { $0.hasPrefix("https://trendshift.io/") })
            #expect(await http.requests.count == 3)

            // GitHub off turns off whichever ranking is chosen.
            await http.clearRequests()
            try await store.setEnabled(false, source: "trendshift")
            let third = try await Refresh.run(store: store, http: http, adapters: rankings(at: now.addingTimeInterval(120)), now: now.addingTimeInterval(120))
            #expect(third.sources.isEmpty)
            #expect(await http.requests.isEmpty)
        }
    }

    @Test func switchingRankingsReplacesTheSnapshotAndKeepsWhatIsSaved() async throws {
        try await withStore { store in
            let http = try bothRankings()
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: now), now: now)
            let github = try await store.repos(period: .monthly, now: now)
            #expect(!github.isEmpty && github.allSatisfy { $0.source == "github_trending" })
            let pinned = github[0]
            #expect(try await store.setSaved(true, id: pinned.id))

            try await store.setRepoRanking(.trendshift)
            // Chosen, not yet fetched: the other ranking's snapshot is not shown under its name.
            #expect(try await store.repos(period: .monthly, now: now).isEmpty)
            let later = now.addingTimeInterval(3600)
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: later), now: later)

            // Trendshift's own order and caps: rank, not stars gained or total stars.
            let daily = try await store.repos(period: .daily, now: later)
            #expect(daily.map(\.title) == TrendshiftAdapter.repos(html: try page("trendshift_daily.html")).prefix(10).map(\.name))
            let monthly = try await store.repos(period: .monthly, now: later)
            #expect(monthly.count == 25)
            #expect(monthly.map(\.title) == TrendshiftAdapter.repos(html: try page("trendshift_monthly.html")).map(\.name))
            #expect(monthly.map { $0.extra["rank_monthly"] } == (1...25).map { String($0) })
            #expect(try await store.repos(period: .weekly, now: later).count == 20)

            // GitHub's unsaved rows are gone, the saved one stays, in Saved only.
            let rows = try await store.items(since: .distantPast)
            #expect(rows.filter { $0.source == "github_trending" }.map(\.id) == [pinned.id])
            #expect(try await store.saved().map(\.id) == [pinned.id])
            #expect(!monthly.contains { $0.id == pinned.id })
        }
    }

    @Test func aBrokenTrendshiftPageKeepsTheLastSnapshot() async throws {
        try await withStore { store in
            let http = try bothRankings()
            try await store.setRepoRanking(.trendshift)
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: now), now: now)
            let before = try await store.repos(period: .daily, now: now)
            #expect(before.count == 10)

            await http.set("https://trendshift.io/", HTTPResponse(status: 200, body: Data("<html></html>".utf8)))
            let later = now.addingTimeInterval(3600)
            let summary = try await Refresh.run(store: store, http: http, adapters: rankings(at: later), now: later)
            #expect(summary.sources.map(\.source) == ["trendshift"])
            #expect(summary.sources[0].error?.contains("no repositories found on the daily page") == true)
            #expect(try await store.repos(period: .daily, now: later) == before)
        }
    }

    /// A saved repository that left GitHub trending is not GitHub's snapshot when GitHub is
    /// chosen again: Trendshift's refresh removed the unsaved rows of GitHub's last
    /// snapshot, so the saved leftover is GitHub's newest row, but not a snapshot.
    @Test func aSavedLeftoverIsNotTheSnapshotAfterSwitchingBack() async throws {
        try await withStore { store in
            func repo(_ name: String, fetched: Date, saved: Bool = false) -> Item {
                let url = "https://github.com/\(name)"
                return Item(id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: name, url: url,
                            publishedAt: fetched, score: 10, extra: ["stars_weekly": "5"], fetchedAt: fetched, saved: saved)
            }
            let older = now.addingTimeInterval(-7200), newer = now.addingTimeInterval(-3600)
            try await store.upsert([repo("o/left", fetched: older, saved: true), repo("o/a", fetched: newer), repo("o/b", fetched: newer)])
            try await store.setSourceState(SourceState(source: "github_trending", lastFetch: newer))
            #expect(try await store.repos(period: .weekly, now: now).map(\.title) == ["o/a", "o/b"])

            try await store.setRepoRanking(.trendshift)
            _ = try await Refresh.run(store: store, http: try bothRankings(), adapters: rankings(at: now), now: now)
            try await store.setRepoRanking(.github)
            #expect(try await store.repos(period: .weekly, now: now).isEmpty)
            #expect(try await store.saved().map(\.title) == ["o/left"])
        }
    }

    /// GitHub's ETags describe its last snapshot. Once Trendshift's snapshot replaced it,
    /// they are not sent again: switching back fetches GitHub's pages in full, so the tab is
    /// not left empty by three 304s for rows that no longer exist.
    @Test func validatorsOfADisplacedSnapshotAreNotReused() async throws {
        try await withStore { store in
            let http = try bothRankings()
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: now), now: now)
            #expect(try await store.sourceState(for: "github_trending")?.etag != nil)
            try await store.setRepoRanking(.trendshift)
            let later = now.addingTimeInterval(60)
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: later), now: later)
            try await store.setRepoRanking(.github)
            let last = now.addingTimeInterval(120)
            _ = try await Refresh.run(store: store, http: http, adapters: rankings(at: last), now: last)
            #expect(try await !store.repos(period: .monthly, now: last).isEmpty)
            #expect(try await store.repos(period: .monthly, now: last).allSatisfy { $0.source == "github_trending" })
        }
    }

    /// A response of the ranking that is no longer chosen is not stored: the check is in the
    /// transaction that would write it, so a switch cannot land between check and write.
    @Test func aResponseOfARankingNoLongerChosenIsNotStored() async throws {
        try await withStore { store in
            let result = try await GitHubTrendingAdapter(now: { now }).fetch(since: .distantPast, http: try bothRankings(), state: nil)
            try await store.setRepoRanking(.trendshift)
            #expect(try await !store.commit(result.items, state: SourceState(source: "github_trending", etag: "x", lastFetch: now)))
            #expect(try await store.items(since: .distantPast).isEmpty)
            #expect(try await store.sourceState(for: "github_trending") == nil)
            try await store.setRepoRanking(.github)
            #expect(try await store.commit(result.items, state: SourceState(source: "github_trending", etag: "x", lastFetch: now)))
            #expect(try await !store.items(since: .distantPast).isEmpty)
        }
    }
}
