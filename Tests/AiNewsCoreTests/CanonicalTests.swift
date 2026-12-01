import Foundation
import Testing

@testable import AiNewsCore

@Test(arguments: [
    // Scheme and host lower cased; path case kept (Hugging Face paths are case sensitive).
    ("HTTPS://HuggingFace.co/blog/Dharma-AI/Some-Post", "https://huggingface.co/blog/Dharma-AI/Some-Post"),
    // Trailing slash dropped, also on the root.
    ("https://deepmind.google/blog/introducing-gemini-4-neon/", "https://deepmind.google/blog/introducing-gemini-4-neon"),
    ("https://openai.com/", "https://openai.com"),
    // Fragment dropped.
    ("https://mistral.ai/news/voxtral-3/#pricing", "https://mistral.ai/news/voxtral-3"),
    // Tracking parameters dropped, in any case; the redirect DeepMind really serves.
    (
        "https://blog.google/models/introducing-gemini-4-neon/?utm_source=deepmind.google&utm_medium=referral&utm_campaign=gdm&utm_content=",
        "https://blog.google/models/introducing-gemini-4-neon"
    ),
    ("https://example.com/a?UTM_Source=x&fbclid=abc&gclid=1&mc_cid=2", "https://example.com/a"),
    // Meaningful parameters kept, in order, with their encoding.
    ("https://example.com/watch/?v=abc&utm_source=x&page=2#top", "https://example.com/watch?v=abc&page=2"),
    ("https://example.com/s?q=a%20b", "https://example.com/s?q=a%20b"),
    // Already canonical, and surrounding whitespace from feed XML.
    ("https://openai.com/index/introducing-shirudo", "https://openai.com/index/introducing-shirudo"),
    ("\n  https://openai.com/index/introducing-shirudo  ", "https://openai.com/index/introducing-shirudo"),
    // Not a URL: left alone.
    ("not a url", "not a url"),
])
func normaliseURL(raw: String, expected: String) {
    #expect(Canonical.normaliseURL(raw) == expected)
    // Normalising twice changes nothing.
    #expect(Canonical.normaliseURL(expected) == expected)
}

private func news(_ url: String) -> Item {
    // Adapters make the id from the raw link.
    Item(
        id: Item.makeID(canonicalKey: url), kind: .news, source: "openai", title: "Title", url: url,
        publishedAt: Date(timeIntervalSince1970: 1_800_000_000), fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
}

@Test func newsGetsNormalisedURLAndIDFromIt() {
    let item = Canonical.item(news("https://OpenAI.com/index/post/?utm_source=rss#top"))
    #expect(item.url == "https://openai.com/index/post")
    #expect(item.id == Item.makeID(canonicalKey: "https://openai.com/index/post"))
}

@Test func papersPassThroughUnchanged() {
    let paper = Item(
        id: Item.makeID(canonicalKey: "2401.00001"), kind: .paper, source: "hf_papers", title: "Paper",
        url: "https://huggingface.co/papers/2401.00001/?utm_source=x", publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
        extra: ["arxiv_id": "2401.00001"]
    )
    #expect(Canonical.item(paper) == paper)
}

@Test func trackingVariantsOfOneLinkCollapseIntoOneStoredRow() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try Store(path: directory.appending(path: "ainews.sqlite").path)

    let variants = [
        news("https://openai.com/index/post/?utm_source=rss&utm_medium=feed"),
        news("https://openai.com/index/post?fbclid=abc#section"),
        news("https://OPENAI.com/index/post"),
    ]
    #expect(Set(variants.map(\.id)).count == 3)
    // In one batch and again in a later one.
    try await store.upsert(variants.map(Canonical.item))
    try await store.upsert([Canonical.item(variants[0])])

    let stored = try await store.items(since: .distantPast)
    #expect(stored.map(\.url) == ["https://openai.com/index/post"])
    #expect(stored.map(\.id) == [Item.makeID(canonicalKey: "https://openai.com/index/post")])
}

@Test func onlyWebURLsCount() {
    for good in ["https://openai.com/index/post", "HTTP://example.com", "HttpS://Example.com/a?b=1"] {
        #expect(Canonical.isWebURL(good), "\(good)")
    }
    for bad in ["file:///etc/passwd", "smb://server/share", "ssh://host", "x-myapp://run?cmd=1",
                "javascript:alert(1)", "https://", "https:/path", "/relative", "", " https://example.com"] {
        #expect(!Canonical.isWebURL(bad), "\(bad)")
    }
}

@Test func itemsDropNonWebURLsAndLinks() {
    var paper = Item(
        id: Item.makeID(canonicalKey: "2611.00001"), kind: .paper, source: "hf_papers", title: "P",
        url: "https://arxiv.org/abs/2611.00001", publishedAt: Date(), fetchedAt: Date()
    )
    paper.extra = ["hf_url": "https://huggingface.co/papers/2611.00001", "github_url": "file:///Users/x", "arxiv_id": "2611.00001"]
    let bad = news("file:///Applications/Calculator.app")
    let stored = Canonical.items([paper, bad])
    #expect(stored.map(\.url) == [paper.url])
    #expect(stored.first?.extra == ["hf_url": "https://huggingface.co/papers/2611.00001", "arxiv_id": "2611.00001"])
}

/// Counts from a source are remote numbers: one that is negative, absurd or not a whole
/// number is dropped, not stored, so nothing downstream formats or adds an extreme value.
@Test func countsOutOfRangeAreDropped() {
    let url = "https://github.com/o/r"
    var repo = Item(id: Item.makeID(canonicalKey: url), kind: .repo, source: "trendshift", title: "o/r", url: url,
                    publishedAt: Date(), score: Int.max, fetchedAt: Date())
    repo.extra = ["stars_total": "\(Int.max)", "forks": "-3", "stars_daily": "12", "rank_daily": "1",
                  "stars_weekly": "1e9", "language": "Go"]
    var story = news("https://example.com/a")
    story.score = -5
    story.extra = ["hn_points": "-1", "hn_comments": "40", "hn_url": "https://news.ycombinator.com/item?id=1"]
    let stored = Canonical.items([repo, story])
    #expect(stored[0].score == nil)
    #expect(stored[0].extra == ["stars_daily": "12", "rank_daily": "1", "language": "Go"])
    #expect(stored[1].score == nil)
    #expect(stored[1].extra == ["hn_comments": "40", "hn_url": "https://news.ycombinator.com/item?id=1"])
    var fine = repo
    fine.score = 250_000
    #expect(Canonical.items([fine])[0].score == 250_000)
}
