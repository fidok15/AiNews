# AiNews

AiNews is a macOS menu bar app that shows what matters in AI right now: the most upvoted
papers, posts from the big AI companies and research labs, AI coverage from the tech press,
analysis newsletters and the AI stories that do well on Hacker News and Lobsters, plus the
repositories trending on GitHub. You pin what you want to keep; everything else clears
itself after 30 days.

<p>
  <img src="docs/design/news-dark.png" width="400" alt="The AiNews popover in dark mode, showing the News tab">
  <img src="docs/design/papers-light.png" width="400" alt="The AiNews popover in light mode, showing the Papers tab">
</p>

The images are offscreen renders, so the Liquid Glass background and the selected tab's
label are missing; in the menu bar the popover sits on the system's glass.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/fidok15/AiNews/main/scripts/install.sh | sh
```

The script downloads the newest release from GitHub, checks its SHA-256 against the checksum
published with the release, puts `AiNews.app` in `~/Applications` and links `ainews` into
`~/.local/bin`. If `~/.local/bin` is not on your `PATH`, it prints the line to add. It does
not need `sudo`.

Then type `ainews` to start the app. Click the brain in the menu bar to open it.

AiNews is not signed with an Apple Developer ID. Installed with `curl` it opens normally,
because `curl` does not mark downloads as quarantined. If you download `AiNews.zip` from the
releases page in a browser instead, macOS blocks the app; open System Settings > Privacy &
Security and choose Open Anyway.

## Commands

```
ainews                         start the menu bar app
ainews quit                    stop the menu bar app
ainews refresh                 fetch every source that is on now
ainews list news [period]      AI news, newest first
ainews list papers [period] [label]
                               the 10 most upvoted papers, optionally on one label
ainews list repos [period]     the 10 repositories that gained the most stars
ainews list saved              everything you pinned
ainews save <id>               pin an item (ids are in the lists)
ainews unsave <id>             unpin an item
ainews update                  install the newest release
ainews version                 print the version
ainews help                    print the help
```

A period is `daily`, `weekly` (the default) or `monthly`. `ainews help` lists the labels.

In the app: arrows move through the list and between tabs, return opens a link, P pins,
space unfolds a row, D, W and M pick the period, R refreshes, escape steps back. The gear
menu turns sources on and off and has Launch at login. A right click on the menu bar icon
shows the version and has Check for updates (the same as `ainews update`) and Quit AiNews.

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
| GitHub trending | all trending repositories, daily, weekly and monthly | trending pages |

Each source can be turned off in the gear menu, where they are grouped as Companies, Labs,
Media, Analysis and Community; a source that is off gets no requests.

## Privacy

- AiNews only talks to the sources above, and to github.com when you run the installer or
  `ainews update`. There is no account, no analytics and no server of its own.
- Requests carry a generic browser `User-Agent` and nothing about you: no name, email,
  identifier or the list of things you pinned.
- It refreshes at most once an hour, and when you open it after 15 minutes or more. Feeds are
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

`swift run` has no app bundle, so Launch at login and Check for updates are hidden there.

## Uninstall

Turn off Launch at login in the gear menu first if you turned it on. Then:

```sh
ainews quit
rm -rf ~/Applications/AiNews.app ~/.local/bin/ainews
rm -rf ~/Library/Application\ Support/AiNews    # your pins and the cache
```

Installed with Homebrew: `brew uninstall --cask ainews` (add `--zap` to remove the data too).

## Releasing

The version is `Constants.version` in `Sources/AiNewsCore/Constants.swift`. After changing it
on `main`, push a tag with the same version:

```sh
git tag v0.1.0 && git push origin v0.1.0
```

The Release workflow builds the archive on GitHub's `xcode-27` runner (macOS 27) and
attaches `AiNews.zip`, `AiNews.zip.sha256` and the filled-in Homebrew cask `ainews.rb` to a
release. Without the workflow, `scripts/release.sh --publish` builds locally and creates the
release with `gh`. The cask template is `homebrew/Casks/ainews.rb`; copy a release's
`ainews.rb` into a tap repository to offer `brew install --cask`.

## License

MIT, see [LICENSE](LICENSE).
