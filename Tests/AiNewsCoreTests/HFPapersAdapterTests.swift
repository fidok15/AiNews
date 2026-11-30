import Foundation
import Testing

@testable import AiNewsCore

private func date(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

private let now = date("2026-11-27T15:00:00Z")
// A short window keeps the day lists readable; the adapter takes any `since`.
private let since = date("2026-11-20T15:00:00Z")
private let adapter = HFPapersAdapter(now: { now })

private let fixture = try! Data(
    contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/hf_daily_papers_2026-11-26.json"))

/// Answers per requested day and records which days were asked for. Days without an
/// entry answer like a weekend: `200 []`.
private actor FakeHTTP: HTTPClient {
    enum Reply { case body(Data), status(Int), transportError }

    private let replies: [String: Reply]
    private(set) var days: [String] = []

    init(_ replies: [String: Reply] = [:]) { self.replies = replies }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        #expect(url.host() == "huggingface.co" && url.path() == "/api/daily_papers")
        #expect(etag == nil && lastModified == nil)
        let day = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            .queryItems!.first { $0.name == "date" }!.value!
        days.append(day)
        switch replies[day] ?? .body(Data("[]".utf8)) {
        case .body(let data): return HTTPResponse(status: 200, body: data)
        case .status(let status): return HTTPResponse(status: status, body: Data(#"{"error":"x"}"#.utf8))
        case .transportError: throw URLError(.timedOut)
        }
    }
}

private func state(lastFetch: Date?) -> SourceState {
    SourceState(source: "hf_papers", lastFetch: lastFetch)
}

@Test func hfMapsTheCapturedFixture() async throws {
    let http = FakeHTTP(["2026-11-26": .body(fixture)])
    let result = try await adapter.fetch(since: since, http: http, state: nil)

    #expect(result.etag == nil && result.lastModified == nil)
    #expect(result.items.map(\.title) == [
        "Sage-Med: Scaling Medical Multimodal Intelligence",
        "PyRUA-Dex: Learning Programmatic Policies for Dexterous Bimanual Manipulation with Coding Agents",
        "Mixture-of-Loops Transformer",
    ])

    let paper = result.items[2]
    #expect(paper.id == Item.makeID(canonicalKey: "2611.34923"))
    #expect(paper.kind == .paper)
    #expect(paper.source == "hf_papers")
    #expect(paper.url == "https://arxiv.org/abs/2611.34923")
    #expect(paper.summary?.hasPrefix("Looped Transformers boost expressivity") == true)
    #expect(paper.publishedAt == date("2026-11-26T00:00:00Z"))  // featured, not the arXiv date
    #expect(paper.score == 72)
    #expect(paper.fetchedAt == now)
    #expect(paper.saved == false)
    #expect(paper.extra["arxiv_id"] == "2611.34923")
    #expect(paper.extra["hf_url"] == "https://huggingface.co/papers/2611.34923")
    #expect(paper.extra["arxiv_published_at"] == "2026-11-25T00:00:00.000Z")
    #expect(paper.extra["authors"]?.hasPrefix("Lianghui Zhu, Shijie Wang, Xinggang Wang") == true)
    #expect(paper.extra["github_url"] == "https://github.com/hustvl/MoLT")
    #expect(paper.extra["github_stars"] == "79")
    #expect(paper.extra["num_comments"] == "2")

    // A paper without a repository has no github keys at all.
    let noRepo = result.items[1]
    #expect(noRepo.extra["github_url"] == nil && noRepo.extra["github_stars"] == nil)
    #expect(noRepo.extra["num_comments"] == "3")
}

@Test func hfFirstFetchRequestsEveryDayInTheWindow() async throws {
    let whole = (20...27).map { "2026-11-\($0)" }
    for state in [nil, state(lastFetch: nil)] {
        let http = FakeHTTP()
        _ = try await adapter.fetch(since: since, http: http, state: state)
        #expect(await http.days == whole)
    }
}

@Test func hfLaterFetchRequestsOnlyTheRecentDays() async throws {
    let http = FakeHTTP()
    _ = try await adapter.fetch(since: since, http: http, state: state(lastFetch: now.addingTimeInterval(-3600)))
    #expect(HFPapersAdapter.refetchDays == 3)
    #expect(await http.days == ["2026-11-25", "2026-11-26", "2026-11-27"])
}

@Test func hfRealWindowIsThirtyOneRequestsOnceThenThree() async throws {
    let window = Constants.windowStart(now: now)
    var http = FakeHTTP(["2026-10-28": .body(Data(#"[{"paper":{"id":"2610.00001","title":"First day"}}]"#.utf8))])
    let first = try await adapter.fetch(since: window, http: http, state: nil)
    #expect(await http.days.count == 31)
    #expect(await http.days.first == "2026-10-28")
    #expect(await http.days.last == "2026-11-27")
    // Stamped at midnight UTC of the first day: kept because `since` is that midnight.
    #expect(first.items.map(\.title) == ["First day"])

    http = FakeHTTP()
    _ = try await adapter.fetch(since: window, http: http, state: state(lastFetch: now.addingTimeInterval(-3600)))
    #expect(await http.days.count == 3)
}

@Test func hfFetchAfterAGapAlsoRequestsTheMissedDays() async throws {
    // Closed for 5 days: everything from the day of the last fetch on.
    var http = FakeHTTP()
    _ = try await adapter.fetch(since: since, http: http, state: state(lastFetch: date("2026-11-22T10:00:00Z")))
    #expect(await http.days == (22...27).map { "2026-11-\($0)" })

    // Closed for longer than the window: never further back than `since`.
    http = FakeHTTP()
    _ = try await adapter.fetch(since: since, http: http, state: state(lastFetch: date("2026-10-01T10:00:00Z")))
    #expect(await http.days == (20...27).map { "2026-11-\($0)" })
}

@Test func hfEmptyAndFailingDaysDoNotFailTheFetch() async throws {
    let http = FakeHTTP([
        "2026-11-22": .body(Data("[]".utf8)),  // weekend
        "2026-11-23": .transportError,
        "2026-11-24": .status(500),
        "2026-11-25": .body(Data("<html>".utf8)),
        "2026-11-26": .body(fixture),
        "2026-11-27": .status(400),  // what the API answers for a date it considers the future
    ])
    let result = try await adapter.fetch(since: since, http: http, state: nil)
    #expect(result.items.count == 3)
    #expect(await http.days.count == 8)
}

@Test func hfFetchFailsWhenNoDayAnswers() async throws {
    let offline = FakeHTTP(Dictionary(uniqueKeysWithValues: (20...27).map { ("2026-11-\($0)", .transportError) }))
    await #expect(throws: URLError.self) {
        try await adapter.fetch(since: since, http: offline, state: nil)
    }
}

@Test func hfDropsItemsOlderThanSince() async throws {
    // The fixture papers were featured at 2026-11-26T00:00Z.
    let http = FakeHTTP(["2026-11-26": .body(fixture)])
    let kept = try await adapter.fetch(since: date("2026-11-26T00:00:00Z"), http: http, state: nil)
    #expect(kept.items.count == 3)
    let dropped = try await adapter.fetch(since: date("2026-11-26T00:00:01Z"), http: http, state: nil)
    #expect(dropped.items.isEmpty)
}

@Test func hfReturnsAPaperOnceAndFallsBackToTheRequestedDay() async throws {
    // No submittedOnDailyAt, a title with a line break, the same paper on two days,
    // and an entry without an id.
    let body = Data(#"[{"paper":{"id":"2611.00001","title":" Two\n  lines "}},{"paper":{"title":"No id"}}]"#.utf8)
    let http = FakeHTTP(["2026-11-24": .body(body), "2026-11-25": .body(body)])
    let result = try await adapter.fetch(since: since, http: http, state: nil)

    #expect(result.items.count == 1)
    #expect(result.items[0].title == "Two lines")
    #expect(result.items[0].publishedAt == date("2026-11-24T00:00:00Z"))
    #expect(result.items[0].summary == nil && result.items[0].score == nil)
    #expect(result.items[0].extra == ["arxiv_id": "2611.00001", "hf_url": "https://huggingface.co/papers/2611.00001"])
}

/// A day that failed is owed: asked again on later fetches until it answers, however old,
/// and forgotten once it leaves the window.
@Test func hfAFailedDayIsAskedAgainUntilItAnswers() async throws {
    var http = FakeHTTP(["2026-11-21": .status(500), "2026-11-22": .transportError, "2026-11-26": .body(fixture)])
    let first = try await adapter.fetch(since: since, http: http, state: nil)
    #expect(first.owed == ["2026-11-21", "2026-11-22"])

    // An hour later: the recent days as usual, plus the owed ones, one of which fails again.
    let later = SourceState(source: "hf_papers", lastFetch: now.addingTimeInterval(-3600), owed: first.owed)
    http = FakeHTTP(["2026-11-22": .status(503)])
    let second = try await adapter.fetch(since: since, http: http, state: later)
    #expect(await http.days == ["2026-11-21", "2026-11-22", "2026-11-25", "2026-11-26", "2026-11-27"])
    #expect(second.owed == ["2026-11-22"])

    // Out of the window: not asked again.
    http = FakeHTTP()
    let third = try await adapter.fetch(since: date("2026-11-23T00:00:00Z"), http: http, state: later)
    #expect(await http.days == ["2026-11-25", "2026-11-26", "2026-11-27"])
    #expect(third.owed == [])
}
