import Foundation
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

private func item(
    _ title: String, key: String? = nil, kind: Kind = .news, ageDays: Double = 1, source: String = "openai",
    cites: String? = nil
) -> Item {
    Item(
        id: Item.makeID(canonicalKey: key ?? title), kind: kind, source: source, title: title,
        url: "https://example.com/\(key ?? title)", publishedAt: now.addingTimeInterval(-ageDays * day),
        extra: cites.map { ["cites": $0] } ?? [:]
    )
}

/// Weights come from the titles being clustered, so a pair alone says nothing (every token
/// is in every title). These are the rest of a window: old enough to be compared with
/// nothing, but they make "ai" and "openai" common and model names rare.
private let window = [
    "OpenAI and AI in schools", "AI agents at work", "The AI index", "OpenAI for countries",
    "AI and the law", "OpenAI on safety", "Why AI is hard", "AI in healthcare",
    "OpenAI careers", "AI chips are scarce", "New AI rules in Europe", "OpenAI in Japan",
].enumerated().map { item($0.element, ageDays: 20 + Double($0.offset), source: "the_verge") }

private func cluster(_ items: [Item]) -> [String: String] {
    Dedupe.cluster(items + window).filter { pair in !window.contains { $0.id == pair.key } }
}

@Test func tokensDropPunctuationFillerAndStopWords() {
    #expect(Dedupe.tokens("Introducing Gemini 3!") == ["gemini", "3"])
    #expect(Dedupe.tokens("Gemini 3: our most intelligent model yet") == ["gemini", "3", "intelligent"])
    #expect(Dedupe.tokens("Announcing GPT-6 — now available") == ["gpt", "6"])
    #expect(Dedupe.tokens("OpenAI’s new model") == ["openai"])
    #expect(Dedupe.tokens("Introducing the") == [])
}

@Test func aSharedRareNameWeighsMoreThanSharedCommonWords() {
    let titles = (window.map(\.title) + ["Gemini 4 Neon is here", "Google ships Gemini 4 Neon"]).map(Dedupe.tokens)
    let weights = Dedupe.weights(titles)
    #expect(weights["neon"]! > weights["ai"]!)
    let name = Dedupe.similarity(titles[titles.count - 2], titles[titles.count - 1], weights: weights)
    // Two window titles that share only "ai".
    let filler = Dedupe.similarity(Dedupe.tokens("AI agents at work"), Dedupe.tokens("AI in healthcare"), weights: weights)
    #expect(name >= Constants.clusterSimilarityThreshold)
    #expect(filler < Constants.clusterSimilarityThreshold)
    #expect(Dedupe.similarity([], [], weights: weights) == 0)
}

@Test func differentSourcesWithASharedNameAreOneStory() {
    let a = item("Amazon launches AI office apps to challenge Microsoft", key: "a", source: "the_verge")
    let b = item("Amazon office apps take on Microsoft Docs", key: "b", source: "techcrunch")
    #expect(cluster([a, b]).count == 2)
}

@Test func onePublishersSimilarTitlesAreSeparateReleasesButACommunityMayPostTwice() {
    let releases = [item("datasette-charts 0.2a0", key: "a", source: "simon_willison"),
                    item("datasette-charts 0.3a0", key: "b", source: "simon_willison")]
    #expect(cluster(releases).isEmpty)
    let posts = [item("Gemini 4 Hydrogen", key: "a", source: "hackernews"),
                 item("Gemini 4 Hydrogen and Orchestrator", key: "b", source: "hackernews")]
    #expect(cluster(posts).count == 2)
}

@Test func anItemThatCitesAnotherIsAboutItAndTheCitedOneLeads() {
    // Nothing in common in the titles; the commentary links to the article.
    let article = item("GLM-5.4 loop transformer", key: "glm", ageDays: 1.5, source: "hackernews")
    let post = item("Quoting a release note", key: "post", ageDays: 1, source: "simon_willison", cites: article.url)
    #expect(cluster([post, article]) == [post.id: article.id, article.id: article.id])
    // The same link two weeks later is not this story any more.
    let late = item("Quoting a release note", key: "late", ageDays: -13, source: "simon_willison", cites: article.url)
    #expect(cluster([late, article]).isEmpty)
}

@Test func aCompanyOrLabLeadsItsStoryEvenWhenItPostedLater() {
    let community = item("Gemini 3 Ultra", key: "hn", ageDays: 1.5, source: "hackernews")
    let commentary = item("Gemini 3 Ultra first impressions", key: "simon", ageDays: 1.2, source: "simon_willison")
    let company = item("Introducing Gemini 3 Ultra", key: "deepmind", ageDays: 1, source: "deepmind")
    let clusters = cluster([community, commentary, company])
    #expect(clusters == [community.id: company.id, commentary.id: company.id, company.id: company.id])
    // Without one, the earliest leads.
    #expect(cluster([commentary, community])[commentary.id] == community.id)
}

@Test func onlyItemsWithinTheDaySpanAreCompared() {
    let a = item("Introducing Gemini 3", key: "a", ageDays: 5, source: "deepmind")
    #expect(cluster([a, item("Gemini 3", key: "b", ageDays: 2.9, source: "hackernews")]).isEmpty)
    #expect(cluster([a, item("Gemini 3", key: "b", ageDays: 3.1, source: "hackernews")]).count == 2)
}

@Test func papersAndRepositoriesNeverCluster() {
    #expect(cluster([item("Gemini 3", key: "a", kind: .paper), item("Gemini 3", key: "b", kind: .paper, source: "x")]).isEmpty)
    #expect(cluster([item("anthropics/skills", kind: .repo), item("Anthropics-Skills/skills", kind: .repo, source: "x")]).isEmpty)
    #expect(cluster([item("Gemini 3", key: "a"), item("Gemini 3", key: "b", kind: .paper, source: "x")]).isEmpty)
}

@Test func chainsShareOneClusterEvenAcrossTheDaySpan() {
    // a~b and b~c match; a and c are 4 days apart and never compared directly.
    let a = item("Introducing Gemini 3", key: "a", ageDays: 5, source: "deepmind")
    let b = item("Gemini 3 is here", key: "b", ageDays: 3, source: "hackernews")
    let c = item("Gemini 3 now available", key: "c", ageDays: 1, source: "lobsters")
    #expect(cluster([c, b, a]) == [a.id: a.id, b.id: a.id, c.id: a.id])
}

@Test func clusterIDIsStableWhileTheLeadStays() {
    let lead = item("Introducing Gemini 3", key: "lead", ageDays: 3, source: "deepmind")
    let second = item("Gemini 3 is here", key: "second", ageDays: 2, source: "hackernews")
    let third = item("Gemini 3 now available", key: "third", ageDays: 1, source: "lobsters")
    let before = cluster([lead, second])
    // A new member joins, input order changes, an unrelated item appears: same cluster id.
    let after = cluster([item("Voxtral 3", source: "mistral"), third, second, lead])
    #expect(before[second.id] == lead.id)
    #expect(after[second.id] == lead.id)
    #expect(after[third.id] == lead.id)
    // The lead leaves (fell out of the window): the next earliest becomes the lead.
    #expect(cluster([second, third])[third.id] == second.id)
}

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

private struct Headline: Decodable {
    let source: String
    let title: String
    let url: String
    let published: Double
}

/// Real DeepMind and Google AI feed entries captured from the live RSS feeds.
@Test func realHeadlinesClusterOnlyTheCrossPostedOnes() throws {
    let items = try JSONDecoder().decode([Headline].self, from: fixture("dedupe_headlines.json")).map {
        Canonical.item(Item(
            id: "", kind: .news, source: $0.source == "googleai" ? "google_ai" : $0.source, title: $0.title,
            url: $0.url, publishedAt: Date(timeIntervalSince1970: $0.published)
        ))
    }
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    let clusters = Dictionary(grouping: Dedupe.cluster(items), by: \.value).mapValues { members in
        Set(members.map { byID[$0.key]!.title })
    }
    // Two stories were posted on both sites; blog.google published first, so it leads.
    // "Gemini 4 Argon for Robotics" and "Developing Gemini 4 Argon responsibly" are one
    // publisher's two posts, not one story.
    #expect(Set(clusters.values) == [
        ["Gemini 4 Argon: Built to solve your hardest problems"],
        ["Gemini Omni 1.2 Flash: Fast and cost-effective with longer clips"],
    ])
    for lead in clusters.keys { #expect(byID[lead]!.source == "google_ai") }
}

/// Every news item of a refresh of all sources into an empty database (2026-11-30), and
/// pairs of them labelled by reading titles and summaries: `same` when both report or
/// discuss the same event, release or announcement, a reaction to it included; a
/// different release of one product, another event of the same company or a shared topic
/// is not. The pairs are the candidates: published within 3 days of each other and sharing
/// a title word (the 205 most similar by weighted title similarity, and the lower ones
/// that turned out to be one story) or a link.
private struct Labelled: Decodable {
    struct Entry: Decodable {
        let id: String
        let source: String
        let title: String
        let url: String
        let published: Double
        let cites: String?
    }
    struct Pair: Decodable {
        let a: String
        let b: String
        let same: Bool
    }
    let items: [Entry]
    let pairs: [Pair]
}

/// Precision and recall of `Dedupe.cluster` over the labelled pairs (two items are
/// predicted one story when they share a cluster), per signal and together. A wrong
/// merge is worse than a miss: precision must stay at 0.95 or better.
///
/// Measured 2026-11-30, 223 pairs, 42 the same story:
/// - before (token Jaccard 0.6, 3 days, any source): precision 0.52, recall 0.26
/// - links alone: precision 1.0, recall 0.05 (2 pairs, both also found by the titles)
/// - titles alone and together: precision 0.96, recall 0.57
@Test func labelledRealPairsMeetThePrecisionTarget() throws {
    let labelled = try JSONDecoder().decode(Labelled.self, from: fixture("dedupe_news.json"))
    let items = labelled.items.map {
        Item(
            id: $0.id, kind: .news, source: $0.source, title: $0.title, url: $0.url,
            publishedAt: Date(timeIntervalSince1970: $0.published), extra: $0.cites.map { ["cites": $0] } ?? [:]
        )
    }
    func score(_ items: [Item]) -> (precision: Double, recall: Double) {
        let clusters = Dedupe.cluster(items)
        let predicted = labelled.pairs.map { pair in clusters[pair.a].map { $0 == clusters[pair.b] } ?? false }
        let hits = zip(labelled.pairs, predicted).count { $0.same && $1 }
        let merged = predicted.count { $0 }
        return (merged == 0 ? 1 : Double(hits) / Double(merged), Double(hits) / Double(labelled.pairs.count { $0.same }))
    }

    let start = ContinuousClock.now
    let together = score(items)
    let elapsed = ContinuousClock.now - start
    // Links alone: titles that match nothing but themselves.
    let links = score(items.map { var item = $0; item.title = item.id; return item })
    // Titles alone.
    let titles = score(items.map { var item = $0; item.extra = [:]; return item })
    print("dedupe: together \(together), links \(links), titles \(titles), \(elapsed) for \(items.count) items")

    #expect(labelled.pairs.count >= 150)
    #expect(together.precision >= 0.95)
    #expect(links.precision >= 0.95)
    #expect(titles.precision >= 0.95)
    // What the measured thresholds reach; a change that loses recall shows up here.
    #expect(together.recall >= 0.55)
    #expect(links.recall > 0)
    #expect(elapsed < .seconds(1))
}
