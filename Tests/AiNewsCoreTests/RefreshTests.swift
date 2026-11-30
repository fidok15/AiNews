import Foundation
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
