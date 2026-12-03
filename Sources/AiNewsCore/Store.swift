import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
}

/// One thing the user hid (`Store.hidden`): `id` is what `Store.unhide` takes.
public struct Hidden: Sendable, Equatable, Identifiable {
    public let id: String
    public let source: String
    public let title: String
}

/// The single SQLite file behind everything. An actor, so it is safe to call from async code.
public actor Store {
    public static var defaultPath: String {
        URL.applicationSupportDirectory.appending(path: "AiNews/ainews.sqlite").path
    }

    // Only touched from the actor (and deinit); the pointer type is just not Sendable.
    private nonisolated(unsafe) let db: OpaquePointer
    /// The database file. The refresh keeps its lock next to it (`Refresh.run`).
    public nonisolated let path: String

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
        self.path = path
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
                last_fetch REAL,
                owed TEXT
            );
            CREATE TABLE IF NOT EXISTS disabled_sources (source TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS shown_topics (topic TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS hidden_items (id TEXT PRIMARY KEY, hidden_with TEXT NOT NULL);
            -- A table of its own, not a column: an older version's inserts into hidden_items name
            -- no columns, so one more would fail its every refresh.
            CREATE TABLE IF NOT EXISTS hidden_times (hidden_with TEXT PRIMARY KEY, hidden_at REAL NOT NULL);
            """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close(handle)
            throw StoreError(description: message)
        }
        do {
            // `saved_at` was added after the first version of the schema. Adding the column touches no row; the
            // items saved before it get their publication date, the order Saved had until then.
            try Self.addColumn(handle, "items", "saved_at REAL", then: "UPDATE items SET saved_at = published_at WHERE saved = 1")
            // `owed` was added after it too: nothing is owed yet.
            try Self.addColumn(handle, "source_state", "owed TEXT")
        } catch {
            sqlite3_close(handle)
            throw StoreError(description: "cannot update \(path): \(error)")
        }
    }

    /// Adds a column (`definition` is its name and type) that a database made by an earlier
    /// version lacks, then runs `backfill`. One transaction, so a failure leaves the file
    /// as it was. The column is looked for again inside it: when the app and the CLI open
    /// the file at once, the second waits for the first (busy timeout) and finds it there.
    private static func addColumn(_ db: OpaquePointer, _ table: String, _ definition: String, then backfill: String = "") throws {
        let column = String(definition.prefix { $0 != " " })
        let has = {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            return sqlite3_prepare_v2(db, "SELECT \(column) FROM \(table) LIMIT 0", -1, &statement, nil) == SQLITE_OK
        }
        guard !has() else { return }
        let fail = { StoreError(description: String(cString: sqlite3_errmsg(db))) }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw fail() }
        guard !has() else { sqlite3_exec(db, "COMMIT", nil, nil, nil); return }
        let sql = "ALTER TABLE \(table) ADD COLUMN \(definition);" + (backfill.isEmpty ? "" : " \(backfill);")
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let error = fail()
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
            let error = fail()
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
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
    ///
    /// Kinds never mix on one row. A paper or a repository owns its url: a story that links
    /// to it changes nothing, and a paper or repository that arrives where a story is takes
    /// the row over whole (id and kind included), keeping only `saved` and `cluster_id`.
    ///
    /// A community's post keeps its own date in `extra` (`Item.postedKeys`), so a row a
    /// publisher took over stays while the post is in the window (`cleanup`).
    public func upsert(_ items: [Item]) throws {
        try transaction { try upsertRows(items) }
    }

    /// Stores one source's fetch: its items and its `source_state` row in one transaction,
    /// so validators are never stored without the items they describe, or the other way round.
    /// Stores nothing and returns false when the source is inactive (`inactiveSources`): the
    /// check is in the same write transaction, so a source turned off or a ranking switched
    /// away from cannot land between the check and the write.
    @discardableResult
    public func commit(_ items: [Item], state: SourceState) throws -> Bool {
        var stored = false
        try transaction {
            guard try !inactive().contains(state.source) else { return }
            try upsertRows(items)
            try setSourceState(state)
            stored = true
        }
        return stored
    }

    private func upsertRows(_ items: [Item]) throws {
        let news = "items.kind = 'news'"
        let takesOver = "\(news) AND excluded.kind != 'news'"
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
            "\(column) = CASE WHEN \(publisherTakesOver) OR \(takesOver) THEN excluded.\(column) ELSE items.\(column) END"
        }
        let refresh = """
            DO UPDATE SET
                fetched_at = excluded.fetched_at,
                score = CASE WHEN \(takesOver) THEN excluded.score
                    WHEN \(news) THEN COALESCE(excluded.score, items.score) ELSE excluded.score END,
                extra = CASE
                    WHEN \(takesOver) THEN excluded.extra
                    WHEN \(news) THEN json_patch(items.extra, excluded.extra)
                    WHEN items.kind = 'paper' THEN \(paperExtra)
                    ELSE excluded.extra END,
                \(["id", "kind", "title", "summary", "published_at"].map(owned).joined(separator: ", ")),
                -- A repository belongs to the ranking that fetched it last (`RepoRanking`), so
                -- one both rankings list joins the new snapshot when the user switches.
                source = CASE WHEN items.kind = 'repo' AND excluded.kind = 'repo' THEN excluded.source
                    WHEN \(publisherTakesOver) OR \(takesOver) THEN excluded.source ELSE items.source END
            WHERE items.kind = excluded.kind OR \(news)
            """
        let sql = """
            INSERT INTO items (id, kind, source, title, url, summary, published_at, score, extra, fetched_at, saved, cluster_id, saved_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(url) \(refresh)
            ON CONFLICT(id) \(refresh)
            """
        for item in items {
            var fields = item.extra
            if let key = Item.postedKeys[item.source] { fields[key] = String(item.publishedAt.timeIntervalSince1970) }
            let extra = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
            try run(sql, [
                item.id, item.kind.rawValue, item.source, item.title, item.url, item.summary,
                item.publishedAt.timeIntervalSince1970, item.score, extra,
                item.fetchedAt.timeIntervalSince1970, item.saved, item.clusterID,
                item.saved ? item.fetchedAt.timeIntervalSince1970 : nil,
            ])
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    /// Deletes unsaved items that fell out of the window. Returns how many were deleted.
    ///
    /// A news row goes when its date and the date of every community post on it
    /// (`Item.postedKeys`) are older than the window: a publisher's row that a community
    /// links to stays while the post is in the window, so the community's next fetch merges
    /// into it instead of storing a row of its own, and once both are out neither source
    /// returns it again.
    ///
    /// For repositories the window is the current trending snapshot, not 30 days: an
    /// unsaved repository goes as soon as a newer snapshot does not contain it, and stays
    /// as long as it is trending, however long ago it was first seen.
    @discardableResult
    public func cleanup(now: Date = Date()) throws -> Int {
        try run(
            """
            DELETE FROM items WHERE saved = 0 AND (
                (kind != 'repo' AND MAX(published_at, \(Self.postedDates)) < ?)
                OR (kind = 'repo' AND fetched_at < \(Self.snapshot))
            )
            """,
            [Constants.windowStart(now: now).timeIntervalSince1970]
        )
        return Int(sqlite3_changes(db))
    }

    private static let postedDates = Item.postedKeys.values.sorted()
        .map { "COALESCE(CAST(json_extract(extra, '$.\($0)') AS REAL), 0)" }.joined(separator: ", ")

    /// `fetched_at` of the newest trending snapshot. One fetch stamps every repository it
    /// returns with the same time, and a 304 writes nothing, so the newest rows are exactly
    /// what the pages showed when they last changed. They are the only complete snapshot:
    /// cleanup removes the unsaved rows of every older one, whichever ranking stored it.
    private static let snapshot = "(SELECT MAX(fetched_at) FROM items WHERE kind = 'repo')"

    /// Repos view: the repositories on the chosen ranking's page of the period
    /// (`repoRanking`), at most `Constants.repoListLimit(period)`. GitHub trending is
    /// re-ranked by stars gained in the period; Trendshift keeps its own order
    /// (`rank_<period>`), then the same tie-break.
    ///
    /// Only the current snapshot counts (the rows with the newest `fetched_at` of any
    /// repository), and only when the chosen source stored it, so a repository that left the
    /// page (kept because it is saved) or left only this period's page (no `stars_<period>`
    /// or `rank_<period>` key any more) is not listed, and neither is the other source's
    /// snapshot, nor a saved row of the chosen source left over from a snapshot that the
    /// other one replaced. A snapshot the pages last
    /// confirmed (a fetch that answered, 304 included) before the 30 day window is not
    /// shown at all.
    public func repos(period: Period, now: Date = Date()) throws -> [Item] {
        let source = try repoRanking().source
        let gained = "CAST(json_extract(extra, '$.stars_\(period.rawValue)') AS INTEGER)"
        let rank = "CAST(json_extract(extra, '$.rank_\(period.rawValue)') AS INTEGER)"
        let confirmed = "(SELECT last_fetch FROM source_state WHERE source = ?1)"
        return try items(
            """
            WHERE kind = 'repo' AND source = ?1 AND fetched_at = \(Self.snapshot)
                AND MAX(fetched_at, COALESCE(\(confirmed), 0)) >= ?2
                AND COALESCE(\(rank), \(gained)) IS NOT NULL AND \(Self.enabled) AND \(Self.visible)
            ORDER BY COALESCE(\(rank), 0), \(gained) DESC, score DESC LIMIT ?3
            """,
            [source, Constants.windowStart(now: now).timeIntervalSince1970, Constants.repoListLimit(period)]
        )
    }

    /// Every repository of the current trending snapshot, whatever its periods or age.
    public func trending() throws -> [Item] {
        try items("WHERE kind = 'repo' AND fetched_at = \(Self.snapshot)")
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
            "WHERE kind = 'paper' AND \(filter) \(labelled) AND \(Self.enabled) AND \(Self.visible) ORDER BY score DESC, published_at DESC LIMIT ?",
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
        // A community that is off counts neither as a source of a row it links to nor by its
        // points. Points are Hacker News's: the only community with a score.
        let off = "(SELECT source FROM disabled_sources)"
        let carriers = (["SELECT story, source FROM n"] + Item.discussionKeys.sorted { $0.key < $1.key }.map {
            "SELECT story, '\($0.key)' FROM n WHERE json_extract(extra, '$.\($0.value)') IS NOT NULL AND '\($0.key)' NOT IN \(off)"
        }).joined(separator: " UNION ")
        let keys = try run(
            """
            WITH n AS (
                SELECT \(Self.story) AS story, source,
                    CASE WHEN 'hackernews' IN \(off) THEN NULL ELSE score END AS score, published_at, extra FROM items
                WHERE kind = 'news' AND published_at >= ? AND \(Self.enabled) AND \(Self.visible)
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

    /// Items with the other sources of their stories, as `Markdown` exports them: what
    /// the app shows under a saved row.
    public func withOthers(_ items: [Item]) throws -> [Story] {
        let clusters = Dictionary(grouping: try stories(Set(items.compactMap(\.clusterID)).sorted()), by: \.clusterID)
        return items.map { item in
            Story(item: item, others: item.clusterID.flatMap { clusters[$0] }?.filter { $0.id != item.id } ?? [])
        }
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

    // MARK: Hidden items

    /// Papers, News and Repos leave out what the user hid, before their limits. A story goes
    /// as a whole: one hidden row is enough, whatever its cluster is called or led by now.
    private static let visible = "\(story) NOT IN (SELECT \(story) FROM items WHERE id IN (SELECT id FROM hidden_items))"

    /// Hides an item for good, a news item with every row of its story (each marked with
    /// `hidden_with`, the id given here). Ids are kept when the items go, so a repository that
    /// trends again stays hidden. Saved items are never marked; returns false when this one is
    /// saved or not stored.
    @discardableResult
    public func hide(id: String, now: Date = Date()) throws -> Bool {
        var hidden = false
        try transaction {
            try run(
                """
                INSERT OR REPLACE INTO hidden_items SELECT id, ?1 FROM items
                WHERE saved = 0 AND \(Self.story) = (SELECT \(Self.story) FROM items WHERE id = ?1 AND saved = 0)
                """,
                [id]
            )
            hidden = sqlite3_changes(db) > 0
            if hidden { try run("INSERT OR REPLACE INTO hidden_times VALUES (?, ?)", [id, now.timeIntervalSince1970]) }
        }
        return hidden
    }

    /// Marks the rows that joined a hidden story. The refresh calls it after clustering, so
    /// the story stays hidden when the rows it was hidden with leave it or the window.
    public func hideJoined() throws {
        try run(
            """
            INSERT OR IGNORE INTO hidden_items
            SELECT joined.id, MIN(hidden_with) FROM hidden_items JOIN items AS old ON old.id = hidden_items.id
            JOIN items AS joined ON joined.cluster_id = old.cluster_id
            WHERE joined.kind = 'news' AND joined.saved = 0 GROUP BY joined.id
            """
        )
    }

    /// Undoes `hide(id:)`, the rows that joined the story since included. Two stories hidden
    /// apart can be one by now, and one hidden row keeps a story out (`visible`), so whatever
    /// else was hidden of the same story comes back with it.
    public func unhide(id: String) throws {
        try transaction {
            try run(
                """
                DELETE FROM hidden_items WHERE hidden_with = ?1 OR hidden_with IN (
                    SELECT hidden_with FROM hidden_items JOIN items USING (id) WHERE \(Self.story) IN (
                        SELECT \(Self.story) FROM hidden_items JOIN items USING (id) WHERE hidden_with = ?1))
                """,
                [id]
            )
            try run("DELETE FROM hidden_times WHERE hidden_with NOT IN (SELECT hidden_with FROM hidden_items)")
        }
    }

    public func unhideAll() throws {
        try transaction {
            try run("DELETE FROM hidden_items")
            try run("DELETE FROM hidden_times")
        }
    }

    /// What was hidden and is still stored, newest first, a story once: the row it was hidden
    /// with, else any other stored row of it. What was hidden before `hidden_times` has no time
    /// and goes last. `hiddenCount` also counts what is no longer stored.
    public func hidden() throws -> [Hidden] {
        // MAX is 1 on the row it was hidden with, and SQLite reads the other columns from the
        // row the one MAX of a query is on.
        try run(
            """
            SELECT hidden_with, source, title, MAX(id = hidden_with)
            FROM hidden_items JOIN items USING (id) LEFT JOIN hidden_times USING (hidden_with)
            GROUP BY hidden_with ORDER BY COALESCE(hidden_at, 0) DESC, hidden_items.rowid DESC
            """,
            []
        ) { Hidden(id: Self.text($0, 0) ?? "", source: Self.text($0, 1) ?? "", title: Self.text($0, 2) ?? "") }
    }

    /// How many times something was hidden: a story counts once, however many rows it has.
    public func hiddenCount() throws -> Int {
        try run("SELECT COUNT(DISTINCT hidden_with) FROM hidden_items", []) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    /// Writes a paper's `topics`, and its `arxiv_categories` when given, in SQLite: every
    /// other key of `extra` stays as stored, also one written since the paper was read.
    /// Returns false when no item has this id.
    @discardableResult
    public func setLabels(topics: String, categories: String?, id: String) throws -> Bool {
        if let categories {
            try run("UPDATE items SET extra = json_set(extra, '$.topics', ?, '$.arxiv_categories', ?) WHERE id = ?", [topics, categories, id])
        } else {
            try run("UPDATE items SET extra = json_set(extra, '$.topics', ?) WHERE id = ?", [topics, id])
        }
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
        try transaction {
            try run("DELETE FROM shown_topics")
            for topic in topics { try run("INSERT INTO shown_topics VALUES (?)", [topic.rawValue]) }
        }
    }

    /// The app's refresh settings. A key that is missing, or holds a value that is not one
    /// of the choices (an older or newer version, a hand edit), reads as its default.
    public func refreshSettings() throws -> RefreshSettings {
        // Not a whole number reads as no number rather than 0, which would mean Off.
        let stored = try integerSettings()
        let defaults = RefreshSettings.defaults
        func pick(_ key: String, _ choices: [TimeInterval], _ fallback: TimeInterval) -> TimeInterval {
            stored[key].map(TimeInterval.init).flatMap { choices.contains($0) ? $0 : nil } ?? fallback
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            stored[key].flatMap { $0 == 0 ? false : $0 == 1 ? true : nil } ?? fallback
        }
        return RefreshSettings(
            background: pick("background_refresh", RefreshSettings.backgroundChoices, defaults.background),
            onOpen: flag("open_refresh", defaults.onOpen),
            openAge: pick("open_refresh_age", RefreshSettings.openAgeChoices, defaults.openAge),
            manual: flag("manual_refresh", defaults.manual)
        )
    }

    /// Stores the settings; with `old`, only the keys whose value differs from it, so a
    /// change made from the same settings in the meantime is not written back over.
    public func setRefreshSettings(_ settings: RefreshSettings, from old: RefreshSettings? = nil) throws {
        func rows(_ settings: RefreshSettings) -> [(String, Int)] {
            [("background_refresh", Int(settings.background)), ("open_refresh", settings.onOpen ? 1 : 0),
             ("open_refresh_age", Int(settings.openAge)), ("manual_refresh", settings.manual ? 1 : 0)]
        }
        let before = old.map { Dictionary(uniqueKeysWithValues: rows($0)) } ?? [:]
        try transaction {
            for (key, value) in rows(settings) where before[key] != value {
                try run("INSERT INTO settings VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
            }
        }
    }

    /// The app's appearance. A missing key or a value that is not a choice reads as its default.
    public func appearance() throws -> Appearance {
        let stored = try integerSettings()
        let defaults = Appearance.defaults
        return Appearance(
            scheme: stored["theme"].flatMap(Appearance.Scheme.init(rawValue:)) ?? defaults.scheme,
            glass: stored["glass"].flatMap(Appearance.Glass.init(rawValue:)) ?? defaults.glass,
            accent: stored["accent"].flatMap(Appearance.Accent.init(rawValue:)) ?? defaults.accent
        )
    }

    /// Where the GitHub tab's ranking comes from. Missing or not a choice reads as GitHub.
    public func repoRanking() throws -> RepoRanking {
        try integerSettings()["repo_ranking"].flatMap(RepoRanking.init(rawValue:)) ?? .defaults
    }

    /// Chooses the ranking. The chosen source takes over the other's on or off, so the
    /// GitHub category stays as the user left it; the other is then never requested
    /// (`inactiveSources`). Its rows go at the next cleanup after the new snapshot is stored.
    public func setRepoRanking(_ ranking: RepoRanking) throws {
        try transaction {
            guard try repoRanking() != ranking else { return }
            let off = try disabledSources().contains(ranking.other.source)
            try run("INSERT INTO settings VALUES ('repo_ranking', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    [ranking.rawValue])
            try setEnabled(!off, source: ranking.source)
        }
    }

    /// What a refresh does not request: the sources that are off and the repository ranking
    /// that is not chosen. Both reads are one read transaction, so it is a combination that
    /// was stored, never half of a ranking switch.
    public func inactiveSources() throws -> Set<String> {
        try run("BEGIN")
        defer { try? run("COMMIT") }
        return try inactive()
    }

    private func inactive() throws -> Set<String> {
        try disabledSources().union([repoRanking().other.source])
    }

    /// The source's state as a fetch should start from. A repository ranking's validators
    /// describe its snapshot: once the other ranking's snapshot replaced it, they are left
    /// out, so the pages are fetched in full instead of answering 304 for rows that are gone.
    public func fetchState(for source: String) throws -> SourceState? {
        var state = try sourceState(for: source)
        let current = try run("SELECT source FROM items WHERE kind = 'repo' AND fetched_at = \(Self.snapshot) LIMIT 1", []) {
            Self.text($0, 0)
        }
        if RepoRanking.allCases.contains(where: { $0.source == source }), current.first ?? nil != source {
            state?.etag = nil
            state?.lastModified = nil
        }
        return state
    }

    public func setAppearance(_ appearance: Appearance) throws {
        try transaction {
            for (key, value) in [("theme", appearance.scheme.rawValue), ("glass", appearance.glass.rawValue),
                                 ("accent", appearance.accent.rawValue)] {
                try run("INSERT INTO settings VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
            }
        }
    }

    /// The `settings` rows whose value is a whole number. Read as text, so a value that is
    /// not one (a text, a real) is no number rather than 0.
    private func integerSettings() throws -> [String: Int] {
        let rows = try run("SELECT key, value FROM settings", []) { (Self.text($0, 0) ?? "", Self.text($0, 1).flatMap { Int($0) }) }
        return Dictionary(rows.compactMap { key, value in value.map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    public func sourceState(for source: String) throws -> SourceState? {
        try run("SELECT source, etag, last_modified, last_fetch, owed FROM source_state WHERE source = ?", [source]) { row in
            SourceState(
                source: Self.text(row, 0) ?? source,
                etag: Self.text(row, 1),
                lastModified: Self.text(row, 2),
                lastFetch: sqlite3_column_type(row, 3) == SQLITE_NULL
                    ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 3)),
                owed: (Self.text(row, 4) ?? "").split(separator: " ").map(String.init)
            )
        }.first
    }

    public func setSourceState(_ state: SourceState) throws {
        try run(
            """
            INSERT INTO source_state (source, etag, last_modified, last_fetch, owed) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(source) DO UPDATE SET
                etag = excluded.etag, last_modified = excluded.last_modified, last_fetch = excluded.last_fetch,
                owed = excluded.owed
            """,
            // Days and URLs hold no space.
            [state.source, state.etag, state.lastModified, state.lastFetch?.timeIntervalSince1970,
             state.owed.isEmpty ? nil : state.owed.joined(separator: " ")]
        )
    }

    // MARK: SQLite plumbing

    private func items(_ tail: String, _ args: [Any?] = []) throws -> [Item] {
        try run(
            "SELECT id, kind, source, title, url, summary, published_at, score, extra, fetched_at, saved, cluster_id FROM items \(tail)",
            args
        ) { row in
            var extra = Self.text(row, 8).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
            // The post dates are the store's own, for cleanup only.
            for key in Item.postedKeys.values { extra?[key] = nil }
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

    func run(_ sql: String, _ args: [Any?] = []) throws {
        _ = try run(sql, args) { _ in () }
    }

    /// Prepares `sql`, binds `args` (String, Int, Double, Bool or nil) and maps every row.
    func run<T>(_ sql: String, _ args: [Any?], row: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw lastError()
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, arg) in args.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch arg {
            case let value as String: result = sqlite3_bind_text(statement, index, value, -1, transient)
            case let value as Int: result = sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Double: result = sqlite3_bind_double(statement, index, value)
            case let value as Bool: result = sqlite3_bind_int64(statement, index, value ? 1 : 0)
            case nil: result = sqlite3_bind_null(statement, index)
            default: throw StoreError(description: "unsupported bind value: \(String(describing: arg))")
            }
            guard result == SQLITE_OK else { throw lastError() }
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
