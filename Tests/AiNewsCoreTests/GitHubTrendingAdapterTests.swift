import Foundation
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func fixture(_ name: String, filePath: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

private func url(_ period: String) -> String { "https://github.com/trending?since=\(period)" }

/// Serves one canned page per URL and records every request with the validator it carried.
/// A request whose `If-None-Match` equals the page's ETag gets a 304, like the real server.
private actor FakeHTTP: HTTPClient {
    var pages: [String: HTTPResponse]
    private(set) var requests: [String] = []

    init(_ pages: [String: HTTPResponse]) { self.pages = pages }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        requests.append(url.absoluteString + (etag.map { " \($0)" } ?? ""))
        guard let page = pages[url.absoluteString] else { return HTTPResponse(status: 404) }
        return etag != nil && etag == page.etag ? HTTPResponse(status: 304, etag: etag) : page
    }

    func set(_ period: String, _ page: HTTPResponse) { pages[url(period)] = page }
    func clearRequests() { requests = [] }
}

/// The three captured pages, with made-up ETags.
private func capturedPages() throws -> FakeHTTP {
    FakeHTTP([
        url("daily"): HTTPResponse(status: 200, body: try fixture("github_trending_daily.html"), etag: "W/\"d1\""),
        url("weekly"): HTTPResponse(status: 200, body: try fixture("github_trending_weekly.html"), etag: "W/\"w1\""),
        url("monthly"): HTTPResponse(status: 200, body: try fixture("github_trending_monthly.html"), etag: "W/\"m1\""),
    ])
}

private func withStore(_ body: (Store) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(try Store(path: directory.appending(path: "ainews.sqlite").path))
}

/// A clock the test moves between refreshes.
private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@Suite struct GitHubTrendingAdapterTests {
    // MARK: Parsing

    @Test func pageGivesEveryRepositoryWithItsNumbers() throws {
        let repos = GitHubTrendingAdapter.repos(html: String(decoding: try fixture("github_trending_daily.html"), as: UTF8.self))
        #expect(repos.map(\.name) == [
            "elementalsouls/Claude-BugHunter", "obra/superpowers", "google-labs-code/stitch-skills", "mvanhorn/last30days-skill",
        ])
        #expect(repos[0] == GitHubTrendingAdapter.Repo(
            name: "elementalsouls/Claude-BugHunter",
            description: "A Claude Code skill bundle for bug hunting and external red-team work - 85 skills, 16 slash commands, "
                + "681 disclosed-report patterns curated across 24 core vulnerability classes, plus enterprise identity + "
                + "infrastructure attack matrices.",
            language: "Python", stars: 25_518, forks: 2_604, gained: 1_615
        ))
        // Entity in the description ("&amp;"), six-digit total.
        #expect(repos[1].description?.hasPrefix("An agentic skills framework & software development methodology") == true)
        #expect(repos[1].stars == 328_022)
        #expect(repos[1].gained == 916)
    }

    @Test func weeklyAndMonthlyLinesAreRead() throws {
        let weekly = GitHubTrendingAdapter.repos(html: String(decoding: try fixture("github_trending_weekly.html"), as: UTF8.self))
        #expect(weekly.map(\.gained) == [1_631, 2_619, 5_090, 325])
        let monthly = GitHubTrendingAdapter.repos(html: String(decoding: try fixture("github_trending_monthly.html"), as: UTF8.self))
        #expect(monthly.map(\.gained) == [26_738, 5_601, 20_206, 4_609, 18_637])
        // A link inside the description: the tags go, the text stays.
        #expect(monthly[2].description == "DeepTutor: Lifelong Personalized Tutoring. https://deeptutor.info/.")
    }

    @Test func missingLanguageAndMissingDescriptionAreNil() throws {
        let repos = GitHubTrendingAdapter.repos(html: String(decoding: try fixture("github_trending_edge_cases.html"), as: UTF8.self))
        #expect(repos.map(\.name) == ["github/advisory-database", "ed-donner/undercover", "greenshot/greenshot"])
        #expect(repos[0].language == nil)
        #expect(repos[0].description?.hasPrefix("Security vulnerability database") == true)
        #expect(repos[0].stars == 2_576)
        #expect(repos[0].gained == 0)
        #expect(repos[1].description == nil)
        #expect(repos[1].language == "Jupyter Notebook")
        #expect(repos[1].stars == 132)
        #expect(repos[1].forks == 321)
        // "1 star today", singular.
        #expect(repos[2].gained == 1)
        #expect(repos[2].language == "C#")
    }

    /// A page is one clean ranking or none: a repository twice, a row that cannot be read,
    /// or a name with a dot segment rejects the page, so a partial snapshot never replaces a
    /// complete one.
    @Test func aMalformedPageIsRejectedWhole() throws {
        func row(_ name: String, gained: String = "5 stars today") -> String {
            #"<article class="Box-row"><h2><a href="/\#(name)">x</a></h2>\#(gained)</article>"#
        }
        #expect(GitHubTrendingAdapter.repos(html: row("a/b") + row("c/d")).map(\.name) == ["a/b", "c/d"])
        #expect(GitHubTrendingAdapter.repos(html: row("a/b") + row("a/b")).isEmpty)
        #expect(GitHubTrendingAdapter.repos(html: row("a/b") + row("c/d", gained: "")).isEmpty)
        for name in ["../b", "a/..", "./b", "a/.", "a/b%20c"] {
            #expect(GitHubTrendingAdapter.repos(html: row("x/y") + row(name)).isEmpty, "\(name)")
        }
    }

    // MARK: Fetch

    @Test func fetchMergesTheThreePagesIntoOneItemPerRepository() async throws {
        let http = try capturedPages()
        let result = try await GitHubTrendingAdapter(now: { now }).fetch(since: .distantPast, http: http, state: nil)

        #expect(await http.requests == [url("daily"), url("weekly"), url("monthly")])
        #expect(result.etag == "W/\"d1\" W/\"w1\" W/\"m1\"")
        #expect(result.lastModified == nil)
        // 4 + 4 + 5 rows, 8 distinct repositories.
        #expect(result.items.count == 8)
        #expect(Set(result.items.map(\.id)).count == 8)

        // On all three pages.
        let stitch = try #require(result.items.first { $0.title == "google-labs-code/stitch-skills" })
        #expect(stitch.kind == .repo)
        #expect(stitch.source == "github_trending")
        #expect(stitch.url == "https://github.com/google-labs-code/stitch-skills")
        #expect(stitch.id == Item.makeID(canonicalKey: "https://github.com/google-labs-code/stitch-skills"))
        #expect(stitch.summary?.hasPrefix("A library of Agent Skills") == true)
        #expect(stitch.score == 13_479)
        #expect(stitch.extra == [
            "language": "TypeScript", "stars_total": "13479", "forks": "1593",
            "stars_daily": "311", "stars_weekly": "2619", "stars_monthly": "4609",
        ])
        #expect(stitch.publishedAt == now)
        #expect(stitch.fetchedAt == now)
        // The canonical step leaves a repository as it is.
        #expect(Canonical.item(stitch) == stitch)

        // On two pages: both keys, no third.
        let bugHunter = try #require(result.items.first { $0.title == "elementalsouls/Claude-BugHunter" })
        #expect(bugHunter.extra["stars_daily"] == "1615")
        #expect(bugHunter.extra["stars_monthly"] == "18637")
        #expect(bugHunter.extra["stars_weekly"] == nil)
        // On one page.
        let hermes = try #require(result.items.first { $0.title == "pookjw/HermesEnabler" })
        #expect(hermes.extra.keys.filter { $0.hasPrefix("stars_") }.sorted() == ["stars_total", "stars_weekly"])
        #expect(hermes.extra["language"] == "Objective-C")
    }

    @Test func itemWithoutLanguageOrDescriptionHasNoSuchFields() async throws {
        let http = try capturedPages()
        await http.set("daily", HTTPResponse(status: 200, body: try fixture("github_trending_edge_cases.html")))
        let result = try await GitHubTrendingAdapter(now: { now }).fetch(since: .distantPast, http: http, state: nil)
        let advisories = try #require(result.items.first { $0.title == "github/advisory-database" })
        #expect(advisories.extra == ["stars_total": "2576", "forks": "944", "stars_daily": "0"])
        #expect(try #require(result.items.first { $0.title == "ed-donner/undercover" }).summary == nil)
        // A page without an ETag leaves an empty slot.
        #expect(result.etag == " W/\"w1\" W/\"m1\"")
    }

    @Test func pageWithoutRepositoriesThrowsLayoutChanged() async throws {
        let http = try capturedPages()
        await http.set("weekly", HTTPResponse(status: 200, body: Data("<html><body><article class=\"Box-row\">Sign in</article></body></html>".utf8)))
        do {
            _ = try await GitHubTrendingAdapter().fetch(since: .distantPast, http: http, state: nil)
            Issue.record("expected an error")
        } catch {
            #expect("\(error)" == "no repositories found on the weekly page; its layout probably changed")
        }
    }

    @Test func errorStatusThrows() async throws {
        let http = try capturedPages()
        await http.set("monthly", HTTPResponse(status: 429))
        await #expect(throws: ScrapeError.self) {
            _ = try await GitHubTrendingAdapter().fetch(since: .distantPast, http: http, state: nil)
        }
    }

    // MARK: Conditional GET

    @Test func threeNotModifiedPagesReturnNothingAndTheGivenEtag() async throws {
        let http = try capturedPages()
        let state = SourceState(source: "github_trending", etag: "W/\"d1\" W/\"w1\" W/\"m1\"")
        let result = try await GitHubTrendingAdapter().fetch(since: .distantPast, http: http, state: state)
        #expect(result == FetchResult(items: [], etag: state.etag))
        #expect(await http.requests == [url("daily") + " W/\"d1\"", url("weekly") + " W/\"w1\"", url("monthly") + " W/\"m1\""])
    }

    @Test func onePageChangedRefetchesTheUnchangedOnesInFull() async throws {
        let http = try capturedPages()
        // Only the daily page moved on since the stored validators.
        let state = SourceState(source: "github_trending", etag: "W/\"d0\" W/\"w1\" W/\"m1\"")
        let result = try await GitHubTrendingAdapter(now: { now }).fetch(since: .distantPast, http: http, state: state)
        #expect(await http.requests == [
            url("daily") + " W/\"d0\"", url("weekly") + " W/\"w1\"", url("monthly") + " W/\"m1\"",
            url("weekly"), url("monthly"),
        ])
        // The whole snapshot, not only the page that changed.
        #expect(result.items.count == 8)
        #expect(result.items.first { $0.title == "pookjw/HermesEnabler" }?.extra["stars_weekly"] == "325")
        #expect(result.etag == "W/\"d1\" W/\"w1\" W/\"m1\"")
    }

    // MARK: Freshness, through the real refresh

    @Test func listsFollowThePagesAndSavedRepositoriesSurvive() async throws {
        try await withStore { store in
            let http = try capturedPages()
            let clock = Clock(now)
            let adapter = GitHubTrendingAdapter(now: { clock.now })
            let titles = { (period: Period) in try await store.repos(period: period, now: clock.now).map(\.title) }

            let first = try await Refresh.run(store: store, http: http, adapters: [adapter], now: clock.now)
            #expect(first == RefreshSummary(sources: [.init(source: "github_trending", itemCount: 8, error: nil, windowCount: 8)], removed: 0))
            // Ranked by stars gained in the period, not by total stars.
            #expect(try await titles(.daily) == [
                "elementalsouls/Claude-BugHunter", "obra/superpowers", "mvanhorn/last30days-skill", "google-labs-code/stitch-skills",
            ])
            #expect(try await titles(.weekly) == [
                "mvanhorn/last30days-skill", "google-labs-code/stitch-skills", "backnotprop/plannotator", "pookjw/HermesEnabler",
            ])
            #expect(try await titles(.monthly) == [
                "Nutlope/hallmark", "HKUDS/DeepTutor", "elementalsouls/Claude-BugHunter", "backnotprop/plannotator",
                "google-labs-code/stitch-skills",
            ])
            // Similar "owner/name" titles never cluster.
            #expect(try await store.items(since: .distantPast).allSatisfy { $0.clusterID == nil })

            // The user pins two repositories; one of them is about to leave trending.
            let superpowers = Item.makeID(canonicalKey: "https://github.com/obra/superpowers")
            let bugHunter = Item.makeID(canonicalKey: "https://github.com/elementalsouls/Claude-BugHunter")
            try await store.setSaved(true, id: superpowers)
            try await store.setSaved(true, id: bugHunter)

            // An hour later nothing changed: three 304s, no rows written, lists as before.
            clock.now = now.addingTimeInterval(hour)
            await http.clearRequests()
            let second = try await Refresh.run(store: store, http: http, adapters: [adapter], now: clock.now)
            #expect(second == RefreshSummary(sources: [.init(source: "github_trending", itemCount: 0, error: nil, windowCount: 8)], removed: 0))
            #expect(await http.requests.count == 3)
            #expect(try await titles(.daily).count == 4)
            #expect(try await titles(.monthly).count == 5)
            #expect(try await store.sourceState(for: "github_trending")?.lastFetch == clock.now)

            // Another hour later the daily page shows other repositories.
            clock.now = now.addingTimeInterval(2 * hour)
            await http.set("daily", HTTPResponse(status: 200, body: try fixture("github_trending_edge_cases.html"), etag: "W/\"d2\""))
            let third = try await Refresh.run(store: store, http: http, adapters: [adapter], now: clock.now)
            // 3 new repositories, 10 on the pages now. Only obra/superpowers left every page,
            // and it is saved; the other three old daily ones are on another page too. The
            // window count is the snapshot: the saved one that left does not count.
            #expect(third.sources == [.init(source: "github_trending", itemCount: 10, error: nil, windowCount: 10)])
            #expect(third.removed == 0)
            #expect(try await titles(.daily) == ["greenshot/greenshot", "github/advisory-database", "ed-donner/undercover"])
            // Still on their other pages, with fresh numbers and without the daily key.
            #expect(try await titles(.weekly).count == 4)
            #expect(try await titles(.monthly).contains("elementalsouls/Claude-BugHunter"))
            let stored = try #require(try await store.item(id: bugHunter))
            #expect(stored.extra["stars_daily"] == nil)
            #expect(stored.extra["stars_monthly"] == "18637")
            #expect(stored.saved)
            #expect(stored.publishedAt == now)  // first seen
            #expect(stored.fetchedAt == clock.now)

            // The pinned repository that left trending is in Saved, with its content, and
            // in no list.
            let pinned = try #require(try await store.item(id: superpowers))
            #expect(pinned.saved)
            #expect(pinned.summary?.hasPrefix("An agentic skills framework") == true)
            #expect(pinned.extra["stars_daily"] == "916")
            #expect(Set(try await store.saved().map(\.title)) == ["obra/superpowers", "elementalsouls/Claude-BugHunter"])
            for period in Period.allCases {
                #expect(try await !titles(period).contains("obra/superpowers"))
            }

            // The daily page changes back: the unsaved repositories that were only on the
            // previous daily page are deleted, the pinned one is listed again.
            clock.now = now.addingTimeInterval(3 * hour)
            await http.set("daily", HTTPResponse(status: 200, body: try fixture("github_trending_daily.html"), etag: "W/\"d3\""))
            let fourth = try await Refresh.run(store: store, http: http, adapters: [adapter], now: clock.now)
            #expect(fourth.removed == 3)
            #expect(try await store.item(id: Item.makeID(canonicalKey: "https://github.com/greenshot/greenshot")) == nil)
            #expect(try await titles(.daily).contains("obra/superpowers"))
            #expect(try await store.items(since: .distantPast).count == 8)

            // Trending for longer than the 30 day window: nothing is cleaned up, because for
            // repositories the window is the snapshot.
            clock.now = now.addingTimeInterval(40 * 86_400)
            await http.set("daily", HTTPResponse(status: 200, body: try fixture("github_trending_daily.html"), etag: "W/\"d4\""))
            let later = try await Refresh.run(store: store, http: http, adapters: [adapter], now: clock.now)
            #expect(later.removed == 0)
            #expect(try await titles(.weekly).count == 4)
        }
    }

    // MARK: Store.repos

    @Test func reposPeriodsRankByStarsGained() async throws {
        try await withStore { store in
            #expect(Constants.repoListLimit(.daily) == 10)
            #expect(try await store.repos(period: .weekly, now: now).isEmpty)

            func repo(_ n: Int, extra: [String: String], fetchedAt: Date = now) -> Item {
                let url = "https://github.com/owner/repo\(n)"
                return Item(
                    id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: "owner/repo\(n)",
                    url: url, publishedAt: now, score: 1_000 - n, extra: extra, fetchedAt: fetchedAt
                )
            }
            // 12 repositories on every page. Daily and total rank them 1...12, weekly the
            // other way round, and monthly compares as numbers ("900" < "10000").
            try await store.upsert((1...12).map {
                repo($0, extra: [
                    "stars_daily": "\(100 - $0)", "stars_weekly": "\($0 * 1_000)", "stars_monthly": $0 == 12 ? "900" : "\(10_000 + $0)",
                ])
            } + [
                // Only on the weekly page.
                repo(13, extra: ["stars_weekly": "50000"]),
                // An earlier snapshot (kept because saved): never listed.
                repo(14, extra: ["stars_daily": "99999", "stars_weekly": "99999", "stars_monthly": "99999"], fetchedAt: now.addingTimeInterval(-hour)),
                // A paper with the same key is not a repository.
                Item(id: "paper", kind: .paper, source: "hf_papers", title: "Paper", url: "https://example.com/paper",
                     publishedAt: now, score: 5, extra: ["stars_daily": "777777"], fetchedAt: now),
            ])
            let numbers = { (period: Period) in
                try await store.repos(period: period, now: now).map { Int($0.title.dropFirst("owner/repo".count))! }
            }
            #expect(try await numbers(.daily) == Array(1...10))
            // Weekly and monthly hold all the page has, fewer than their limits.
            #expect(try await numbers(.weekly) == [13] + Array((1...12).reversed()))
            #expect(try await numbers(.monthly) == Array((1...11).reversed()) + [12])
            // A snapshot older than the window is not shown.
            #expect(try await store.repos(period: .daily, now: now.addingTimeInterval(32 * 86_400)).isEmpty)
        }
    }

    @Test func eachReposPeriodIsCappedAtItsOwnLimit() async throws {
        #expect(Period.allCases.map(Constants.repoListLimit) == [10, 20, 30])
        try await withStore { store in
            // 35 repositories on every page, more than any period's limit.
            try await store.upsert((1...35).map { n in
                let url = "https://github.com/owner/repo\(n)"
                return Item(
                    id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: "owner/repo\(n)",
                    url: url, publishedAt: now, score: 1_000 - n,
                    extra: ["stars_daily": "\(100 - n)", "stars_weekly": "\(200 - n)", "stars_monthly": "\(300 - n)"],
                    fetchedAt: now
                )
            })
            for period in Period.allCases {
                let titles = try await store.repos(period: period, now: now).map(\.title)
                #expect(titles == (1...Constants.repoListLimit(period)).map { "owner/repo\($0)" })
            }
        }
    }
}
