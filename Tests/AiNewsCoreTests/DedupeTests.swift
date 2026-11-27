import Foundation
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

private func item(_ title: String, key: String? = nil, kind: Kind = .news, ageDays: Double = 1, source: String = "openai") -> Item {
    Item(
        id: Item.makeID(canonicalKey: key ?? title), kind: kind, source: source, title: title,
        url: "https://example.com/\(key ?? title)", publishedAt: now.addingTimeInterval(-ageDays * day)
    )
}

@Test func tokensDropPunctuationFillerAndStopWords() {
    #expect(Dedupe.tokens("Introducing Gemini 3!") == ["gemini", "3"])
    #expect(Dedupe.tokens("Gemini 3: our most intelligent model yet") == ["gemini", "3", "intelligent"])
    #expect(Dedupe.tokens("Announcing GPT-6 — now available") == ["gpt", "6"])
    #expect(Dedupe.tokens("OpenAI’s new model") == ["openai"])
    #expect(Dedupe.tokens("Introducing the") == [])
}

/// Headline pairs that are the same story. The last two are real: Google published them
/// on both blog.google and deepmind.google.
@Test(arguments: [
    ("Introducing Gemini 3", "Gemini 3: our most intelligent model yet"),
    ("Announcing Mistral Large 4", "Mistral Large 4 is now available"),
    ("Gemini 4 Carbon: Our next frontier model", "Gemini 4 Carbon is now available"),
    ("Gemini 4 Argon: Built to solve your hardest problems", "Gemini 4 Argon: Built to solve your hardest problems"),
])
func sameStoryClusters(a: String, b: String) {
    #expect(Dedupe.similarity(a, b) >= Constants.clusterSimilarityThreshold)
    #expect(Dedupe.cluster([item(a, key: "a"), item(b, key: "b")]).count == 2)
}

/// Real headline pairs, same company and same day or two, that are different stories.
@Test(arguments: [
    ("Introducing Gemini 4 Neon", "Genie 4 is now available"),
    ("Introducing Gemini 4 Hydrogen", "Gemini 4 Carbon is now available"),
    ("Gemini 4 Carbon is now available", "Introducing AlphaProof Code: a breakthrough in verifying complex software at depth"),
    ("Gemini 4 Argon for Robotics", "Developing Gemini 4 Argon responsibly and safely"),
    ("Introducing Timestral", "Introducing Mistral Large 4"),
    ("Introducing the", "Announcing a new"),
])
func differentStoriesDoNotCluster(a: String, b: String) {
    #expect(Dedupe.similarity(a, b) < Constants.clusterSimilarityThreshold)
    #expect(Dedupe.cluster([item(a, key: "a"), item(b, key: "b")]).isEmpty)
}

/// Where the heuristic is known to be wrong. These pin the current behaviour so a change
/// to the threshold or the filler list shows up here.
@Test func knownLimits() {
    // Missed: one launch, but the long headline dilutes the shared tokens (real pair).
    #expect(Dedupe.similarity("Introducing Gemini 4 Hydrogen", "Google Search gets a major upgrade with Gemini 4 Hydrogen") < Constants.clusterSimilarityThreshold)
    // Missed: no shared wording at all.
    #expect(Dedupe.similarity("Le Chonk: Built for Coders, Trusted by Defenders.", "Introducing Mistral Large 4") == 0)
    // Wrongly merged: a short name that only differs by a variant word.
    #expect(Dedupe.similarity("Introducing GPT-6", "Introducing GPT-6 mini") >= Constants.clusterSimilarityThreshold)
}

@Test func leadIsEarliestAndClusterIDIsItsID() {
    let later = item("Gemini 3: our most intelligent model yet", ageDays: 1, source: "googleai")
    let earlier = item("Introducing Gemini 3", ageDays: 2, source: "deepmind")
    let alone = item("Voxtral 3", ageDays: 1)
    let clusters = Dedupe.cluster([later, alone, earlier])
    #expect(clusters == [later.id: earlier.id, earlier.id: earlier.id])
    #expect(clusters[alone.id] == nil)
}

@Test func onlyItemsWithinTheDaySpanAreCompared() {
    let a = item("Introducing Gemini 3", key: "a", ageDays: 5)
    #expect(Dedupe.cluster([a, item("Introducing Gemini 3", key: "b", ageDays: 2)]).count == 2)
    #expect(Dedupe.cluster([a, item("Introducing Gemini 3", key: "b", ageDays: 1.9)]).isEmpty)
}

@Test func onlyItemsOfTheSameKindAreCompared() {
    let news = item("Gemini 3", key: "a")
    let paper = item("Gemini 3", key: "b", kind: .paper)
    #expect(Dedupe.cluster([news, paper]).isEmpty)
}

@Test func repositoriesNeverCluster() {
    // Same tokens, same kind, same day: news would cluster, repositories do not.
    let a = item("anthropics/skills", kind: .repo)
    let b = item("Anthropics-Skills/skills", kind: .repo)
    #expect(Dedupe.similarity(a.title, b.title) >= Constants.clusterSimilarityThreshold)
    #expect(Dedupe.cluster([a, b]).isEmpty)
}

@Test func chainsShareOneClusterEvenAcrossTheDaySpan() {
    // a~b and b~c match; a and c are 5 days apart and never compared directly.
    let a = item("Introducing Gemini 3", key: "a", ageDays: 6)
    let b = item("Gemini 3 is here", key: "b", ageDays: 3.5)
    let c = item("Gemini 3 now available", key: "c", ageDays: 1)
    #expect(Dedupe.cluster([c, b, a]) == [a.id: a.id, b.id: a.id, c.id: a.id])
}

@Test func clusterIDIsStableWhileTheLeadStays() {
    let lead = item("Introducing Gemini 3", key: "lead", ageDays: 3)
    let second = item("Gemini 3 is here", key: "second", ageDays: 2)
    let third = item("Gemini 3 now available", key: "third", ageDays: 1)
    let before = Dedupe.cluster([lead, second])
    // A new member joins, input order changes, an unrelated item appears: same cluster id.
    let after = Dedupe.cluster([item("Voxtral 3"), third, second, lead])
    #expect(before[second.id] == lead.id)
    #expect(after[second.id] == lead.id)
    #expect(after[third.id] == lead.id)
    // The lead leaves (fell out of the window): the next earliest becomes the lead.
    #expect(Dedupe.cluster([second, third])[third.id] == second.id)
}

private struct Headline: Decodable {
    let source: String
    let title: String
    let url: String
    let published: Double
}

/// Real DeepMind and Google AI feed entries captured from the live RSS feeds.
@Test func realHeadlinesClusterOnlyTheCrossPostedOnes() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/dedupe_headlines.json")
    let items = try JSONDecoder().decode([Headline].self, from: Data(contentsOf: fixture)).map {
        Canonical.item(Item(
            id: "", kind: .news, source: $0.source, title: $0.title, url: $0.url,
            publishedAt: Date(timeIntervalSince1970: $0.published)
        ))
    }
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    let clusters = Dictionary(grouping: Dedupe.cluster(items), by: \.value).mapValues { members in
        Set(members.map { byID[$0.key]!.source })
    }
    // Two stories were posted on both sites; blog.google published first, so it leads.
    #expect(clusters.count == 2)
    #expect(Set(clusters.keys.map { byID[$0]!.title }) == [
        "Gemini 4 Argon: Built to solve your hardest problems",
        "Gemini Omni 1.2 Flash: Fast and cost-effective with longer clips",
    ])
    for (lead, sources) in clusters {
        #expect(byID[lead]!.source == "googleai")
        #expect(sources == ["googleai", "deepmind"])
    }
}
