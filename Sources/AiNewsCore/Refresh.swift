import Foundation

/// What one refresh did.
public struct RefreshSummary: Sendable, Equatable {
    public struct SourceResult: Sendable, Equatable {
        public var source: String
        /// Items the adapter returned; nil when the source failed.
        public var itemCount: Int?
        /// Why the source failed; nil when it succeeded.
        public var error: String?
    }

    /// One entry per adapter, in the order the adapters were given.
    public var sources: [SourceResult]
    /// Unsaved items deleted because they fell out of the window.
    public var removed: Int
}

public enum Refresh {
    /// Fetches every adapter concurrently, stores what they return, cleans up, reclusters.
    ///
    /// A source that fails is recorded in the summary and skipped: the other sources are
    /// unaffected and its `source_state` row is left as it was. Only a store failure during
    /// cleanup or reclustering throws.
    public static func run(
        store: Store,
        http: HTTPClient,
        adapters: [any SourceAdapter],
        now: Date = Date()
    ) async throws -> RefreshSummary {
        // Rounded down to the start of its UTC day; cleanup below uses the same cutoff.
        let since = Constants.windowStart(now: now)
        let sources = await withTaskGroup(of: (Int, RefreshSummary.SourceResult).self) { group in
            for (index, adapter) in adapters.enumerated() {
                group.addTask {
                    let source = adapter.source
                    do {
                        let state = try await store.sourceState(for: source)
                        let result = try await adapter.fetch(since: since, http: http, state: state)
                        try await store.upsert(result.items.map(Canonical.item))
                        try await store.setSourceState(SourceState(
                            source: source, etag: result.etag, lastModified: result.lastModified, lastFetch: now
                        ))
                        return (index, .init(source: source, itemCount: result.items.count, error: nil))
                    } catch {
                        return (index, .init(source: source, itemCount: nil, error: "\(error)"))
                    }
                }
            }
            var results: [(Int, RefreshSummary.SourceResult)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let removed = try await store.cleanup(now: now)
        let items = try await store.items(since: since)
        let clusters = Dedupe.cluster(items)
        for item in items where item.clusterID != clusters[item.id] {
            try await store.setClusterID(clusters[item.id], id: item.id)
        }
        return RefreshSummary(sources: sources, removed: removed)
    }

    /// True when the oldest `lastFetch` among the sources is at least `minimumAge` old, or
    /// a source was never fetched (nil). Pass `Constants.backgroundRefreshInterval` for the
    /// background timer and `Constants.openRefreshMinimumAge` when the app is opened.
    public static func isDue(oldestLastFetch: Date?, minimumAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let oldestLastFetch else { return true }
        return now.timeIntervalSince(oldestLastFetch) >= minimumAge
    }
}
