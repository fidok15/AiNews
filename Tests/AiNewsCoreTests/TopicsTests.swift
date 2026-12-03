import Foundation
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func fixture(_ name: String) -> Data {
    try! Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

private func withStore(_ body: (Store) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(try Store(path: directory.appending(path: "ainews.sqlite").path))
}

/// Real papers from HF Daily Papers (September to November 2026) with their arXiv categories and the
/// labels a reader would give them.
private struct Labelled: Decodable {
    var title: String
    var summary: String
    var categories: [String]
    var topics: [String]
}

private let labelled = try! JSONDecoder().decode([Labelled].self, from: fixture("topics_papers.json"))

private func labels(_ titleStart: String, categories: Bool = true) -> [String] {
    let paper = labelled.first { $0.title.hasPrefix(titleStart) }!
    return Topic.label(title: paper.title, summary: paper.summary, categories: categories ? paper.categories : [])
        .map(\.rawValue)
}

// MARK: The labelling function

@Test func topicsOfRealPapersMatchWhatAReaderWouldSay() {
    for paper in labelled {
        let topics = Topic.label(title: paper.title, summary: paper.summary, categories: paper.categories)
        #expect(topics.map(\.rawValue) == paper.topics, "\(paper.title)")
    }
}

@Test func topicsAvoidWordsThatMeanSomethingElseHere() {
    // "Alignment" of modalities and of a query rewriter is not AI safety.
    #expect(labels("From Points to Trajectories") == ["multimodal"])
    #expect(labels("WeFair") == [])
    // On-policy distillation is not reinforcement learning.
    #expect(labels("SpecOPD") == ["efficiency", "training"])
    // UI navigation is not robot navigation; an avatar is not 3D; a waveform is not audio.
    #expect(labels("Online Dense Reinforcement Learning") == ["agents", "rl"])
    #expect(labels("Avatar Intelligence") == ["agents"])
    #expect(labels("Towards Real-Time Full-Waveform LiDAR") == ["vision", "efficiency"])
    // Anticipating edit requests is not a recommender system.
    #expect(labels("Edit Recommendation") == ["llm"])
    // Nothing clear: no label rather than a guess.
    #expect(labels("e-means") == [])
}

@Test func xaiIsExplainabilityAndNotTheCompanyOrAnotherMeaning() {
    // The fixture's real papers: a semantic autoencoder, a verifier that explains its
    // verdict, data attribution, and xAI the company are not explainable AI.
    #expect(labels("DC-SAE") == ["generation"])
    #expect(labels("SciGen-Verifier") == ["generation", "multimodal"])
    #expect(labels("From Reweighting to Rewriting") == ["training"])
    #expect(labels("Another Blueprint In The Wall") == [])
    // Interpretability is no longer safety; a paper about both carries both.
    #expect(labels("SAE Interprets MoE") == ["xai", "architecture"])
    #expect(labels("Abstention Direction") == ["xai", "safety", "llm"])

    func topics(_ title: String, _ summary: String) -> [Topic] { Topic.label(title: title, summary: summary) }
    #expect(topics("xAI's Grok 5", "xAI releases Grok 5. xAI's model beats the other xAI models, says xAI.") == [])
    #expect(topics("Explaining Our Method", "We explain our method, explain why it works and give an explanation of each step.") == [])
    #expect(topics("Authorship Attribution at Scale", "Author attribution and source attribution by probing style.") == [])
    #expect(topics("XAI for Sensor Fault Alarms", "Explainable Artificial Intelligence (XAI) helps operators. We compare XAI methods such as SHAP and LIME.") == [.xai])
    #expect(topics("What Drives the Forecast?", "Feature attribution, integrated gradients, saliency maps, Grad-CAM and counterfactual explanations compared.") == [.xai])
}

@Test func topicsReadCamelCaseNamesAndPreferTheNarrowerVisualLabel() {
    // "Bench" is inside the name; Vision (cs.CV) gives way to Image & video gen and 3D.
    #expect(labels("ProxyGenBench") == ["generation", "eval"])
    #expect(labels("Holo4D") == ["3d", "generation"])
}

@Test func arxivCategoriesLabelWhatTheTextDoesNot() {
    // The abstract never says "computer vision"; cs.CV does.
    #expect(labels("Reviso", categories: false) == [])
    #expect(labels("Reviso") == ["vision"])
    // A cross-listing alone is not enough, and cs.CL alone is not LLM.
    #expect(Topic.label(title: "On Curves", summary: nil, categories: ["cs.LG", "cs.RO"]) == [])
    #expect(Topic.label(title: "On Curves", summary: nil, categories: ["cs.CL"]) == [])
    #expect(Topic.label(title: "On Curves", summary: nil, categories: ["q-bio.BM", "cs.LG"]) == [.science])
}

@Test func topicsAreAtMostThreeAndMostSpecificFirst() {
    for paper in labelled {
        #expect(Topic.label(title: paper.title, summary: paper.summary, categories: paper.categories).count <= 3)
    }
    // A paper about everything: the three strongest, in vocabulary order.
    let everything = Topic.label(
        title: "A speech robot benchmark for LLM agents",
        summary: "Speech and audio. Robot manipulation. A benchmark. LLM agents with tool use. Jailbreak safety. Retrieval with RAG. Reinforcement learning. Quantization.",
        categories: ["cs.RO", "cs.SD", "cs.CL"]
    )
    #expect(everything == [.audio, .robotics, .llm])
    // A title word alone is not enough; a plural matches.
    #expect(Topic.label(title: "Robots", summary: nil) == [])
    #expect(Topic.label(title: "Robots", summary: "Two robots.") == [.robotics])
}

@Test func topicKeysAndNames() {
    #expect(Topic.allCases.count == 19)
    #expect(Set(Topic.allCases.map(\.name)).count == 19)
    #expect(Topic(rawValue: "xai")?.name == "XAI")
    #expect(Topic(rawValue: "safety")?.name == "Safety")
    #expect(Topic(rawValue: "3d")?.name == "3D")
    #expect(Topic(rawValue: "efficiency")?.name == "Edge & efficiency")
    // Stored keys back to labels; a key from another vocabulary is skipped.
    #expect(Topic.list("audio,gone,llm") == [.audio, .llm])
    #expect(Topic.list("") == [] && Topic.list(nil) == [])
    let item = Item(id: "a", kind: .paper, source: "hf_papers", title: "t", url: "u", publishedAt: now, extra: ["topics": "3d,vision"])
    #expect(item.topics == [.threeD, .vision])
}

// MARK: arXiv categories

/// Answers the arXiv API and records the id lists asked for.
private actor FakeArxiv: HTTPClient {
    enum Reply { case body(Data), status(Int), transportError }

    private var reply: Reply
    private(set) var idLists: [[String]] = []

    init(_ reply: Reply) { self.reply = reply }
    func set(_ reply: Reply) { self.reply = reply }

    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        #expect(url.host() == "export.arxiv.org" && url.path() == "/api/query")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let ids = query.first { $0.name == "id_list" }!.value!.split(separator: ",").map(String.init)
        #expect(query.first { $0.name == "max_results" }?.value == String(ids.count))
        idLists.append(ids)
        switch reply {
        case .body(let data): return HTTPResponse(status: 200, body: data)
        case .status(let status): return HTTPResponse(status: status)
        case .transportError: throw URLError(.timedOut)
        }
    }
}

@Test func arxivParsesTheCapturedResponse() throws {
    // Three papers; the request also asked for 2611.99999, which arXiv does not have.
    #expect(try ArxivCategories.parse(fixture("arxiv_query.xml")) == [
        "2611.33144": "cs.RO",
        "2611.34575": "cs.CV cs.AI",
        "2611.34923": "cs.LG cs.CL",
    ])
    #expect(throws: (any Error).self) { try ArxivCategories.parse(Data("<feed><entry>".utf8)) }
}

@Test func arxivFetchBatchesAndMarksUnknownIds() async {
    let http = FakeArxiv(.body(fixture("arxiv_query.xml")))
    let ids = ["2611.34923", "2611.99999"] + (0..<ArxivCategories.batchSize).map { "2610.\(10_000 + $0)" }
    let (found, error) = await ArxivCategories.fetch(ids: ids, http: http, spacing: .zero)

    #expect(error == nil)
    #expect(await http.idLists.map(\.count) == [ArxivCategories.batchSize, 2])
    #expect(found.count == ids.count)
    #expect(found["2611.34923"] == "cs.LG cs.CL")
    // Answered, no entry: empty, so it is never asked for again.
    #expect(found["2611.99999"] == "")
}

@Test func arxivFetchFailureReturnsNothingAndSaysWhy() async {
    for reply in [FakeArxiv.Reply.status(503), .transportError, .body(Data("not xml".utf8))] {
        let (found, error) = await ArxivCategories.fetch(ids: ["2611.34923"], http: FakeArxiv(reply))
        #expect(found.isEmpty)
        #expect(error != nil)
    }
}

// MARK: The refresh step

private struct PapersAdapter: SourceAdapter {
    let source = "hf_papers"
    let items: @Sendable () -> [Item]

    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        FetchResult(items: items())
    }
}

/// The papers of the HF fixture, as the real adapter maps them (no topics, no categories).
private func fixturePapers() async throws -> [Item] {
    struct Day: HTTPClient {
        func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
            let today = url.absoluteString.contains("date=2026-11-26")
            return HTTPResponse(status: 200, body: today ? fixture("hf_daily_papers_2026-11-26.json") : Data("[]".utf8))
        }
    }
    let day = try Date("2026-11-26T12:00:00Z", strategy: .iso8601)
    return try await HFPapersAdapter(now: { day }).fetch(since: day.addingTimeInterval(-86_400), http: Day(), state: nil).items
}

private let fixtureDay = try! Date("2026-11-26T12:00:00Z", strategy: .iso8601)

@Test func refreshLabelsPapersAndKeepsTheLabelsOnLaterRefreshes() async throws {
    try await withStore { store in
        let papers = try await fixturePapers()
        #expect(papers.count == 3 && papers.allSatisfy { $0.extra["topics"] == nil })
        let adapter = PapersAdapter { papers }
        let http = FakeArxiv(.body(fixture("arxiv_query.xml")))

        let summary = try await Refresh.run(store: store, http: http, adapters: [adapter], now: fixtureDay)
        #expect(summary.categoriesError == nil)
        #expect(await http.idLists.count == 1)

        func stored(_ arxivID: String) async throws -> Item {
            try #require(try await store.item(id: Item.makeID(canonicalKey: arxivID)))
        }
        // Sage-Med, PyRUA-Dex, Mixture-of-Loops Transformer.
        #expect(try await stored("2611.34575").topics == [.multimodal, .training, .science])
        #expect(try await stored("2611.34575").extra["arxiv_categories"] == "cs.CV cs.AI")
        #expect(try await stored("2611.33144").topics == [.robotics, .code, .agents])
        #expect(try await stored("2611.34923").topics == [.architecture])
        // What the adapter stored is still there.
        #expect(try await stored("2611.34923").extra["hf_url"] == "https://huggingface.co/papers/2611.34923")

        // The adapter returns the same papers again, without the keys: the upsert keeps
        // them, and arXiv is not asked a second time.
        await http.set(.transportError)
        let again = try await Refresh.run(store: store, http: http, adapters: [adapter], now: fixtureDay.addingTimeInterval(3600))
        #expect(again.categoriesError == nil)
        #expect(await http.idLists.count == 1)
        #expect(try await stored("2611.33144").topics == [.robotics, .code, .agents])
        #expect(try await stored("2611.33144").extra["arxiv_categories"] == "cs.RO")
        #expect(try await stored("2611.33144").fetchedAt == fixtureDay)  // the adapter's stamp, refreshed by the upsert
    }
}

@Test func papersStoredBeforeLabelsExistedGetThemWithoutARefetch() async throws {
    try await withStore { store in
        // An older database: papers with no topics, one of them saved and long out of the window.
        var papers = try await fixturePapers()
        papers[0].publishedAt = fixtureDay.addingTimeInterval(-90 * 86_400)
        try await store.upsert(papers)
        try await store.setSaved(true, id: papers[0].id)

        // No adapter runs: labelling does not depend on the papers being fetched again.
        _ = try await Refresh.run(store: store, http: FakeArxiv(.body(fixture("arxiv_query.xml"))), adapters: [], now: fixtureDay)
        for paper in papers {
            let stored = try #require(try await store.item(id: paper.id))
            #expect(!stored.topics.isEmpty)
            #expect(stored.extra["arxiv_categories"] != nil)
        }
        // News is left alone.
        let news = Item(id: "n", kind: .news, source: "openai", title: "A robot LLM agent", url: "https://example.com/n", publishedAt: fixtureDay)
        try await store.upsert([news])
        _ = try await Refresh.run(store: store, http: FakeArxiv(.transportError), adapters: [], now: fixtureDay)
        #expect(try await store.item(id: "n")?.extra == [:])
    }
}

@Test func aPaperLabelledByAnOlderVocabularyIsRelabelledAndATickedSafetyStays() async throws {
    try await withStore { store in
        // Stored when interpretability was part of "safety", with Safety ticked in Papers.
        let paper = labelled.first { $0.title.hasPrefix("SAE Interprets MoE") }!
        let old = Item(
            id: "sae", kind: .paper, source: "hf_papers", title: paper.title, url: "https://arxiv.org/abs/2611.08089",
            summary: paper.summary, publishedAt: fixtureDay, score: 5,
            extra: ["arxiv_id": "2611.08089", "arxiv_categories": "cs.LG", "topics": "safety,architecture"], fetchedAt: fixtureDay
        )
        try await store.upsert([old])
        try await store.setShownTopics([.safety])
        #expect(try await store.papers(period: .weekly, topics: [.safety], now: fixtureDay).map(\.id) == ["sae"])

        _ = try await Refresh.run(store: store, http: FakeArxiv(.transportError), adapters: [], now: fixtureDay)
        #expect(try await store.item(id: "sae")?.topics == [.xai, .architecture])
        #expect(try await store.shownTopics() == [.safety])
        #expect(try await store.papers(period: .weekly, topics: [.safety], now: fixtureDay).isEmpty)
        #expect(try await store.papers(period: .weekly, topics: [.xai], now: fixtureDay).map(\.id) == ["sae"])
    }
}

@Test func categoryFetchFailingDoesNotFailTheRefreshOrLoseThePaper() async throws {
    try await withStore { store in
        let papers = try await fixturePapers()
        let adapter = PapersAdapter { papers }
        let http = FakeArxiv(.status(503))

        let summary = try await Refresh.run(store: store, http: http, adapters: [adapter], now: fixtureDay)
        #expect(summary.sources == [.init(source: "hf_papers", itemCount: 3, error: nil, windowCount: 3)])
        #expect(summary.categoriesError == "arXiv answered HTTP 503; the next refresh retries")
        // Stored and labelled from the text alone; the categories are still unknown.
        let robot = try #require(try await store.item(id: Item.makeID(canonicalKey: "2611.33144")))
        #expect(robot.topics == [.robotics, .code, .agents])
        #expect(robot.extra["arxiv_categories"] == nil)
        #expect(try await store.papers(period: .monthly, now: fixtureDay).count == 3)

        // arXiv is back: the next refresh asks again and stores them.
        await http.set(.body(fixture("arxiv_query.xml")))
        let next = try await Refresh.run(store: store, http: http, adapters: [adapter], now: fixtureDay.addingTimeInterval(3600))
        #expect(next.categoriesError == nil)
        #expect(await http.idLists.count == 2)
        #expect(try await store.item(id: robot.id)?.extra["arxiv_categories"] == "cs.RO")
    }
}

@Test func papersViewShowsPapersWithAnyTickedTopic() async throws {
    try await withStore { store in
        func paper(_ id: String, score: Int, topics: String) -> Item {
            Item(
                id: id, kind: .paper, source: "hf_papers", title: id, url: "https://arxiv.org/abs/\(id)",
                publishedAt: now.addingTimeInterval(-86_400), score: score, extra: ["topics": topics], fetchedAt: now
            )
        }
        try await store.upsert([
            paper("a", score: 9, topics: "rl,llm"), paper("b", score: 7, topics: "audio"),
            paper("c", score: 5, topics: "audio,llm"), paper("d", score: 3, topics: ""),
        ])
        #expect(try await store.papers(period: .weekly, now: now).map(\.id) == ["a", "b", "c", "d"])
        #expect(try await store.papers(period: .weekly, topics: [.llm], now: now).map(\.id) == ["a", "c"])
        #expect(try await store.papers(period: .weekly, topics: [.audio], now: now).map(\.id) == ["b", "c"])
        // At least one ticked label is enough.
        #expect(try await store.papers(period: .weekly, topics: [.rl, .audio], now: now).map(\.id) == ["a", "b", "c"])
        // "rl" is not found inside another key.
        #expect(try await store.papers(period: .weekly, topics: [.rl], now: now).map(\.id) == ["a"])
        #expect(try await store.papers(period: .weekly, topics: [.world], now: now).isEmpty)
        // Nothing ticked is every paper, the unlabelled one too.
        #expect(try await store.papers(period: .weekly, topics: [], now: now).map(\.id) == ["a", "b", "c", "d"])
    }
}

@Test func tickedTopicsPersistAcrossARestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    #expect(try await store.shownTopics().isEmpty)
    try await store.setShownTopics([.audio, .threeD])
    store = try Store(path: path)
    #expect(try await store.shownTopics() == [.audio, .threeD])
    // A new choice replaces the old one; none at all clears it.
    try await store.setShownTopics([.llm])
    #expect(try await store.shownTopics() == [.llm])
    try await store.setShownTopics([])
    #expect(try await store.shownTopics().isEmpty)
}
