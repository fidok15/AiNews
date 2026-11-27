# AiNews

macOS menu bar app that shows what is currently important in AI: breakthrough
papers and announcements from the big AI companies. The user pins interesting
items; everything else is a self-cleaning cache.

Status: core (fetching, storage, dedupe) is being built first. The menu bar UI
and its visual design come later and are out of scope until the user says so.

## Stack

- Swift 6, Swift Package Manager. Only Command Line Tools are installed (no
  Xcode), so everything must build with `swift build` and no `.xcodeproj`.
- Zero third-party dependencies. Use Foundation (`URLSession`, `XMLParser`,
  `JSONDecoder`, `NSRegularExpression`) and the system `SQLite3` module.
  Adding a dependency needs the user's approval.
- Targets:
  - `AiNewsCore` (library): models, store, source adapters, dedupe, refresh.
  - `ainews` (executable): thin CLI over the core, used to exercise it before
    the UI exists (`ainews refresh`,
    `ainews list papers|news [daily|weekly|monthly]` (default weekly),
    `ainews list saved`, `ainews save <id>`, `ainews unsave <id>`).
  - `AiNewsCoreTests`: tests, written with Swift Testing (`import Testing`,
    `@Test`, `#expect`). XCTest is not available under Command Line Tools.

## Commands

```
swift build
swift test
swift run ainews refresh
swift run ainews list papers
```

`swift test` works under Command Line Tools only because the test target in
`Package.swift` passes `-plugin-path` for the Swift Testing macro plugin
(`/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`).
Keep that setting. The `ld: warning: search path ... not found` lines are noise.

`AINEWS_DB=/some/file.sqlite swift run ainews ...` points the CLI at another
database file, for trying things out without touching the real one.

## Data model

One unified record for every source:

```swift
public struct Item: Sendable, Codable, Equatable {
    public var id: String            // stable hash of canonicalKey
    public var kind: Kind            // .paper | .news
    public var source: String        // "hf_papers", "openai", "anthropic", ...
    public var title: String
    public var url: String           // canonical URL
    public var summary: String?      // abstract or feed description
    public var publishedAt: Date
    public var score: Int?           // HF upvotes; nil for news
    public var extra: [String: String] // arxiv_id, github_url, github_stars, authors...
    public var fetchedAt: Date
    public var saved: Bool
    public var clusterID: String?    // items about the same thing share this
}
```

Every source is an adapter behind one protocol. Adding a company means adding
one adapter and registering it; nothing else changes.

```swift
public protocol SourceAdapter: Sendable {
    var source: String { get }
    /// Returns items no older than `since`. Must not return older items.
    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult
}
```

`state` and `FetchResult` exist for conditional GET. Adapters never touch the
store. The refresh reads the source's `source_state` row (nil on the first
fetch) and passes it in; the adapter sends `state.etag` / `state.lastModified`
with its request and returns `FetchResult(items:etag:lastModified:)` with the
validators from the response. On `304` it returns no items and the validators
it was given. After a successful fetch the refresh writes the returned
validators back with `last_fetch = now`; a source that failed keeps its old
row. `state.lastFetch` also tells the HF adapter which days it has already
fetched once, and the Anthropic adapter which articles it has already opened.

Adapters are registered in one place: `Adapters.all` in
`Sources/AiNewsCore/SourceAdapter.swift`.

`Item.makeID(canonicalKey:)` derives `id`: the first 16 hex characters of the
SHA-256 of the canonical key.

`HTTPClient` is a protocol so adapters are tested against fixture data, never
the live network.

## Storage

Single SQLite file at `~/Library/Application Support/AiNews/ainews.sqlite`
(path injectable for tests). Tables:

- `items`: the record above, `id` primary key, `UNIQUE(url)`. A conflict on
  either is handled the same way (rule 2).
- `source_state(source, etag, last_modified, last_fetch)`: for conditional GET.

Rules, all three are required:

1. **Window in the adapter.** Adapters drop items older than the 30 day window
   before anything is stored. Cleanup only removes what fell out of the
   window, so a removed item can never be fetched again. The window is the
   same for papers and news and starts at midnight UTC, 30 days back
   (`Constants.windowStart`): the refresh passes that as `since` and cleanup
   uses it as the cutoff. Rounding to the day matters because several sources
   stamp items at midnight UTC.
2. **Upsert.** `ON CONFLICT(url) DO UPDATE` refreshes `score`, `fetched_at`
   and `extra` only. It never touches `saved` or `cluster_id`.
3. **Cleanup spares saved items.**
   `DELETE FROM items WHERE published_at < :cutoff AND saved = 0`.
   Saved items stay forever with their full content, so they work offline.

Views. Papers and News are each split by `Period` (daily, weekly, monthly),
by `published_at`; an item can be in more than one period. Weekly is the last
7 days and monthly the last 30, both starting at midnight UTC.

- Papers: `Store.papers(period:)`, the 10 most upvoted papers of the period,
  by score. There is no upvote threshold. `published_at` is the day the paper
  was featured. Daily is the most recent featured day that has any papers,
  not the last 24 hours (a weekend or an early morning UTC has none).
- News: `Store.news(period:)`, all `kind='news'` of the period, newest first.
  News has no popularity score, so a period is only a time filter and there
  is no cap. Daily starts at midnight UTC of the day that 24 hours ago falls
  in, because some sources give dates at day precision. Old saved news is in
  Saved only.
- Saved: `saved = 1`.

The 30 day window, the list size of 10 and the period lengths are named
constants in one place (`Constants`).

## Sources

| Source | How | Notes |
|---|---|---|
| HF Daily Papers | JSON `huggingface.co/api/daily_papers?date=YYYY-MM-DD` | upvotes, abstract, arXiv id, GitHub repo and stars; `limit=100` gets a whole day in one request (default 50); every paper is stamped midnight UTC of its featured day; no validators |
| OpenAI | RSS `openai.com/news/rss.xml` | no `ETag` or `Last-Modified`, always a full fetch |
| Google DeepMind | RSS `deepmind.google/blog/rss.xml` | |
| Google AI | RSS `blog.google/technology/ai/rss/` | no `ETag` or `Last-Modified`, always a full fetch |
| Mistral | RSS `mistral.ai/rss.xml` | served as `text/plain` |
| Hugging Face blog | RSS `huggingface.co/blog/feed.xml` | |
| NVIDIA | RSS `blogs.nvidia.com/feed/` | |
| Anthropic | `anthropic.com/sitemap.xml`, `/news/` URLs with `lastmod` | no RSS, no `ETag` or `Last-Modified`; title and date from the article meta tags (`og:title`, `article:published_time`), date at day precision; `last_fetch` decides which articles are reopened |
| Meta AI | HTML `ai.meta.com/blog/`, links `ai.meta.com/blog/<slug>/` | no RSS, no sitemap, no `ETag` or `Last-Modified`; most fragile source; the listing shows only 10 posts, dates at day precision, newest dated 2026-07-27 when checked on 2026-11-27 |

Prefer the most stable method available: JSON API, then RSS, then sitemap,
then HTML. No headless browser.

## Being a polite, cheap client

- Conditional GET on every feed: send `If-None-Match` / `If-Modified-Since`
  from `source_state`; on `304` do nothing, no parsing. Sources that send no
  validators (see the table) are fetched in full every time.
- HF Papers is fetched per day: the whole window on the first run (31
  requests), afterwards only the last 3 days (upvotes still move there) plus
  any days missed since the last fetch. Older days are fetched once.
- Anthropic opens only articles whose sitemap `lastmod` is newer than the
  last successful fetch, at most 60 per refresh.
- Refresh at most hourly in the background, and on open if the last fetch is
  older than 15 minutes.
- One failing source must not fail the refresh: log it and continue.
- Send a plain browser-like `User-Agent`. Never put the user's name, email or
  any personal detail into a request.

## Dedupe

Duplicates are grouped, never deleted.

1. **Canonical key (exact).** Papers: `arxiv_id`. News: normalised URL (lower
   case host, no `utm_*` or other tracking params, no fragment, no trailing
   slash).
2. **Title similarity (fuzzy).** Normalise (lower case, strip punctuation and
   filler such as "introducing", "announcing"), then token Jaccard. Compare
   only items published within 3 days of each other. Matches share a
   `clusterID`; the earliest published item is the cluster's lead and its id
   is the cluster id.

Embeddings are deliberately not built. Add them only if fuzzy matching is
shown to miss real duplicates.

## Conventions

- Keep it small: no abstraction with one implementation beyond the two
  protocols above, no config for values that never change.
- Parsers get a test with a real captured fixture under
  `Tests/AiNewsCoreTests/Fixtures/`. Tests never hit the network.
- Commit only when the user asks.
