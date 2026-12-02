import Foundation
import SQLite3
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

private func withStore(_ body: (Store) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(try Store(path: directory.appending(path: "ainews.sqlite").path))
}

/// Fake adapters never use it; a call would be a test hitting the network.
private struct NoHTTP: HTTPClient {
    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

private struct Boom: Error {}

private struct FakeAdapter: SourceAdapter {
    let source: String
    let handler: @Sendable (Date, SourceState?) throws -> FetchResult

    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        try handler(since, state)
    }
}

private func news(_ title: String, url: String, source: String, ageDays: Double = 1) -> Item {
    Item(
        id: Item.makeID(canonicalKey: url), kind: .news, source: source, title: title, url: url,
        publishedAt: now.addingTimeInterval(-ageDays * day), fetchedAt: now
    )
}

@Test func refreshStoresCanonicalItemsAndWritesSourceState() async throws {
    try await withStore { store in
        let adapter = FakeAdapter(source: "openai") { since, state in
            // 30 days back, rounded down to the start of that UTC day (`now` is 08:00 UTC).
            #expect(since == now.addingTimeInterval(-30 * day - 8 * 3600))
            #expect(state == nil)
            return FetchResult(
                items: [
                    news("Voxtral 3", url: "https://Example.com/voxtral-3/?utm_source=rss", source: "openai"),
                    news("Voxtral 3", url: "https://example.com/voxtral-3#top", source: "openai"),
                ],
                etag: "\"v1\"", lastModified: "Wed, 21 Oct 2026 07:28:00 GMT"
            )
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)

        #expect(summary == RefreshSummary(sources: [.init(source: "openai", itemCount: 2, error: nil, windowCount: 1)], removed: 0))
        let stored = try await store.items(since: .distantPast)
        #expect(stored.map(\.url) == ["https://example.com/voxtral-3"])
        #expect(stored.first?.clusterID == nil)
        #expect(try await store.sourceState(for: "openai") == SourceState(
            source: "openai", etag: "\"v1\"", lastModified: "Wed, 21 Oct 2026 07:28:00 GMT", lastFetch: now
        ))
    }
}

@Test func notModifiedResultStillUpdatesLastFetch() async throws {
    try await withStore { store in
        let earlier = now.addingTimeInterval(-3600)
        try await store.setSourceState(SourceState(source: "openai", etag: "\"v1\"", lastModified: "then", lastFetch: earlier))
        // What an adapter does on 304: no items, the validators it was given.
        let adapter = FakeAdapter(source: "openai") { _, state in
            #expect(state?.etag == "\"v1\"")
            #expect(state?.lastFetch == earlier)
            return FetchResult(items: [], etag: state?.etag, lastModified: state?.lastModified)
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)

        #expect(summary.sources == [.init(source: "openai", itemCount: 0, error: nil, windowCount: 0)])
        #expect(try await store.sourceState(for: "openai") == SourceState(
            source: "openai", etag: "\"v1\"", lastModified: "then", lastFetch: now
        ))
    }
}

@Test func failingSourceIsRecordedAndDoesNotAffectTheOthers() async throws {
    try await withStore { store in
        let before = SourceState(source: "meta", etag: "\"old\"", lastModified: nil, lastFetch: now.addingTimeInterval(-7200))
        try await store.setSourceState(before)
        let failing = FakeAdapter(source: "meta") { _, _ in throw Boom() }
        let working = FakeAdapter(source: "openai") { _, _ in
            FetchResult(items: [news("Voxtral 3", url: "https://example.com/voxtral-3", source: "openai")])
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [failing, working], now: now)

        // Results come back in adapter order, whichever finished first.
        #expect(summary.sources.map(\.source) == ["meta", "openai"])
        #expect(summary.sources[0].itemCount == nil)
        #expect(summary.sources[0].error == "Boom(); the next refresh retries")
        #expect(summary.sources[1] == .init(source: "openai", itemCount: 1, error: nil, windowCount: 1))
        #expect(try await store.items(since: .distantPast).count == 1)
        #expect(try await store.sourceState(for: "meta") == before)
        #expect(try await store.sourceState(for: "openai")?.lastFetch == now)
    }
}

@Test func cleanupRemovesOldItemsButSparesSavedOnes() async throws {
    try await withStore { store in
        let oldSaved = news("Old saved", url: "https://example.com/old-saved", source: "openai", ageDays: 60)
        let oldUnsaved = news("Old unsaved", url: "https://example.com/old-unsaved", source: "openai", ageDays: 31)
        try await store.upsert([oldSaved, oldUnsaved])
        try await store.setSaved(true, id: oldSaved.id)

        let adapter = FakeAdapter(source: "openai") { _, _ in
            FetchResult(items: [news("Fresh", url: "https://example.com/fresh", source: "openai")])
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)

        #expect(summary.removed == 1)
        #expect(Set(try await store.items(since: .distantPast).map(\.title)) == ["Old saved", "Fresh"])
        #expect(try await store.saved().map(\.title) == ["Old saved"])
    }
}

@Test func clusterIDsAreWrittenAndClearedWhenTheMatchIsGone() async throws {
    try await withStore { store in
        let first = news("Introducing Gemini 3", url: "https://deepmind.example/gemini-3", source: "deepmind", ageDays: 2)
        let second = news("Gemini 3: our most intelligent model yet", url: "https://blog.example/gemini-3", source: "googleai", ageDays: 1)
        let other = news("Voxtral 3", url: "https://example.com/voxtral-3", source: "mistral")
        let adapters = [
            FakeAdapter(source: "deepmind") { _, _ in FetchResult(items: [first]) },
            FakeAdapter(source: "googleai") { _, _ in FetchResult(items: [second, other]) },
        ]
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: adapters, now: now)

        #expect(try await store.item(id: first.id)?.clusterID == first.id)
        #expect(try await store.item(id: second.id)?.clusterID == first.id)
        #expect(try await store.item(id: other.id)?.clusterID == nil)

        // A month later the lead has left the window: the remaining member is alone again.
        let later = now.addingTimeInterval(29.5 * day)
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [], now: later)
        #expect(try await store.item(id: first.id) == nil)
        #expect(try await store.item(id: second.id)?.clusterID == nil)
    }
}

@Test func refreshIsDueByAgeOfTheOldestFetch() {
    // Never fetched.
    #expect(Refresh.isDue(oldestLastFetch: nil, minimumAge: Constants.openRefreshMinimumAge, now: now))
    // Opened 20 minutes after the last fetch: due on open, not yet for the background timer.
    let last = now.addingTimeInterval(-20 * 60)
    #expect(Refresh.isDue(oldestLastFetch: last, minimumAge: Constants.openRefreshMinimumAge, now: now))
    #expect(!Refresh.isDue(oldestLastFetch: last, minimumAge: Constants.backgroundRefreshInterval, now: now))
    #expect(Refresh.isDue(oldestLastFetch: now.addingTimeInterval(-3600), minimumAge: Constants.backgroundRefreshInterval, now: now))
    #expect(!Refresh.isDue(oldestLastFetch: now.addingTimeInterval(-60), minimumAge: Constants.openRefreshMinimumAge, now: now))
}

/// Records every request and answers each with a 404, so a real adapter fails fast.
private actor Recorder: HTTPClient {
    var urls: [URL] = []
    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        urls.append(url)
        return HTTPResponse(status: 404)
    }
}

@Test func aSourceThatIsOffIsNotRequestedAndNeitherIsArxiv() async throws {
    try await withStore { store in
        // A stored paper without categories: with papers on, the refresh asks arXiv for them.
        try await store.upsert([Item(
            id: Item.makeID(canonicalKey: "2401.00001"), kind: .paper, source: "hf_papers", title: "A paper",
            url: "https://huggingface.co/papers/2401.00001", publishedAt: now.addingTimeInterval(-day),
            extra: ["arxiv_id": "2401.00001"], fetchedAt: now
        )])
        try await store.setEnabled(false, source: "hf_papers")
        try await store.setEnabled(false, source: "github_trending")
        let http = Recorder()
        let other = FakeAdapter(source: "openai") { _, _ in FetchResult(items: []) }
        let summary = try await Refresh.run(
            store: store, http: http, adapters: [HFPapersAdapter(now: { now }), GitHubTrendingAdapter(), other], now: now
        )
        #expect(await http.urls.isEmpty)
        #expect(summary.sources.map(\.source) == ["openai"])
        #expect(try await store.sourceState(for: "hf_papers") == nil)

        // On again, the same refresh requests Hugging Face and arXiv.
        try await store.setEnabled(true, source: "hf_papers")
        _ = try await Refresh.run(store: store, http: http, adapters: [HFPapersAdapter(now: { now }), GitHubTrendingAdapter()], now: now)
        let hosts = Set(await http.urls.compactMap(\.host))
        #expect(hosts == ["huggingface.co", "export.arxiv.org"], "\(hosts)")
    }
}

@Test func refreshNeverStoresANonWebURL() async throws {
    try await withStore { store in
        let adapter = FakeAdapter(source: "openai") { _, _ in
            var story = news("Story", url: "https://example.com/story", source: "openai")
            story.extra["hn_url"] = "x-myapp://run"
            story.extra["lobsters_url"] = "file:///etc/passwd"
            return FetchResult(items: [
                news("Local file", url: "file:///Applications/Calculator.app", source: "openai"),
                news("Share", url: "smb://server/share", source: "openai"),
                story,
            ], etag: nil, lastModified: nil)
        }
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)
        let stored = try await store.items(since: .distantPast)
        #expect(stored.map(\.url) == ["https://example.com/story"])
        #expect(stored.first?.extra["hn_url"] == nil)
        #expect(stored.first?.extra["lobsters_url"] == nil)
    }
}

@Test func aSourceWithNothingInTheWindowSaysSoInsteadOfLookingHealthy() async throws {
    try await withStore { store in
        // Answers, but only with posts older than the window, as Meta AI's listing does.
        let stale = FakeAdapter(source: "meta_ai") { _, _ in FetchResult(items: []) }
        let fresh = FakeAdapter(source: "openai") { _, _ in
            FetchResult(items: [news("Voxtral 3", url: "https://example.com/voxtral-3", source: "openai")])
        }
        // A community whose only story links to a publisher's row: still a healthy source.
        let community = FakeAdapter(source: "hackernews") { _, _ in
            var story = news("Voxtral 3", url: "https://example.com/voxtral-3", source: "hackernews")
            story.extra["hn_url"] = "https://news.ycombinator.com/item?id=1"
            return FetchResult(items: [story])
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [stale, fresh, community], now: now)

        #expect(summary.sources.map(\.windowCount) == [0, 1, 1])
        #expect(summary.sources.map(\.outcome) == ["no posts in the last 30 days", "1 item", "1 item"])
    }
}

@Test func errorsReachTheUserAsOnePlainLine() {
    #expect(Refresh.reason(URLError(.timedOut)) == "the request timed out")
    // What URLSession throws carries the URL, which must not show.
    let url = "https://export.arxiv.org/api/query?id_list=2611.00001,2611.00002"
    let dump = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
        NSURLErrorFailingURLErrorKey: URL(string: url)!, NSLocalizedDescriptionKey: "The request timed out.",
    ])
    #expect(Refresh.reason(dump) == "the request timed out")
    let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: [
        NSURLErrorFailingURLErrorKey: URL(string: url)!, NSLocalizedDescriptionKey: "The Internet connection appears to be offline.",
    ])
    #expect(Refresh.reason(offline) == "there is no internet connection")
    #expect(Refresh.reason(RSSError(source: "openai", status: 503)) == "the feed answered HTTP 503")
    #expect(Refresh.reason(NSError(domain: XMLParser.errorDomain, code: 4)) == "the answer could not be read")
    #expect(Refresh.reason(Boom()) == "Boom()")
}

/// An adapter that runs async code, for tests that act while a refresh is under way.
private struct AsyncAdapter: SourceAdapter {
    let source: String
    let handler: @Sendable (HTTPClient) async throws -> FetchResult

    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        try await handler(http)
    }
}

/// Two refreshes of one database never run at once, in one process or two (each opens its
/// own `Store`); the second says so. The lock goes with the refresh that held it.
@Test func aSecondRefreshOfTheSameDatabaseSaysOneIsRunning() async throws {
    try await withStore { store in
        let (started, startedNow) = AsyncStream.makeStream(of: Void.self)
        let (release, releaseNow) = AsyncStream.makeStream(of: Void.self)
        let slow = AsyncAdapter(source: "openai") { _ in
            startedNow.yield()
            for await _ in release { break }
            return FetchResult(items: [])
        }
        let first = Task { try await Refresh.run(store: store, http: NoHTTP(), adapters: [slow], now: now) }
        for await _ in started { break }

        let other = try Store(path: store.path)
        await #expect(throws: RefreshBusy()) { try await Refresh.run(store: other, http: NoHTTP(), adapters: [], now: now) }
        #expect(Refresh.isRunning(store.path))
        releaseNow.yield()
        _ = try await first.value
        #expect(!Refresh.isRunning(store.path))
        _ = try await Refresh.run(store: other, http: NoHTTP(), adapters: [], now: now)
    }
}

/// A source's items and its validators are stored together or not at all.
@Test func itemsAndValidatorsOfASourceCommitTogether() async throws {
    try await withStore { store in
        var db: OpaquePointer?
        #expect(sqlite3_open(store.path, &db) == SQLITE_OK)
        let failing = "CREATE TRIGGER no_state BEFORE INSERT ON source_state BEGIN SELECT RAISE(ABORT, 'disk full'); END;"
        #expect(sqlite3_exec(db, failing, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let adapter = FakeAdapter(source: "openai") { _, _ in
            FetchResult(items: [news("Voxtral 3", url: "https://example.com/voxtral-3", source: "openai")], etag: "\"v2\"")
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)
        #expect(summary.sources.first?.error != nil)
        #expect(try await store.items(since: .distantPast).isEmpty)
        #expect(try await store.sourceState(for: "openai") == nil)
    }
}

/// What an adapter still owes is stored with its validators and handed back next time.
@Test func whatASourceOwesIsHandedBackOnTheNextRefresh() async throws {
    try await withStore { store in
        let adapter = FakeAdapter(source: "anthropic") { _, state in
            FetchResult(items: [], owed: (state?.owed ?? []) + ["https://example.com/\(state?.owed.count ?? 0)"])
        }
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)
        #expect(try await store.sourceState(for: "anthropic")?.owed == ["https://example.com/0", "https://example.com/1"])
    }
}

/// The label pass writes only its own keys: a paper refreshed meanwhile keeps the new values.
@Test func labellingPatchesOnlyItsOwnKeys() async throws {
    let paper = Item(
        id: Item.makeID(canonicalKey: "2401.00001"), kind: .paper, source: "hf_papers", title: "A speech model",
        url: "https://arxiv.org/abs/2401.00001", publishedAt: now.addingTimeInterval(-day),
        extra: ["arxiv_id": "2401.00001", "github_stars": "1"], fetchedAt: now
    )
    /// While arXiv is asked, another writer stores newer numbers for the paper.
    actor Interloper: HTTPClient {
        let store: Store, newer: Item
        init(store: Store, newer: Item) { (self.store, self.newer) = (store, newer) }
        func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
            try await store.upsert([newer])
            return HTTPResponse(status: 404)
        }
    }
    try await withStore { store in
        try await store.upsert([paper])
        var newer = paper
        newer.extra["github_stars"] = "99"
        _ = try await Refresh.run(store: store, http: Interloper(store: store, newer: newer), adapters: [], now: now)
        let row = try #require(try await store.item(id: paper.id))
        #expect(row.extra["github_stars"] == "99")
        #expect(row.extra["topics"] != nil)
    }
}

/// A publisher's row that a community links to stays while either part is in the window,
/// so the community's next fetch merges into it instead of bringing back a row of its own.
@Test func aMergedRowStaysWhileItsCommunityPostIsInTheWindow() async throws {
    try await withStore { store in
        let url = "https://example.com/voxtral-3"
        let publisher = news("Voxtral 3", url: url, source: "openai", ageDays: 29)
        var community = news("Voxtral 3 is out", url: url, source: "hackernews", ageDays: 1)
        community.extra = ["hn_url": "https://news.ycombinator.com/item?id=1", "hn_points": "300"]
        let post = community
        let hn = FakeAdapter(source: "hackernews") { since, _ in FetchResult(items: post.publishedAt >= since ? [post] : []) }
        _ = try await Refresh.run(
            store: store, http: NoHTTP(), adapters: [FakeAdapter(source: "openai") { _, _ in FetchResult(items: [publisher]) }, hn],
            now: now
        )
        // Five days on the article is older than the window, the discussion is not.
        let later = now.addingTimeInterval(5 * day)
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [hn], now: later)
        let row = try #require(try await store.item(id: publisher.id))
        #expect(row.source == "openai" && row.title == "Voxtral 3" && row.extra["hn_points"] == "300")
        // Once the discussion has left the window too, the row goes and does not come back.
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [hn], now: now.addingTimeInterval(31 * day))
        #expect(try await store.items(since: .distantPast).isEmpty)
    }
}

/// Turned off while a refresh runs, a source gets no further requests from it, and with
/// papers off neither does arXiv; it has no entry in the summary, like a source that was off.
@Test func aSourceTurnedOffDuringARefreshIsNotRequestedAgain() async throws {
    /// Turns Hugging Face off when it answers the first time.
    actor SwitchOff: HTTPClient {
        let store: Store
        var urls: [URL] = []
        init(store: Store) { self.store = store }
        func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
            urls.append(url)
            try await store.setEnabled(false, source: "hf_papers")
            return HTTPResponse(status: 200, body: Data("[]".utf8))
        }
    }
    try await withStore { store in
        try await store.upsert([Item(
            id: Item.makeID(canonicalKey: "2401.00001"), kind: .paper, source: "hf_papers", title: "A paper",
            url: "https://arxiv.org/abs/2401.00001", publishedAt: now.addingTimeInterval(-day),
            extra: ["arxiv_id": "2401.00001"], fetchedAt: now
        )])
        let http = SwitchOff(store: store)
        let summary = try await Refresh.run(store: store, http: http, adapters: [HFPapersAdapter(now: { now })], now: now)
        #expect(await http.urls.count == 1)
        #expect(summary.sources.isEmpty)
        #expect(try await store.sourceState(for: "hf_papers") == nil)
    }
}

/// Turned on while a refresh runs, a source is fetched by a follow-up when it ends.
@Test func aSourceTurnedOnDuringARefreshIsFetchedWhenItEnds() async throws {
    try await withStore { store in
        try await store.setEnabled(false, source: "mistral")
        let openai = AsyncAdapter(source: "openai") { _ in
            try await store.setEnabled(true, source: "mistral")
            return FetchResult(items: [])
        }
        let mistral = FakeAdapter(source: "mistral") { _, _ in
            FetchResult(items: [news("Voxtral 3", url: "https://example.com/voxtral-3", source: "mistral")])
        }
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [openai, mistral], now: now)
        #expect(summary.sources.map(\.source) == ["openai", "mistral"])
        #expect(try await store.sourceState(for: "mistral")?.lastFetch == now)
        #expect(try await store.items(since: .distantPast).count == 1)
    }
}

private func repo(_ name: String, firstSeen: Double, fetched: Double, saved: Bool = false) -> Item {
    Item(
        id: Item.makeID(canonicalKey: "https://github.com/\(name)"), kind: .repo, source: "github_trending",
        title: name, url: "https://github.com/\(name)", publishedAt: now.addingTimeInterval(-firstSeen * day),
        score: 100, extra: ["stars_weekly": "10"], fetchedAt: now.addingTimeInterval(-fetched * day), saved: saved
    )
}

/// What a trending fetch answers when all three pages are unchanged.
private let unchangedTrending = FakeAdapter(source: "github_trending") { _, state in FetchResult(items: [], etag: state?.etag) }

/// A snapshot the pages keep confirming (304) is current, however long ago it changed.
@Test func anUnchangedTrendingSnapshotStaysWhileThePagesConfirmIt() async throws {
    try await withStore { store in
        try await store.upsert([repo("o/old", firstSeen: 40, fetched: 40)])
        try await store.setSourceState(SourceState(source: "github_trending", etag: "a b c", lastFetch: now.addingTimeInterval(-day)))
        #expect(try await store.repos(period: .weekly, now: now).map(\.title) == ["o/old"])
        _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [unchangedTrending], now: now)
        #expect(try await store.repos(period: .weekly, now: now).map(\.title) == ["o/old"])
    }
}

/// Trending's window count is the current snapshot: a saved repository that left it does
/// not count, one first seen long ago that is still on it does.
@Test func trendingCountsTheCurrentSnapshot() async throws {
    try await withStore { store in
        try await store.upsert([
            repo("o/left", firstSeen: 5, fetched: 4, saved: true),
            repo("o/long1", firstSeen: 40, fetched: 3), repo("o/long2", firstSeen: 40, fetched: 3),
            repo("o/new", firstSeen: 2, fetched: 3),
        ])
        let summary = try await Refresh.run(store: store, http: NoHTTP(), adapters: [unchangedTrending], now: now)
        #expect(summary.sources.first?.windowCount == 3)
    }
}

/// A hidden story is hidden as a whole, whichever of its rows was picked, and stays hidden
/// when a refresh adds a row to it, when its lead changes, and when the rows that were there
/// when it was hidden are gone. Every other story, and the list's limit, is as before.
@Test func aHiddenStoryStaysHiddenAsAWhole() async throws {
    try await withStore { store in
        let first = news("Voxtral 3 is out", url: "https://news.example/voxtral", source: "the_verge", ageDays: 3)
        let second = news("Voxtral 3 is out now", url: "https://tech.example/voxtral", source: "techcrunch", ageDays: 2)
        // Announced later by its publisher, who then leads the story.
        let publisher = news("Introducing Voxtral 3", url: "https://mistral.example/voxtral-3", source: "mistral", ageDays: 1)
        let fillers = (1...25).map { news("Filler\($0) topic\($0)", url: "https://f.example/\($0)", source: "openai", ageDays: 4) }
        func refresh(_ items: [Item], now: Date = now) async throws {
            let adapter = FakeAdapter(source: "openai") { _, _ in FetchResult(items: items) }
            _ = try await Refresh.run(store: store, http: NoHTTP(), adapters: [adapter], now: now)
        }
        func shown(_ now: Date = now) async throws -> [String] { try await store.news(period: .monthly, now: now).map(\.item.title) }
        func onlyFillers() async throws -> Bool {
            let titles = try await shown()
            return titles.count == 20 && titles.allSatisfy { $0.hasPrefix("Filler") }
        }

        try await refresh([first, second] + fillers)
        let before = try await shown()
        #expect(before.first == first.title && before.count == 20)
        // Hidden from its second source; counted once.
        #expect(try await store.hide(id: second.id))
        #expect(try await onlyFillers())
        #expect(try await store.hiddenCount() == 1)

        try await refresh([publisher])
        #expect(try await store.item(id: first.id)?.clusterID == publisher.id)
        #expect(try await onlyFillers())

        // The first two have left the window; the publisher's post, alone now, was never
        // listed when the story was hidden.
        let later = now.addingTimeInterval(29.5 * day)
        try await refresh([], now: later)
        #expect(try await store.item(id: first.id) == nil)
        #expect(try await store.item(id: second.id) == nil)
        #expect(try await store.item(id: publisher.id)?.clusterID == nil)
        #expect(try await shown(later).isEmpty)
        #expect(try await store.hiddenCount() == 1)

        // Undone by the row it was hidden with: the whole story is back.
        try await store.unhide(id: second.id)
        #expect(try await shown(later) == [publisher.title])
    }
}
