import Foundation
import Testing

@testable import AiNewsCore

private func fixture(_ name: String, filePath: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

/// Answers every request with one canned response and records the validators it was sent.
private final class FakeHTTP: HTTPClient, @unchecked Sendable {
    let response: HTTPResponse
    private(set) var sent: [(etag: String?, lastModified: String?)] = []

    init(_ response: HTTPResponse) { self.response = response }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        sent.append((etag, lastModified))
        return response
    }
}

private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private let adapter = RSSAdapter(source: "openai", feedURL: URL(string: "https://example.com/feed.xml")!)

/// Runs a fixture through the adapter with the window wide open.
private func items(_ name: String) async throws -> [Item] {
    try await adapter.fetch(since: .distantPast, http: FakeHTTP(HTTPResponse(status: 200, body: fixture(name))), state: nil).items
}

// MARK: - One test per feed format found live

@Test func parsesOpenAIFeedWithCDATAAndGMTDates() async throws {
    let items = try await items("rss_openai.xml")
    #expect(items.count == 3)
    let first = try #require(items.first)
    #expect(first.title == "GPT-6 models demonstrate intrinsic protein-design capabilities")
    #expect(first.url == "https://openai.com/index/gpt-6-models-demonstrate-intrinsic-protein-design-capabilities")
    #expect(first.id == Item.makeID(canonicalKey: first.url))
    #expect(first.summary?.hasPrefix("GPT-6 models design protein structures") == true)
    #expect(first.publishedAt == utc(2026, 11, 24, 13))
    #expect(first.kind == .news)
    #expect(first.source == "openai")
    #expect(first.score == nil)
    #expect(items[1].title == "How OpenAI’s Performance Factory keeps ChatGPT fast")
}

@Test func parsesGoogleFeedWithEscapedHTMLAndNestedTitles() async throws {
    let items = try await items("rss_google_ai.xml")
    #expect(items.count == 3)
    // Items carry <og><title> and <author><title>; only the item's own title counts.
    #expect(items.map(\.title) == [
        "How Gemini is changing the game for Golden State's organization and fans.",
        "Introducing Tool Retrieval in the Gemini API",
        "Introducing Playground: Create and play custom games",
    ])
    #expect(items[1].url == "https://blog.google/innovation-and-ai/technology/developers-tools/gemini-api-tool-retrieval/")
    // The description starts with an escaped <img> tag.
    #expect(items[1].summary == "Give your agents access to hundreds of tools while using fewer tokens with Tool Retrieval, now in preview in the Gemini API.")
    #expect(items[1].publishedAt == utc(2026, 11, 19, 18))
}

@Test func parsesHuggingFaceFeedWithoutDescriptions() async throws {
    let items = try await items("rss_huggingface_blog.xml")
    #expect(items.count == 3)
    #expect(items[1].title == "Your Experts Have Partners. There's HOPE for Keeping Them Together")
    #expect(items.allSatisfy { $0.summary == nil })
    #expect(items[0].publishedAt == utc(2026, 11, 27))
}

@Test func parsesNvidiaWordPressFeed() async throws {
    let items = try await items("rss_nvidia.xml")
    #expect(items.count == 2)
    #expect(items[1].title == "AI Day Seoul Brings Together Korea’s Industry Leaders, Startups and Developer Communities")
    #expect(items[1].url.hasPrefix("https://blogs.nvidia.com/blog/"))
    // <description>, not the full article in <content:encoded>; `[&#8230;]` decoded.
    let summary = try #require(items[0].summary)
    #expect(summary.hasPrefix("To train an AI model, thousands of GPUs have to work together"))
    #expect(summary.count <= 301)
    #expect(!summary.contains("&#"))
    #expect(items[0].publishedAt == utc(2026, 11, 16, 16, 0, 51))
}

@Test func parsesAtomFeed() async throws {
    let items = try await items("rss_atom_github.xml")
    #expect(items.count == 2)
    #expect(items[0].title == "Patch release v5.22.1")
    #expect(items[0].url == "https://github.com/huggingface/transformers/releases/tag/v5.22.1")
    #expect(items[0].publishedAt == utc(2026, 10, 30, 9, 36, 3))
    #expect(items[0].summary?.hasPrefix("Patch release v5.22.1 We just had to fix the documentation!") == true)
    #expect(items[0].summary?.contains("<") == false)
}

@Test func parsesVergeAtomFeedWithOffsetDates() async throws {
    let items = try await items("rss_the_verge.xml")
    #expect(items.count == 2)
    #expect(items[0].title == "Amazon launches AI office apps to challenge Microsoft and Google")
    // The entry's alternate link, not the feed's own links above the entries.
    #expect(items[0].url == "https://www.theverge.com/tech/1046293/amazon-aws-quick-workspace-apps-docs-sheets-slides")
    #expect(items[0].publishedAt == utc(2026, 11, 30, 13, 14, 30))
    #expect(items[0].summary?.hasPrefix("Amazon has introduced a new suite of office apps") == true)
}

@Test func parsesSimonWillisonAtomFeedWithHTMLSummaries() async throws {
    let items = try await items("rss_simon_willison.xml")
    #expect(items.map(\.title) == ["Lenny's Podcast: Coding is solved—now what do we do? - Simon Willison", "sqlite-utils 4.2.2"])
    #expect(items[1].url == "https://simonwillison.net/2026/Nov/29/sqlite-utils/")
    #expect(items[1].publishedAt == utc(2026, 11, 29, 22, 28, 22))
    #expect(items[0].summary?.contains("<") == false)
    #expect(items[0].summary?.contains("Lenny Rachitsky") == true)
}

@Test func anEntryCitesTheFirstLinkToAnotherSite() async throws {
    // The Atom summary is escaped HTML. The release note's first outside link is its
    // subject; the podcast write-up links to more than ten places, so it cites none.
    let items = try await items("rss_simon_willison.xml")
    #expect(items.map { $0.extra["cites"] } == [nil, "https://github.com/simonw/sqlite-utils/releases/tag/4.2.2"])
    let own = "https://www.example.com/post"
    #expect(RSSAdapter.cited([], by: own) == nil)
    #expect(RSSAdapter.cited(["/relative", "mailto:a@b.c", "https://example.com/older", "HTTPS://Other.org/a/?utm_source=x#top"], by: own)
        == "https://other.org/a")
    // A digest links to many things and is about none.
    let many = (1...11).map { "https://site\($0).org/" }
    #expect(RSSAdapter.cited(Array(many.prefix(10)), by: own) == "https://site1.org")
    #expect(RSSAdapter.cited(many, by: own) == nil)
    // The same link twice counts once.
    #expect(RSSAdapter.cited(Array(many.prefix(10)) + ["https://site1.org"], by: own) == "https://site1.org")
}

@Test func parsesGoogleResearchSingleLineFeed() async throws {
    let items = try await items("rss_google_research.xml")
    #expect(items.count == 3)
    #expect(items[1].title == "Supercharging transformer residual connections")
    #expect(items[1].url == "https://research.google/blog/supercharging-transformer-residual-connections/")
    #expect(items[1].publishedAt == utc(2026, 11, 23, 17, 21, 12))
    // The feed's description is the post's first category, nothing more.
    #expect(items[1].summary == "Algorithms & Theory")
}

@Test func lobstersKeepsTheDiscussionAndNoScoreOrSummary() async throws {
    let lobsters = RSSAdapter(source: "lobsters", feedURL: URL(string: "https://example.com/feed.xml")!, discussionKey: "lobsters_url")
    let http = FakeHTTP(HTTPResponse(status: 200, body: try fixture("rss_lobsters.xml")))
    let items = try await lobsters.fetch(since: .distantPast, http: http, state: nil).items
    #expect(items.count == 3)
    let first = try #require(items.first)
    #expect(first.title == "The Agent Use of Agent Beings: Agent Cybernetics Is the Missing Science of Foundation Agents")
    // The story's own link, the article it points at.
    #expect(first.url == "https://arxiv.org/html/2605.10754")
    #expect(first.extra == ["lobsters_url": "https://lobste.rs/s/4mt9fz/agent_use_agent_beings_agent_cybernetics"])
    #expect(first.publishedAt == utc(2026, 11, 29, 18, 42, 55))
    // The feed has no score, and the description is only a link to the comments.
    #expect(items.allSatisfy { $0.score == nil && $0.summary == nil })
    #expect(items[2].title == "Matrix Multiplication is Θ(n^2.25)")

    // A plain feed ignores <comments>.
    #expect(try await adapter.fetch(since: .distantPast, http: http, state: nil).items.allSatisfy { $0.extra["lobsters_url"] == nil })
    // A community's entry cites nothing: its description is only the discussion link.
    #expect(items.allSatisfy { $0.extra["cites"] == nil })
}

@Test func everyRegisteredFeedHasItsOwnSourceAndOnlyLobstersIsACommunity() {
    let sources = RSSAdapter.all.map(\.source)
    #expect(Set(sources).count == sources.count)
    #expect(RSSAdapter.all.filter { $0.discussionKey != nil }.map(\.source) == ["lobsters"])
    #expect(Item.communities.isSuperset(of: ["hackernews", "lobsters"]))
}

// MARK: - Adapter behaviour

@Test func notModifiedReturnsNoItemsAndTheGivenValidators() async throws {
    let http = FakeHTTP(HTTPResponse(status: 304))
    let state = SourceState(source: "openai", etag: "\"abc\"", lastModified: "Thu, 26 Nov 2026 14:00:22 GMT")
    let result = try await adapter.fetch(since: .distantPast, http: http, state: state)
    #expect(result == FetchResult(items: [], etag: "\"abc\"", lastModified: "Thu, 26 Nov 2026 14:00:22 GMT"))
    #expect(http.sent.count == 1)
    #expect(http.sent[0].etag == "\"abc\"")
    #expect(http.sent[0].lastModified == "Thu, 26 Nov 2026 14:00:22 GMT")
}

@Test func okReturnsTheValidatorsFromTheResponse() async throws {
    let http = FakeHTTP(HTTPResponse(status: 200, body: try fixture("rss_openai.xml"), etag: "\"new\"", lastModified: "Fri, 27 Nov 2026 10:00:00 GMT"))
    let result = try await adapter.fetch(since: .distantPast, http: http, state: SourceState(source: "openai", etag: "\"old\""))
    #expect(result.etag == "\"new\"")
    #expect(result.lastModified == "Fri, 27 Nov 2026 10:00:00 GMT")
    #expect(result.items.count == 3)
}

@Test func otherStatusThrowsNamingSourceAndStatus() async throws {
    let http = FakeHTTP(HTTPResponse(status: 503))
    await #expect(throws: RSSError(source: "openai", status: 503)) {
        try await adapter.fetch(since: .distantPast, http: http, state: nil)
    }
    #expect(RSSError(source: "openai", status: 503).description == "the feed answered HTTP 503")
}

@Test func dropsItemsOlderThanSince() async throws {
    // Fixture items: 24 Nov 13:00, 19 Nov 08:00, 17 Nov 17:45.
    let http = FakeHTTP(HTTPResponse(status: 200, body: try fixture("rss_openai.xml")))
    let result = try await adapter.fetch(since: utc(2026, 11, 19, 8), http: http, state: nil)
    #expect(result.items.map(\.publishedAt) == [utc(2026, 11, 24, 13), utc(2026, 11, 19, 8)])
}

@Test func dropsEntriesWithoutUsableDateOrLink() async throws {
    let feed = """
        <rss version="2.0"><channel><title>Feed</title><link>https://example.com</link>
        <item><title>No date</title><link>https://example.com/a</link></item>
        <item><title>Bad date</title><link>https://example.com/b</link><pubDate>yesterday</pubDate></item>
        <item><title>No link</title><pubDate>Tue, 24 Nov 2026 13:00:00 GMT</pubDate></item>
        <item><title>Good</title><link>https://example.com/d</link><pubDate>Tue, 24 Nov 2026 13:00:00 GMT</pubDate></item>
        </channel></rss>
        """
    let result = try await adapter.fetch(since: .distantPast, http: FakeHTTP(HTTPResponse(status: 200, body: Data(feed.utf8))), state: nil)
    #expect(result.items.map(\.title) == ["Good"])
}

@Test func malformedFeedThrows() async {
    let http = FakeHTTP(HTTPResponse(status: 200, body: Data("<html><body>Just a moment...".utf8)))
    await #expect(throws: (any Error).self) {
        try await adapter.fetch(since: .distantPast, http: http, state: nil)
    }
}

// MARK: - Parser pieces

@Test func parsesEveryDateFormat() {
    let expected = utc(2026, 11, 24, 13, 7, 53)
    for string in [
        "Tue, 24 Nov 2026 13:07:53 GMT",
        "Tue, 24 Nov 2026 13:07:53 +0000",
        "Tue, 24 Nov 2026 14:07:53 +0100",
        "Tue, 24 Nov 2026 08:07:53 EST",
        "24 Nov 2026 13:07:53 GMT",
        "2026-11-24T13:07:53Z",
        "2026-11-24T14:07:53+01:00",
        "  2026-11-24T13:07:53Z\n",
    ] {
        #expect(RSSParser.date(from: string) == expected, "\(string)")
    }
    #expect(RSSParser.date(from: "2026-11-24T13:07:53.250Z") == expected.addingTimeInterval(0.25))
    #expect(RSSParser.date(from: "yesterday") == nil)
}

@Test func atomPrefersPublishedAndAlternateLinkAndSummary() throws {
    let feed = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Feed</title>
        <entry>
          <title type="html"><![CDATA[Fish &amp; Chips]]></title>
          <updated>2026-11-25T10:00:00.123Z</updated>
          <published>2026-11-24T13:07:53.250Z</published>
          <link rel="self" href="https://example.com/a.atom"/>
          <link rel="alternate" href="https://example.com/a"/>
          <content type="html">&lt;p&gt;Full text&lt;/p&gt;</content>
          <summary>Short</summary>
        </entry>
        </feed>
        """
    let entry = try #require(try RSSParser.parse(Data(feed.utf8)).first)
    #expect(entry.link == "https://example.com/a")
    #expect(entry.date == utc(2026, 11, 24, 13, 7, 53).addingTimeInterval(0.25))
    #expect(entry.summary == "Short")
    #expect(RSSParser.clean(entry.title) == "Fish & Chips")
}

@Test func cleansSummaries() {
    #expect(RSSParser.summary("<p>Hello,\n\n  <b>world</b>&nbsp;&amp; all&#8230; it&#x2019;s &lt;fine&gt;</p>") == "Hello, world & all… it’s <fine>")
    #expect(RSSParser.summary("AT&T & R&D; &unknown; 5 < 6") == "AT&T & R&D; &unknown; 5 < 6")
    #expect(RSSParser.summary("  ") == "")

    let long = RSSParser.summary(String(repeating: "word ", count: 100))
    #expect(long.count <= 301)
    #expect(long.hasSuffix("word…"))
    #expect(RSSParser.summary(String(repeating: "x", count: 400)).count == 301)
}
