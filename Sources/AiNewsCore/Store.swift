import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
}

/// The single SQLite file behind everything. An actor, so it is safe to call from async code.
public actor Store {
    public static var defaultPath: String {
        URL.applicationSupportDirectory.appending(path: "AiNews/ainews.sqlite").path
    }

    // Only touched from the actor (and deinit); the pointer type is just not Sendable.
    private nonisolated(unsafe) let db: OpaquePointer

    /// Opens (and creates if needed) the database at `path`, creating its directory.
    public init(path: String = Store.defaultPath) throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(handle)
            throw StoreError(description: "cannot open \(path): \(message)")
        }
        db = handle
        sqlite3_busy_timeout(handle, 5000)
        let schema = """
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                source TEXT NOT NULL,
                title TEXT NOT NULL,
                url TEXT NOT NULL UNIQUE,
                summary TEXT,
                published_at REAL NOT NULL,
                score INTEGER,
                extra TEXT NOT NULL,
                fetched_at REAL NOT NULL,
                saved INTEGER NOT NULL DEFAULT 0,
                cluster_id TEXT,
                saved_at REAL
            );
            CREATE INDEX IF NOT EXISTS items_published_at ON items(published_at);
            CREATE TABLE IF NOT EXISTS source_state (
                source TEXT PRIMARY KEY,
                etag TEXT,
                last_modified TEXT,
                last_fetch REAL
            );
            CREATE TABLE IF NOT EXISTS disabled_sources (source TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS shown_topics (topic TEXT PRIMARY KEY);
            """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close(handle)
            throw StoreError(description: message)
        }
        // `saved_at` came after the first release. Adding the column touches no row; the
        // items saved before it get their publication date, the order Saved had until then.
        // One transaction, so a failure leaves the file as it was. When the app and the CLI
        // migrate at once, the one that loses finds the column there and goes on.
        let migrate = """
            BEGIN IMMEDIATE;
            ALTER TABLE items ADD COLUMN saved_at REAL;
            UPDATE items SET saved_at = published_at WHERE saved = 1;
            COMMIT;
            """
        if !Self.hasSavedAt(handle), sqlite3_exec(handle, migrate, nil, nil, nil) != SQLITE_OK {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            guard Self.hasSavedAt(handle) else {
                sqlite3_close(handle)
                throw StoreError(description: "cannot add saved_at to \(path): \(message)")
            }
        }
    }

    private static func hasSavedAt(_ db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(db, "SELECT saved_at FROM items LIMIT 0", -1, &statement, nil) == SQLITE_OK
    }

    deinit { sqlite3_close(db) }

    // MARK: Items

    /// Inserts new items. For an item already stored (same url, or same id) only `score`,
    /// `fetched_at` and `extra` are refreshed; `saved` and `cluster_id` are never touched.
    ///
    /// News can be stored by two sources under one url: the company that published the
    /// article and a community (`Item.communities`: Hacker News, Lobsters) that links to it.
    /// Both end up in one row,
    /// whichever arrives first and however often either is fetched again:
    /// - `extra` is merged key by key, so the community's `hn_*` keys stay when the company
    ///   is fetched again and the other way round;
    /// - a missing score does not erase a stored one;
    /// - the publisher's source, title, summary and date replace a community post's.
    /// Papers and repositories keep the plain refresh: their `extra` is replaced. A paper
    /// keeps two keys through it, `arxiv_categories` and `topics`: the adapter does not
    /// know them, the refresh adds them afterwards (`Refresh.labelPapers`).
    public func upsert(_ items: [Item]) throws {
        let news = "items.kind = 'news'"
        // A key the stored row does not have is a JSON null here, which json_patch ignores.
        let kept = ["arxiv_categories", "topics"].map { "'\($0)', json_extract(items.extra, '$.\($0)')" }
        let paperExtra = "json_patch(excluded.extra, json_object(\(kept.joined(separator: ", "))))"
        let communities = Item.communities.sorted().map { "'\($0)'" }.joined(separator: ", ")
        // Only a news publisher: a paper that shares a story's arXiv url leaves the story alone.
        let publisherTakesOver = """
            \(news) AND excluded.kind = 'news' AND items.source IN (\(communities)) \
            AND excluded.source NOT IN (\(communities))
            """
        let owned = { (column: String) in
            "\(column) = CASE WHEN \(publisherTakesOver) THEN excluded.\(column) ELSE items.\(column) END"
        }
        let refresh = """
            DO UPDATE SET
                fetched_at = excluded.fetched_at,
                score = CASE WHEN \(news) THEN COALESCE(excluded.score, items.score) ELSE excluded.score END,
                extra = CASE
                    WHEN \(news) THEN json_patch(items.extra, excluded.extra)
                    WHEN items.kind = 'paper' THEN \(paperExtra)
                    ELSE excluded.extra END,
                \(["source", "title", "summary", "published_at"].map(owned).joined(separator: ", "))
            """
        let sql = """
            INSERT INTO items (id, kind, source, title, url, summary, published_at, score, extra, fetched_at, saved, cluster_id, saved_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(url) \(refresh)
            ON CONFLICT(id) \(refresh)
            """
        try run("BEGIN")
        do {
            for item in items {
                let extra = String(decoding: try JSONEncoder().encode(item.extra), as: UTF8.self)
                try run(sql, [
                    item.id, item.kind.rawValue, item.source, item.title, item.url, item.summary,
                    item.publishedAt.timeIntervalSince1970, item.score, extra,
                    item.fetchedAt.timeIntervalSince1970, item.saved, item.clusterID,
                    item.saved ? item.fetchedAt.timeIntervalSince1970 : nil,
                ])
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    /// Deletes unsaved items that fell out of the window. Returns how many were deleted.
    ///
    /// For repositories the window is the current trending snapshot, not 30 days: an
    /// unsaved repository goes as soon as a newer snapshot does not contain it, and stays
    /// as long as it is trending, however long ago it was first seen.
    @discardableResult
    public func cleanup(now: Date = Date()) throws -> Int {
        try run(
            """
            DELETE FROM items WHERE saved = 0 AND (
                (kind != 'repo' AND published_at < ?)
                OR (kind = 'repo' AND fetched_at < \(Self.snapshot))
            )
            """,
            [Constants.windowStart(now: now).timeIntervalSince1970]
        )
        return Int(sqlite3_changes(db))
    }

    /// `fetched_at` of the newest trending snapshot. One fetch stamps every repository it
    /// returns with the same time, and a 304 writes nothing, so the newest rows are exactly
    /// what the pages showed when they last changed.
    private static let snapshot = "(SELECT MAX(fetched_at) FROM items WHERE kind = 'repo')"

    /// Repos view: the repositories on GitHub's trending page of the period, at most
    /// `Constants.repoListLimit`, most stars gained in the period first.
    ///
    /// Only the current snapshot counts, so a repository that left the page (kept because
    /// it is saved) or left only this period's page (no `stars_<period>` key any more) is
    /// not listed. A snapshot from before the 30 day window is not shown at all.
    public func repos(period: Period, now: Date = Date()) throws -> [Item] {
        let gained = "CAST(json_extract(extra, '$.stars_\(period.rawValue)') AS INTEGER)"
        return try items(
            """
            WHERE kind = 'repo' AND fetched_at = \(Self.snapshot) AND fetched_at >= ?
                AND \(gained) IS NOT NULL AND \(Self.enabled)
            ORDER BY \(gained) DESC, score DESC LIMIT ?
            """,
            [Constants.windowStart(now: now).timeIntervalSince1970, Constants.repoListLimit]
        )
    }

    /// Papers view: the most upvoted papers of the period, best first, at most
    /// `Constants.paperListLimit`. Periods go by `published_at`, the day a paper was featured.
    ///
    /// Daily is the most recent featured day in the window that has any papers, not the
    /// last 24 hours: every paper is stamped at midnight UTC and a weekend or an early
    /// morning has none.
    ///
    /// With `topics` the list is the most upvoted papers of the period that carry at least
    /// one of those labels; empty means every paper, labelled or not. Daily is still the
    /// most recent featured day, whatever its papers are about.
    public func papers(period: Period, topics: Set<Topic> = [], now: Date = Date()) throws -> [Item] {
        let filter: String
        let start: Date
        switch period {
        case .daily:
            filter = """
                CAST(published_at / 86400 AS INTEGER) = (
                    SELECT CAST(MAX(published_at) / 86400 AS INTEGER) FROM items
                    WHERE kind = 'paper' AND published_at >= ?
                )
                """
            start = Constants.windowStart(now: now)
        case .weekly, .monthly:
            filter = "published_at >= ?"
            start = Constants.dayStart(daysBefore: period.days, now: now)
        }
        // `topics` is a comma-separated list of keys.
        let keys = topics.map { ",\($0.rawValue)," }.sorted()
        let labelled = keys.isEmpty ? "" : "AND (" + keys.map { _ in
            "instr(',' || json_extract(extra, '$.topics') || ',', ?) > 0"
        }.joined(separator: " OR ") + ")"
        return try items(
            "WHERE kind = 'paper' AND \(filter) \(labelled) AND \(Self.enabled) ORDER BY score DESC, published_at DESC LIMIT ?",
            [start.timeIntervalSince1970] + keys + [Constants.paperListLimit]
        )
    }

    /// News view: the top `Constants.newsListLimit` stories of one period. A story is a
    /// cluster (or an item in none), ranked by how many sources carry it, then by its
    /// community points, then by its newest item. A community that links to a publisher's
    /// article counts as a source of that row (`Item.discussionKeys`), because the two
    /// share one row (Dedupe rule 1). Every period starts at midnight UTC (daily: of the
    /// day 24 hours ago) because some sources give dates at day precision.
    ///
    /// The ranking and the limit run in SQLite, so only the items of the shown stories are
    /// read: the lead, an item of the period: the cluster's lead (the original, see
    /// `Dedupe.cluster`) when it is in the period, else the publisher's when there is one,
    /// else the earliest; and its other sources from the whole window.
    public func news(period: Period, now: Date = Date()) throws -> [Story] {
        let start = Constants.dayStart(daysBefore: period.days, now: now)
        let carriers = (["SELECT story, source FROM n"] + Item.discussionKeys.sorted { $0.key < $1.key }.map {
            "SELECT story, '\($0.key)' FROM n WHERE json_extract(extra, '$.\($0.value)') IS NOT NULL"
        }).joined(separator: " UNION ")
        let keys = try run(
            """
            WITH n AS (
                SELECT \(Self.story) AS story, source, score, published_at, extra FROM items
                WHERE kind = 'news' AND published_at >= ? AND \(Self.enabled)
            ),
            c AS (SELECT story, COUNT(*) AS sources FROM (\(carriers)) GROUP BY story)
            SELECT n.story FROM n JOIN c ON c.story = n.story GROUP BY n.story
            ORDER BY MAX(c.sources) DESC, COALESCE(MAX(n.score), 0) DESC, MAX(n.published_at) DESC, n.story
            LIMIT ?
            """,
            [start.timeIntervalSince1970, Constants.newsListLimit]
        ) { Self.text($0, 0) ?? "" }
        let members = Dictionary(grouping: try stories(keys, now: now), by: { $0.clusterID ?? $0.id })
        return keys.compactMap { key in
            let all = members[key] ?? []
            let inPeriod = all.filter { $0.publishedAt >= start }
            // The cluster's lead (`Dedupe.cluster`: the original) when it is in the period.
            guard let lead = inPeriod.first(where: { $0.id == key })
                ?? inPeriod.first(where: { !Item.communities.contains($0.source) }) ?? inPeriod.first
            else { return nil }
            return Story(item: lead, others: all.filter { $0.id != lead.id })
        }
    }

    /// Every news item of the window in these stories (cluster ids, or the id of an item in
    /// no cluster), oldest first, without the sources that are off. Also what the app reads
    /// for the other sources of a saved story.
    public func stories(_ keys: [String], now: Date = Date()) throws -> [Item] {
        guard !keys.isEmpty else { return [] }
        return try items(
            """
            WHERE kind = 'news' AND \(Self.story) IN (\(keys.map { _ in "?" }.joined(separator: ", ")))
                AND published_at >= ? AND \(Self.enabled) ORDER BY published_at, id
            """,
            keys + [Constants.windowStart(now: now).timeIntervalSince1970]
        )
    }

    /// A row's story: its cluster, or the row itself when it is in none.
    private static let story = "COALESCE(cluster_id, id)"

    /// Saved view: every saved item of any age, in the order of the tabs (news, papers,
    /// repositories), each kind most recently saved first.
    public func saved() throws -> [Item] {
        try items(
            "WHERE saved = 1 ORDER BY CASE kind WHEN 'news' THEN 0 WHEN 'paper' THEN 1 ELSE 2 END, saved_at DESC, published_at DESC"
        )
    }

    /// Every stored item published at or after `since`, newest first. Input for dedupe.
    public func items(since: Date) throws -> [Item] {
        try items("WHERE published_at >= ? ORDER BY published_at DESC", [since.timeIntervalSince1970])
    }

    public func item(id: String) throws -> Item? {
        try items("WHERE id = ?", [id]).first
    }

    /// Saving records when (`saved_at`, which orders Saved); saving again keeps the first
    /// time. Returns false when no item has this id.
    @discardableResult
    public func setSaved(_ saved: Bool, id: String, now: Date = Date()) throws -> Bool {
        try run(
            "UPDATE items SET saved = ?, saved_at = CASE WHEN ? = 0 THEN NULL WHEN saved = 1 THEN saved_at ELSE ? END WHERE id = ?",
            [saved, saved, now.timeIntervalSince1970, id]
        )
        return sqlite3_changes(db) > 0
    }

    /// Replaces an item's `extra`. Returns false when no item has this id.
    @discardableResult
    public func setExtra(_ extra: [String: String], id: String) throws -> Bool {
        try run("UPDATE items SET extra = ? WHERE id = ?", [String(decoding: try JSONEncoder().encode(extra), as: UTF8.self), id])
        return sqlite3_changes(db) > 0
    }

    /// Returns false when no item has this id.
    @discardableResult
    public func setClusterID(_ clusterID: String?, id: String) throws -> Bool {
        try run("UPDATE items SET cluster_id = ? WHERE id = ?", [clusterID, id])
        return sqlite3_changes(db) > 0
    }

    // MARK: Source state

    /// Papers, News and Repos leave out the items of a source that is off. Saved does not,
    /// and nothing is deleted: the window cleanup removes them as usual. A merged news row
    /// is the company's (its `source`), so it follows the company, not Hacker News.
    private static let enabled = "source NOT IN (SELECT source FROM disabled_sources)"

    /// The sources the user turned off. The refresh does not request them at all.
    public func disabledSources() throws -> Set<String> {
        Set(try run("SELECT source FROM disabled_sources", []) { Self.text($0, 0) ?? "" })
    }

    public func setEnabled(_ enabled: Bool, source: String) throws {
        try run(enabled ? "DELETE FROM disabled_sources WHERE source = ?" : "INSERT OR IGNORE INTO disabled_sources VALUES (?)", [source])
    }

    /// The labels the user ticked for Papers; empty means every paper. The app and the CLI
    /// share it, like the disabled sources.
    public func shownTopics() throws -> Set<Topic> {
        Set(try run("SELECT topic FROM shown_topics", []) { Self.text($0, 0).flatMap(Topic.init(rawValue:)) }.compactMap { $0 })
    }

    /// Ticks or unticks one label: an insert or a delete, so two toggles never overwrite
    /// each other the way two whole sets written from stale copies would.
    public func setTopic(_ topic: Topic, shown: Bool) throws {
        try run(shown ? "INSERT OR IGNORE INTO shown_topics VALUES (?)" : "DELETE FROM shown_topics WHERE topic = ?", [topic.rawValue])
    }

    public func setShownTopics(_ topics: Set<Topic>) throws {
        try run("BEGIN")
        do {
            try run("DELETE FROM shown_topics")
            for topic in topics { try run("INSERT INTO shown_topics VALUES (?)", [topic.rawValue]) }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    public func sourceState(for source: String) throws -> SourceState? {
        try run("SELECT source, etag, last_modified, last_fetch FROM source_state WHERE source = ?", [source]) { row in
            SourceState(
                source: Self.text(row, 0) ?? source,
                etag: Self.text(row, 1),
                lastModified: Self.text(row, 2),
                lastFetch: sqlite3_column_type(row, 3) == SQLITE_NULL
                    ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 3))
            )
        }.first
    }

    public func setSourceState(_ state: SourceState) throws {
        try run(
            """
            INSERT INTO source_state (source, etag, last_modified, last_fetch) VALUES (?, ?, ?, ?)
            ON CONFLICT(source) DO UPDATE SET
                etag = excluded.etag, last_modified = excluded.last_modified, last_fetch = excluded.last_fetch
            """,
            [state.source, state.etag, state.lastModified, state.lastFetch?.timeIntervalSince1970]
        )
    }

    // MARK: SQLite plumbing

    private func items(_ tail: String, _ args: [Any?] = []) throws -> [Item] {
        try run(
            "SELECT id, kind, source, title, url, summary, published_at, score, extra, fetched_at, saved, cluster_id FROM items \(tail)",
            args
        ) { row in
            let extra = Self.text(row, 8).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
            return Item(
                id: Self.text(row, 0) ?? "",
                kind: Kind(rawValue: Self.text(row, 1) ?? "") ?? .news,
                source: Self.text(row, 2) ?? "",
                title: Self.text(row, 3) ?? "",
                url: Self.text(row, 4) ?? "",
                summary: Self.text(row, 5),
                publishedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)),
                score: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, 7)),
                extra: extra ?? [:],
                fetchedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 9)),
                saved: sqlite3_column_int64(row, 10) != 0,
                clusterID: Self.text(row, 11)
            )
        }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    private func run(_ sql: String, _ args: [Any?] = []) throws {
        _ = try run(sql, args) { _ in () }
    }

    /// Prepares `sql`, binds `args` (String, Int, Double, Bool or nil) and maps every row.
    private func run<T>(_ sql: String, _ args: [Any?], row: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw lastError()
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, arg) in args.enumerated() {
            let index = Int32(offset + 1)
            switch arg {
            case let value as String: sqlite3_bind_text(statement, index, value, -1, transient)
            case let value as Int: sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Double: sqlite3_bind_double(statement, index, value)
            case let value as Bool: sqlite3_bind_int64(statement, index, value ? 1 : 0)
            case nil: sqlite3_bind_null(statement, index)
            default: throw StoreError(description: "unsupported bind value: \(String(describing: arg))")
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(row(statement))
            case SQLITE_DONE: return rows
            default: throw lastError()
            }
        }
    }

    private func lastError() -> StoreError {
        StoreError(description: String(cString: sqlite3_errmsg(db)))
    }
}
