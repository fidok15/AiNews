import Foundation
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
        let oldUnsaved = item("old-unsaved", ageDays: 8)
        let oldSaved = item("old-saved", ageDays: 30)
        let fresh = item("fresh", ageDays: 6)
        try await store.upsert([oldUnsaved, oldSaved, fresh])
        try await store.setSaved(true, id: oldSaved.id)

        #expect(try await store.cleanup(now: now) == 1)

        let left = Set(try await store.items(since: .distantPast).map(\.id))
        #expect(left == [oldSaved.id, fresh.id])
        // The saved item keeps its full content.
        #expect(try await store.item(id: oldSaved.id)?.summary == "Summary old-saved")
        #expect(try await store.saved().map(\.id) == [oldSaved.id])
    }
}

@Test func papersViewAppliesThresholdAndWindow() async throws {
    try await withStore { store in
        try await store.upsert([
            item("top", ageDays: 5, score: 500),
            item("good", ageDays: 1, score: 101),
            item("at-threshold", score: 100),
            item("no-score", score: nil),
            item("too-old", ageDays: 8, score: 900),
            item("news", kind: .news, score: 999),
        ])
        #expect(try await store.papers(now: now).map(\.title) == ["Title top", "Title good"])
    }
}

@Test func newsViewIsNewestFirst() async throws {
    try await withStore { store in
        try await store.upsert([
            item("older", kind: .news, ageDays: 3, score: nil),
            item("newer", kind: .news, ageDays: 1, score: nil),
            item("paper", ageDays: 2),
        ])
        #expect(try await store.news(now: now).map(\.title) == ["Title newer", "Title older"])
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
