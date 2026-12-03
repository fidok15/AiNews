import Foundation
import SQLite3
import Testing

@testable import AiNewsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

/// A store on a fresh temporary database file, removed when the test ends.
private func withStore(_ body: (Store) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    // The nested path also checks that the store creates missing directories.
    try await body(try Store(path: directory.appending(path: "nested/ainews.sqlite").path))
}

private func item(
    _ key: String,
    kind: Kind = .paper,
    ageDays: Double = 1,
    score: Int? = 150,
    extra: [String: String] = [:],
    saved: Bool = false,
    clusterID: String? = nil
) -> Item {
    Item(
        id: Item.makeID(canonicalKey: key),
        kind: kind,
        source: kind == .paper ? "hf_papers" : "openai",
        title: "Title \(key)",
        url: "https://example.com/\(key)",
        summary: "Summary \(key)",
        publishedAt: now.addingTimeInterval(-ageDays * day),
        score: score,
        extra: extra,
        fetchedAt: now,
        saved: saved,
        clusterID: clusterID
    )
}

@Test func makeIDIsStableAndShort() {
    #expect(Item.makeID(canonicalKey: "2401.00001") == Item.makeID(canonicalKey: "2401.00001"))
    #expect(Item.makeID(canonicalKey: "2401.00001") != Item.makeID(canonicalKey: "2401.00002"))
    // SHA-256("abc") starts with ba7816bf8f01cfea.
    #expect(Item.makeID(canonicalKey: "abc") == "ba7816bf8f01cfea")
}

@Test func itemRoundTripsThroughTheStore() async throws {
    try await withStore { store in
        let original = item("a", extra: ["arxiv_id": "2401.00001", "authors": "A, B"])
        try await store.upsert([original])
        #expect(try await store.item(id: original.id) == original)
    }
}

@Test func upsertRefreshesScoreButKeepsSavedAndCluster() async throws {
    try await withStore { store in
        let original = item("a", score: 120, extra: ["github_stars": "10"])
        try await store.upsert([original])
        #expect(try await store.setSaved(true, id: original.id))
        #expect(try await store.setClusterID("cluster-1", id: original.id))

        // Same url fetched again: new score, extra and fetch time; unsaved and unclustered,
        // and with a changed title that must not overwrite the stored one.
        var refetched = item("a", score: 300, extra: ["github_stars": "99"])
        refetched.title = "Changed title"
        refetched.fetchedAt = now.addingTimeInterval(3600)
        try await store.upsert([refetched])

        let stored = try #require(try await store.item(id: original.id))
        #expect(stored.score == 300)
        #expect(stored.extra == ["github_stars": "99"])
        #expect(stored.fetchedAt == refetched.fetchedAt)
        #expect(stored.saved)
        #expect(stored.clusterID == "cluster-1")
        #expect(stored.title == original.title)
        #expect(try await store.items(since: .distantPast).count == 1)
    }
}

@Test func upsertWithSameIDButDifferentURLDoesNotFail() async throws {
    try await withStore { store in
        let original = item("a", score: 120)
        var other = item("a", score: 200)
        other.url = "https://example.com/other-url"
        try await store.upsert([original])
        try await store.upsert([other])

        let all = try await store.items(since: .distantPast)
        #expect(all.count == 1)
        #expect(all.first?.score == 200)
        #expect(all.first?.url == original.url)
    }
}

@Test func cleanupRemovesOldUnsavedAndKeepsOldSaved() async throws {
    try await withStore { store in
        let oldUnsaved = item("old-unsaved", ageDays: 31)
        let oldSaved = item("old-saved", ageDays: 60)
        let fresh = item("fresh", ageDays: 29)
        // `now` is 08:00 UTC: this is 03:12 on the day the window starts, and the cutoff
        // is rounded down to that day's midnight.
        let firstDay = item("first-day", ageDays: 30.2)
        try await store.upsert([oldUnsaved, oldSaved, fresh, firstDay])
        try await store.setSaved(true, id: oldSaved.id)

        #expect(try await store.cleanup(now: now) == 1)

        let left = Set(try await store.items(since: .distantPast).map(\.id))
        #expect(left == [oldSaved.id, fresh.id, firstDay.id])
        // The saved item keeps its full content.
        #expect(try await store.item(id: oldSaved.id)?.summary == "Summary old-saved")
        #expect(try await store.saved().map(\.id) == [oldSaved.id])
    }
}

@Test func windowStartIsMidnightUTCThirtyDaysBack() {
    let iso = { (text: String) in try! Date(text, strategy: .iso8601) }
    #expect(Constants.windowStart(now: iso("2026-11-27T15:00:00Z")) == iso("2026-10-28T00:00:00Z"))
    #expect(Constants.windowStart(now: iso("2026-11-27T00:00:00Z")) == iso("2026-10-28T00:00:00Z"))
    #expect(Constants.dayStart(daysBefore: 7, now: iso("2026-11-27T23:59:59Z")) == iso("2026-11-20T00:00:00Z"))
}

/// `now` is 08:00 UTC; like Hugging Face, papers are stamped at midnight UTC of their day.
private func paper(_ key: String, daysAgo: Int, score: Int?) -> Item {
    item(key, ageDays: Double(daysAgo) + 1.0 / 3, score: score)
}

@Test func papersPeriodsCoverDayWeekAndMonth() async throws {
    try await withStore { store in
        try await store.upsert([
            // Nothing today or yesterday (a weekend): daily is the day before that.
            paper("d2-low", daysAgo: 2, score: 5),
            paper("d2-top", daysAgo: 2, score: 40),
            paper("d2-unscored", daysAgo: 2, score: nil),
            paper("d3", daysAgo: 3, score: 900),
            paper("d7", daysAgo: 7, score: 300),  // first day of the week, kept by the rounding
            paper("d8", daysAgo: 8, score: 800),
            paper("d30", daysAgo: 30, score: 700),  // first day of the month
            paper("d31", daysAgo: 31, score: 999),
            item("news", kind: .news, ageDays: 2, score: 9999),
        ])
        let titles = { (period: Period) in
            try await store.papers(period: period, now: now).map { String($0.title.dropFirst(6)) }
        }
        #expect(try await titles(.daily) == ["d2-top", "d2-low", "d2-unscored"])
        #expect(try await titles(.weekly) == ["d3", "d7", "d2-top", "d2-low", "d2-unscored"])
        #expect(try await titles(.monthly) == ["d3", "d8", "d30", "d7", "d2-top", "d2-low", "d2-unscored"])
    }
}

@Test func papersPeriodsReturnAtMostThirty() async throws {
    try await withStore { store in
        #expect(Constants.paperListLimit == 30)
        #expect(try await store.papers(period: .daily, now: now).isEmpty)
        try await store.upsert((1...32).map { (n: Int) in paper("p\(n)", daysAgo: 1, score: n) })
        for period in Period.allCases {
            #expect(try await store.papers(period: period, now: now).map(\.score) == Array((3...32).reversed()))
        }
    }
}

@Test func dailyIgnoresPapersOutsideTheWindow() async throws {
    try await withStore { store in
        // Only an old saved paper is left: it lives in Saved, not in a period list.
        let old = paper("old", daysAgo: 40, score: 500)
        try await store.upsert([old])
        try await store.setSaved(true, id: old.id)
        #expect(try await store.papers(period: .daily, now: now).isEmpty)
    }
}

/// Each period keeps its own rows and ranks them: more sources first, then community
/// points, then newest. The rows differ in all three, so each rule is what decides a place.
@Test func newsPeriodsFilterByTimeAndRankBySourcesPointsThenNewest() async throws {
    try await withStore { store in
        // `now` is not midnight, so a whole number of days back is inside the rounded day.
        try await store.upsert([
            item("d31", kind: .news, ageDays: 31, score: 900, extra: ["hn_url": "https://news.ycombinator.com/item?id=31"]),
            item("d30", kind: .news, ageDays: 30, score: nil),
            // Two sources (Hacker News links it) beat any number of points.
            item("d8", kind: .news, ageDays: 8, score: 5, extra: ["hn_url": "https://news.ycombinator.com/item?id=8"]),
            // Points beat newer posts without any; more points first.
            item("d7", kind: .news, ageDays: 7, score: 300),
            item("d2", kind: .news, ageDays: 2, score: 100),
            item("d1", kind: .news, ageDays: 1, score: nil),  // kept by the day rounding
            item("paper", ageDays: 0.5),
        ] + (1...11).map { item("h\($0)", kind: .news, ageDays: Double($0) / 100, score: nil) })
        let titles = { (period: Period) in
            try await store.news(period: period, now: now).map { String($0.item.title.dropFirst(6)) }
        }
        let today = (1...11).map { "h\($0)" }
        #expect(try await titles(.daily) == today + ["d1"])
        #expect(try await titles(.weekly) == ["d7", "d2"] + today + ["d1"])
        #expect(try await titles(.monthly) == ["d8", "d7", "d2"] + today + ["d1", "d30"])
    }
}

/// A story is a cluster. More sources first, then community points, then newest, and a
/// period shows at most `Constants.newsListLimit` stories, each with its other sources.
@Test func newsShowsTheTopStoriesWithTheirOtherSources() async throws {
    try await withStore { store in
        func post(_ key: String, _ source: String, hours: Double, points: Int? = nil, cluster: String? = nil,
                  extra: [String: String] = [:]) -> Item {
            Item(
                id: Item.makeID(canonicalKey: key), kind: .news, source: source, title: "Title \(key)",
                url: "https://example.com/\(key)", publishedAt: now.addingTimeInterval(-hours * 3600), score: points,
                extra: extra, fetchedAt: now, clusterID: cluster.map { Item.makeID(canonicalKey: $0) }
            )
        }
        // A story told by three sources; only the Hacker News post is of the last day.
        let lead = post("big-openai", "openai", hours: 40, cluster: "big-openai")
        let told = [lead, post("big-verge", "the_verge", hours: 38, cluster: "big-openai"),
                    post("big-hn", "hackernews", hours: 20, points: 50, cluster: "big-openai")]
        // A company post Hacker News links to: one row, two sources.
        let linked = post("linked", "deepmind", hours: 20, points: 10, extra: ["hn_url": "https://news.ycombinator.com/item?id=1"])
        // Single sources: a loud Hacker News story, then newer company posts without points.
        let loud = post("loud", "hackernews", hours: 40, points: 900)
        let fresh = (1...25).map { post("fresh\($0)", "techcrunch", hours: Double($0) / 10) }
        try await store.upsert(told + [linked, loud] + fresh)

        let weekly = try await store.news(period: .weekly, now: now)
        #expect(Constants.newsListLimit == 20)
        #expect(weekly.count == 20)
        #expect(weekly.prefix(4).map(\.item.id) == [lead.id, linked.id, loud.id, fresh[0].id])
        #expect(weekly.dropFirst(3).map(\.item.id) == fresh.prefix(17).map(\.id))
        // The publisher leads its cluster; the others arrive with it, oldest first.
        #expect(weekly[0].others.map(\.id) == told.dropFirst().map(\.id))
        #expect(weekly.dropFirst().allSatisfy { $0.others.isEmpty })

        // Daily ranks by the rows of the period: the story is one Hacker News post there,
        // which leads it, and the older sources still arrive with it.
        let daily = try await store.news(period: .daily, now: now)
        #expect(daily.count == 20)
        #expect(daily.prefix(2).map(\.item.id) == [linked.id, told[2].id])
        #expect(daily[1].others.map(\.id) == [lead.id, told[1].id])
    }
}

/// The story's row is the cluster's lead, the original, even when a commentator who is not
/// a community wrote about it later (a Simon Willison link post about a Hacker News story).
@Test func newsIsLedByTheClustersLead() async throws {
    try await withStore { store in
        func post(_ key: String, _ source: String, hours: Double, extra: [String: String] = [:]) -> Item {
            Item(
                id: Item.makeID(canonicalKey: key), kind: .news, source: source, title: "GLM-5.4 \(key)",
                url: "https://example.com/\(key)", publishedAt: now.addingTimeInterval(-hours * 3600), extra: extra, fetchedAt: now
            )
        }
        let original = post("glm", "hackernews", hours: 30)
        let commentary = post("simon", "simon_willison", hours: 2, extra: ["cites": original.url])
        try await store.upsert([original, commentary])
        let clusters = Dedupe.cluster([original, commentary])
        for (id, cluster) in clusters { try await store.setClusterID(cluster, id: id) }
        #expect(clusters[commentary.id] == original.id)
        let weekly = try await store.news(period: .weekly, now: now)
        #expect(weekly.map(\.item.id) == [original.id])
        #expect(weekly[0].others.map(\.id) == [commentary.id])
        // When the lead is older than the period, the period's publisher row leads there.
        #expect(try await store.news(period: .daily, now: now.addingTimeInterval(day)).map(\.item.id) == [commentary.id])
    }
}

@Test func setSavedReportsMissingID() async throws {
    try await withStore { store in
        let found = try await store.setSaved(true, id: "missing")
        #expect(!found)
    }
}

@Test func sourceStateRoundTripsAndOverwrites() async throws {
    try await withStore { store in
        #expect(try await store.sourceState(for: "openai") == nil)

        let first = SourceState(source: "openai", etag: "\"abc\"", lastModified: "Wed, 21 Oct 2026 07:28:00 GMT", lastFetch: now)
        try await store.setSourceState(first)
        #expect(try await store.sourceState(for: "openai") == first)

        let second = SourceState(source: "openai", etag: nil, lastModified: nil, lastFetch: now.addingTimeInterval(60))
        try await store.setSourceState(second)
        #expect(try await store.sourceState(for: "openai") == second)
    }
}

// MARK: A company post and a community post with the same url

private let articleURL = "https://mistral.ai/news/mistral-large-4-oss"

private func company(extra: [String: String] = [:]) -> Item {
    Item(
        id: Item.makeID(canonicalKey: articleURL), kind: .news, source: "mistral",
        title: "Mistral Large 4 is open", url: articleURL, summary: "From the feed",
        publishedAt: now.addingTimeInterval(-2 * day), extra: extra, fetchedAt: now)
}

private func community(points: Int, comments: Int) -> Item {
    Item(
        id: Item.makeID(canonicalKey: articleURL), kind: .news, source: "hackernews",
        title: "We're releasing the weights of Mistral Large 4", url: articleURL,
        publishedAt: now.addingTimeInterval(-1.5 * day), score: points,
        extra: [
            "hn_url": "https://news.ycombinator.com/item?id=50289418",
            "hn_points": "\(points)", "hn_comments": "\(comments)",
        ],
        fetchedAt: now)
}

@Test func companyAndCommunityPostMergeIntoOneCompanyRowInEitherOrder() async throws {
    for companyFirst in [true, false] {
        try await withStore { store in
            let arrivals = companyFirst
                ? [company(), community(points: 1700, comments: 400)]
                : [community(points: 1700, comments: 400), company()]
            for arrival in arrivals { try await store.upsert([arrival]) }

            let rows = try await store.news(period: .weekly, now: now)
            #expect(rows.count == 1 && rows.first?.others == [])
            let row = try #require(rows.first?.item)
            // The company's row ...
            #expect(row.source == "mistral")
            #expect(row.title == "Mistral Large 4 is open")
            #expect(row.summary == "From the feed")
            #expect(row.publishedAt == company().publishedAt)
            // ... with the community's numbers attached.
            #expect(row.score == 1700)
            #expect(row.extra == community(points: 1700, comments: 400).extra)
        }
    }
}

@Test func laterRefreshesFromEitherSideKeepTheOtherSidesFields() async throws {
    try await withStore { store in
        try await store.upsert([community(points: 1700, comments: 400)])
        try await store.upsert([company()])
        #expect(try await store.setSaved(true, id: company().id))

        // The company feed again, now with a key of its own: the points stay.
        try await store.upsert([company(extra: ["category": "release"])])
        var row = try #require(try await store.item(id: company().id))
        #expect(row.score == 1700)
        #expect(row.extra["hn_points"] == "1700" && row.extra["category"] == "release")

        // Hacker News again with moved numbers: they update, the row stays the company's.
        try await store.upsert([community(points: 1732, comments: 441)])
        row = try #require(try await store.item(id: company().id))
        #expect(row.source == "mistral" && row.title == "Mistral Large 4 is open")
        #expect(row.summary == "From the feed")
        #expect(row.score == 1732)
        #expect(row.extra == [
            "hn_url": "https://news.ycombinator.com/item?id=50289418",
            "hn_points": "1732", "hn_comments": "441", "category": "release",
        ])
        #expect(row.saved)
    }
}

@Test func aCommunityWithoutScoreStillGivesWayToThePublisher() async throws {
    // Lobsters has no points: which side is the publisher goes by source, not by score.
    let lobsters = Item(
        id: Item.makeID(canonicalKey: articleURL), kind: .news, source: "lobsters",
        title: "Mistral Large 4 weights released", url: articleURL,
        publishedAt: now.addingTimeInterval(-1.5 * day),
        extra: ["lobsters_url": "https://lobste.rs/s/abc123/mistral_large_4"], fetchedAt: now)
    for companyFirst in [true, false] {
        try await withStore { store in
            for arrival in companyFirst ? [company(), lobsters] : [lobsters, company()] { try await store.upsert([arrival]) }
            let row = try #require(try await store.item(id: company().id))
            #expect(row.source == "mistral" && row.title == "Mistral Large 4 is open")
            #expect(row.score == nil)
            #expect(row.extra == lobsters.extra)
        }
    }
    // A paper with the url of a story is not a publisher of news: it takes the row as a
    // paper (aStoryNeverOverwritesARepositoryOrAPaperAtTheSameURL), never as the story's publisher.
    try await withStore { store in
        try await store.upsert([lobsters])
        let paper = Item(
            id: Item.makeID(canonicalKey: "2611.00001"), kind: .paper, source: "hf_papers", title: "A paper",
            url: articleURL, publishedAt: now, score: 40, fetchedAt: now)
        try await store.upsert([paper])
        #expect(try await store.item(id: lobsters.id) == nil)
        #expect(try await store.item(id: paper.id) == paper)
        #expect(try await store.news(period: .weekly, now: now).isEmpty)
    }
}

@Test func communityOnlyPostKeepsItsOwnTitleAndPapersStillReplaceExtra() async throws {
    try await withStore { store in
        try await store.upsert([community(points: 300, comments: 10)])
        try await store.upsert([community(points: 350, comments: 12)])
        let row = try #require(try await store.item(id: company().id))
        #expect(row.source == "hackernews" && row.score == 350 && row.extra["hn_comments"] == "12")

        // Not news: a key that is gone from the source is gone from the row.
        try await store.upsert([item("p", extra: ["github_url": "x", "authors": "A"])])
        try await store.upsert([item("p", extra: ["authors": "A"])])
        #expect(try await store.item(id: item("p").id)?.extra == ["authors": "A"])
    }
}

@Test func aSourceThatIsOffLeavesTheViewsButStaysSavedAndPersists() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    let paper = item("p"), pinned = item("q", saved: true), post = item("n", kind: .news, score: nil)
    let repo = Item(
        id: Item.makeID(canonicalKey: "r"), kind: .repo, source: "github_trending", title: "o/r",
        url: "https://github.com/o/r", publishedAt: now, score: 5, extra: ["stars_weekly": "3"], fetchedAt: now
    )
    try await store.upsert([paper, pinned, post, repo])
    try await store.setEnabled(false, source: "hf_papers")
    try await store.setEnabled(false, source: "openai")
    try await store.setEnabled(false, source: "openai")

    // A restart keeps the choice.
    store = try Store(path: path)
    #expect(try await store.disabledSources() == ["hf_papers", "openai"])
    #expect(try await store.papers(period: .weekly, now: now).isEmpty)
    #expect(try await store.news(period: .weekly, now: now).isEmpty)
    #expect(try await store.repos(period: .weekly, now: now).map(\.id) == [repo.id])
    #expect(try await store.saved().map(\.id) == [pinned.id])
    // Nothing is deleted: on again, the stored items are back.
    #expect(try await store.items(since: .distantPast).count == 4)
    try await store.setEnabled(true, source: "hf_papers")
    #expect(try await store.disabledSources() == ["openai"])
    #expect(Set(try await store.papers(period: .weekly, now: now).map(\.id)) == [paper.id, pinned.id])
}

/// Saved comes in the tabs' order (news, papers, repositories), each kind most recently
/// saved first. Saving again keeps the first time; unsaving forgets it.
@Test func savedIsGroupedByKindAndMostRecentlySavedFirst() async throws {
    try await withStore { store in
        let older = item("n1", kind: .news, ageDays: 1), newer = item("n2", kind: .news, ageDays: 5)
        let paper = item("p"), repo = Item(
            id: Item.makeID(canonicalKey: "r"), kind: .repo, source: "github_trending", title: "o/r",
            url: "https://github.com/o/r", publishedAt: now, score: 5, fetchedAt: now
        )
        try await store.upsert([older, newer, paper, repo])
        // Saved in this order: repo, the newer story, paper, the older story.
        for (offset, saved) in [repo, older, paper, newer].enumerated() {
            try await store.setSaved(true, id: saved.id, now: now.addingTimeInterval(Double(offset)))
        }
        #expect(try await store.saved().map(\.id) == [newer.id, older.id, paper.id, repo.id])
        // Saving again keeps its place; unsaved and saved again, it is the most recent.
        try await store.setSaved(true, id: older.id, now: now.addingTimeInterval(10))
        #expect(try await store.saved().map(\.id) == [newer.id, older.id, paper.id, repo.id])
        try await store.setSaved(false, id: older.id, now: now.addingTimeInterval(11))
        try await store.setSaved(true, id: older.id, now: now.addingTimeInterval(12))
        #expect(try await store.saved().map(\.id) == [older.id, newer.id, paper.id, repo.id])
    }
}

/// A database from before `saved_at` gets the column without losing a saved item; the
/// items saved then keep the order they had (by date), and a new save goes first.
@Test func theSavedAtMigrationKeepsExistingSavedItems() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appending(path: "ainews.sqlite").path
    // The items table as the released app created it.
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    let old = """
        CREATE TABLE items (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, source TEXT NOT NULL, title TEXT NOT NULL,
            url TEXT NOT NULL UNIQUE, summary TEXT, published_at REAL NOT NULL, score INTEGER,
            extra TEXT NOT NULL, fetched_at REAL NOT NULL, saved INTEGER NOT NULL DEFAULT 0, cluster_id TEXT
        );
        INSERT INTO items VALUES ('a', 'paper', 'hf_papers', 'Old A', 'https://example.com/a', 'Kept', 100, 3, '{}', 100, 1, NULL);
        INSERT INTO items VALUES ('b', 'paper', 'hf_papers', 'Old B', 'https://example.com/b', NULL, 200, 4, '{}', 200, 1, NULL);
        INSERT INTO items VALUES ('c', 'paper', 'hf_papers', 'Old C', 'https://example.com/c', NULL, 300, 5, '{}', 300, 0, NULL);
        """
    #expect(sqlite3_exec(db, old, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    var store = try Store(path: path)
    #expect(try await store.saved().map(\.id) == ["b", "a"])
    #expect(try await store.item(id: "a")?.summary == "Kept")
    #expect(try await store.items(since: .distantPast).count == 3)
    // Opening again does not migrate again.
    store = try Store(path: path)
    try await store.setSaved(true, id: "c", now: now)
    #expect(try await store.saved().map(\.id) == ["c", "b", "a"])
}

/// One url, two kinds: a story that links to a trending repository or an arXiv abstract
/// never changes the repository's or the paper's row. In the other order the repository
/// or the paper takes the story's row over, so it is listed where it belongs.
@Test func aStoryNeverOverwritesARepositoryOrAPaperAtTheSameURL() async throws {
    let repoURL = "https://github.com/o/r", paperURL = "https://arxiv.org/abs/2401.00001"
    let repo = Item(
        id: Item.makeID(canonicalKey: repoURL), kind: .repo, source: "github_trending", title: "o/r",
        url: repoURL, summary: "A repository", publishedAt: now, score: 5000,
        extra: ["stars_total": "5000", "stars_daily": "300"], fetchedAt: now
    )
    let paper = Item(
        id: Item.makeID(canonicalKey: "2401.00001"), kind: .paper, source: "hf_papers", title: "A paper",
        url: paperURL, publishedAt: now, score: 40, extra: ["arxiv_id": "2401.00001"], fetchedAt: now
    )
    func story(_ url: String) -> Item {
        Item(
            id: Item.makeID(canonicalKey: url), kind: .news, source: "hackernews", title: "Show HN: \(url)",
            url: url, publishedAt: now.addingTimeInterval(-3600), score: 250,
            extra: ["hn_url": "https://news.ycombinator.com/item?id=1", "hn_points": "250"],
            fetchedAt: now.addingTimeInterval(60)
        )
    }
    try await withStore { store in
        try await store.upsert([repo, paper])
        try await store.upsert([story(repoURL), story(paperURL)])
        #expect(try await store.item(id: repo.id) == repo)
        #expect(try await store.item(id: paper.id) == paper)
        #expect(try await store.items(since: .distantPast).count == 2)
        #expect(try await store.repos(period: .daily, now: now).map(\.id) == [repo.id])
    }
    try await withStore { store in
        let stories = [story(repoURL), story(paperURL)]
        try await store.upsert(stories)
        try await store.setSaved(true, id: stories[0].id, now: now)
        try await store.upsert([repo, paper])
        var pinned = repo
        pinned.saved = true
        #expect(try await store.item(id: repo.id) == pinned)
        #expect(try await store.item(id: paper.id) == paper)
        #expect(try await store.item(id: stories[1].id) == nil)
        #expect(try await store.items(since: .distantPast).count == 2)
        #expect(try await store.saved().map(\.id) == [repo.id])
    }
}

/// A value SQLite cannot bind is an error, not a statement run with a missing value.
@Test func aBindFailureIsAnError() async throws {
    try await withStore { store in
        await #expect(throws: StoreError.self) { try await store.run("SELECT ?", ["a", "b"]) }
    }
}

/// A community that is off adds nothing to a story's rank: neither as one of its sources
/// nor by its points, also on a publisher's row it links to.
@Test func aCommunityThatIsOffDoesNotRankNews() async throws {
    try await withStore { store in
        let linked = company(), alone = Item(
            id: Item.makeID(canonicalKey: "https://example.com/other"), kind: .news, source: "openai",
            title: "Something else entirely", url: "https://example.com/other",
            publishedAt: now.addingTimeInterval(-day), fetchedAt: now)
        try await store.upsert([linked, community(points: 900, comments: 10), alone])
        #expect(try await store.news(period: .weekly, now: now).map(\.item.id) == [linked.id, alone.id])
        try await store.setEnabled(false, source: "hackernews")
        // One source each, no points: the newer story first.
        #expect(try await store.news(period: .weekly, now: now).map(\.item.id) == [alone.id, linked.id])
    }
}

/// The refresh settings default to what the app did before they existed, survive a
/// restart, and a stored value that is not one of the choices reads as its default.
@Test func refreshSettingsDefaultPersistAndFallBack() async throws {
    #expect(RefreshSettings.defaults == RefreshSettings(background: 3600, onOpen: true, openAge: 15 * 60))
    #expect(RefreshSettings.defaults.openRefreshAge == TimeInterval(15 * 60))
    #expect(RefreshSettings(background: 0, onOpen: false, openAge: 300).openRefreshAge == nil)
    #expect(RefreshSettings.backgroundChoices.filter { $0 > 0 }.min() == TimeInterval(30 * 60))
    #expect(RefreshSettings.backgroundChoices.contains(86_400) && RefreshSettings.backgroundChoices.contains(604_800))
    #expect(RefreshSettings.openAgeChoices == [300, 900, 1800, 3600, 10_800, 21_600, 43_200, 86_400])
    // Manual is off by default; on, it stops both automatic paths and keeps their values.
    #expect(!RefreshSettings.defaults.manual && RefreshSettings.defaults.backgroundInterval == 3600)
    let manual = RefreshSettings(background: 3600, onOpen: true, openAge: 900, manual: true)
    #expect(manual.backgroundInterval == 0 && manual.openRefreshAge == nil)
    #expect(manual.background == 3600 && manual.onOpen && manual.openAge == 900)

    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    #expect(try await store.refreshSettings() == .defaults)

    let chosen = RefreshSettings(background: 0, onOpen: false, openAge: 5 * 60)
    try await store.setRefreshSettings(chosen)
    store = try Store(path: path)
    #expect(try await store.refreshSettings() == chosen)
    for long in [86_400.0, 604_800] {
        try await store.setRefreshSettings(RefreshSettings(background: long, onOpen: true, openAge: 900))
        #expect(try await Store(path: path).refreshSettings().background == long)
    }
    for age in RefreshSettings.openAgeChoices {
        try await store.setRefreshSettings(RefreshSettings(background: 3600, onOpen: true, openAge: age, manual: true))
        #expect(try await Store(path: path).refreshSettings() == RefreshSettings(background: 3600, onOpen: true, openAge: age, manual: true))
    }
    try await store.setRefreshSettings(chosen)
    #expect(try await store.refreshSettings().manual == false)
    try await store.run("UPDATE settings SET value = 1 WHERE key = 'manual_refresh'")

    // Not one of the choices, not 0 or 1, not a whole number: each reads as its default.
    try await store.run("UPDATE settings SET value = 60 WHERE key = 'background_refresh'")
    try await store.run("UPDATE settings SET value = 2 WHERE key = 'open_refresh'")
    try await store.run("UPDATE settings SET value = 900.5 WHERE key = 'open_refresh_age'")
    try await store.run("UPDATE settings SET value = 2 WHERE key = 'manual_refresh'")
    #expect(try await store.refreshSettings() == .defaults)
    try await store.run("UPDATE settings SET value = 'yes' WHERE key = 'manual_refresh'")
    try await store.run("UPDATE settings SET value = 120 WHERE key = 'open_refresh_age'")
    #expect(try await store.refreshSettings() == .defaults)
    // A text is no number, so it is not 0 (Off); an unknown key is ignored.
    try await store.run("UPDATE settings SET value = 'Off' WHERE key = 'background_refresh'")
    try await store.run("INSERT INTO settings VALUES ('unknown', 7)")
    #expect(try await store.refreshSettings().background == 3600)
}

/// A database made before the settings table gets it on open, with every row kept.
@Test func theSettingsTableIsAddedToAnOldDatabaseWithRows() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    try await store.upsert([item("p", saved: true)])
    try await store.setEnabled(false, source: "openai")
    try await store.run("DROP TABLE settings")
    store = try Store(path: path)
    #expect(try await store.refreshSettings() == .defaults)
    #expect(try await store.saved().map(\.id) == [item("p").id])
    #expect(try await store.disabledSources() == ["openai"])
}

/// The appearance is stored like the refresh settings: each key on its own, read back after
/// a reopen, and a missing, unknown or non-integer value reads as its default. The two
/// groups of settings never overwrite each other.
@Test func appearanceDefaultsPersistAndFallBack() async throws {
    #expect(Appearance.defaults == Appearance(scheme: .system, glass: .regular, accent: .system))
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    #expect(try await store.appearance() == .defaults)

    let refresh = RefreshSettings(background: 0, onOpen: false, openAge: 5 * 60)
    try await store.setRefreshSettings(refresh)
    let chosen = Appearance(scheme: .dark, glass: .solid, accent: .graphite)
    try await store.setAppearance(chosen)
    store = try Store(path: path)
    #expect(try await store.appearance() == chosen)
    #expect(try await store.refreshSettings() == refresh)

    try await store.run("UPDATE settings SET value = 9 WHERE key = 'theme'")
    try await store.run("UPDATE settings SET value = 'clear' WHERE key = 'glass'")
    try await store.run("UPDATE settings SET value = 2.5 WHERE key = 'accent'")
    #expect(try await store.appearance() == .defaults)
    try await store.run("DELETE FROM settings WHERE key IN ('theme', 'glass', 'accent')")
    #expect(try await store.appearance() == .defaults)
}

// MARK: Hidden items

private func repo(_ name: String, fetched: Double = 0, gained: Int, saved: Bool = false) -> Item {
    let url = "https://github.com/\(name)"
    return Item(id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: name, url: url,
                publishedAt: now, score: 10, extra: ["stars_weekly": String(gained)], fetchedAt: now.addingTimeInterval(fetched), saved: saved)
}

/// Hidden items leave Papers and Repos before the limit, so the lists refill. Nothing is
/// deleted, undo brings one back and show all brings back the rest.
@Test func hiddenPapersAndReposLeaveTheListsWhichRefill() async throws {
    try await withStore { store in
        let papers = (1...32).map { paper("p\($0)", daysAgo: 1, score: 1000 - $0) }
        let repos = (1...22).map { repo("o/r\($0)", gained: 100 - $0) }
        try await store.upsert(papers + repos)
        #expect(try await store.papers(period: .weekly, now: now).map(\.id) == papers.prefix(30).map(\.id))
        for id in [papers[0].id, papers[4].id, repos[1].id] { #expect(try await store.hide(id: id)) }

        let left = papers.map(\.id).filter { $0 != papers[0].id && $0 != papers[4].id }
        #expect(try await store.papers(period: .weekly, now: now).map(\.id) == left)
        #expect(try await store.papers(period: .daily, now: now).map(\.id) == left)
        #expect(try await store.repos(period: .weekly, now: now).map(\.id) == (repos.prefix(1) + repos.dropFirst(2).prefix(19)).map(\.id))
        #expect(try await store.hiddenCount() == 3)
        #expect(try await store.item(id: papers[0].id) != nil)
        #expect(try await store.trending().count == 22)

        try await store.unhide(id: papers[4].id)
        #expect(try await store.papers(period: .weekly, now: now).map(\.id) == papers.dropFirst().prefix(30).map(\.id))
        try await store.unhideAll()
        #expect(try await store.hiddenCount() == 0)
        #expect(try await store.papers(period: .weekly, now: now).map(\.id) == papers.prefix(30).map(\.id))
        #expect(try await store.repos(period: .weekly, now: now).map(\.id) == repos.prefix(20).map(\.id))
    }
}

/// A saved item cannot be hidden, and neither can one that is not stored. Hidden, then
/// saved (`ainews save`): it is in Saved, which leaves nothing out.
@Test func aSavedItemCannotBeHidden() async throws {
    try await withStore { store in
        try await store.upsert([item("s", saved: true), item("t")])
        #expect(try await !store.hide(id: item("s").id))
        #expect(try await !store.hide(id: "missing"))
        #expect(try await store.hiddenCount() == 0)
        #expect(try await store.hide(id: item("t").id))
        try await store.setSaved(true, id: item("t").id)
        #expect(Set(try await store.saved().map(\.id)) == [item("s").id, item("t").id])
    }
}

/// A repository that leaves trending loses its row; when it returns it is still hidden.
@Test func aHiddenRepositoryStaysHiddenInANewerSnapshot() async throws {
    try await withStore { store in
        try await store.upsert([repo("o/a", gained: 9), repo("o/b", gained: 5)])
        #expect(try await store.hide(id: repo("o/a", gained: 0).id))
        try await store.upsert([repo("o/b", fetched: 3600, gained: 5)])
        try await store.cleanup(now: now)
        #expect(try await store.item(id: repo("o/a", gained: 0).id) == nil)
        try await store.upsert([repo("o/a", fetched: 7200, gained: 50), repo("o/b", fetched: 7200, gained: 5)])
        try await store.cleanup(now: now)
        #expect(try await store.repos(period: .weekly, now: now).map(\.title) == ["o/b"])
        #expect(try await store.hiddenCount() == 1)
    }
}

/// A database made before the table gets it on open, with every row kept.
@Test func theHiddenItemsTableIsAddedToAnOldDatabaseWithRows() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    try await store.upsert([item("p", saved: true), item("q")])
    let before = try await store.items(since: .distantPast)
    try await store.run("DROP TABLE hidden_items")
    store = try Store(path: path)
    #expect(try await store.items(since: .distantPast) == before)
    #expect(try await store.hiddenCount() == 0)
    #expect(try await store.hide(id: item("q").id))
    // Kept across a restart.
    store = try Store(path: path)
    #expect(try await store.papers(period: .weekly, now: now).map(\.id) == [item("p").id])
}

/// The list behind Settings: newest first, a story as one row named after the row it was
/// hidden with, what is no longer stored only counted. One comes back alone, or all do.
@Test func whatIsHiddenIsListedNewestFirst() async throws {
    try await withStore { store in
        func story(_ key: String, _ source: String, _ cluster: String?) -> Item {
            Item(id: key, kind: .news, source: source, title: "Story \(key)", url: "https://n.example/\(key)", publishedAt: now, fetchedAt: now, clusterID: cluster)
        }
        let old = paper("old", daysAgo: 1, score: 5), gone = repo("o/gone", gained: 9)
        try await store.upsert([story("a", "openai", "a"), story("b", "techcrunch", "a"), old, gone])
        #expect(try await store.hidden().isEmpty)
        for (minutes, id) in [(2.0, "b"), (1, old.id), (3, gone.id)] {
            #expect(try await store.hide(id: id, now: now.addingTimeInterval(minutes * 60)))
        }
        // Hidden later or not, a row that joins the story changes neither its place nor its name.
        try await store.upsert([story("c", "the_verge", "a")])
        try await store.hideJoined()
        #expect(try await store.hidden().map(\.title) == ["o/gone", "Story b", old.title])
        #expect(try await store.hidden().map(\.source) == ["github_trending", "techcrunch", "hf_papers"])

        // The repository left trending: no title any more, still hidden and counted.
        try await store.upsert([repo("o/new", fetched: 3600, gained: 1)])
        try await store.cleanup(now: now)
        #expect(try await store.hidden().map(\.id) == ["b", old.id])
        #expect(try await store.hiddenCount() == 3)
        // The row the story was hidden with is gone: another of its rows names it.
        try await store.run("DELETE FROM items WHERE id = 'b'")
        let name = try await store.hidden().first?.title
        #expect(name == "Story a" || name == "Story c")

        try await store.unhide(id: "b")
        #expect(try await store.hidden().map(\.id) == [old.id])
        #expect(try await Set(store.news(period: .weekly, now: now).flatMap { [$0.item.id] + $0.others.map(\.id) }) == ["a", "c"])
        #expect(try await store.hiddenCount() == 2)
        try await store.unhideAll()
        #expect(try await store.hidden().isEmpty)
        #expect(try await store.hiddenCount() == 0)
        #expect(try await store.run("SELECT 1 FROM hidden_times", []) { _ in 1 }.isEmpty)
    }
}

/// Two stories hidden apart that a refresh made one: showing either again shows the story.
@Test func showingOneOfTwoHiddenStoriesThatBecameOneShowsIt() async throws {
    try await withStore { store in
        func story(_ key: String) -> Item {
            Item(id: key, kind: .news, source: key, title: key, url: "https://n.example/\(key)", publishedAt: now, fetchedAt: now)
        }
        try await store.upsert([story("openai"), story("the_verge"), story("nvidia")])
        for id in ["openai", "the_verge", "nvidia"] { try await store.hide(id: id) }
        for id in ["openai", "the_verge"] { try await store.setClusterID("openai", id: id) }
        try await store.unhide(id: "the_verge")
        #expect(try await store.news(period: .weekly, now: now).map(\.item.id) == ["openai"])
        #expect(try await store.hidden().map(\.id) == ["nvidia"])
    }
}

/// A database whose `hidden_items` is older than `hidden_times` keeps what was hidden, below
/// what is hidden from now on, and the version that made it can still write to it.
@Test func whatWasHiddenBeforeTheTimesIsKeptAndGoesLast() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    var store = try Store(path: path)
    try await store.upsert(["a", "b", "c", "d"].map { item($0) })
    // As the version before the times left it.
    try await store.run("DROP TABLE hidden_times")
    let older = "INSERT OR REPLACE INTO hidden_items SELECT id, ?1 FROM items WHERE id = ?1"
    for key in ["a", "b"] { try await store.run(older, [item(key).id]) }

    store = try Store(path: path)
    #expect(try await store.hidden().map(\.id) == ["b", "a"].map { item($0).id })
    #expect(try await store.hide(id: item("c").id, now: now))
    #expect(try await store.hidden().map(\.id) == ["c", "b", "a"].map { item($0).id })
    // The older app, put back by a failed update, opens the same file.
    try await store.run(older, [item("d").id])
    #expect(try await store.hiddenCount() == 4)
    #expect(try await store.hidden().first?.id == item("c").id)
}
