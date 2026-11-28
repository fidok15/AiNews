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

    /// One entry per adapter that is on, in the order the adapters were given. A source the
    /// user turned off has no entry: it was not requested.
    public var sources: [SourceResult]
    /// Unsaved items deleted because they fell out of the window.
    public var removed: Int
    /// Why arXiv's categories could not be fetched for some papers; nil when they were, or
    /// when no paper needed them. Those papers are labelled from their text and asked for
    /// again on the next refresh.
    public var categoriesError: String? = nil
}

public enum Refresh {
    /// Fetches every adapter concurrently, stores what they return, cleans up, labels the
    /// papers, reclusters.
    ///
    /// Sources in `Store.disabledSources()` are left out before anything is requested, and
    /// with Hugging Face Papers off the arXiv categories lookup does not run either.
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
        let off = try await store.disabledSources()
        let adapters = adapters.filter { !off.contains($0.source) }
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
        // The categories lookup belongs to the papers: no papers come in while they are off.
        let categoriesError = off.contains(HFPapersAdapter().source) ? nil : try await labelPapers(store: store, http: http)
        let items = try await store.items(since: since)
        let clusters = Dedupe.cluster(items)
        for item in items where item.clusterID != clusters[item.id] {
            try await store.setClusterID(clusters[item.id], id: item.id)
        }
        return RefreshSummary(sources: sources, removed: removed, categoriesError: categoriesError)
    }

    /// Gives every stored paper its `topics` (`Topic.label`), after fetching arXiv's
    /// categories for the papers that have none yet: once per paper, newest first.
    ///
    /// It runs over all stored papers on every refresh instead of in the adapter, so
    /// papers stored before labels existed get them without a refetch, and a changed
    /// vocabulary relabels everything. Returns why the category fetch failed, if it did;
    /// that never fails the refresh, the papers are labelled from their text alone.
    private static func labelPapers(store: Store, http: HTTPClient) async throws -> String? {
        let papers = try await store.items(since: .distantPast).filter { $0.kind == .paper }
        let unknown = papers.filter { $0.extra["arxiv_categories"] == nil }.compactMap { $0.extra["arxiv_id"] }
        let (found, error) = unknown.isEmpty ? ([:], nil) : await ArxivCategories.fetch(ids: unknown, http: http)
        for paper in papers {
            var labelled = paper
            if let categories = paper.extra["arxiv_id"].flatMap({ found[$0] }) {
                labelled.extra["arxiv_categories"] = categories
            }
            labelled.extra["topics"] = Topic
                .label(title: paper.title, summary: paper.summary, categories: labelled.arxivCategories)
                .map(\.rawValue).joined(separator: ",")
            if labelled.extra != paper.extra { try await store.setExtra(labelled.extra, id: paper.id) }
        }
        return error
    }

    /// True when the oldest `lastFetch` among the sources is at least `minimumAge` old, or
    /// a source was never fetched (nil). Pass `Constants.backgroundRefreshInterval` for the
    /// background timer and `Constants.openRefreshMinimumAge` when the app is opened.
    public static func isDue(oldestLastFetch: Date?, minimumAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let oldestLastFetch else { return true }
        return now.timeIntervalSince(oldestLastFetch) >= minimumAge
    }
}
