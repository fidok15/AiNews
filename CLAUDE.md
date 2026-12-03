# AiNews

macOS menu bar app that shows what is currently important in AI: breakthrough
papers, announcements from the big AI companies and labs, AI coverage from the
tech press, analysis newsletters and community discussion, plus the repositories
trending on GitHub (all of them, not only AI). The user pins interesting
items; everything else is a self-cleaning cache.

Status: the core (fetching, storage, dedupe, refresh) and the menu bar app are
both built. The visual direction is Apple's Liquid Glass, see "UI design".

## Stack

- Swift 6, Swift Package Manager, macOS 27. Only Command Line Tools are
  installed (no Xcode), so everything must build with `swift build` and no
  `.xcodeproj`.
- Zero third-party dependencies. Use Foundation (`URLSession`, `XMLParser`,
  `JSONDecoder`, `NSRegularExpression`) and the system `SQLite3` module.
  Adding a dependency needs the user's approval.
- Targets:
  - `AiNewsCore` (library): models, store, source adapters, dedupe, refresh.
  - `ainews` (executable): the one command users type. With no arguments (or
    `ainews start`) it starts the menu bar app; `ainews help` (`-h`, `--help`, and after an
    unknown command), `ainews version` (`--version`), `ainews quit`,
    `ainews update` and `ainews install` manage the app (see "Release and
    install"), all parsed by `AppControl.Command`. These never open the database. The rest is a thin CLI over the
    core (`ainews refresh`,
    `ainews list papers|news|repos [daily|weekly|monthly]` (default weekly),
    `ainews list papers [period] [label]` (a label key such as `audio`),
    `ainews list saved` (in the app's three sections, each headed with its count),
    `ainews save <id>`, `ainews unsave <id>`, `ainews export <id>|saved`: Markdown on
    stdout, any stored item or everything saved in the same sections, formatted by the
    pure `Markdown` in `AiNewsCore`, which escapes every remote field). `ainews refresh`
    skips the sources turned off in the app and lists them as off, and requests only
    the repository ranking chosen in the app (`RepoRanking`); while it runs it
    names each source as it finishes on stderr, so stdout stays the summary.
  - `AiNewsCoreTests`: tests, written with Swift Testing (`import Testing`,
    `@Test`, `#expect`). XCTest is not available under Command Line Tools.
  - `ainewsTests`: the `ainews` target's tests (install and rollback with each step
    made to fail through `AppControl.Steps`, update target, commands, terminal output,
    the installer's curl options).

## Commands

```
swift build
swift test
swift run ainews                  # start the menu bar app built next to it
swift run ainews refresh
swift run ainews list papers
scripts/release.sh                # dist/AiNews.app, dist/AiNews.zip(.sha256), dist/ainews.rb
```

The version is one constant, `Constants.version` in
`Sources/AiNewsCore/Constants.swift`, used by the CLI, the app (right-click
menu) and `scripts/release.sh`, which reads it from that line.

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
    public var kind: Kind            // .paper | .news | .repo
    public var source: String        // "hf_papers", "openai", "github_trending", ...
    public var title: String
    public var url: String           // canonical URL
    public var summary: String?      // abstract, feed or repository description
    public var publishedAt: Date     // repositories: first seen trending
    public var score: Int?           // HF upvotes, GitHub stars, HN points; nil for company news
    public var extra: [String: String] // arxiv_id, github_url, github_stars, authors...
    public var fetchedAt: Date
    public var saved: Bool
    public var clusterID: String?    // items about the same thing share this
}
```

A repository (`kind = .repo`) has title `owner/name`, url
`https://github.com/owner/name`, `score` = total stars, and in `extra`:
`language` (when GitHub shows one), `stars_total`, `forks`, and `stars_daily` /
`stars_weekly` / `stars_monthly`, the stars gained in that period. A period's
key is present only while the repository is on that period's trending page.
Its `source` is the ranking that fetched it last, `github_trending` or `trendshift`
(the upsert sets it, see "Trending is a snapshot"). A Trendshift row also has
`rank_daily` / `rank_weekly` / `rank_monthly`, its place on that period's Trendshift
page, under the same presence rule.

A Hacker News story is `kind = .news` with `score` = points and in `extra`:
`hn_url` (the discussion), `hn_points`, `hn_comments`, `hn_author`. The keys
carry the community's prefix so they can sit on a row that a company source
owns (Dedupe rule 1) and a second community could add its own next to them.

A Lobsters story is `kind = .news` with no `score` (the feed has none) and in
`extra` only `lobsters_url`, the discussion from the feed's `<comments>`. Its
description is only a link to that discussion, so it has no `summary`. The
communities and the `extra` key of each one's discussion are listed in
`Item.discussionKeys` (`Item.communities` is its keys).

A news item from a feed that is not a community may carry `extra["cites"]`: what
the entry is about by its links (`RSSAdapter.cited`), the first `href` in its
description, summary, content or `content:encoded` that points to another site,
normalised like a news url, kept only when the entry links to at most 10 other
sites (a digest links to everything it covers and is about none of it). Dedupe
rule 2 reads it. It lives in `extra`, so no schema change.

A paper (`kind = .paper`) carries what it is about in `extra["topics"]`: at
most 3 keys of `Topic` separated by commas, most specific first, or an empty
string when nothing is clear. `Topic(rawValue:)?.name` is the display name and
`Item.topics` reads the list. The vocabulary is fixed, 19 labels, in
`Sources/AiNewsCore/Topics.swift`:

| Key | Name | Key | Name |
|---|---|---|---|
| `audio` | Audio | `rl` | RL |
| `robotics` | Robotics | `efficiency` | Edge & efficiency |
| `3d` | 3D | `training` | Training |
| `world` | World models | `eval` | Benchmarks |
| `generation` | Image & video gen | `xai` | XAI |
| `multimodal` | Multimodal | `safety` | Safety |
| `vision` | Vision | `science` | Science & math |
| `code` | Code | `architecture` | Architecture |
| `agents` | Agents | `llm` | LLM |
| `retrieval` | Retrieval |  |  |

`Topic.label(title:summary:categories:)` is a pure function: keyword and phrase
counting over the title and abstract, plus the paper's arXiv categories
(`extra["arxiv_categories"]`, separated by spaces, primary first; a primary
`cs.RO`, `cs.CV`, `cs.SD`, `eess.AS`, `cs.IR`, `cs.SE` or `cs.CR` is enough for
its label). It is a heuristic with a known ceiling, written at the function; an
unlabelled paper is preferred to a wrong label.

`xai` is explainability and interpretability (attribution, saliency, probing, circuits,
sparse autoencoders, concept bottlenecks, faithful explanations); `safety` is safety,
alignment, robustness, jailbreaks, privacy and security. A paper about both carries both.
`xai` sits just before `safety`: it is the narrower field, and often the means to a safety
end. Bare words that mean something else are left out on purpose and only phrases count:
"xai" (text is compared in lower case, so it would match the company xAI), "explain",
"explainable", "attribution", "probing", "linear probe", "circuit", "sae" (also a semantic
autoencoder) and "activation steering" (a control technique, also used in attacks).

Hugging Face's own
`ai_keywords` are not used: free text, and missing on about a quarter of
papers, mostly the newest.

The adapter does not label. The refresh does, after cleanup, over every stored
paper (`Refresh.labelPapers`): it fetches the arXiv categories of the papers
that have none, then writes `topics` where they differ from what the function
gives. So papers stored before labels existed get them without a refetch, and a
changed vocabulary relabels everything on the next refresh.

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
`state.owed` / `FetchResult.owed` are the requests that failed and are tried
again on later fetches: Hugging Face days, Anthropic article URLs (stored in
`source_state.owed`, separated by spaces). A source's items and its
`source_state` row are written in one transaction (`Store.commit`), which first checks
that the source is still active (`inactiveSources`) and otherwise writes nothing and
returns false, so a source turned off, or a ranking switched away from, cannot land
between the check and the write. The refresh reads the state through
`Store.fetchState`: a repository ranking's validators are left out unless the current
snapshot (the repository rows with the newest `fetched_at`) is that ranking's, so pages
whose snapshot the other ranking replaced are fetched in full, not answered with `304`.
GitHub trending has three pages but one `etag` field: it stores the three
ETags joined with a space, in daily, weekly, monthly order.

Adapters are registered in one place: `Adapters.all` in
`Sources/AiNewsCore/SourceAdapter.swift`.

`Item.makeID(canonicalKey:)` derives `id`: the first 16 hex characters of the
SHA-256 of the canonical key (a repository's key is its url).

`URLSessionHTTPClient` follows a redirect only to https on the same site (the
last two host labels; every source redirect seen on 2026-11-30 stayed on its
site, so there is no allow-list) and refuses a body over 10 MB
(`bodyLimit`); both are errors of that source.

`HTTPClient` is a protocol so adapters are tested against fixture data, never
the live network.

## Storage

Single SQLite file at `~/Library/Application Support/AiNews/ainews.sqlite`
(path injectable for tests). Tables:

- `items`: the record above, `id` primary key, `UNIQUE(url)`. A conflict on
  either is handled the same way (rule 2). One more column, `saved_at`, not on
  `Item`: when the item was saved, set by `Store.setSaved` (saving again keeps the
  first time, unsaving clears it) and by an upsert of an item that arrives saved
  (its `fetched_at`). It was added after the first version of the schema: opening a database without it
  adds it in one transaction and gives the rows already saved their `published_at`
  (the order Saved had), so no saved row is lost or changed otherwise. When two
  processes migrate at once, the one that loses finds the column and goes on.
- `source_state(source, etag, last_modified, last_fetch, owed)`: for conditional GET,
  and what a source still owes (above). `owed` was added after the first version of the schema and is
  added on open like `saved_at`: one `BEGIN IMMEDIATE` transaction that looks for the
  column again inside it, so two processes opening the file at once migrate once.
- `disabled_sources(source)`: the sources the user turned off in the gear menu, one
  row each (`Store.disabledSources`, `Store.setEnabled`). The app and the CLI share it.
  `Refresh.run` drops these adapters before any request, so a source that is off gets
  zero requests and has no entry in `RefreshSummary.sources`; with `hf_papers` off the
  arXiv categories lookup (`Refresh.labelPapers`) does not run either. Papers, News and
  Repos leave out an off source's items (`source NOT IN disabled_sources`); Saved keeps
  them and nothing is deleted, so the window cleanup removes them as usual. A merged
  news row has the company's `source` and follows the company, but a community that
  is off adds nothing to its rank in News (neither as a source nor by points).
  Turned back on, a source fetches what it missed by its `last_fetch`, as after any
  gap. During a refresh: a source turned off gets no further request from it (every
  request checks, `Refresh.WhileOn`; with `hf_papers` the arXiv lookup too), its
  answer is not stored and it has no entry; a source turned on is fetched by a
  follow-up pass before `Refresh.run` returns, its entry after the others.
- `shown_topics(topic)`: the topic labels the user ticked for Papers, one row each
  (`Store.shownTopics`; `Store.setTopic` ticks or unticks one label, so two toggles
  never overwrite each other; `Store.setShownTopics` replaces the whole set). Empty
  means every paper. Stored like `disabled_sources` so the CLI can honour it too; today
  the app passes it to `Store.papers(period:topics:)` and the CLI does not read it.
- `hidden_items(id, hidden_with)`: what the user hid ("not interesting"), one row per item;
  `hidden_with` is the id that was hidden, so a story's rows go and come back together
  (`Store.hide`, `unhide`, `unhideAll`) and count once (`hiddenCount`). Papers, News and Repos
  leave hidden items out in SQL before their limits (`Store.visible`), so the lists refill;
  Saved, `item(id:)` and the export do not. Nothing is deleted and cleanup, dedupe and the
  snapshot rule know nothing of it; ids stay when the items go, so a repository that trends
  again is still hidden. A story is hidden as a whole: hiding marks every unsaved row of its
  cluster, and a story with any marked row is left out, whatever its `cluster_id` or lead is by
  now. After clustering the refresh marks the rows that joined a hidden story
  (`Store.hideJoined`), so it stays hidden when the rows it was hidden with leave it or the
  window. A saved item is never marked: `hide` returns false for it. `unhide` also brings back
  whatever else was hidden of the same story by now, because one marked row keeps a story out.
  Added after the first version of the schema as a new table, so opening an older database touches no row.
- `hidden_times(hidden_with, hidden_at)`: when each thing was hidden, for the order of
  `Store.hidden()`: the hidden things that are still stored as `Hidden` (id, source, title),
  newest first, a story once, titled by the row it was hidden with, else by another stored row.
  `hiddenCount` minus those is what is no longer stored. Hidden before this table existed is no
  row, reads as time 0 and goes last. A table and not a column of `hidden_items`: the version
  before it inserts into `hidden_items` without naming columns (in every refresh), so one more
  column would break that version when a failed update puts it back.
- `settings(key, value)`: the app's refresh settings (`Store.refreshSettings`,
  `Store.setRefreshSettings`, which given the settings it started from writes only the keys
  that changed, so two quick changes never undo each other; `RefreshSettings` in
  `Constants.swift`), one integer row per
  key: `background_refresh` (seconds, 0 is off), `open_refresh` (0 or 1),
  `open_refresh_age` (seconds), `manual_refresh` (0 or 1: only when the user clicks
  Refresh; `RefreshSettings.manual`, read through `backgroundInterval` and `openRefreshAge`,
  which are 0 and nil while it is on, so the two stored automatic values are kept for
  switching back). A missing key, or a value that is not one of the choices
  (`RefreshSettings.backgroundChoices`, `openAgeChoices`) or not a whole number, reads as
  its default, which is the constant in `Constants`. It was added after the first version of the
  schema as a new table (`CREATE TABLE IF NOT EXISTS`), so opening an older database touches no row.
  The CLI does not read it: `ainews refresh` always refreshes.
  The same table holds the appearance (`Store.appearance`, `Store.setAppearance`,
  `Appearance` in `Constants.swift`), each the raw value of its enum: `theme` (0 system,
  1 light, 2 dark), `glass` (0 regular, 1 solid), `accent` (0 system, then blue, purple,
  pink, orange, green, graphite). Missing, unknown or not a whole number reads as the
  default (system, regular, system), which is the look from before the setting existed.
  And the repository ranking (`Store.repoRanking`, `Store.setRepoRanking`, `RepoRanking`
  in `Constants.swift`): `repo_ranking` (0 GitHub trending, 1 Trendshift), missing or
  unknown reads as GitHub trending. Unlike the refresh settings, the CLI follows it:
  `ainews refresh` requests only the chosen source and `ainews list repos` lists its
  snapshot. The source that is not chosen is in `Store.inactiveSources()` (one read
  transaction, so never half of a switch) with the ones
  that are off, so the refresh never requests it (every check that `Refresh.run` makes
  for a source that is off reads this set, a switch during a refresh included). Choosing
  one hands it the other's on or off (`setRepoRanking`), so the GitHub category keeps its
  state and its switch only ever writes the chosen source.

Rules, all three are required. Rules 1 and 3 read differently for
repositories, see "Trending is a snapshot" below.

1. **Window in the adapter.** Adapters drop items older than the 30 day window
   before anything is stored. Cleanup only removes what fell out of the
   window, so a removed item can never be fetched again. The window is the
   same for papers and news and starts at midnight UTC, 30 days back
   (`Constants.windowStart`): the refresh passes that as `since` and cleanup
   uses it as the cutoff. Rounding to the day matters because several sources
   stamp items at midnight UTC.
2. **Upsert.** `ON CONFLICT(url) DO UPDATE` refreshes `score`, `fetched_at`
   and `extra` only. It never touches `saved` or `cluster_id`. For news the
   refresh merges instead of replacing, because a publisher and a community can
   store the same url (Dedupe rule 1): `extra` is merged key by key
   (`json_patch`), a missing score does not erase a stored one, and the
   publisher's source, title, summary and date replace a community post's.
   Which side is the community goes by source (`Item.communities`), not by
   score, because Lobsters has none; only a news item takes a row over.
   Papers and repositories keep the plain replace, except that a paper keeps
   `arxiv_categories` and `topics`, which the refresh owns and the adapter
   does not return; the label pass writes only those two keys, in SQLite
   (`Store.setLabels`, `json_set`). Kinds never mix on one row: a paper or a
   repository owns its url. A story that links to one (a Hacker News post of a
   trending repository or an arXiv abstract) changes nothing and is not in
   News; a paper or repository arriving where such a story is takes the row
   over whole, id and kind included, keeping `saved` and `cluster_id`. This is
   a rule in the upsert (`DO UPDATE ... WHERE`) rather than identity by
   (kind, url): that would need a table rebuild and new repository ids, for a
   story the paper or repository tab already shows.
3. **Cleanup spares saved items.**
   `DELETE FROM items WHERE MAX(published_at, <post dates>) < :cutoff AND saved = 0`.
   Saved items stay forever with their full content, so they work offline.
   A merged news row (a publisher's row a community links to) is kept while any
   of its parts is in the window: the upsert stores each community post's own
   date in `extra` (`Item.postedKeys`: `hn_posted_at`, `lobsters_posted_at`;
   the store strips them when it reads a row). So a community that fetches the
   post again merges into the publisher's row instead of storing a row of its
   own, and once every part is out of the window no source returns it again.
   The row is listed in News by the publisher's date.

Trending is a snapshot, not an archive, so for `kind = 'repo'` the window is
the current snapshot instead of 30 days:

- A fetch returns the whole snapshot (all three pages) or, when all three
  answer `304`, nothing. Every item of one fetch has the same `fetched_at`,
  so the repositories with the newest `fetched_at` are exactly what the
  pages showed when they last changed. A `304` writes no rows and the newest
  ones stay current; the snapshot's age is the last fetch that answered
  (`source_state.last_fetch`, a `304` included), not when it last changed.
- The upsert (rule 2, unchanged) replaces `extra`, which drops the
  `stars_<period>` key of a period whose page the repository left.
- Cleanup deletes an unsaved repository as soon as a newer snapshot does not
  contain it (`fetched_at < MAX(fetched_at)` over repositories), and never by
  `published_at`: a repository can trend for longer than 30 days. It comes
  back if it trends again, which is correct for a snapshot.
- A saved repository that left trending keeps its row and its last numbers,
  shows in Saved only, and is listed again if it returns.
- Two rankings feed it, GitHub trending and Trendshift, one at a time (the
  `repo_ranking` setting). A snapshot is one source's: the upsert gives a repository
  row the `source` of the fetch that stores it (a repository both list moves to the new
  one), and `Store.repos` reads the rows with the newest `fetched_at` of any repository
  (the only complete snapshot: cleanup removed the unsaved rows of every older one),
  only when the chosen source stored them, confirmed by that source's `source_state`. So
  a saved row of the chosen source left over from a snapshot the other ranking replaced
  is never listed as trending. Cleanup is unchanged: after a
  switch, the first refresh stores the new source's snapshot with the newest
  `fetched_at`, so every unsaved row of the old one goes and saved ones stay. Until that
  refresh succeeds the tab is empty rather than showing the other ranking's list under
  this one's name; a later failure of the chosen source leaves its last snapshot listed.
  A response of the ranking no longer chosen is not stored (`Store.commit`), so it
  cannot displace the chosen one's snapshot.

Views. Papers, News and Repos are each split by `Period` (daily, weekly,
monthly); an item can be in more than one period. Papers and News go by
`published_at`, where weekly is the last 7 days and monthly the last 30, both
starting at midnight UTC; Repos go by the chosen ranking's own three pages.

- Papers: `Store.papers(period:topics:)`, the 30 most upvoted papers of the
  period, by score. There is no upvote threshold. `published_at` is the day the
  paper was featured. Daily is the most recent featured day that has any papers,
  not the last 24 hours (a weekend or an early morning UTC has none). With
  `topics`, the same list among the papers that carry at least one of those
  labels; an empty set is every paper, unlabelled ones included.
- News: `Store.news(period:)`, the top 20 stories of the period as `Story`
  values (a lead item and its other sources). A story is a cluster, or an item
  in none. Ranked by the number of distinct sources carrying it among the
  period's rows (a community that links to a publisher's row counts, by its
  `Item.discussionKeys` key), then by community points (the highest `score`;
  company posts have none), then by its newest row. The ranking and the limit
  run in SQLite, so only the shown stories' rows are read; their other
  sources come from the whole window (`Store.stories`, also what the app reads
  for a saved story's sources). The lead is a row of the period: the
  cluster's lead (Dedupe rule 2, the original) when it is in the period, else
  the row of a source that is not a community, else the earliest. Daily starts at midnight
  UTC of the day that 24 hours ago falls in, because some sources give dates
  at day precision. Old saved news is in Saved only.
- Repos: `Store.repos(period:)`, the repositories of the chosen ranking's current
  snapshot: 10 daily, 20 weekly, 30 monthly (`Constants.repoListLimit(_:)`). GitHub
  trending is re-ranked by the stars gained in the period (`stars_<period>`), not the
  most stars in total; Trendshift keeps its own order (`rank_<period>`; its score is in
  the payload but is its own formula and is not shown). Each source decides what is on
  a page: GitHub 15 to 25 repositories (16 daily, 15 weekly, 19 monthly on
  2026-12-01), Trendshift 25, so monthly shows at most 25 with Trendshift and the
  lists are shorter than their limit when the page is. No other source pads them. A
  snapshot the pages last confirmed before the 30 day window is not shown.
  A trending source's `windowCount` is the current snapshot (`Store.trending`).
- Saved: `Store.saved()`, `saved = 1` in the tabs' order (news, papers,
  repositories), each kind most recently saved first (`saved_at`).

Papers, News and Repos leave out the items of a source that is off (`disabled_sources`)
and what the user hid (`hidden_items`), for the CLI too.

The 30 day window, the list sizes (`paperListLimit` 30, `newsListLimit` 20,
`repoListLimit(period)` 10 daily, 20 weekly, 30 monthly) and the period lengths are named constants in one place
(`Constants`).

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
| Google Research | RSS `research.google/blog/rss/` | Labs; about 100 items, a year deep; `Last-Modified` only; the description is the post's first category ("Generative AI"), not a summary |
| Microsoft Research | RSS `microsoft.com/en-us/research/feed/` | Labs; WordPress; 10 items, blog posts and podcasts |
| Apple ML Research | RSS `machinelearning.apple.com/rss.xml` | Labs; 10 items, dates at midnight UTC; served as `text/xml` |
| The Verge AI | Atom `theverge.com/rss/ai-artificial-intelligence/index.xml` | Media; 10 entries, about 5 days; dates with a UTC offset; `ETag` only |
| TechCrunch AI | RSS `techcrunch.com/category/artificial-intelligence/feed/` | Media; WordPress; 20 items, about 6 days |
| Ars Technica AI | RSS `arstechnica.com/ai/feed/` | Media; WordPress; 20 items, about 2 weeks |
| MIT Technology Review AI | RSS `technologyreview.com/topic/artificial-intelligence/feed` | Media; WordPress; 10 items, about 2 weeks |
| The Decoder | RSS `the-decoder.com/feed/` | Media; WordPress; 10 items, about 2 days |
| Simon Willison | Atom `simonwillison.net/atom/everything/` | Analysis; 30 entries, about 11 days, including link posts, quotes and release notes; `Last-Modified` only |
| Latent Space | RSS `www.latent.space/feed` | Analysis; Substack; 20 items, includes the daily "[AINews]" digest; no `ETag` |
| Import AI | RSS `importai.substack.com/feed` | Analysis; Substack; weekly; `ETag` only |
| Lobsters | RSS `lobste.rs/t/ai.rss` | Community; the `ai` tag, 25 stories, about 5 weeks; `<link>` is the article and `<comments>` the discussion; no score, so no threshold |
| Anthropic | `anthropic.com/sitemap.xml`, `/news/` URLs with `lastmod` | no RSS, no `ETag` or `Last-Modified`; title and date from the article meta tags (`og:title`, `article:published_time`), date at day precision; `last_fetch` decides which articles are reopened |
| GitHub trending | HTML `github.com/trending?since=daily`, `weekly`, `monthly` | no API; each repository is an `<article class="Box-row">`; description and language can be missing; sends a weak `ETag` per page and answers `304`; zero repositories on a page is an error, and so is a page with a row that cannot be read, a repository twice or a name with a dot segment (`isRepoName`), so a partial page never replaces a snapshot |
| Trendshift | HTML `trendshift.io/`, `/weekly`, `/monthly` | the other repository ranking, requested only when chosen; Next.js: the list is JSON in the RSC payload (`self.__next_f.push` strings, `"initialData":[...]`), read instead of the markup; 25 rows a page, no paging (`?page=2` is the same list); weekly is the calendar week so far (from Monday), monthly the calendar month so far (`/weekly/2026/48`, `/monthly/2026/11` are past ones), so early in a month monthly is a day or two deep; a row has rank, `full_name`, language (can be null), description (can be empty), total stars, forks and stars gained in the period (and a score, likes, bookmarks, mentions, not used); the markup shows only stars gained and, unlabelled, likes and bookmarks; no `ETag` or `Last-Modified`; robots.txt allows the pages and disallows `/api/` (checked 2026-12-01), the terms forbid no reading but call the rankings Trendshift's; zero repositories on a page is an error, and so is a page with a repository or a rank twice, a rank under 1 or a name that is not `owner/name` without dot segments |
| Hacker News | JSON `hn.algolia.com/api/v1/search_by_date` | official Algolia API; stories of all of tech, so the search is the AI filter: one OR query (`optionalWords`) over the terms in `HackerNewsAdapter.terms`, title only, whole words (`queryType=prefixNone`), no typo tolerance, `points>=200`; the adapter repeats the title check; about 160 stories per 30 days, roughly 40% of them opinion and Show HN rather than news; no validators |
| Meta AI | HTML `ai.meta.com/blog/`, links `ai.meta.com/blog/<slug>/` | no RSS, no sitemap, no `ETag` or `Last-Modified`; most fragile source; the listing shows only 10 posts, dates at day precision, newest dated 2026-07-27 when checked on 2026-11-27 |
| arXiv categories | Atom `export.arxiv.org/api/query?id_list=...&max_results=N` | not a source of items: categories for stored papers, once per paper (`ArxivCategories`); 200 ids per request, 3 s between requests and one at a time (arXiv's API terms: one request every three seconds, a single connection); 5 requests on the first run, afterwards 1 on a refresh that brought new papers and 0 otherwise; an id arXiv has no entry for is stored as empty and not asked again; a failure is reported in `RefreshSummary.categoriesError`, never fails the refresh, and is retried on the next one |

Prefer the most stable method available: JSON API, then RSS, then sitemap,
then HTML. No headless browser.

Not sources: X and Instagram cannot be read without a paid API or breaking
their terms. Reddit refuses unauthenticated clients (checked 2026-11-27:
`top.json` answers `403`, old.reddit.com redirects to the login page, `.rss`
answers `404`); it would need an OAuth app on the user's own account. Hacker
News and Lobsters stand in for all three as the community sources.

## Being a polite, cheap client

- Conditional GET on every feed: send `If-None-Match` / `If-Modified-Since`
  from `source_state`; on `304` do nothing, no parsing. Sources that send no
  validators (see the table) are fetched in full every time.
- HF Papers is fetched per day: the whole window on the first run (31
  requests), afterwards only the last 3 days (upvotes still move there) plus
  any days missed since the last fetch. Older days are fetched once; a day that
  failed (no answer, any status but 200, unreadable) is owed and asked again on
  every refresh until it answers or leaves the window.
- Hacker News is 1 request per refresh: the whole window on the first run,
  afterwards only stories created in the last 3 days (points still move
  there) plus any days missed since the last fetch.
- Anthropic opens only articles whose sitemap `lastmod` is newer than the
  last successful fetch, plus the ones owed, at most 60 per refresh. An
  article that answered 404 or 410 is gone; one that failed otherwise is owed
  and opened again, also after a sitemap `304`, while the sitemap lists it in
  the window.
- GitHub trending is 3 conditional requests per refresh. When some pages
  answer `304` and others do not, the unchanged ones are requested again in
  full (5 requests at most), because the snapshot is only stored whole.
- Trendshift is 3 full requests per refresh while it is the chosen ranking, none
  otherwise; it sends no validators.
- A source the user turned off is not requested at all (`disabled_sources`), and
  neither is the repository ranking that is not chosen.
- One refresh of a database at a time, across processes: `Refresh.run` takes an
  advisory lock (`flock`) on `<database>.refresh` and throws `RefreshBusy` when
  another refresh holds it. The kernel releases it when the process ends, so a
  crash cannot leave it held. Busy is not an error: `ainews refresh` says a refresh
  is already running and exits 75 (`EX_TEMPFAIL`); the app stays in its running
  state until `Refresh.isRunning` is false, then reloads, and asks nothing itself.
  A source turned on during a refresh is fetched by that refresh's follow-up pass,
  not by a second refresh. In the app, one turned on (or a ranking chosen) after that
  pass, while the turning symbol stays up, or a ranking chosen again after its fetch, is
  fetched before the refresh ends, alone (`AppModel.pending`).
- Refresh at most hourly in the background, and on open if the last fetch is
  older than 15 minutes. These are the defaults (`Constants.backgroundRefreshInterval`,
  `Constants.openRefreshMinimumAge`); Settings offers every 30 minutes, 1, 3 or 6 hours,
  once a day, once a week or off, and on open after 5, 15 or 30 minutes, 1, 3, 6 or 12 hours,
  1 day or never. "Only when I click Refresh" (`RefreshSettings.manual`, default off) turns
  both off in one choice and keeps their values; Refresh (popover, right-click menu, R) and
  turning a source on still fetch, and the menu's "Updated Xm ago" stays. 30 minutes is the shortest
  on purpose: more often would only repeat requests that return nothing new. A change
  reschedules the background loop at once (`AppModel.scheduleBackground`); the new loop
  refreshes only when the data is older than its interval and a refresh attempted within
  it counts, so a shorter interval brings at most one refresh, never a burst. It then
  waits until the next refresh is due by the stored `last_fetch` (and the last attempt),
  rounded up to a minute (`AppModel.secondsUntilDue`), never a whole interval from launch,
  so a restart does not push a daily refresh back; the wait is `Task.sleep` on the
  continuous clock, which runs through sleep, so a refresh due while the Mac slept comes on
  waking. Refresh on open is independent of it. A day or a week is safe for papers and
  Hacker News (both fetch the days missed since `last_fetch`) and Anthropic (the sitemap
  lists every article); feeds and Meta give only what they still list, so a busy feed can
  lose entries over a week, and the trending snapshot is as old as the last refresh. Settings says so.
- One failing source must not fail the refresh: log it and continue. Every source
  error, and the arXiv lookup's, passes through `Refresh.reason`: one plain line, no
  NSError dump or URL; the summary adds "; the next refresh retries". A source that answered but
  has nothing in the window has `windowCount` 0 in its `RefreshSummary` entry, and its
  `outcome` reads "no posts in the last 30 days" instead of looking healthy.
- Send a plain browser-like `User-Agent`. Never put the user's name, email or
  any personal detail into a request.

## Dedupe

Duplicates are grouped, never deleted.

1. **Canonical key (exact).** Papers: `arxiv_id`. News: normalised URL (lower
   case host, no `utm_*` or other tracking params, no fragment, no trailing
   slash). A Hacker News or Lobsters story that links to an article another
   source stores has the same key, so both are one row: the publisher's (its
   source, title, summary, date) with the community's `score` and `hn_*` or
   `lobsters_*` keys attached. The upsert does this (Storage rule 2), in either
   arrival order, and a later fetch of one side never wipes the other's
   fields. A story whose link no other source stores stays a `hackernews` or
   `lobsters` row; when both communities link it, the first one keeps the row
   and the other's keys are added.
2. **Same story (`Dedupe.cluster`).** Only news is compared: papers are keyed by
   their arXiv id already and `owner/name` titles say nothing about two
   repositories being the same thing. Two news items published within 2 days
   of each other (`Constants.clusterMaxDaySpan`) are one story when
   - one cites the other: its `extra["cites"]` is the other's url (a Simon
     Willison link post about a Hacker News story), or
   - their titles are alike and they come from different sources. Titles are
     normalised (lower case, punctuation and filler such as "introducing",
     "announcing" dropped) and compared by weighted token Jaccard, each token
     weighing its inverse document frequency over the titles of the news being
     clustered: a model name or a version weighs a lot, "ai" or "openai"
     little. A pair matches at 0.25 (`Constants.clusterSimilarityThreshold`).
     Two similar titles of one publisher are two releases (datasette-charts
     0.2a0 and 0.3a0), so they never match; two posts of one community can.
   Matches are transitive and share a `clusterID`, the id of the cluster's
   lead: the earliest item of a company or lab (`Item.publishers`, the gear
   menu's Companies and Labs), else the earliest item another member cites,
   else the earliest. So the story's row opens the original and the others sit
   under it. This is also what groups a Hacker News story with a company post
   about the same thing under a different URL.

The thresholds are measured, not tuned by eye: `Fixtures/dedupe_news.json`
holds every news item of one full refresh (2026-11-30, 483 items) and 223
candidate pairs labelled by hand (42 the same story), and
`labelledRealPairsMeetThePrecisionTarget` keeps checking them. A wrong merge is
worse than a miss, so the target is precision 0.95 or better. Measured on that
set: the old token Jaccard (0.6, 3 days, any source, pairwise) had precision
0.52 and recall 0.26; links alone 1.0 and 0.05 (the link fires rarely: 78 of 483 items
cite something, 2 of those cite another stored item); titles weighted by rarity,
with links, 0.96 and 0.62. Clustering 483 items takes 50 to 100 ms in a debug
build. Media pairs that say the same thing in other words (0.07 to 0.2) stay
missed: raising recall past this needs more than titles.

Embeddings are deliberately not built. The misses above are where they would
help; build them only if those misses matter, and measure them on the same
labelled set.

## Conventions

- Every URL from a source is remote text. `Canonical.items`, which every fetch
  passes through in the refresh, drops an item whose url is not http or https
  with a host, and drops `hn_url`, `lobsters_url`, `hf_url` or `github_url` when it is not one.
  The app opens links only through `AppModel.openWeb`, which checks the same
  rule (`Canonical.isWebURL`) again. Remote text is never parsed as markdown, and the CLI
  prints it through `printable`, which drops control characters and bidi overrides.
  Counts are remote numbers: `Canonical.items` drops a `score` or a count in `extra`
  (`Canonical.countKeys`: stars, forks, ranks, points, comments) that is negative, over
  `Constants.maxCount` or not a whole number, and `Fmt.compact` rounds by quotient and
  remainder, so no stored count can trap.
- Keep it small: no abstraction with one implementation beyond the two
  protocols above, no config for values that never change.
- Parsers get a test with a real captured fixture under
  `Tests/AiNewsCoreTests/Fixtures/`. Tests never hit the network.
- Commit only when the user asks.

## Release and install

There is no Developer ID: the bundle is signed ad hoc (`codesign -s -`) and
never notarised. That works because the installer downloads with `curl`,
which sets no quarantine attribute. Nothing removes a quarantine attribute.

- Layout. `AiNews.app/Contents/MacOS/` holds `AiNewsBar` (the bundle's
  executable) and `ainews`; `Contents/Resources/install.sh` is a copy of
  `scripts/install.sh` and `Contents/Resources/LICENSE` of `LICENSE` (the MIT notice
  travels with every copy; `scripts/release.sh` checks it is in the zip). `Info.plist` (written by `scripts/release.sh`):
  `io.github.fidok15.AiNews`, `LSUIElement`, `LSMinimumSystemVersion` 27.0,
  `CFBundleIconFile` `AppIcon`. `Contents/Resources/AppIcon.icns` is drawn at build
  time by `scripts/icon.swift` (the `brain` symbol, white, on a blue rounded square)
  and packed with `iconutil`; nothing is downloaded.
  The same script with a `.png` path (`swift scripts/icon.swift docs/icon.png`) writes
  the 256 pixel logo beside the title in README.md; run it again after the icon changes.
  `~/.local/bin/ainews` is a symlink to the `ainews` in the bundle; `ainews`
  resolves its own path and is "bundled" when it sits in
  `<x>.app/Contents/MacOS`. arm64 only: macOS 27 does not run on Intel.
- Start and quit (`AppControl` in `Sources/ainews/AppControl.swift`). Bundled,
  `ainews` opens the bundle through Launch Services; after `swift build` it
  spawns the `AiNewsBar` next to it in a new session (`POSIX_SPAWN_SETSID`),
  so closing the terminal does not end it. Running copies are matched by
  path, never by name: the bundle's path when bundled, the exact executable
  otherwise, so another checkout's or another install's app is left alone.
- `scripts/install.sh` (also `curl ... | sh`): refuses before macOS 27,
  downloads `AiNews.zip` and `AiNews.zip.sha256` from
  `github.com/fidok15/AiNews/releases/latest/download/` (HTTPS only, also
  after redirects; every `curl` starts with `-q`, so `~/.curlrc` cannot turn off
  certificate checks), checks the SHA-256, unpacks with `ditto`, and only then
  runs the downloaded `ainews install`. `AINEWS_RELEASES` may replace the
  base with a `file://` URL, for tests; any other value is refused. A failed
  download says which case it is: a `404` (no release published yet, or one
  without the file; a missing `file://` file is the same) says there is
  nothing to install and exits 3, which is not an error; no answer at all
  says to check the connection; any other status names it.
- `ainews install` (`AppControl.place`) copies its bundle to `~/Applications` (or
  `AINEWS_APPS`), staged in the same folder and swapped in with
  `renamex_np(RENAME_SWAP)`, so the app is never half-replaced. Whatever sits at
  `AiNews.app` must have this bundle's `CFBundleIdentifier`, else nothing is copied
  and the error names what is there. The same version is left as it is, and an
  installed version newer than this one is never downgraded (versions compare
  numerically). A copy of the replaced app that was running is quit before the
  swap; one that does not quit leaves everything as it was, and a failed swap
  starts it again. After the swap the staging folder holds the old app, which is
  removed only once the new one has run for 3 seconds from the destination path
  (or when none was running). When the new app does not start, quits within 3
  seconds or another copy answers, the old app is swapped back and started with
  `--update-failed <reason>`, which it shows in an alert; when that swap fails
  too, the old app stays in the staging folder and the error gives its path and
  the commands to put it back. It links
  `~/.local/bin/ainews` and says what to add to PATH when that is missing. A
  file at the link's place that is not an AiNews link stops the install
  before anything is copied.
- `ainews update` refuses when a Homebrew `Caskroom/ainews` exists (it says
  `brew upgrade --cask ainews`) and when the bundle is not named `AiNews.app`
  (the installer would replace another path), else runs the bundle's own
  `install.sh` with `AINEWS_APPS` set to the folder the bundle is in.
- Check for app updates, in the menu bar icon's right-click menu and in Settings (bundle
  only; `model.checkingForUpdates` while it runs), runs the
  bundle's `ainews update` off the main thread, its output in a temporary file (not a pipe:
  the updater outlives the app it restarts). The result is an alert: already the newest
  version, "No update available" (exit 3, no release published), or the last line of the
  output (the installer's error, the Homebrew advice). On
  success the updater quits the app and starts the new one, which says "Updated to X" from
  the old version it finds in `UserDefaults` (`updateFrom`).
- Launch at login: `SMAppService.mainApp`, one toggle in the gear menu and in Settings, shown
  only when the app runs from a bundle.
- Homebrew: `homebrew/Casks/ainews.rb` is a template; `scripts/release.sh`
  writes the filled-in `dist/ainews.rb`, which goes into a release and then
  into a tap.
- Releases: `.github/workflows/release.yml` runs on a `v*` tag on the
  `xcode-27` runner (macOS 27): checks the tag against `Constants.version`,
  tests, runs `scripts/release.sh`, attaches the zip, checksum and cask.
  `scripts/release.sh --publish` does the same from this machine with `gh`.
- Test install and update only against a `file://` fixture with `HOME`
  pointed into a `mktemp -d` directory, never the real `~/Applications`,
  `PATH` or login items. While the installed AiNews runs, Launch Services hands
  back that app for a test bundle with the same identifier, so test bundles that
  must run get another `CFBundleIdentifier` (re-sign after the change).

## UI design

The menu bar app is the `AiNewsBar` target (`Sources/AiNewsBar/`), tested by
`AiNewsBarTests`. It needs macOS 27: the package minimum is 27.0 and the code
has no availability checks or fallbacks.

```
swift run AiNewsBar                    # the real database
swift run AiNewsBar --demo             # a temporary database seeded with invented items
swift run AiNewsBar --demo --inspect   # open the popover, list its system glass views, exit (1 when no popover is on screen)
swift run AiNewsBar --snapshot <dir>   # render the main states to PNG, dark and light
swift run AiNewsBar --stage [<dir>]    # the real popover over a painted backdrop on a fresh refresh; with <dir>, photograph it (docs/screenshots)
  [--theme light|dark] [--glass regular|solid|all] [--accent blue|...]   # the look to stage; --glass all: News in each glass
AINEWS_DB=/some/file.sqlite swift run AiNewsBar   # another database, as for the CLI
```

How it runs without Xcode: a SwiftPM executable (wrapped in `AiNews.app` for
a release, see "Release and install") whose app delegate owns an
`NSStatusItem` and an `NSPopover` that hosts `RootView`. The delegate sets the
`.accessory` activation policy, which stands in for `LSUIElement` (no bundle,
no Info.plist, no Dock icon; the bundle's Info.plist says `LSUIElement` too). A left click
opens the popover. A right click (or control-click) on the menu bar icon opens a menu
(`AppDelegate.menu`, built from the model's state on each click): the version as a disabled
line; "Refresh news, papers and repositories", the popover's refresh (`AppModel.refresh`)
without opening the popover, disabled and "Refreshing …" while one runs, its subtitle
"Updated 12m ago" (`AppModel.updatedText`, the footer's text) or "Waiting for another refresh
to finish" while another process holds the refresh lock (`waitingForOtherRefresh`, which the
status also says); a failure the popover would show at its top (`errorText`) comes as an alert
when the popover is closed; "Check for app updates" (bundle only); "Settings…" (Command-comma);
a separator; Quit AiNews. Refresh, Settings and Quit are also in the gear's menu.

Settings (`Settings.swift`) is one standard window (a grouped `Form` of system controls in an
`NSWindow`, made on first use and brought forward after, activated because the app is an
accessory; closing it only hides it). It holds the settings the popover has, through the
same bindings (`AppModel.enabled(_:name:)` for any set of sources, `AppModel.shown(_:)` for a
topic label), so a change in one shows in the other at once, plus the refresh settings
that live only here (`AppModel.refreshSetting`): General (Launch at login and
Check for app updates, bundle only; the version; the database path with Show in Finder),
Hidden (one row per hidden thing, `AppModel.hiddenItems`: title, source name, Show again; the
newest 5, the rest in a `DisclosureGroup` "Show N more"; one line for what is no longer stored;
"Hidden items: N" with Show all again, disabled at 0),
Appearance (`AppModel.appearanceSetting`: Theme, Popover background, Accent colour, see
"Appearance" below), Refresh (Refresh, a radio group: Automatically or Only when I click Refresh, which disables
the three below and keeps their values; Background refresh, a `Picker`, with why 30 minutes
is the shortest under it and, for a day or a week only, that busy feeds can miss news
(`SettingsView.backgroundHelp`); Refresh when the popover opens, a toggle, and while on,
When older than, a `Picker`),
Sources (Papers, GitHub, Repository ranking, News, then each News section with its switch and its sources, each
with its last outcome) and Paper topics (Show all and the 19 labels). It is `NSPopover`
and not `MenuBarExtra` because the popover is the system component that
brings its own Liquid Glass, and because it can be opened from code
(`--inspect`).

`@State` is a macro in this SDK and its compiler plugin ships with Xcode only.
Use `@Stored` (a typealias of the `State` property wrapper, in `Theme.swift`)
instead. `@StateObject`, `@Environment`, `@FocusState` and `@Namespace` are
fine.

The direction is Apple's Liquid Glass, taken from Apple's own guidance and
built from system components: the popover's glass, system pickers, system
glass buttons, system text styles and colours. Nothing imitates glass.

### Liquid Glass rules

Each rule is followed in the code. HIG is the Human Interface Guidelines at
developer.apple.com/design/human-interface-guidelines; the sessions are
WWDC25 "Meet Liquid Glass" (219), "Get to know the new design system" (356),
"Build a SwiftUI app with the new design" (323) and "Build an AppKit app with
the new design" (310); "Adopting" is the article "Adopting Liquid Glass".

1. A popover is regular Liquid Glass, the variant for components with a lot of text; clear glass is only for media backgrounds and needs a dimming layer. (HIG Materials)
2. Do not put a visual effect view or any background of your own behind a popover's content; the system provides it. (Adopting, "Windows and modals")
3. Never glass on glass: what lies on glass uses fills, transparency and vibrancy, not a second glass effect. (Session 219)
4. No Liquid Glass in the content layer: rows, chips and the buttons inside rows are content. (HIG Materials)
5. Text and symbols on glass use the system's vibrant label colours, which adapt with the glass. (HIG Materials; session 219)
6. Use standard components and the `glass` button style instead of custom glass effects; a custom effect is the last resort. (Adopting, "Controls"; HIG Materials)
7. Glass that sits together shares one `GlassEffectContainer`, because glass cannot sample other glass. (Session 323; "Applying Liquid Glass to custom views")
8. Titles and status indicators are not interactive and carry no glass. (Session 310)
9. Separate bars from scrolling content with the scroll edge effect, not dividers or fills; a custom bar registers with `safeAreaBar`; one effect per edge; the hard style is for bars with plain text. (HIG Layout; Adopting; session 356)
10. Colour goes in the content layer. Controls stay monochrome over a colourful background, and tint is kept for status and for what a tint means. (HIG Color, "Liquid Glass color"; session 219)
11. Prefer system colours: they carry their own Increase Contrast and dark variants. (HIG Accessibility; Adopting)
12. Do not hard-code control heights; a dense layout such as a popover uses the smaller control sizes. Small and medium controls are rounded rectangles on macOS, large ones capsules. (Sessions 323, 310, 356)
13. A segmented control holds text or images, not both, with segments of equal weight. (HIG Segmented controls)
14. Corners are concentric with the container, with a minimum radius as the fallback. (Adopting; session 356; `ConcentricRectangle`)
15. Use the macOS text styles (Title 2 17, Title 3 15, Body 13, Callout 12, Subheadline 11, Footnote 10) and symbols that take the weight of the text beside them. (HIG Typography; HIG SF Symbols)
16. Do not add an animation where the system has one, and keep feedback brief. Reduce Motion, Reduce Transparency and Increase Contrast are honoured by the system parts on their own; custom motion must check Reduce Motion itself. (HIG Motion; Adopting; session 219)
17. Text keeps 4.5:1 where the app chooses the colours. (HIG Accessibility)

### What is on screen

The popover is 420 by 640. Its ground is the system popover's Liquid Glass
(rules 1, 2); the app paints nothing behind its content. Reduce Transparency
and Increase Contrast change that glass in the system, not in this code.

1. Header: the app mark (SF Symbol `brain`, also the menu bar icon, so a
   template image) and "AiNews" as one label, a status dot (green when every
   source answered the last refresh, orange when some failed, also when the
   first refresh failed everywhere, grey before the first refresh, pulsing
   while one runs), the Daily / Weekly / Monthly switch
   (a segmented `Picker`, default Weekly; it and Saved's switch share one slot as
   wide as the wider, so the title does not move with the tab), then the gear and
   Refresh as `glass` buttons in one `GlassEffectContainer`. The gear's menu
   reads in three levels, category, section, source. First the categories,
   the tabs that sources feed (`AppModel.sources(feeding:)`): News, a submenu
   whose title says its state ("News: all on", "3 of 21 off", "all off"),
   then Papers (`hf_papers`) and GitHub (the chosen ranking's source,
   `github_trending` or `trendshift`; the item reads "GitHub: Trendshift: …" when
   Trendshift is chosen), each a checkmark item, because each has one source, then
   Repository ranking, a `Picker` with GitHub Trending and Trendshift
   (`AppModel.rankingSetting`, the same binding as in Settings, so a change in one shows
   in the other at once; a change refreshes once, like turning a source on, and the
   source that is not chosen has no line in the status anywhere). The News submenu starts with one item
   that turns all news off, or on when all of it is off, then the sections
   Companies, Labs, Media, Analysis, Community (Hacker News, Lobsters), each
   with its state in its header, one item that turns the section off or on,
   and every source as a checkmark item (a `Toggle`) with the outcome of the
   last refresh, or "off". Then Launch at login (bundle only), Refresh,
   Settings… and Quit AiNews. A source's display name and its section sit together in
   `Sources.all` (`Kinds.swift`). Every switch only writes `disabled_sources`
   (`AppModel.setEnabled(_:sources:name:)`), so a category or section that is
   off gets no requests. A source that answered the last refresh with nothing in the
   window (`windowCount == 0`, `AppModel.empty`) reads "no posts in the last 30 days",
   neither fetched nor failed. Turning sources on refreshes once, however many;
   turned on while a refresh runs, that refresh fetches them before it ends (its
   follow-up pass, or `AppModel.pending` once that has passed). A ranking change reloads
   the lists and the source lines at once, so the GitHub tab is empty, not the old
   ranking's list, until the new one is stored. Turning them off only reloads the lists. A source that is off does not
   count as failed in the dot, the footer or the refresh-due check; with
   every source off the status says "All sources off". A tab whose sources
   are all off stays, says so in its empty state and offers a button that
   turns them back on.
   There are no other settings: add one only when it does something.
2. Tabs: News, Papers, GitHub, Saved as a `Picker` with the `tabs` style
   (macOS 27). Text only (rule 13). Selection, tint and movement are the
   system's.
3. One list for all four tabs (`ItemList`, rows from `AppModel.entries`), so a
   row that is in both the old and the new selection moves instead of being
   replaced. It is a `LazyVStack`: only the rows on screen are built. An eager
   stack built, laid out and animated every row on each change; with 470 News
   rows that froze the app (160 to 410 ms per tab or period switch, 114 ms per
   arrow key, release build), and `theListBuildsOnlyTheRowsOnScreen` keeps it
   lazy: every row built is among the first twelve, nothing further down (`Row.made`,
   in debug builds only). The app holds only the capped lists: 3 × 20 stories
   with their other sources, 3 × 30 papers, 10 + 20 + 30 repositories, and Saved. The list is the content: it scrolls beneath both bars, which are
   `safeAreaBar`s with the hard scroll edge effect (rule 9). There is no
   plate, no detail sheet and no divider between bars and list.
   Its scroller is the overlay kind (a thin knob while scrolling, no track) whatever "Show
   scroll bars" says: the legacy kind is an opaque track down the glass. SwiftUI only shows or
   hides the indicator, so `OverlayScroller`, an empty view in the list's content, sets
   AppKit's `NSScrollView.scrollerStyle` on its `enclosingScrollView`, and observes it to set
   it again when AppKit puts the system's kind back. Settings keeps the system's scroller.
   `/` or Command-F shows a search line above the rows (`SearchField`, a system
   `TextField`; nothing while closed). `AppModel.search` (nil is closed) narrows what is
   in memory, no query and no request: `AppModel.matches` looks for the text, case and
   diacritics ignored, in the title, a news row's source name and a repository's
   description. Papers and repositories are not matched by source: no row shows it and a
   tab's rows share one, so "face" would find every Hugging Face paper. A row keeps its
   rank in the full list, Saved keeps the sections that have a match (the header counts the
   matches), and none reads `No matches for "x".`. A tab change keeps the text, closing the
   popover clears it. The field sits outside the lazy stack, which drops what scrolls away:
   it must keep the keyboard while the arrows walk far down.
   It is a `plain` text field beside a `magnifyingglass`, in the system label colours, on the
   fill of a row under the pointer and as wide. No system bezel: measured in the macOS 27 SDK,
   `roundedBorder`, `bordered` (either `textInputBorderShape`) and `NSSearchField` all paint
   the same 98% opaque ground, near-black in dark, and `searchable` places its field only in a
   toolbar or a sidebar. No glass of its own: the field scrolls with the rows on the popover's
   glass (rules 3, 4). `theFieldHasNoOpaqueBox` keeps the box out.
4. Footer: "Updated 12m ago • Local SQLite • Built with SwiftUI" and the
   source status, as plain text (rule 8); when sources failed, the count opens
   the same status list.
5. The notice (`Notice`), over the rows just above the footer: what went wrong
   (`AppModel.errorText`) or what was done (`AppModel.notice`), one `NoticeKind`: done
   (`checkmark.circle.fill`, system green), hidden (`eye.slash.fill`, secondary, with Undo), error
   (`exclamationmark.triangle.fill`, the dot's orange, with Dismiss). It is as wide as a row's
   highlight, with its corners (`concentric(9)`) and its text edge, `Face.body`, a hairline in the
   rows' separator colour, and its buttons are semibold text with the rows' `Press` style.
   Its ground is opaque, by the chip rule: `Theme.notice` is the fill of a neutral chip, lettered
   in the ink. Not a material, which takes the colour of the row under it and greys, so its text
   would depend on what scrolls there; not glass, which would lie on the popover's glass (rule 3)
   and must not fade. With no system control and no glass in it, it may fade and move: up 8
   points while fading in (`Motion.fade`), only the fade under Reduce Motion.
   `NoticeKind.seconds` is how long it stays: done 2 seconds, hidden 5 because of Undo, an error
   until Dismiss. While VoiceOver is on, hidden stays too, with Dismiss beside Undo. The time
   (`AppModel.startNoticeClock`) runs only while the popover is open and starts over when the
   pointer leaves the notice. Closing the popover drops good news and keeps an error.
   VoiceOver hears it once, when it is on screen (`AppModel.announce`, high priority because the
   list changes at the same moment).
   The overlay comes after the root view's 420 point frame. The header needs about 415 points and
   has 388, so everything inside that frame is laid out 447 wide and centred: a notice there ran
   off both sides and lost its corners. `theNoticeIsAsWideAsARow` keeps it inside.

Rows. A semibold title of up to two lines, a line of facts under it, a pin at
the right. Clicking a row opens its link. Rows are content: no glass (rule 4).
A right click on a row gives the row's own system menu in place of the gear's
(`.contextMenu` on `Row`): Open, Copy link, Copy as Markdown (what the export writes),
Pin or Unpin, Hide (not on Saved, disabled on a pinned row: unpin it first), and on Saved
Export as Markdown…. Hide and H (`AppModel.hide`) hide for good, on News the whole story, also
from one of its other sources, and select the next row when the arrows chose this one; a held H hides one row only. The
notice "Hidden" has Undo (`AppModel.hiddenID`, dropped by any other notice). Undo and Command-Z are `AppModel.undoHide`: the last hide since the app
started that was not shown again, its notice up or not, then the one before it. Copy link (and C)
copies the url return opens, only a web url (`AppModel.copyLink`). Text reaches the
pasteboard only through the closure `AppModel.copy`, set in `App.swift`, so tests never
touch the real one. "Link copied", "Copied as Markdown", "Hidden" and "Exported …" are notices that
go by themselves (`AppModel.say`). Copy link and Hide are also VoiceOver actions.
A pin shows at once; when the store has no such row any more (a cleanup removed
it while it was on screen), the pin is undone, the lists reload and a notice says so.

- News: a source chip (one tint per source, `Tint` in `Theme.swift`; Hacker
  News is orange), the age, and "N sources" for a cluster. A story with a
  discussion gets an indented line under it for each community discussing it,
  Hacker News first (connector, the community's triangle, points, comments,
  arrow) that opens the discussion (`AppModel.discussions`, from
  `Item.discussions` of the story's rows). A community that is off has no line,
  also on a publisher's row it merged into. A Lobsters discussion has no numbers
  and reads "Discussed on Lobsters". A community's own row carries its points
  and comments in the facts line instead, or "Discussion" for Lobsters; a story
  it leads still offers the other communities' lines.
- Papers: the rank in the period at the left, the upvotes in a chip, then
  first author "and N others", age, GitHub stars. The upvote chip opens the
  paper's Hugging Face page (`hf_url`), the stars its code (`github_url`). Under that, on a line of
  their own, the paper's topic chips (`Item.topics`, at most three; a paper
  without labels has no such line). The first line of Papers is the topic
  filter (`TopicFilter`): a system `Menu` labelled "All topics", or "N topics"
  with a filled symbol and the ticked names beside it, holding "Show all" and
  a checkmark `Toggle` for each of the 19 labels. Ticked labels are stored
  (`shown_topics`) and survive a restart; Papers shows the top 30 among papers
  with any ticked label. With a filter on, a "Show all" button sits at the
  end of the line. A topic chip on a row ticks only its label; the same chip
  again, when it is the only one ticked, shows all. Escape also clears it.
- GitHub: rank, `owner/name`, the description, a language chip, stars gained
  in the period, total stars, from either ranking (a row without stars gained shows
  only the total). The language chip is tinted with the language's GitHub
  colour by the same chip rule as a source chip (no dot), also in Saved; a language
  missing from the table gets the neutral chip.
- Saved: three sections in the tabs' order, News, Papers, GitHub
  (`AppModel.savedSections`), each headed by the tab's symbol, its name and the
  count (`SectionHeader`: plain text in the list, not pinned, no fill, a VoiceOver
  heading). A kind with nothing saved has no section; nothing saved at all is one
  message. Rows are as on their own tabs, without a rank or a kind symbol, most
  recently saved first. Headers are lines of the same lazy list (`AppModel.lines`;
  `entries` are its rows), so the keyboard walks the rows across sections and never
  lands on a header. Saved has no period: in the period switch's place it shows the
  same kind of segmented `Picker` with All, News, Papers, GitHub (`AppModel.savedKind`,
  `.saved` meaning All, `selectSaved`; not stored, All after a restart). All is the
  three sections; one kind is that kind's rows alone, without a header, and a kind with
  nothing saved says "No saved papers yet." (or news, repositories).
  Only rows on Saved have `ExportButton`, "Export as Markdown" (`square.and.arrow.down`),
  beside the pin and shown on hover or keyboard focus, the chevron's rule. It (and E) runs
  `AppModel.export`: the item read again from the store with its story's other sources
  (`Store.withOthers`, also the CLI's), as `Markdown.item`, written where the system save
  panel says (Downloads first, the name from `Markdown.fileName`). The panel, not a silent
  write: the app is signed ad hoc, so writing to Downloads itself would ask for folder
  access again after every update. The panel is behind a closure (`AppModel.chooseFile`),
  set in `App.swift`, which closes the popover first, as for Settings, and shows one panel
  at a time without `runModal`. "Exported <file name>" is `AppModel.notice`, shown
  the next time the popover opens (its 2 seconds start then); a failed write is
  `errorText`, an alert when the popover is closed. A row the store no longer has is
  handled as for a pin.
- Unfolding in place replaces the detail sheet: the chevron under the pin
  (shown on hover, keyboard focus or when open), "N sources", or space. It
  shows a paper's abstract, a story's summary and its other sources.

### Appearance

Settings has Theme, Popover background and Accent colour (`Appearance`, stored in
`settings`). Each change shows at once, popover open or not, with no restart.

- Theme: System (default), Light, Dark. It sets `NSApp.appearance` (nil, `aqua`,
  `darkAqua`; `Appearance.Scheme.nsAppearance`), which the popover, Settings, the
  right-click menu and alerts all inherit. System follows macOS live.
- Popover background: Regular (default, the popover's own Liquid Glass, nothing painted)
  or Solid (`windowBackgroundColor` painted behind the root view, the opaque ground Reduce
  Transparency gives; the user's explicit exception to rule 2). There is no Clear: the
  macOS 27 SDK gives `NSPopover` only `appearance`, no material, glass style or tint, and
  the popover's glass view (`NSGlassView` in `NSPopoverFrame`) is private. `Glass.clear`
  and `NSGlassEffectView.Style.clear` exist, but only for glass of our own: inside the
  popover that is glass on glass (rule 3) over the popover's regular glass, so not
  clearer. A tint strength has the same gap. Reduce Transparency wins: Settings shows
  Solid, disabled, and says why (`AppModel.glassSetting(reduceTransparency:)`); the stored
  choice is kept.
- Accent colour: System (default) or blue, purple, pink, orange, green, graphite. It is
  `.tint` on the root view, so it fills the selected segment of the period (and Saved's)
  switch, and colours a pinned pin and the keyboard outline (`Accent.focus`). The glass
  buttons reset it (`.tint(nil)`, rule 10). The tab picker's selection takes no tint;
  that is the system's. With an accent the system letters the selected segment white in
  light and black in dark, so each accent has a darker light and a lighter dark value
  (`Accent.hex`), and `everyAccentKeepsTheSelectedLabelReadable` holds that label at 4.5:1
  over the measured glass and both solid grounds, the fill composited at 0.85 (measured
  in `--stage`). System leaves the system's neutral selection, the system's to keep.

Colour. Text is `.primary` and `.secondary` (rule 5). The status dot is system
green and orange, a pinned pin is the system accent, the keyboard outline is
the system focus colour (rules 10, 11), unless an accent is picked (Appearance). The only colours made here are the accents, the
chips' and the notice's ground, a neutral chip's fill. A chip paints its own opaque fill (white with its tint at 16% in light,
near-black with its tint at 30% in dark) and is lettered in the tint pulled
towards the ink, so what the glass shows behind it does not decide whether it
can be read. One tint per source still tells the sources apart. When the tint pulled
by `chipInk` is under 4.5:1 on its fill, `Theme.chipText` pulls it further towards the
ink in steps of 0.05 until it passes; no source or topic tint needs that, only pale
language colours on light (JavaScript, Batchfile, Roff, SystemVerilog). A language's
colour is GitHub's (`Languages.swift`: 70 languages copied from Linguist's
`languages.yml` `color` field on 2026-11-30, no request at run time; others get the
neutral grey), and it is the tint of the language's chip, which `Tint.all` includes, so
every language is held to the contrast test. Close Linguist colours stay close on the
chip (Python and TypeScript are two pale blues on light; Go is a cyan): the chip rule
does not spread them and no colour is invented. The accent never reaches a chip. To add
a language, copy its value from Linguist, never from memory.

Motion, all in `Motion` (`Theme.swift`). The system moves its own parts: the
selection in both pickers, the press and hover of the glass buttons, the menu
growing out of the gear, the Refresh symbol turning (`symbolEffect(.rotate)`).
The rest is the app's: rows move, leave and arrive when the period, tab or
topic changes, and numbers count (`Count`); rows highlight on hover and scale
a little when pressed; a pin fills and tilts in with a spring, and unpinning
is quicker; the dot pulses during a refresh and new rows slide in at the top;
opening the popover plays one staggered entrance (`Entrance`) of the rows and the
empty state's text, which belongs to that one open: closed or reopened before it starts,
it does not play.

Glass never animates its opacity. Liquid Glass at partial opacity, or before its backdrop
is there, draws dark until it settles: with the header bar inside `Entrance`, the switch,
the tabs and the glass buttons opened black and turned normal once the popover had
opened. So the bars (header with the period and Saved switches, tabs, footer) are whole
from the first frame and the system popover's own animation is their entrance; the topic
filter and the empty state's button (system controls) come and go with no fade
(`.transition(.identity)`); the period and Saved switches swap with an unanimated opacity
(`.animation(nil) { $0.opacity(...) }`), so the tab change's animation does not fade them.
What may fade or move: rows, section headers, chips, text, symbols and the notice. A view that holds
glass, or a bar, carries `HoldsGlass(name:)`; `glassIsNeverPartOfTheEntrance` fails when
one of them sits inside `Entrance`, and when a mark its case lays out (the empty state's
Turn on button among them) was not seen. Its opacity and transitions are not checked by a test.

Files: `Theme.swift` (chip colours, tints, type roles in `Face`, `Motion`,
`Layout`, `concentric`), `Languages.swift` (GitHub's language colours), `Views.swift` (everything drawn), `Model.swift`
(state, store and refresh wiring, source status, pinning, topic filter,
keyboard), `Kinds.swift` (source names and sections, discussions), `DemoData.swift`,
`Snapshot.swift` (also `Wallpaper`, the painted backdrop), `Staging.swift` (`--stage`),
`Settings.swift` (the settings window), `App.swift` (status item, popover, right-click menu,
settings window, `--inspect`).

Rules:

- Use a system component or style before drawing anything, and follow the
  Liquid Glass rules above. A new glass effect needs a reason the rules allow.
- Chip contrast is checked in `AiNewsBarTests` for both appearances, each chip
  composited at its opacity over the lightest and darkest glass measured in the
  `--stage` captures and over the solid ground of Reduce Transparency; keep every
  chip at 4.5:1 or better on all of them (rule 17). A flat ground alone is not
  enough: the glass takes the desktop's colour. Other text is the system's.
- Copy is plain and sentence case, and buttons say what they do ("Open
  paper", "Pin", "Unpin", "Refresh"). Errors say what happened and what to do.
- Respect Reduce Motion in custom motion (movement becomes a short
  cross-fade, nothing turns or pulses, the unfold chevron swaps its symbol
  instead of turning, and the list jumps to the keyboard's row instead of
  gliding).
- Keyboard: arrows move through the list (in Saved across its sections, skipping
  the headers) and between tabs, return opens the
  link, C copies it, P pins, H hides (not on Saved, not a pinned row), space unfolds a row that has something to unfold (`Entry.unfolds`,
  the chevron's condition; else it does nothing), D, W and M pick the period, on Saved 1, 2, 3
  and 4 pick All, News, Papers and GitHub and E exports the row, R refreshes,
  Command-Z undoes the last hide, `/` or Command-F searches, escape closes the search, then folds everything back, then
  clears the topic filter, then closes.
  C, P, H, E and space act on the row the arrows chose (`cursorID`), else on the row under the
  pointer (`AppModel.hoverID`, set only by the row's `onHover`, so it is the row that shows its
  highlight), else on nothing. SwiftUI moves the hover when the rows move, so H hides row after
  row under a still pointer. Return is for the arrows' row only: in the search field it must
  not open the row the pointer rests on.
  The root view's `onKeyPress` hears these while SwiftUI's focus is in the
  popover; a key monitor in `App.swift` (`AppDelegate.takes`) passes them to the same
  handler when an AppKit control (a picker) or the search field holds the keyboard or
  nothing does, so a focused picker does not keep the arrows. Space stays the control's.
  While the search field has the keyboard (`AppModel.searchFocused`, set as it opens) the
  handler, where both ways end, takes only up, down, return and escape; every other key
  types. Keys with Command, Control or Option are no shortcuts, except Command-F and Command-Z,
  which the key monitor has. In the search field Command-Z is the field's own undo: the monitor
  runs it and calls `didChangeText`, because the field editor's undo posts no text change and
  SwiftUI would keep the list narrowed to the old text. The app
  delegate sets a main menu that is never shown, only so Command-X, C, V and A work in the field.
  Rows and controls carry VoiceOver labels.
- Look at the work, and know what each check can show. `--snapshot` renders
  offscreen and needs no screen recording permission, but Liquid Glass does
  not draw offscreen: the renders in `docs/design/` show layout, type and
  colour over a flat stand-in, with no glass, no scroll edge effect (so rows
  show through the footer text), and the selected tab's label missing.
  `--inspect` proves the system glass, the scroll edge pockets and the system
  controls are in the live popover. How the glass looks has to be seen by eye,
  or photographed with `--stage`.
- `--stage [<dir>]` (`Staging.swift`) shows the real popover with its real glass. It
  makes a folder with `mkdtemp`, refreshes every source into a database there (never
  the user's; `AINEWS_DB` is ignored), pins the top 3 weekly stories, 2 papers and 2
  repositories, and opens the popover over a borderless window of its own that paints
  `Wallpaper` (dimmed in dark), anchored to a view in that window, not to a status
  item. With `<dir>` it takes news, papers (one label ticked), github and saved in
  dark and news and github in light, then exits; without it, or without the permission, it stays
  up until Control-C. Exit and SIGINT/SIGTERM remove the folder. Pictures come from
  ScreenCaptureKit with `SCShareableContent.currentProcess` (this process's windows
  only) and a `sourceRect` of the popover plus 40 points, so nothing of another app,
  the menu bar or the desktop can be in them, and they show the composited glass. It
  captures only when `CGPreflightScreenCaptureAccess()` is already true and never calls
  the request API, so no dialog appears. Before each picture it posts an
  application-defined event and waits: once, with no input, the list was still a step
  behind the tabs. Menus (gear, topics) are not photographed: SwiftUI's `Menu` did not
  open from a synthetic click, and the stage posts no system-wide events.
