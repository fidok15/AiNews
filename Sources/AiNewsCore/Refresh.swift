import Foundation

/// What one refresh did.
public struct RefreshSummary: Sendable, Equatable {
    public struct SourceResult: Sendable, Equatable {
        public var source: String
        /// Items the adapter returned; nil when the source failed.
        public var itemCount: Int?
        /// Why the source failed, as one plain line (`Refresh.reason`); nil when it succeeded.
        public var error: String?
        /// Items from this source in the store inside the window after the refresh, a
        /// community's discussions on other sources' rows included; nil when the source failed.
        /// Zero means the source answered but has nothing recent (`outcome`).
        public var windowCount: Int? = nil

        public init(source: String, itemCount: Int?, error: String?, windowCount: Int? = nil) {
            (self.source, self.itemCount, self.error, self.windowCount) = (source, itemCount, error, windowCount)
        }

        /// What the refresh did for this source, in one line for the user: the failure,
        /// "no posts in the last 30 days" for a source that answered with nothing recent, or
        /// the number of items it returned.
        public var outcome: String {
            if let error { return error }
            if windowCount == 0 { return "no posts in the last \(Constants.windowDays) days" }
            return itemCount == 1 ? "1 item" : "\(itemCount ?? 0) items"
        }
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
    /// cleanup or reclustering throws. `progress` hears each source as it finishes, before
    /// cleanup, labelling and `windowCount`.
    public static func run(
        store: Store,
        http: HTTPClient,
        adapters: [any SourceAdapter],
        now: Date = Date(),
        progress: @Sendable (RefreshSummary.SourceResult) -> Void = { _ in }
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
                        try await store.upsert(Canonical.items(result.items))
                        try await store.setSourceState(SourceState(
                            source: source, etag: result.etag, lastModified: result.lastModified, lastFetch: now
                        ))
                        return (index, .init(source: source, itemCount: result.items.count, error: nil))
                    } catch {
                        return (index, .init(source: source, itemCount: nil, error: retries(reason(error))))
                    }
                }
            }
            var results: [(Int, RefreshSummary.SourceResult)] = []
            for await result in group {
                progress(result.1)
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let removed = try await store.cleanup(now: now)
        // The categories lookup belongs to the papers: no papers come in while they are off.
        let categoriesError = off.contains(HFPapersAdapter().source) ? nil : try await labelPapers(store: store, http: http)
        let items = try await store.items(since: since)
        let counted = sources.map { result in
            guard result.error == nil else { return result }
            let key = Item.discussionKeys[result.source]
            var counted = result
            counted.windowCount = items.count { item in
                item.source == result.source || key.map { item.extra[$0] != nil } == true
            }
            return counted
        }
        let clusters = Dedupe.cluster(items)
        for item in items where item.clusterID != clusters[item.id] {
            try await store.setClusterID(clusters[item.id], id: item.id)
        }
        return RefreshSummary(sources: counted, removed: removed, categoriesError: categoriesError)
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
        return error.map(retries)
    }

    /// One plain line for an error that reaches the user (CLI, gear menu, alerts): what went
    /// wrong, never an NSError dump or a URL. Every source error passes through here.
    public static func reason(_ error: Error) -> String {
        var line: String
        if error is DecodingError || (error as NSError).domain == XMLParser.errorDomain || error is CocoaError {
            line = "the answer could not be read"
        } else if let known = (error as? URLError).flatMap({ urlReasons[$0.code] }) {
            // Named here because a URLError made without userInfo has no readable text.
            line = known
        } else if error is URLError || type(of: error) is NSError.Type {
            // A Foundation error: its description is a dump with the URL, its localized text
            // one sentence ("The request timed out."), made to read as part of a line.
            line = error.localizedDescription
            if line.hasSuffix(".") { line.removeLast() }
            if let first = line.first, line.dropFirst().first?.isLowercase == true { line = first.lowercased() + line.dropFirst() }
        } else {
            line = "\(error)"
        }
        line = String(line.split(whereSeparator: \.isNewline).first ?? "unknown error")
        return String(line.prefix(160))
    }

    private static let urlReasons: [URLError.Code: String] = [
        .timedOut: "the request timed out",
        .notConnectedToInternet: "there is no internet connection",
        .networkConnectionLost: "the connection was lost",
        .cannotFindHost: "the server could not be found",
        .dnsLookupFailed: "the server could not be found",
        .cannotConnectToHost: "the server could not be reached",
        .secureConnectionFailed: "a secure connection could not be made",
        .badServerResponse: "the server sent an unexpected answer",
    ]

    /// `reason` and what happens next: a failed source or lookup is tried again.
    static func retries(_ reason: String) -> String { "\(reason); the next refresh retries" }

    /// True when the oldest `lastFetch` among the sources is at least `minimumAge` old, or
    /// a source was never fetched (nil). Pass `Constants.backgroundRefreshInterval` for the
    /// background timer and `Constants.openRefreshMinimumAge` when the app is opened.
    public static func isDue(oldestLastFetch: Date?, minimumAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let oldestLastFetch else { return true }
        return now.timeIntervalSince(oldestLastFetch) >= minimumAge
    }
}
