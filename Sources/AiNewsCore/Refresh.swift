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

    /// One entry per adapter that is on, in the order the adapters were given; a source
    /// turned on during the refresh comes after them (the follow-up). A source the user
    /// turned off, before or during the refresh, has no entry.
    public var sources: [SourceResult]
    /// Unsaved items deleted because they fell out of the window.
    public var removed: Int
    /// Why arXiv's categories could not be fetched for some papers; nil when they were, or
    /// when no paper needed them. Those papers are labelled from their text and asked for
    /// again on the next refresh.
    public var categoriesError: String? = nil
}

/// Thrown by `Refresh.run` when another refresh of the same database is running, in this
/// process or another (the app and the CLI).
public struct RefreshBusy: Error, CustomStringConvertible, Equatable {
    public init() {}
    public var description: String { "a refresh is already running (the app or another ainews); try again when it ends" }
}

public enum Refresh {
    /// Fetches every adapter concurrently, stores what they return, cleans up, labels the
    /// papers, reclusters.
    ///
    /// One refresh of a database at a time, across processes (the app and the CLI): a
    /// second one throws `RefreshBusy` before it requests anything (`lock`).
    ///
    /// Sources in `Store.inactiveSources()` (turned off, or the repository ranking that is
    /// not chosen) are left out before anything is requested, and
    /// with Hugging Face Papers off the arXiv categories lookup does not run either. A
    /// source turned off during the refresh gets no further request from it and its answer
    /// is not stored (`WhileOn`); one turned on during it is fetched by a follow-up pass
    /// before this call returns.
    ///
    /// A source that fails is recorded in the summary and skipped: the other sources are
    /// unaffected and its `source_state` row is left as it was. A source's items and its
    /// `source_state` row are stored in one transaction. Only a store failure during
    /// cleanup or reclustering throws. `progress` hears each source as it finishes, before
    /// cleanup, labelling and `windowCount`.
    public static func run(
        store: Store,
        http: HTTPClient,
        adapters: [any SourceAdapter],
        now: Date = Date(),
        progress: @Sendable (RefreshSummary.SourceResult) -> Void = { _ in }
    ) async throws -> RefreshSummary {
        let lock = try lock(store.path)
        defer { close(lock) }
        var summary = RefreshSummary(sources: [], removed: 0)
        var off = try await store.inactiveSources()
        var adapters = adapters
        while true {
            let pass = try await pass(
                store: store, http: http, adapters: adapters.filter { !off.contains($0.source) }, now: now, progress: progress)
            summary.sources += pass.sources
            summary.removed += pass.removed
            summary.categoriesError = pass.categoriesError ?? summary.categoriesError
            // Turned on during the pass: fetched now, not on the next refresh.
            let stillOff = try await store.inactiveSources()
            adapters = adapters.filter { off.contains($0.source) && !stillOff.contains($0.source) }
            guard !adapters.isEmpty else { return summary }
            off = stillOff
        }
    }

    /// Takes the refresh lock of the database at `path`: an advisory lock (`flock`) on a
    /// file next to it. The kernel releases it when the descriptor is closed, and when the
    /// process ends, a crash included, so it is never left held. Throws `RefreshBusy` when
    /// another refresh holds it, in this process or another.
    private static func lock(_ path: String) throws -> Int32 {
        let descriptor = open(path + ".refresh", O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw StoreError(description: "cannot open the refresh lock: \(String(cString: strerror(errno)))")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            let message = String(cString: strerror(errno))
            close(descriptor)
            if busy { throw RefreshBusy() }
            throw StoreError(description: "cannot take the refresh lock: \(message)")
        }
        return descriptor
    }

    /// Whether a refresh of the database at `path` holds the lock now, in any process.
    public static func isRunning(_ path: String) -> Bool {
        do {
            close(try lock(path))
            return false
        } catch {
            return error is RefreshBusy
        }
    }

    /// One pass over `adapters`, all of them on when it starts.
    private static func pass(
        store: Store,
        http: HTTPClient,
        adapters: [any SourceAdapter],
        now: Date,
        progress: @Sendable (RefreshSummary.SourceResult) -> Void
    ) async throws -> RefreshSummary {
        // Rounded down to the start of its UTC day; cleanup below uses the same cutoff.
        let since = Constants.windowStart(now: now)
        let sources = await withTaskGroup(of: (Int, RefreshSummary.SourceResult)?.self) { group in
            for (index, adapter) in adapters.enumerated() {
                group.addTask {
                    let source = adapter.source
                    let isOff = { (try? await store.inactiveSources().contains(source)) == true }
                    do {
                        let state = try await store.fetchState(for: source)
                        let result = try await adapter.fetch(
                            since: since, http: WhileOn(http: http, store: store, source: source), state: state)
                        // Turned off meanwhile (or no longer the chosen ranking): as if it had
                        // been off, its state stays as it was. Checked as it is written.
                        guard try await store.commit(Canonical.items(result.items), state: SourceState(
                            source: source, etag: result.etag, lastModified: result.lastModified, lastFetch: now,
                            owed: result.owed
                        )) else { return nil }
                        return (index, .init(source: source, itemCount: result.items.count, error: nil))
                    } catch {
                        if await isOff() { return nil }
                        return (index, .init(source: source, itemCount: nil, error: retries(reason(error))))
                    }
                }
            }
            var results: [(Int, RefreshSummary.SourceResult)] = []
            for await case let result? in group {
                progress(result.1)
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let removed = try await store.cleanup(now: now)
        // The categories lookup belongs to the papers: no papers come in while they are off,
        // and turned off during the lookup, arXiv gets no further request.
        let papers = HFPapersAdapter().source
        var categoriesError: String?
        if try await !store.disabledSources().contains(papers) {
            categoriesError = try await labelPapers(store: store, http: WhileOn(http: http, store: store, source: papers))
            if try await store.disabledSources().contains(papers) { categoriesError = nil }
        }
        let items = try await store.items(since: since)
        // In the window: news and papers by date, repositories by the current snapshot,
        // which can be older than the window or leave out a recently seen saved one.
        let window = items.filter { $0.kind != .repo } + (try await store.trending())
        let counted = sources.map { result in
            guard result.error == nil else { return result }
            let key = Item.discussionKeys[result.source]
            var counted = result
            counted.windowCount = window.count { item in
                item.source == result.source || key.map { item.extra[$0] != nil } == true
            }
            return counted
        }
        let clusters = Dedupe.cluster(items)
        for item in items where item.clusterID != clusters[item.id] {
            try await store.setClusterID(clusters[item.id], id: item.id)
        }
        try await store.hideJoined()
        return RefreshSummary(sources: counted, removed: removed, categoriesError: categoriesError)
    }

    /// The client one source fetches through: before each request it checks that the source
    /// is still on, so a source turned off during a refresh gets no further request.
    private struct WhileOn: HTTPClient {
        let http: HTTPClient, store: Store, source: String

        func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
            guard try await !store.inactiveSources().contains(source) else { throw TurnedOff() }
            return try await http.get(url, etag: etag, lastModified: lastModified)
        }
    }

    private struct TurnedOff: Error {}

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
            let categories = paper.extra["arxiv_id"].flatMap { found[$0] }
            if let categories { labelled.extra["arxiv_categories"] = categories }
            let topics = Topic
                .label(title: paper.title, summary: paper.summary, categories: labelled.arxivCategories)
                .map(\.rawValue).joined(separator: ",")
            if topics != paper.extra["topics"] || categories != nil {
                try await store.setLabels(topics: topics, categories: categories, id: paper.id)
            }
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
    /// a source was never fetched (nil). The app passes its background interval for the
    /// background timer and its open age when the popover opens (`RefreshSettings`).
    public static func isDue(oldestLastFetch: Date?, minimumAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let oldestLastFetch else { return true }
        return now.timeIntervalSince(oldestLastFetch) >= minimumAge
    }
}
