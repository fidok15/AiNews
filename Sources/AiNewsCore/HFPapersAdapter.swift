import Foundation

/// Hugging Face Daily Papers: one JSON request per day of the window.
public struct HFPapersAdapter: SourceAdapter {
    /// Upvotes still move on the most recent days, so these are fetched on every refresh.
    /// Older days in the window are fetched once.
    public static let refetchDays = 3

    public let source = "hf_papers"
    private let now: @Sendable () -> Date

    /// `now` is injectable so tests are deterministic.
    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        let now = now()
        var items: [Item] = []
        var seen = Set<String>()
        var succeeded = false
        var lastError: Error = URLError(.badServerResponse)
        var owed: [String] = []

        // Days a previous fetch failed on are asked again until they answer or leave the window.
        let first = since.formatted(Self.dayStyle)
        let days = Set(Self.days(since: since, now: now, lastFetch: state?.lastFetch))
            .union((state?.owed ?? []).filter { $0 >= first })
        // "YYYY-MM-DD" sorts by date.
        for day in days.sorted() {
            let response: HTTPResponse
            do {
                response = try await http.get(Self.url(day: day))
            } catch {
                lastError = error
                owed.append(day)
                continue
            }
            // A day the server rejects (400 for a date it considers the future) or fails on
            // is owed: asked again on the next fetch.
            guard response.status == 200,
                let entries = try? JSONSerialization.jsonObject(with: response.body) as? [[String: Any]]
            else {
                owed.append(day)
                continue
            }
            succeeded = true
            for entry in entries {
                guard let item = Self.item(entry, day: day, fetchedAt: now),
                    item.publishedAt >= since,
                    seen.insert(item.id).inserted
                else { continue }
                items.append(item)
            }
        }
        // Nothing answered (offline, API down): fail, so the refresh does not record this
        // as a fetch and the days are requested again next time.
        guard succeeded else { throw lastError }
        return FetchResult(items: items, owed: owed)
    }

    // MARK: Days

    /// "2026-11-26" in UTC, both ways.
    private static let dayStyle = Date.ISO8601FormatStyle().year().month().day()

    /// UTC days to request, oldest first: the whole window on the first fetch, afterwards
    /// the last `refetchDays` days plus any earlier days since `lastFetch`. The days still
    /// owed (`SourceState.owed`) are added by `fetch`.
    static func days(since: Date, now: Date, lastFetch: Date?) -> [String] {
        let startOfDay = { (date: Date) in (try? Date(date.formatted(dayStyle), strategy: dayStyle)) ?? date }
        let today = startOfDay(now)
        var first = startOfDay(since)
        if let lastFetch {
            let refetchStart = today.addingTimeInterval(-TimeInterval(refetchDays - 1) * 86_400)
            first = max(first, min(startOfDay(lastFetch), refetchStart))
        }
        // UTC has no daylight saving, so a day is always 86 400 s.
        return stride(from: first, through: today, by: 86_400).map { $0.formatted(dayStyle) }
    }

    private static func url(day: String) -> URL {
        // The default page is the 50 most upvoted papers; 100 is the API maximum and
        // covers a whole day in one request.
        URL(string: "https://huggingface.co/api/daily_papers?date=\(day)&limit=100")!
    }

    // MARK: Mapping

    private static func item(_ entry: [String: Any], day: String, fetchedAt: Date) -> Item? {
        guard let paper = entry["paper"] as? [String: Any],
            let arxivID = paper["id"] as? String, !arxivID.isEmpty,
            let title = paper["title"] as? String,
            // The window is about when the paper trended, not when it reached arXiv.
            let featured = timestamp(paper["submittedOnDailyAt"]) ?? (try? Date(day, strategy: dayStyle))
        else { return nil }

        var extra = ["arxiv_id": arxivID, "hf_url": "https://huggingface.co/papers/\(arxivID)"]
        extra["arxiv_published_at"] = paper["publishedAt"] as? String
        let authors = (paper["authors"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        if !authors.isEmpty { extra["authors"] = authors.joined(separator: ", ") }
        extra["github_url"] = paper["githubRepo"] as? String
        extra["github_stars"] = (paper["githubStars"] as? Int).map(String.init)
        extra["num_comments"] = (entry["numComments"] as? Int).map(String.init)

        return Item(
            id: Item.makeID(canonicalKey: arxivID),
            kind: .paper,
            source: "hf_papers",
            title: title.split(whereSeparator: \.isWhitespace).joined(separator: " "),
            url: "https://arxiv.org/abs/\(arxivID)",
            summary: (paper["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: featured,
            score: paper["upvotes"] as? Int,
            extra: extra,
            fetchedAt: fetchedAt
        )
    }

    private static func timestamp(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        return (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(string, strategy: .iso8601))
    }
}
