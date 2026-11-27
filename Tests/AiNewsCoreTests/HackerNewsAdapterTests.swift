import Foundation
import Testing

@testable import AiNewsCore

private func date(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

private let now = date("2026-11-27T15:00:00Z")
private let since = Constants.windowStart(now: now)  // 2026-10-28T00:00:00Z
private let adapter = HackerNewsAdapter(now: { now })

/// Hits trimmed from live captures of 2026-11-27. Eight are from the adapter's own request.
/// Two ("United Airlines", "Coway air purifier") are what Algolia returned for "AI" before
/// `queryType=prefixNone` was added, and one ("OpenAI raises less than half") is from a
/// capture with a threshold of 150: the server no longer sends these, so they show that the
/// adapter's own checks hold without it.
private let fixture = try! Data(
    contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/hn_search.json"))

/// Answers every request with one canned response and records the requests.
private actor FakeHTTP: HTTPClient {
    private let response: HTTPResponse
    private(set) var requests: [(url: URL, etag: String?, lastModified: String?)] = []

    init(_ response: HTTPResponse = HTTPResponse(status: 200, body: fixture)) { self.response = response }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        requests.append((url, etag, lastModified))
        return response
    }

    /// Query parameters of the only request made.
    func onlyQuery() -> [String: String] {
        #expect(requests.count == 1)
        let items = URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}

private func state(lastFetch: Date?) -> SourceState {
    SourceState(source: "hackernews", lastFetch: lastFetch)
}

@Suite struct HackerNewsAdapterTests {
    @Test func mapsALinkPost() async throws {
        let result = try await adapter.fetch(since: since, http: FakeHTTP(), state: nil)
        let item = try #require(result.items.first)  // most upvoted first

        #expect(item.title == "We're releasing the weights of Mistral Large 4")
        #expect(item.url == "https://mistral.ai/news/mistral-large-4-oss/")
        #expect(item.id == Item.makeID(canonicalKey: item.url))
        #expect(item.kind == .news)
        #expect(item.source == "hackernews")
        #expect(item.summary == nil)
        #expect(item.publishedAt == date("2026-10-29T14:13:21Z"))
        #expect(item.score == 1732)
        #expect(item.fetchedAt == now)
        #expect(item.saved == false)
        #expect(item.extra == [
            "hn_url": "https://news.ycombinator.com/item?id=50289418", "hn_points": "1732", "hn_comments": "441",
            "hn_author": "kuberwastaken",
        ])
        #expect(result.etag == nil && result.lastModified == nil)
    }

    @Test func textPostsLinkToTheirDiscussion() async throws {
        let result = try await adapter.fetch(since: since, http: FakeHTTP(), state: nil)
        let ask = try #require(result.items.first { $0.title.hasPrefix("Ask HN: Anthropic is accusing") })
        #expect(ask.url == "https://news.ycombinator.com/item?id=50630809")
        #expect(ask.extra["hn_url"] == ask.url)
        #expect(ask.score == 470)
    }

    @Test func keepsAIStoriesAboveTheThresholdOncePerLink() async throws {
        let result = try await adapter.fetch(since: since, http: FakeHTTP(), state: nil)
        #expect(HackerNewsAdapter.minPoints == 200)
        // Not here: the two "air" titles, the story with 188 points, and the less upvoted
        // of the two submissions of the Fable announcement (926 points).
        #expect(result.items.map(\.title) == [
            "We're releasing the weights of Mistral Large 4",
            "Claude Fable 5.2 and Mythos 5.2",
            "Tell HN: Gemini trains on chat history, even for subscribers (personal accounts)",
            "LLM Voice",
            "Language Models Can Rewrite Their Own Weights",
            "Ask HN: Anthropic is accusing my company of distilling. How can I prove I'm not?",
        ])
        #expect(result.items[1].score == 1000)
        #expect(result.items[1].extra["hn_url"] == "https://news.ycombinator.com/item?id=50429906")
    }

    @Test func aiFilterMatchesWholeWordsInTheTitle() {
        for title in [
            "AI made self-hosting fun again", "Not Everything Needs an LLM", "LLMs can read executables",
            "GPT‑6.2 Astra and Sol", "AMD-specific fork of llama.cpp", "Kimi K3.1 Pro model weights are out",
            "Ripple-65B Preview: U.S. Open-Weight SOTA on Agentic Coding", "What Comes After AGI?",
        ] {
            #expect(HackerNewsAdapter.isAboutAI(title), "\(title)")
        }
        for title in [
            "United Airlines experiencing a widespread system outage, airline says",
            "Reverse engineering my Coway air purifier to ditch the cloud",
            "All US airports are currently ground stopped", "Nvidia Reinstates Jensen Huang as CEO",
            "Italy fines Meta $887M over Android users' data access", "Email is hard", "",
        ] {
            #expect(!HackerNewsAdapter.isAboutAI(title), "\(title)")
        }
    }

    @Test func dropsItemsOlderThanSince() async throws {
        // The oldest fixture story was created at 2026-10-29T14:13:21Z, the next at 14:57:55Z.
        let kept = try await adapter.fetch(since: date("2026-10-29T14:13:21Z"), http: FakeHTTP(), state: nil)
        #expect(kept.items.count == 6)
        let dropped = try await adapter.fetch(since: date("2026-10-29T14:13:22Z"), http: FakeHTTP(), state: nil)
        #expect(dropped.items.count == 5)
        #expect(!dropped.items.contains { $0.title.contains("Mistral") })
    }

    @Test func firstFetchIsOneRequestForTheWholeWindow() async throws {
        for state in [nil, state(lastFetch: nil)] {
            let http = FakeHTTP()
            _ = try await adapter.fetch(since: since, http: http, state: state)
            let query = await http.onlyQuery()
            let url = await http.requests[0].url

            #expect(url.host() == "hn.algolia.com" && url.path() == "/api/v1/search_by_date")
            #expect(query["tags"] == "story")
            #expect(query["query"] == HackerNewsAdapter.terms.joined(separator: " "))
            #expect(query["optionalWords"] == query["query"])
            #expect(query["restrictSearchableAttributes"] == "title")
            #expect(query["queryType"] == "prefixNone")
            #expect(query["typoTolerance"] == "false")
            #expect(query["hitsPerPage"] == "1000")
            #expect(query["numericFilters"] == "points>=200,created_at_i>=\(Int(since.timeIntervalSince1970))")
        }
    }

    @Test func laterFetchAsksOnlyForTheRecentDays() async throws {
        let http = FakeHTTP()
        _ = try await adapter.fetch(since: since, http: http, state: state(lastFetch: now.addingTimeInterval(-3600)))
        #expect(HackerNewsAdapter.refetchDays == 3)
        let from = Int(date("2026-11-25T00:00:00Z").timeIntervalSince1970)
        #expect(await http.onlyQuery()["numericFilters"] == "points>=200,created_at_i>=\(from)")
    }

    @Test func fetchAfterAGapAlsoAsksForTheMissedDays() {
        let from = { HackerNewsAdapter.createdFrom(since: since, now: now, lastFetch: $0) }
        // Closed for 5 days: everything from the day of the last fetch on.
        #expect(from(date("2026-11-22T10:00:00Z")) == date("2026-11-22T00:00:00Z"))
        // Closed for longer than the window: never further back than `since`.
        #expect(from(date("2026-10-01T10:00:00Z")) == since)
    }

    @Test func passesValidatorsAndReturnsThemOnNotModified() async throws {
        let http = FakeHTTP(HTTPResponse(status: 304))
        let state = SourceState(source: "hackernews", etag: "\"abc\"", lastModified: "yesterday", lastFetch: now)
        let result = try await adapter.fetch(since: since, http: http, state: state)
        #expect(result == FetchResult(items: [], etag: "\"abc\"", lastModified: "yesterday"))
        #expect(await http.requests[0].etag == "\"abc\"")
        #expect(await http.requests[0].lastModified == "yesterday")
    }

    @Test func otherStatusesAndUnexpectedBodiesThrow() async throws {
        for (response, message) in [
            (HTTPResponse(status: 503), "hackernews: search returned HTTP 503"),
            (HTTPResponse(status: 200, body: Data("<html>".utf8)), "hackernews: search response has no hits"),
        ] {
            do {
                _ = try await adapter.fetch(since: since, http: FakeHTTP(response), state: nil)
                Issue.record("expected an error")
            } catch {
                #expect("\(error)".contains(message))
            }
        }
    }
}
