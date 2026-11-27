import Foundation
import Testing

@testable import AiNewsCore

private func fixture(_ name: String, filePath: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

/// Answers every request with one canned response and counts the requests.
private actor FakeHTTP: HTTPClient {
    private let response: HTTPResponse
    private(set) var requests: [String] = []

    init(_ response: HTTPResponse) { self.response = response }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        requests.append(url.absoluteString)
        return response
    }
}

private func date(_ iso: String) -> Date { try! Date.ISO8601FormatStyle().parse(iso) }

@Suite struct MetaAIAdapterTests {
    @Test func listingGivesEveryPostOnceWithTitleAndDate() throws {
        let posts = MetaAIAdapter.posts(html: String(decoding: try fixture("meta_blog_listing.html"), as: UTF8.self))
        #expect(posts.count == 10)
        #expect(Set(posts.map(\.url)).count == 10)
        // From a card ("July 9, 2026").
        #expect(posts.first?.url == "https://ai.meta.com/blog/introducing-muse-spark-meta-model-api/")
        #expect(posts.first?.title == "Introducing Muse Spark 1.1")
        #expect(posts.first?.publishedAt == date("2026-07-09T00:00:00Z"))
        // Only in the noscript grid ("March 10, 2026"), with an entity in the title.
        let canopy = try #require(posts.first { $0.url.contains("canopy-height-maps-v2") })
        #expect(canopy.title == "Mapping the World's Forests with Greater Precision: Introducing Canopy Height Maps v2")
        #expect(canopy.publishedAt == date("2026-03-10T00:00:00Z"))
    }

    @Test func fetchKeepsOnlyPostsInsideTheWindow() async throws {
        let http = FakeHTTP(HTTPResponse(status: 200, body: try fixture("meta_blog_listing.html")))
        let result = try await MetaAIAdapter().fetch(since: date("2026-07-21T00:00:00Z"), http: http, state: nil)
        #expect(result.items.map(\.url) == [
            "https://ai.meta.com/blog/assistive-robotics-university-of-pittsburgh-sam-dino/",
            "https://ai.meta.com/blog/genesis-mission-lawrence-berkeley-national-laboratory-segment-anything-dino/",
        ])
        let item = try #require(result.items.last)
        #expect(item.kind == .news)
        #expect(item.source == "meta_ai")
        #expect(item.title == "How Meta’s AI Models Are Powering the First Wave of Genesis Mission Projects")
        #expect(item.publishedAt == date("2026-07-21T00:00:00Z"))
        #expect(item.id == Item.makeID(canonicalKey:
            "https://ai.meta.com/blog/genesis-mission-lawrence-berkeley-national-laboratory-segment-anything-dino"))
        // Titles and dates come from the listing: one request, no article pages.
        #expect(await http.requests == ["https://ai.meta.com/blog/"])
    }

    @Test func listingWithoutPostsThrowsLayoutChanged() async throws {
        let http = FakeHTTP(HTTPResponse(status: 200, body: Data("<html><body>Log in to continue</body></html>".utf8)))
        do {
            _ = try await MetaAIAdapter().fetch(since: .distantPast, http: http, state: nil)
            Issue.record("expected an error")
        } catch {
            #expect("\(error)".contains("layout probably changed"))
        }
    }

    @Test func notModifiedReturnsTheGivenValidators() async throws {
        let http = FakeHTTP(HTTPResponse(status: 304))
        let state = SourceState(source: "meta_ai", etag: "\"abc\"")
        let result = try await MetaAIAdapter().fetch(since: .distantPast, http: http, state: state)
        #expect(result == FetchResult(items: [], etag: "\"abc\""))
    }
}
