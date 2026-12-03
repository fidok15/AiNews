# <img src="docs/icon.png" width="64" height="64" align="absmiddle" alt=""> AiNews

AiNews is a macOS menu bar app that shows what matters in AI right now: the most upvoted
papers, posts from the big AI companies and research labs, AI coverage from the tech press,
analysis newsletters and the AI stories that do well on Hacker News and Lobsters, plus the
repositories trending on GitHub, ranked by GitHub Trending or Trendshift. You pin what you want to keep; everything else clears
itself: news and papers after 30 days, a repository when it leaves the ranking.

<p>
  <img src="docs/screenshots/news-dark.png" width="400" alt="The AiNews popover in dark mode, showing the News tab">
  <img src="docs/screenshots/papers-dark.png" width="400" alt="The AiNews popover in dark mode, showing the Papers tab filtered to one topic">
</p>
<p>
  <img src="docs/screenshots/github-dark.png" width="400" alt="The AiNews popover in dark mode, showing the GitHub tab">
  <img src="docs/screenshots/saved-dark.png" width="400" alt="The AiNews popover in dark mode, showing Saved in sections">
</p>
<p>
  <img src="docs/screenshots/news-light.png" width="400" alt="The AiNews popover in light mode, showing the News tab">
  <img src="docs/screenshots/github-light.png" width="400" alt="The AiNews popover in light mode, showing the GitHub tab with its language chips">
</p>

These are the real popover and its Liquid Glass, on real data from a refresh, photographed
by the app itself over a backdrop it paints (`AiNewsBar --stage`, see Build from source).

## What it shows

- **News**: the 20 top stories of the day, week or month. A story is one article and every
  source that carries it, ranked by how many sources carry it, then by community points. A
  story discussed on Hacker News or Lobsters has a line for each discussion, also when the
  story is led by another community's post; a community you turn off shows none.
- **Papers**: the 30 most upvoted papers on Hugging Face Daily Papers in the period. Each
  paper has up to three topic labels (Audio, Robotics, Agents, LLM and 15 more). The topic
  menu above the list shows only papers with the labels you tick; clicking a label on a row
  shows only that label. The upvotes open the paper on Hugging Face, the GitHub stars its
  code.
- **GitHub**: the repositories on GitHub's trending pages that gained the most stars in
  the period, at most 10 daily, 20 weekly and 30 monthly, with their language and total
  stars. All of GitHub, not only AI. GitHub's trending page lists only 15 to 25
  repositories per period, so weekly and monthly can show fewer. With Repository ranking
  set to Trendshift, the tab shows Trendshift's daily, weekly and monthly lists in its own
  order instead (25 repositories each, so monthly shows at most 25).
- **Saved**: what you pinned, in three sections, News, Papers and GitHub, most recently
  pinned first. In place of the period switch, Saved has All, News, Papers and GitHub to
  show one kind only. Pinned items are kept with their full text, also after they leave
  the other tabs.

The Daily, Weekly and Monthly switch picks the period for News, Papers and GitHub.

## Install

Needs macOS 27 on a Mac with Apple silicon.

```sh
curl -q -fsSLo install.sh https://raw.githubusercontent.com/fidok15/AiNews/main/scripts/install.sh && sh install.sh
```

Downloading the script to a file first means a failed download stops there, and you can read
`install.sh` before running it.

The script downloads the newest release from GitHub, checks its SHA-256 against the checksum
published with the release, puts `AiNews.app` in `~/Applications` and links `ainews` into
`~/.local/bin`. If `~/.local/bin` is not on your `PATH`, it prints the line to add. It does
not need `sudo`. While no release is published, it says there is nothing to install yet;
build from source instead.

Then type `ainews` to start the app. Click the brain in the menu bar to open it.

### Unsigned build

AiNews is not signed with an Apple Developer ID and not notarised: the app is signed ad hoc,
which only proves the files were not changed after the build. Apple has not checked it.
Installed with `curl` it opens normally, because `curl` does not mark downloads as
quarantined. If you download `AiNews.zip` from the releases page in a browser, macOS blocks
the app; open System Settings > Privacy & Security and choose Open Anyway, if you trust the
build.

What the installer checks, and what it does not: it downloads over HTTPS only, with
certificate checks that your own curl settings cannot turn off (`curl -q` skips `~/.curlrc`),
and it compares the zip with the SHA-256 published next to it. The checksum catches a damaged
or truncated download. It does not prove who published the release: the zip and its checksum
come from the same GitHub release, and the script itself comes from this repository's `main`
branch, so anyone able to change those could change both. You trust this GitHub repository
and its owner's account, nothing more.

### Update

`ainews update` installs the newest release over the installed app and restarts it if it
was running. While no release is published, it says there is no update. It quits the
running app before anything changes, and an app that does not quit is left as it was. The old version is removed only once the new one is running; when the new
version does not start, the old one is put back, and if even that fails the error says where
the old version was kept. The installer only ever replaces an app that is AiNews: anything
else named `AiNews.app` in the folder stops it before anything is copied. An app renamed from
`AiNews.app` is not updated; rename it back first. The same runs
from Check for app updates in the right-click menu of the menu bar icon or in Settings. An installed version is
never replaced by an older one.

## Commands

```
ainews, ainews start           start the menu bar app
ainews quit                    stop the menu bar app
ainews refresh                 fetch every source that is on now
ainews list news [period]      the top AI stories
ainews list papers [period] [label]
                               the 30 most upvoted papers, optionally on one label
ainews list repos [period]     at most 10, 20 or 30 trending repositories, in the ranking
                               set in the app: GitHub trending (by stars gained) or
                               Trendshift (in its own rank order)
ainews list saved              everything you pinned, by kind
ainews save <id>               pin an item (ids are in the lists)
ainews unsave <id>             unpin an item
ainews export <id>             print an item as Markdown
ainews export saved            print everything you pinned as one Markdown document
ainews update                  install the newest release
ainews install                 copy this AiNews.app to ~/Applications and link ainews
ainews version                 print the version
ainews help                    print the help
```

A period is `daily`, `weekly` (the default) or `monthly`. `ainews help` lists the labels and
the database file. Each list entry starts with the item's id, its date and its source, then
the title, a paper's topics, the link and any Hacker News or Lobsters discussion.

`ainews export` prints to the terminal; to keep a file, redirect it:
`ainews export saved > saved.md`.

`ainews refresh` fetches only the sources turned on in the app, and of GitHub trending and
Trendshift only the ranking chosen there. While it runs it names each source as it finishes
(on stderr); at the end it prints one line per source with its result, the sources that are
off and how many old items were removed. When the app or another `ainews` is already
refreshing, it says so and exits with status 75. `AINEWS_DB=/path/file.sqlite ainews ...`
uses another database file.

## In the app

- Keyboard: the arrows move through the list and between tabs, return opens a link, C copies
  it, P pins, H hides it (not on Saved), space unfolds a row that has more to show (a paper's abstract, a story's
  summary and its other sources), D, W and M pick the period, on Saved 1, 2, 3 and 4 pick
  All, News, Papers and GitHub and E exports the row, R refreshes, Command-Z undoes the last
  hide (while you type in the search field, your typing), / or Command-F searches, escape closes the search, then folds rows back, then clears the topic filter,
  then closes. C, P, H, E and space act on the row you chose with the arrows or, when there is
  none, on the row under the pointer. When a switch has the keyboard focus (after Tab), space
  presses the switch instead; the other keys still work.
- Search narrows the list you are on (on Saved, every section) to rows with the text in the
  title, in a news row's source name or in a repository's description; capitals and accents
  do not matter. While you type, the up and down arrows and return still work on the list. It
  looks only through what the list shows, and the text stays when you change the tab.
- A right click on a row has Open, Copy link, Copy as Markdown, Pin or Unpin and Hide, and on
  Saved Export as Markdown in place of Hide.
- Hide (or H) takes a story with all its sources, a paper or a repository out of its list for
  good, in the app and in `ainews list`; the next one moves up. The notice has
  Undo for five seconds, longer while the pointer is on it (with VoiceOver, until you dismiss it);
  Command-Z does the same after the notice is gone, one hide after another, until you quit
  AiNews. Settings lists what is hidden, newest first, each with Show again, and has Show all
  again. A pinned item cannot be hidden; unpin it first.
- On Saved, Export as Markdown (the arrow beside the pin, on the row under the pointer or the
  keyboard, or E) saves that item as a `.md` file, the same text `ainews export <id>` prints.
  The save panel starts in Downloads.
- The gear menu turns sources on and off: News as a whole, each of its groups (Companies,
  Labs, Media, Analysis, Community) and each source, then Papers and GitHub, which have one
  source each, and Repository ranking (GitHub Trending or Trendshift). Every entry says
  whether it is on and how the last refresh went. A source that is off gets no requests and
  its items leave the lists; what you pinned stays. The gear menu also has Launch at login
  (only for the installed app), Refresh, Settings and Quit AiNews.
- A right click on the menu bar icon shows the version, Refresh news, papers and
  repositories (the data, without opening the window; it says when it last updated or that
  it waits for another refresh to finish, and shows an alert when a refresh fails), Check
  for app updates (the app itself, only for the installed app), Settings (Command-comma)
  and Quit AiNews.
- Settings is a window in six parts. General: Launch at login and Check for app updates
  (both only for the installed app), the version and where the database is, with Show in
  Finder. Hidden: what you hid, with Show again for each and Show all again; what has left the
  lists since (a repository that stopped trending) is only counted. Appearance: the theme
  (System, Light or Dark), the popover background (Regular
  Liquid Glass, or Solid, which Reduce Transparency always forces) and the accent colour of
  the selected period, pinned pins and the keyboard outline. Refresh: automatically or only
  when you click Refresh, how often in the background, and whether opening the popover
  refreshes when the data is older than a chosen age (see Privacy); `ainews refresh` always
  refreshes. Sources: the same switches as the gear menu, with Repository ranking. Paper
  topics: the same labels as the topic menu. A change there shows in the popover at once,
  and the other way round.
- The dot next to the name is green when every source answered the last refresh, orange
  when some did not, and grey before the first one. The footer says when the last refresh
  was and how many sources failed; the count opens the list of them.

## Sources

| Source | What | How |
|---|---|---|
| Hugging Face Daily Papers | papers, by upvotes | JSON API |
| arXiv | the categories of those papers, for the topic labels | export API, one request every 3 s |
| OpenAI, Google DeepMind, Google AI, Mistral, Hugging Face, NVIDIA | company posts | RSS |
| Anthropic | company posts | sitemap and article pages |
| Meta AI | company posts | blog page |
| Google Research, Microsoft Research, Apple ML Research | lab posts | RSS |
| The Verge, TechCrunch, Ars Technica, MIT Technology Review, The Decoder | AI coverage from the tech press | RSS and Atom |
| Simon Willison, Latent Space, Import AI | analysis and newsletters | RSS and Atom |
| Hacker News | AI stories with 200 points or more | Algolia API |
| Lobsters | stories tagged `ai` | RSS |
| GitHub trending | all trending repositories, daily, weekly and monthly, by stars gained | trending pages |
| Trendshift | the same, in Trendshift's own ranking (its week and month are the calendar week and month so far) | trendshift.io pages |

That is 24 sources; arXiv is only asked for the categories of papers already stored. GitHub
trending and Trendshift are one choice, Repository ranking in the gear menu and in Settings
(GitHub Trending by default): only the chosen one is fetched, and switching replaces the
GitHub tab's list with the other's on the next refresh, which starts at once; pinned
repositories stay. Each source can be turned off in the gear menu.

## Privacy

- AiNews only talks to the sources above: huggingface.co, export.arxiv.org, openai.com,
  deepmind.google, blog.google, mistral.ai, blogs.nvidia.com, research.google,
  www.microsoft.com, machinelearning.apple.com, www.theverge.com, techcrunch.com,
  arstechnica.com, www.technologyreview.com, the-decoder.com, simonwillison.net,
  www.latent.space, importai.substack.com, lobste.rs, hn.algolia.com, www.anthropic.com,
  ai.meta.com, and github.com or trendshift.io for the repository ranking. The app follows
  a redirect only to the same site, and a source you turn off gets no requests. The install
  command fetches the script from raw.githubusercontent.com; the installer and
  `ainews update` download the release from github.com, which redirects to GitHub's download
  servers. Links you click open in your browser. There is no account, no analytics and no
  server of its own.
- Requests carry a generic browser `User-Agent` and nothing about you: no name, email,
  identifier or the list of things you pinned.
- It refreshes at most once an hour, and when you open it after 15 minutes or more. Settings
  can change both: every 30 minutes, 1, 3 or 6 hours, once a day, once a week or never in the
  background, and on open after 5, 15 or 30 minutes, 1, 3, 6 or 12 hours, a day or never; the
  two are independent. "Only when I click Refresh" turns both off in one choice (and keeps
  them for when you switch back): Refresh in the popover, in the menu bar icon's menu and the
  R key still fetch, and so does turning a source on. The menu still says how old the data is. The
  background schedule counts from the last refresh, also across a restart or sleep. Once a
  day or a week still catches every paper and Hacker News story, but news feeds list only
  their latest posts (The Decoder about 2 days, The Verge about 5), so some news can be
  missed, and the repository ranking is as old as the last refresh. 30 minutes is the most often, because the sources change
  slowly and more often would only repeat requests that return nothing new. Feeds are
  fetched with conditional requests, so an unchanged feed costs one short answer.
- Everything is stored in one SQLite file on your Mac:
  `~/Library/Application Support/AiNews/ainews.sqlite`.

## Requirements

- macOS 27 or later (the app uses Liquid Glass), on Apple silicon.
- To build from source: Swift 6 from Xcode or the Command Line Tools
  (`xcode-select --install`).

## Build from source

```sh
git clone https://github.com/fidok15/AiNews.git
cd AiNews
swift build
swift test
swift run ainews                 # starts the menu bar app built next to it
swift run AiNewsBar --demo       # the app on invented data, the real database untouched
```

`scripts/release.sh` builds the app bundle (`dist/AiNews.app`) and the release archive. To
install that build: `dist/AiNews.app/Contents/MacOS/ainews install`.

`swift run` has no app bundle, so Launch at login and Check for app updates are hidden there.

### Screenshots

`swift run AiNewsBar --stage docs/screenshots` takes the pictures at the top of this page.
It refreshes every source into a new temporary database (never yours), pins a few items,
opens the popover over a window that paints a wallpaper, photographs the popover in each
state and removes the temporary database. The pictures hold only the app's own windows, so
nothing else on your screen can be in them. It takes them only when the terminal already
has the Screen Recording permission, and never asks for it. Without the permission, or with
no folder given, it leaves the staged popover on screen for pictures taken by hand
(Control-C in the terminal ends it and removes the temporary database). `--theme light|dark`, `--glass regular|solid|all`
and `--accent <colour>` stage another look; `--glass all` takes News in each background.

## Uninstall

Turn off Launch at login in the gear menu first if you turned it on. Then:

```sh
ainews quit
rm -rf ~/Applications/AiNews.app ~/.local/bin/ainews
rm -rf ~/Library/Application\ Support/AiNews    # your pins and the cache
```

Homebrew is planned, not available: there is no tap yet.

## Releasing

The version is `Constants.version` in `Sources/AiNewsCore/Constants.swift`. After changing it
on `main`, tag the reviewed commit on `main` (not whatever is checked out) with the same
version, check it, and push the tag once:

```sh
git fetch origin && git tag v0.1.0 <reviewed-main-sha>
git rev-parse 'v0.1.0^{commit}' && git push origin refs/tags/v0.1.0
```

The workflow refuses a tag whose commit is not on `main`. The repository's tag rules
keep a pushed tag from being moved or deleted, so check before pushing.

The Release workflow builds the archive on GitHub's `xcode-27` runner (macOS 27) and
attaches `AiNews.zip`, `AiNews.zip.sha256` and the filled-in Homebrew cask `ainews.rb` to a
release. Without the workflow, `scripts/release.sh --publish` builds locally and creates the
release with `gh`. The cask template is `homebrew/Casks/ainews.rb`; copy a release's
`ainews.rb` into a tap repository to offer `brew install --cask`.

## Security

To report a vulnerability privately, and for what the installer and the release do and do
not guarantee, see [SECURITY.md](SECURITY.md).

## License

MIT, see [LICENSE](LICENSE).
