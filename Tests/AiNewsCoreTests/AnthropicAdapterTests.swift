import Foundation
import Testing

@testable import AiNewsCore

private func fixture(_ name: String, filePath: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

/// Serves canned responses by URL and records every request.
private actor FakeHTTP: HTTPClient {
    private let responses: [String: HTTPResponse]
    private(set) var requests: [String] = []
    private(set) var sentETags: [String?] = []

    init(_ responses: [String: HTTPResponse]) { self.responses = responses }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        requests.append(url.absoluteString)
        sentETags.append(etag)
        return responses[url.absoluteString] ?? HTTPResponse(status: 404)
    }
}

private let sitemapURL = "https://www.anthropic.com/sitemap.xml"
private let ipoURL = "https://www.anthropic.com/news/ipo-close"
private let evaluatorsURL = "https://www.anthropic.com/news/an-update-on-independent-evaluators"

private func date(_ iso: String) -> Date { try! Date.ISO8601FormatStyle().parse(iso) }

private func liveSite() throws -> FakeHTTP {
    FakeHTTP([
        sitemapURL: HTTPResponse(status: 200, body: try fixture("anthropic_sitemap.xml")),
        ipoURL: HTTPResponse(status: 200, body: try fixture("anthropic_article_ipo_close.html")),
        evaluatorsURL: HTTPResponse(
            status: 200, body: try fixture("anthropic_article_an_update_on_independent_evaluators.html")),
    ])
}

@Suite struct AnthropicAdapterTests {
    @Test func sitemapKeepsOnlyNewsArticles() throws {
        let sitemap = String(decoding: try fixture("anthropic_sitemap.xml"), as: UTF8.self)
        let entries = AnthropicAdapter.newsEntries(sitemap: sitemap)
        // Not the home page, /engineering, /research/..., nor the index pages /news,
        // /news/announcements and /news/models.
        #expect(entries.map(\.url.absoluteString) == [
            "https://www.anthropic.com/news/100k-context-windows", evaluatorsURL, ipoURL,
        ])
        #expect(entries.last?.lastmod == date("2026-11-20T12:41:01Z").addingTimeInterval(0.161))
    }

    @Test func articlePageGivesTitleSummaryAndPublicationDate() throws {
        let html = String(decoding: try fixture("anthropic_article_an_update_on_independent_evaluators.html"), as: UTF8.self)
        let fetchedAt = date("2026-11-27T12:00:00Z")
        let item = try #require(AnthropicAdapter.item(url: URL(string: evaluatorsURL)!, html: html, fetchedAt: fetchedAt))
        #expect(item == Item(
            id: Item.makeID(canonicalKey: evaluatorsURL),
            kind: .news,
            source: "anthropic",
            title: "Anthropic update on independent evaluators",
            url: evaluatorsURL,
            summary: "Anthropic announces updates to embedding independent evaluators",
            publishedAt: date("2026-10-15T00:00:00Z"),
            fetchedAt: fetchedAt
        ))
    }

    @Test func titleFallsBackToTheTitleElementWithoutSiteSuffix() throws {
        let html = """
            <head><title>Claude &amp; friends \\ Anthropic</title>
            <meta property="article:published_time" content="2026-11-20T00:00:00.000Z"/></head>
            """
        let item = try #require(AnthropicAdapter.item(url: URL(string: ipoURL)!, html: html, fetchedAt: Date()))
        #expect(item.title == "Claude & friends")
        #expect(item.summary == nil)
        // Seen live: an og:title that carries the suffix too.
        let suffixed = html + #"<meta property="og:title" content="Singapore office and government MOU | Anthropic"/>"#
        #expect(AnthropicAdapter.item(url: URL(string: ipoURL)!, html: suffixed, fetchedAt: Date())?.title
            == "Singapore office and government MOU")
        #expect(AnthropicAdapter.item(url: URL(string: ipoURL)!, html: "<title>News | Anthropic</title>", fetchedAt: Date()) == nil)
    }

    @Test func windowUsesThePublicationDateNotLastmod() async throws {
        let http = try liveSite()
        // Both articles were modified after `since`, but one was published a month earlier.
        let result = try await AnthropicAdapter().fetch(since: date("2026-11-10T00:00:00Z"), http: http, state: nil)
        #expect(result.items.map(\.url) == [ipoURL])
        #expect(result.items.first?.title.hasPrefix("Anthropic announces closing of initial public offering") == true)
        #expect(result.items.first?.title.hasSuffix("private placement") == true)
        // Only entries with lastmod in the window are opened, newest first.
        #expect(await http.requests == [sitemapURL, ipoURL, evaluatorsURL])
    }

    @Test func notModifiedMakesNoFurtherRequests() async throws {
        let http = FakeHTTP([sitemapURL: HTTPResponse(status: 304)])
        let state = SourceState(source: "anthropic", etag: "\"abc\"", lastModified: "Fri, 20 Nov 2026 12:41:01 GMT")
        let result = try await AnthropicAdapter().fetch(since: date("2026-11-10T00:00:00Z"), http: http, state: state)
        #expect(result == FetchResult(items: [], etag: "\"abc\"", lastModified: "Fri, 20 Nov 2026 12:41:01 GMT"))
        #expect(await http.requests == [sitemapURL])
        #expect(await http.sentETags == ["\"abc\""])
    }

    @Test func pagesUnchangedSinceTheLastFetchAreNotReopened() async throws {
        let http = try liveSite()
        // Last fetch was after the evaluators edit and before the IPO post.
        let state = SourceState(source: "anthropic", lastFetch: date("2026-11-19T00:00:00Z"))
        let result = try await AnthropicAdapter().fetch(since: date("2026-11-10T00:00:00Z"), http: http, state: state)
        #expect(result.items.map(\.url) == [ipoURL])
        #expect(await http.requests == [sitemapURL, ipoURL])
    }

    @Test func sitemapWithoutNewsEntriesThrows() async throws {
        let http = FakeHTTP([sitemapURL: HTTPResponse(status: 200, body: Data("<urlset></urlset>".utf8))])
        await #expect(throws: ScrapeError.self) {
            try await AnthropicAdapter().fetch(since: .distantPast, http: http, state: nil)
        }
    }

    /// An article that answered with a transient error is owed and opened again, even when
    /// the sitemap answers 304 next time; one that is gone (404, 410) is not.
    @Test func anArticleThatFailedIsOpenedAgainUntilItAnswers() async throws {
        let since = date("2026-11-10T00:00:00Z")
        let flaky = FakeHTTP([
            sitemapURL: HTTPResponse(status: 200, body: try fixture("anthropic_sitemap.xml")),
            ipoURL: HTTPResponse(status: 503),
            evaluatorsURL: HTTPResponse(status: 410),
        ])
        let first = try await AnthropicAdapter().fetch(since: since, http: flaky, state: nil)
        #expect(first.items.isEmpty)
        #expect(first.owed == [ipoURL])

        let healed = try liveSite()
        let state = SourceState(source: "anthropic", etag: "\"abc\"", lastFetch: Date(), owed: first.owed)
        let unchanged = FakeHTTP([sitemapURL: HTTPResponse(status: 304), ipoURL: try await healed.get(URL(string: ipoURL)!)])
        let second = try await AnthropicAdapter().fetch(since: since, http: unchanged, state: state)
        #expect(second.items.map(\.url) == [ipoURL])
        #expect(second.owed == [])
        #expect(await unchanged.requests == [sitemapURL, ipoURL])
    }
}
