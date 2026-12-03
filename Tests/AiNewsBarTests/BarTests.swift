import AppKit
import AiNewsCore
import Combine
import Foundation
import SwiftUI
import Testing
@testable import AiNewsBar

/// The sources a refresh asks and the app lists: every adapter but the repository ranking
/// that is not chosen (`RepoRanking`).
private let requested = Adapters.all.count - 1

/// Text is the system's label colours on the system's glass, so its contrast is the
/// system's to keep. The chips are the colours made here, and the glass behind them is
/// not one colour: it takes the colour of the desktop. So each chip is composited over
/// the lightest and the darkest glass measured in the text-free margins of the staged
/// captures in docs/screenshots (`--stage`, before the chips were opaque), and over the
/// solid ground of Reduce Transparency. A chip that lets the glass through must pass on
/// all of them; nothing is rendered here.
@Test func chipsPassContrastOnTheGlassTheyCanSitOn() {
    let grounds: [(Theme, [Hex])] = [(.light, [0x8992EC, 0xD3D0E6, Theme.light.solid]),
                                     (.dark, [0x474E91, 0x7E7C8C, Theme.dark.solid])]
    for (theme, glass) in grounds {
        for tint in Tint.all {
            let worst = glass.map { theme.chipText(tint).contrast(theme.chip(tint, on: $0)) }.min()!
            #expect(worst >= 4.5, "chip \(String(tint.value, radix: 16)) on \(theme == .light ? "light" : "dark"): \(worst)")
        }
        // The notice: an opaque ground by the same rule, so what lies under it does not matter.
        #expect(theme.ink.contrast(theme.notice) >= 4.5 && theme.notice == theme.chipFill(Tint.neutral))
    }
}

/// The key picks a topic's tint from a small palette (`Tint.topic`), so labels can share
/// one. XAI shares its with no other label, so beside Benchmarks or Safety it reads apart.
@Test func xaiHasATintOfItsOwn() {
    let tint = Tint.topic(Topic.xai.rawValue)
    #expect(Tint.all.contains(tint))
    #expect(Topic.allCases.filter { Tint.topic($0.rawValue) == tint } == [.xai])
}

/// A language chip is tinted with the language's GitHub colour through the same chip rule
/// as a source, so every language in the table is held to 4.5:1 on the light and dark
/// glass and on the solid ground, the lightest and darkest Linguist colours included
/// (JavaScript's yellow, Lua's navy). The table is Linguist's values; a language it lacks
/// gets the neutral chip. The accent never reaches a chip: its colours are explicit.
@Test func everyLanguageChipIsTintedAndReadable() {
    #expect(Languages.colors.count >= 60)
    #expect(Tint.language("Python") == 0x3572A5)
    #expect(Tint.language("JavaScript") == 0xF1E05A)
    #expect(Tint.language("Swift") == 0xF05138)
    #expect(Tint.language("Brainfuck++") == Tint.neutral)
    #expect(Tint.all.contains(Tint.neutral))
    let grounds: [(Theme, String, [Hex])] = [(.light, "light", [0x8992EC, 0xD3D0E6, Theme.light.solid]),
                                             (.dark, "dark", [0x474E91, 0x7E7C8C, Theme.dark.solid])]
    var worst = (ratio: Double.infinity, what: "")
    for (theme, scheme, glass) in grounds {
        for (language, tint) in Languages.colors {
            for ground in glass {
                let ratio = theme.chipText(tint).contrast(theme.chip(tint, on: ground))
                if ratio < worst.ratio { worst = (ratio, "\(language) \(scheme)") }
                #expect(ratio >= 4.5, "\(language) on \(scheme) \(String(ground.value, radix: 16)): \(ratio)")
            }
        }
    }
    print("worst language chip: \(worst.what) \(worst.ratio)")
    // Python, TypeScript and Go are three blues on GitHub; their chips still differ.
    for theme in [Theme.light, .dark] {
        let fills = ["Python", "TypeScript", "Go"].map { theme.chipFill(Tint.language($0)) }
        #expect(Set(fills.map(\.value)).count == 3)
    }
}

@MainActor @Test func topicLabelsAreTickedInTheStoreAndAnyTickedLabelMatches() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    model.select(Tab.papers)
    let all = model.entries
    #expect(model.topics.isEmpty)
    #expect(all.allSatisfy { $0.item.topics.count <= Topic.maximumLabels })
    let labels = all.flatMap(\.item.topics)
    let topic = try #require(labels.first { topic in all.contains { !$0.item.topics.contains(topic) } })
    let second = try #require(labels.first { $0 != topic })

    // A row's chip shows only its label: the store's top of the period within it, ranked from 1.
    await model.showOnly(topic)
    #expect(model.topics == [topic])
    #expect(try await store.shownTopics() == [topic])
    #expect(!model.entries.isEmpty && model.entries.allSatisfy { $0.item.topics.contains(topic) })
    #expect(model.entries.map(\.rank) == Array(1...model.entries.count))
    #expect(model.entries.map(\.id) == (try await store.papers(period: .weekly, topics: [topic]).map(\.id)))

    // The menu ticks a second label: a paper with either one is shown.
    await model.setTopic(second, shown: true)
    #expect(try await store.shownTopics() == [topic, second])
    #expect(model.entries.allSatisfy { !Set($0.item.topics).isDisjoint(with: [topic, second]) })
    #expect(model.entries.count >= all.filter { $0.item.topics.contains(topic) }.count)

    // A chip with more labels ticked shows only its own; the same chip again shows all.
    await model.showOnly(topic)
    #expect(model.topics == [topic])
    await model.showOnly(topic)
    #expect(model.topics.isEmpty && model.entries.map(\.id) == all.map(\.id))

    // What is stored is what the app shows, whoever stored it (the CLI, a restart).
    try await store.setShownTopics([second])
    await model.reload(animated: false)
    #expect(model.topics == [second])

    // Escape clears the filter.
    #expect(model.handle(key: .escape, characters: ""))
    for _ in 0..<100 where !model.topics.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.topics.isEmpty && model.entries.map(\.id) == all.map(\.id))
}

/// The list builds only the rows on screen. With an eager stack every row was built, laid
/// out and animated on each change of tab, period, cursor or data: 470 News rows took
/// 160 to 410 ms per switch and 114 ms per arrow key. Counting rows needs no clock.
/// Saved, with its section headers, is drawn by the same lazy list, and so is a search.
@MainActor @Test(arguments: [(AiNewsBar.Tab.papers, nil), (.saved, nil), (.saved, "e")])
func theListBuildsOnlyTheRowsOnScreen(tab: AiNewsBar.Tab, search: String?) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    if tab == .saved {
        for item in (model.papers[.monthly] ?? []) + (model.repos[.monthly] ?? []) where !model.isSaved(item) {
            model.togglePin(item)
        }
    }
    model.pose(tab: tab, period: .monthly)
    model.search = search
    let entries = model.entries.map(\.id)
    #expect(entries.count > 20)
    Row.made = []
    let host = NSHostingView(rootView: RootView().environmentObject(model))
    host.frame = CGRect(origin: .zero, size: Layout.popover)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    // A 640 point popover shows about eight rows; the lazy stack may prepare a few more.
    // Every row it built is among the first twelve, and nothing further down was built.
    let built = entries.filter(Row.made.contains)
    #expect(!built.isEmpty && built == Array(entries.prefix(built.count)), "\(built.count) of \(entries.count)")
    #expect(built.count <= 12, "\(built.count) of \(entries.count)")
}

@MainActor @Test func agesAreShort() {
    let now = Date()
    #expect(Fmt.ago(now.addingTimeInterval(-30), now: now) == "just now")
    #expect(Fmt.ago(now.addingTimeInterval(-12 * 60), now: now) == "12m ago")
    #expect(Fmt.ago(now.addingTimeInterval(-3 * 3600), now: now) == "3h ago")
    #expect(Fmt.ago(now.addingTimeInterval(-2 * 86_400), now: now) == "2d ago")
}

@MainActor @Test func compactNumbers() {
    #expect(Fmt.compact(412) == "412")
    #expect(Fmt.compact(1240) == "1.2k")
    #expect(Fmt.compact(3980) == "4k")
    #expect(Fmt.compact(48_200) == "48k")
    #expect(Fmt.compact(1_499) == "1.5k" && Fmt.compact(9_999) == "10k" && Fmt.compact(10_499) == "10k")
    // No count traps, however large: it rounds by quotient and remainder.
    #expect(Fmt.compact(Int.max) == "\(Int.max / 1000 + 1)k")
    #expect(Fmt.compact(Int.max - 500) == "\(Int.max / 1000)k")
}

@MainActor @Test func demoModelFillsEveryTabAndPinsRoundTrip() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()

    // The three periods differ, and none has more papers or repositories than its limit.
    let papers = Period.allCases.map { model.papers[$0] ?? [] }
    let repos = Period.allCases.map { model.repos[$0] ?? [] }
    #expect(Set(papers.map { $0.map(\.id) }).count == 3)
    #expect(Set(repos.map { $0.map(\.id) }).count == 3)
    #expect(papers.allSatisfy { !$0.isEmpty && $0.count <= Constants.paperListLimit })
    #expect(zip(Period.allCases, repos).allSatisfy { !$1.isEmpty && $1.count <= Constants.repoListLimit($0) })

    // A company post leads its cluster, with the community threads folded under it.
    let rows = model.news[.weekly] ?? []
    let story = try #require(rows.first { $0.item.source == "openai" })
    #expect(Set(story.others.map(\.source)) == ["hackernews", "reddit"])
    #expect(!rows.contains { $0.item.source == "reddit" && $0.item.clusterID != nil })
    let monthly = (model.news[.monthly] ?? []).count
    #expect(monthly > rows.count)

    // One of each kind is pinned in the demo data.
    #expect(Set(model.saved.map(\.kind)) == [.paper, .repo, .news])

    // Pin and unpin reach the store.
    let paper = try #require(papers[1].first { !model.isSaved($0) })
    model.togglePin(paper)
    #expect(model.isSaved(paper) && model.saved.count == 4)
    try await Task.sleep(for: .milliseconds(100))
    #expect(try await model.store?.item(id: paper.id)?.saved == true)
    model.togglePin(paper)
    #expect(!model.isSaved(paper) && model.saved.count == 3)

    // One list serves every tab: its rows follow the tab and the period.
    model.select(Tab.papers)
    #expect(model.entries.map(\.id) == papers[1].map(\.id))
    #expect(model.entries.map(\.rank) == Array(1...papers[1].count))
    model.select(Period.daily)
    #expect(model.entries.map(\.id) == papers[0].map(\.id))
    model.select(Tab.saved)
    #expect(model.entries.count == 3)

    // Every source is listed, and the demo says all of them answered.
    #expect(model.sources.count == requested)
    #expect(model.failedSources.isEmpty && model.statusText == "All sources online")
    model.pose(tab: .news, failing: ["openai"])
    #expect(model.statusText == "1 source failed")
}

/// A second topic picked while a reload is still asking the store must not leave rows of
/// the first topic under the second one's banner, in any period, at any moment.
@MainActor @Test func papersNeverShowAnotherTopicThanTheOnePicked() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    // Daily is the first period a reload asks for: a paper there has `first` and lacks `second`.
    let paper = try #require(model.papers[.daily]?.first { !$0.topics.isEmpty })
    let first = paper.topics[0]
    let second = try #require(Topic.allCases.first { !paper.topics.contains($0) })

    // Every list the model publishes is checked against the topic it shows at that moment.
    nonisolated(unsafe) var mixed = false
    let watch = model.$papers.sink { papers in
        MainActor.assumeIsolated {
            guard !model.topics.isEmpty else { return }
            if papers.values.joined().contains(where: { Set($0.topics).isDisjoint(with: model.topics) }) { mixed = true }
        }
    }
    // The second pick lands after 0, 1, 2... of the first reload's questions to the store:
    // each wait here is one round trip to the same actor the reload is queued on.
    for answered in 0..<14 {
        await model.setTopics([])
        let picking = Task { await model.setTopics([first]) }
        await Task.yield()
        for _ in 0..<answered { _ = try await store.saved() }
        if model.topics != [second] { await model.setTopics([second]) }
        await picking.value
    }
    watch.cancel()
    #expect(!mixed)
}

@MainActor @Test func aFirstRefreshWhereEverySourceFailsSaysSo() async {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.pose(tab: .news, failing: model.sources.map(\.id), neverFetched: true)
    #expect(model.lastUpdated == nil)
    #expect(model.statusText == "\(requested) sources failed")
    #expect(model.statusColour == .orange)
}

@MainActor @Test func aSourceThatIsOffLeavesTheListsAndIsNotCountedAsFailed() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let pinned = try #require(model.saved.first { $0.kind == .news })
    let source = pinned.source
    await model.setEnabled(false, source: source)

    // Its rows leave News, also as another source of a story; a pinned one stays in Saved.
    let rows = Period.allCases.flatMap { model.news[$0] ?? [] }
    #expect(!rows.contains { $0.item.source == source || $0.others.contains { $0.source == source } })
    #expect(model.saved.contains { $0.id == pinned.id })
    #expect(model.sources.first { $0.id == source }.map(model.statusLine) == "\(Fmt.sourceName(source)): off")
    // A failure of a source that is off is not a failure.
    model.pose(tab: .news, failing: [source])
    #expect(model.failedSources.isEmpty && model.statusText == "All sources online")

    // Every source off: the lists say so and where to turn them on.
    for line in model.sources { await model.setEnabled(false, source: line.id) }
    model.select(Tab.papers)
    #expect(model.entries.isEmpty)
    #expect(model.emptyText == "Every source is off.\nTurn sources on in the gear menu.")
    #expect(model.statusText == "All sources off")
}

/// A right click or a control-click on the menu bar icon opens the Quit menu; a plain left
/// click opens the popover.
@MainActor @Test func rightClickOrControlClickWantsTheMenu() {
    func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    }
    #expect(AppDelegate.wantsMenu(click(.rightMouseUp)))
    #expect(AppDelegate.wantsMenu(click(.leftMouseUp, .control)))
    #expect(!AppDelegate.wantsMenu(click(.leftMouseUp)))
    #expect(!AppDelegate.wantsMenu(nil))
}

/// Every registered source has a display name and a section of the gear menu, and each
/// section has some source in it.
@MainActor @Test func everySourceHasANameAndAGroup() {
    let ids = Adapters.all.map(\.source)
    #expect(ids.allSatisfy { Sources.all[$0] != nil }, "\(ids.filter { Sources.all[$0] == nil })")
    #expect(Set(ids.compactMap { Sources.all[$0]?.group }) == Set(SourceGroup.allCases))
    // No two sources show the same name in the menu.
    let names = ids.compactMap { Sources.all[$0]?.name }
    #expect(Set(names).count == names.count)
    #expect(Fmt.sourceName("lobsters") == "Lobsters")
    // The publishers that lead a story (`Dedupe.cluster`) are the menu's companies and labs.
    #expect(Item.publishers == Set(Sources.all.filter { [.companies, .labs].contains($0.value.group) }.keys))
}

@Test func discussionsComeFromEachCommunitysKeys() throws {
    func news(_ source: String, score: Int? = nil, _ extra: [String: String]) -> Item {
        Item(id: "x", kind: .news, source: source, title: "t", url: "https://example.com", publishedAt: .now, score: score, extra: extra)
    }
    let lobsters = try #require(news("lobsters", ["lobsters_url": "https://lobste.rs/s/abc"]).ownDiscussion)
    #expect(lobsters.community == "Lobsters" && lobsters.url == "https://lobste.rs/s/abc")
    #expect(lobsters.points == nil && lobsters.comments == nil)

    // A company row that both communities link to lists Hacker News first, with its numbers,
    // and has no thread of its own for the facts line.
    let merged = news("simon_willison", score: 420, ["hn_url": "https://news.ycombinator.com/item?id=1", "hn_comments": "77", "lobsters_url": "https://lobste.rs/s/abc"])
    let hn = try #require(merged.discussions.first)
    #expect(hn.community == "Hacker News" && hn.points == 420 && hn.comments == 77)
    #expect(merged.ownDiscussion == nil)
    #expect(news("openai", [:]).ownDiscussion == nil)

    // A Lobsters row that Hacker News merged into (the staged "AI is Now Smarter than Me"):
    // its own thread is Lobsters', without numbers, never Hacker News's points and comments.
    let both = ["hn_url": "https://news.ycombinator.com/item?id=2", "hn_points": "247", "hn_comments": "246",
                "lobsters_url": "https://lobste.rs/s/xyz"]
    let own = try #require(news("lobsters", score: 247, both).ownDiscussion)
    #expect(own.community == "Lobsters" && own.url == "https://lobste.rs/s/xyz" && own.points == nil && own.comments == nil)
    // The mirror: a Hacker News row that Lobsters links to keeps Hacker News's thread.
    let mirror = try #require(news("hackernews", score: 247, both).ownDiscussion)
    #expect(mirror.community == "Hacker News" && mirror.points == 247 && mirror.comments == 246)
}

@MainActor @Test func onlyWebLinksAreOpened() {
    var opened: [URL] = []
    let open: (URL) -> Bool = { opened.append($0); return true }
    for bad in ["file:///Applications/Calculator.app", "x-myapp://run?cmd=1", "smb://server/share", "https://", nil] {
        #expect(!AppModel.openWeb(bad, open: open))
    }
    #expect(AppModel.openWeb("http://example.com/a", open: open))
    #expect(AppModel.openWeb("HTTPS://example.com/b", open: open))
    #expect(opened.map(\.absoluteString) == ["http://example.com/a", "HTTPS://example.com/b"])
}

/// Records every request and answers each with a 404; nothing reaches the network.
private actor Recorder: HTTPClient {
    var urls: [URL] = []
    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        urls.append(url)
        return HTTPResponse(status: 404)
    }
}

/// A section of the gear menu turns off as one: every source of it is off, and a refresh
/// asks none of them. Turned on again, the section is fetched in a single refresh.
@MainActor @Test func aSectionTurnsOffAsOneAndIsNotRequested() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    let media = model.sources(in: .media).map(\.id)
    #expect(media.count == 5)

    await model.setEnabled(false, sources: media, name: "Media")
    #expect(try await store.disabledSources() == Set(media))
    #expect(model.sources(in: .media).allSatisfy { !$0.enabled })
    let http = Recorder()
    let summary = try await Refresh.run(store: store, http: http, adapters: Adapters.all)
    #expect(!summary.sources.contains { media.contains($0.source) })
    let hosts = Set(await http.urls.compactMap(\.host))
    #expect(!hosts.isEmpty)
    for host in ["www.theverge.com", "techcrunch.com", "arstechnica.com", "www.technologyreview.com", "the-decoder.com"] {
        #expect(!hosts.contains(host), "\(host)")
    }

    // On again: one refresh for the whole section.
    nonisolated(unsafe) var refreshes = 0
    let watch = model.$refreshing.sink { if $0 { refreshes += 1 } }
    await model.setEnabled(true, sources: media, name: "Media")
    watch.cancel()
    #expect(refreshes == 1)
    #expect(try await store.disabledSources().isEmpty)
}

/// A category (a tab) whose sources are all off stays, says so and offers to turn them
/// back on, and a refresh does not ask any of its sources.
@MainActor @Test func aTabWhoseSourcesAreOffSaysSo() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.select(Tab.github)
    #expect(!model.tabIsOff)
    await model.setEnabled(false, source: "github_trending")
    #expect(model.entries.isEmpty && model.tabIsOff)
    #expect(model.emptyText == "GitHub is off.\nTurn it on here or in the gear menu.")
    #expect(model.turnOnLabel == "Turn on GitHub")

    model.select(Tab.news)
    let news = model.sources(feeding: .news).map(\.id)
    #expect(!news.contains("hf_papers") && !news.contains("github_trending") && news.count == requested - 2)
    await model.setEnabled(false, sources: news, name: "News")
    // Only the demo's Reddit rows are left, a source the app does not fetch.
    #expect(model.tabIsOff && model.entries.allSatisfy { $0.item.source == "reddit" })
    #expect(model.emptyText == "Every news source is off.\nTurn them on here or in the gear menu.")
    // The News category off: a refresh asks only Papers and GitHub.
    let http = Recorder()
    let summary = try await Refresh.run(store: try #require(model.store), http: http, adapters: Adapters.all)
    #expect(Set(summary.sources.map(\.source)) == ["hf_papers"])
    #expect(Set(await http.urls.compactMap(\.host)).isSubset(of: ["huggingface.co", "export.arxiv.org"]))
    // Papers still has its source.
    model.select(Tab.papers)
    #expect(!model.tabIsOff && !model.entries.isEmpty)
}

/// Saved is in sections in the tabs' order, each with a header and most recently pinned
/// first; a kind with nothing pinned has no section, and Saved with nothing is one message.
@MainActor @Test func savedIsInSectionsAndTheKeyboardSkipsTheHeaders() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let paper = try #require((model.papers[.monthly] ?? []).first { !model.isSaved($0) })
    let story = try #require((model.news[.monthly] ?? []).first { !model.isSaved($0.item) }?.item)
    model.togglePin(paper)
    model.togglePin(story)
    model.select(Tab.saved)
    #expect(model.savedSections.map(\.tab) == [.news, .papers, .github])
    #expect(model.savedSections.map(\.items.first?.id) == [story.id, paper.id, model.savedSections[2].items.first?.id])
    #expect(model.lines.map(\.id).filter { $0.hasPrefix("header-") } == ["header-News", "header-Papers", "header-GitHub"])
    // The store agrees after a reload.
    try await Task.sleep(for: .milliseconds(100))
    await model.reload(animated: false)
    #expect(model.savedSections.map { $0.items.first?.id } == [story.id, paper.id, model.savedSections[2].items.first?.id])

    // Down walks every row across the sections, never a header.
    let rows = model.savedSections.flatMap(\.items).map(\.id)
    #expect(model.entries.map(\.id) == rows)
    var visited: [String] = []
    for _ in rows {
        #expect(model.handle(key: .downArrow, characters: ""))
        visited.append(model.cursorID ?? "")
    }
    #expect(visited == rows)

    // Nothing pinned of a kind: no section, no header.
    for repo in model.saved.filter({ $0.kind == .repo }) { model.togglePin(repo) }
    #expect(model.savedSections.map(\.tab) == [.news, .papers])
    #expect(!model.lines.contains { $0.id == "header-GitHub" })
    // Nothing pinned at all: no lines, one message.
    for item in model.saved { model.togglePin(item) }
    #expect(model.lines.isEmpty && model.emptyText.hasPrefix("Nothing pinned yet."))
}

/// Saved can show one kind: its rows without a header, the keys 1 to 4 pick it, and a kind
/// with nothing saved says so.
@MainActor @Test func savedShowsOneKindAtATime() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.select(Tab.saved)
    #expect(model.savedKind == .saved)
    // The keys work only on Saved.
    model.select(Tab.news)
    #expect(!model.handle(key: KeyEquivalent("3"), characters: "3") && model.savedKind == .saved)
    model.select(Tab.saved)

    #expect(model.handle(key: KeyEquivalent("3"), characters: "3"))
    #expect(model.savedKind == .papers)
    #expect(model.savedSections.map(\.tab) == [.papers])
    #expect(!model.lines.isEmpty && model.lines.allSatisfy { !$0.id.hasPrefix("header-") })
    #expect(model.entries.allSatisfy { $0.item.kind == .paper })
    #expect(model.entries.map(\.id) == model.saved.filter { $0.kind == .paper }.map(\.id))
    // The keyboard walks only what is shown.
    #expect(model.handle(key: .upArrow, characters: ""))
    #expect(model.cursorID == model.entries.last?.id)

    _ = model.handle(key: KeyEquivalent("4"), characters: "4")
    #expect(model.savedKind == .github && model.entries.allSatisfy { $0.item.kind == .repo })
    #expect(model.cursorID == nil)
    _ = model.handle(key: KeyEquivalent("2"), characters: "2")
    #expect(model.savedKind == .news && model.entries.allSatisfy { $0.item.kind == .news })

    // A kind with nothing saved stays selectable and says so.
    for repo in model.saved.filter({ $0.kind == .repo }) { model.togglePin(repo) }
    model.selectSaved(.github)
    #expect(model.savedKind == .github && model.lines.isEmpty)
    #expect(model.emptyText == "No saved repositories yet.\nPin a repository to keep it here.")

    // All keeps the sections.
    _ = model.handle(key: KeyEquivalent("1"), characters: "1")
    #expect(model.savedKind == .saved)
    #expect(model.lines.map(\.id).filter { $0.hasPrefix("header-") } == ["header-News", "header-Papers"])
}

// MARK: Release review

/// A pin of a row the store no longer has (a CLI refresh cleaned it up while the popover
/// showed it) must not look saved: the optimistic pin is undone and the user is told.
@MainActor @Test func aPinTheStoreRefusesIsUndoneAndSaysSo() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    let paper = try #require((model.papers[.monthly] ?? []).first { !model.isSaved($0) })
    // Everything unsaved falls out of the window, as after a long gap.
    try await store.cleanup(now: Date().addingTimeInterval(90 * 86_400))
    #expect(try await store.item(id: paper.id) == nil)

    await model.togglePin(paper).value
    #expect(!model.isSaved(paper) && !model.saved.contains { $0.id == paper.id })
    #expect(model.errorText?.hasPrefix("Could not pin this: it is no longer stored") == true)
}

/// Two topic toggles that run before either reload publishes both land: each is its own
/// insert or delete in the store, not a whole set written from a cached copy.
@MainActor @Test func topicTogglesDoNotOverwriteEachOther() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    let first = Task { await model.setTopic(.audio, shown: true) }
    let second = Task { await model.setTopic(.robotics, shown: true) }
    await first.value
    await second.value
    #expect(try await store.shownTopics() == [.audio, .robotics])
    #expect(model.topics == [.audio, .robotics])
    // Unticking one leaves the other.
    let third = Task { await model.setTopic(.audio, shown: false) }
    let fourth = Task { await model.setTopic(.code, shown: true) }
    await third.value
    await fourth.value
    #expect(try await store.shownTopics() == [.robotics, .code])
}

/// A community that is off shows no discussion line, also on a publisher's row it merged
/// into; a story led by a community row offers the discussions of its other members too.
@MainActor @Test func discussionsFollowTheCommunitiesThatAreOn() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    func news(_ source: String, _ extra: [String: String]) -> Item {
        Item(id: source, kind: .news, source: source, title: "t", url: "https://example.com/\(source)",
             publishedAt: .now, score: nil, extra: extra)
    }
    let hn = ["hn_url": "https://news.ycombinator.com/item?id=1"]
    let lobsters = ["lobsters_url": "https://lobste.rs/s/abc"]
    let merged = Entry(item: news("openai", hn.merging(lobsters) { $1 }))
    #expect(model.discussions(merged).map(\.community) == ["Hacker News", "Lobsters"])

    // Led by the Hacker News post: its own thread is in its facts line, Lobsters' is offered.
    let led = Entry(item: news("hackernews", hn), others: [news("lobsters", lobsters), news("deepmind", [:])])
    #expect(model.discussions(led).map(\.community) == ["Lobsters"])

    // A row one community owns and the other merged into: the owner's thread is in the facts
    // line, the other's gets its own line with its own numbers.
    let both = hn.merging(lobsters) { $1 }.merging(["hn_points": "247", "hn_comments": "246"]) { $1 }
    let lobstersRow = Entry(item: news("lobsters", both))
    let lines = model.discussions(lobstersRow)
    #expect(lines.map(\.community) == ["Hacker News"])
    #expect(lines.first?.points == 247 && lines.first?.comments == 246)
    let hnRow = Entry(item: news("hackernews", both))
    #expect(model.discussions(hnRow).map(\.community) == ["Lobsters"])

    await model.setEnabled(false, source: "hackernews")
    #expect(model.discussions(merged).map(\.community) == ["Lobsters"])
    #expect(model.discussions(lobstersRow).isEmpty)
    await model.setEnabled(false, source: "lobsters")
    #expect(model.discussions(merged).isEmpty && model.discussions(led).isEmpty)
}

/// The entrance waits a beat for the popover's first frame; it must not play after the
/// popover was closed in that beat.
@MainActor @Test func theEntranceDoesNotPlayAfterThePopoverClosed() async throws {
    let model = AppModel(demo: true)
    await model.start()
    // Waits for the delayed start itself, not a clock, so a loaded machine cannot fail it.
    model.opened()
    model.closed()
    await model.entrance?.value
    #expect(!model.developed)
    // A fast reopen plays once, from its own open.
    model.opened()
    #expect(!model.developed)
    await model.entrance?.value
    #expect(model.developed)
}

/// Space unfolds only a row that has something to unfold, so escape never folds an
/// invisible change instead of closing the popover.
@MainActor @Test func spaceOnARowWithNothingToUnfoldDoesNothing() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    // A post with no summary, in no story: there is nothing to unfold.
    let bare = Item(id: Item.makeID(canonicalKey: "bare"), kind: .news, source: "openai", title: "Bare post",
                    url: "https://example.com/bare", publishedAt: Date(), score: nil)
    try await #require(model.store).upsert([bare])
    await model.reload(animated: false)
    #expect(model.entries.contains { $0.id == bare.id && !$0.unfolds })
    model.cursorID = bare.id
    #expect(!model.handle(key: .space, characters: " "))
    #expect(model.expanded.isEmpty)
    #expect(!model.handle(key: .escape, characters: ""))

    model.select(Tab.papers)
    #expect(model.handle(key: .downArrow, characters: ""))
    #expect(model.handle(key: .space, characters: " "))
    #expect(model.expanded == [model.cursorID ?? ""])
    #expect(model.handle(key: .escape, characters: ""))
    #expect(model.expanded.isEmpty)
}

/// Answers 200 with an empty feed for one host and 404 for every other; nothing reaches
/// the network.
private actor Answers: HTTPClient {
    let emptyHost: String?
    init(emptyHost: String? = nil) { self.emptyHost = emptyHost }
    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        guard url.host == emptyHost else { return HTTPResponse(status: 404) }
        return HTTPResponse(status: 200, body: Data("<rss version=\"2.0\"><channel><title>x</title></channel></rss>".utf8))
    }
}

/// The refresh's summary reaches the status: a first refresh where every source fails, and
/// a source that answered with nothing in the window. Run through `refresh`, not posed.
@MainActor @Test func theRefreshSummaryReachesTheStatus() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(demo: false, path: directory.appending(path: "ainews.sqlite").path)
    model.frozenTime = 1000
    await model.start()
    #expect(model.statusText == "Not refreshed yet")

    model.http = Answers()
    await model.refresh()
    #expect(model.lastUpdated == nil)
    #expect(model.statusText == "\(requested) sources failed")
    #expect(model.statusColour == .orange)
    #expect(model.errorText == "No source answered. Check the connection, then try Refresh again.")

    model.errorText = nil
    model.http = Answers(emptyHost: "openai.com")
    await model.refresh()
    let openai = try #require(model.sources.first { $0.id == "openai" })
    #expect(model.statusLine(openai) == "OpenAI: no posts in the last 30 days")
    #expect(!model.failedSources.contains { $0.id == "openai" })
    #expect(model.statusText == "\(requested - 1) sources failed")
    #expect(model.errorText == nil)
}

/// A source switched on while a refresh runs costs no second refresh: `Refresh.run` fetches
/// it in a follow-up pass (`aSourceTurnedOnDuringARefreshIsFetchedWhenItEnds`).
@MainActor @Test func aSourceTurnedOnDuringARefreshAddsNoSecondRefresh() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    await model.setEnabled(false, source: "openai")
    nonisolated(unsafe) var refreshes = 0
    let watch = model.$refreshing.sink { if $0 { refreshes += 1 } }
    let running = Task { await model.refresh() }
    while !model.refreshing { await Task.yield() }
    await model.setEnabled(true, source: "openai")
    await running.value
    watch.cancel()
    #expect(refreshes == 1)
    #expect(!model.refreshing)
}

/// Another process refreshing the same database is not an error for the app: it stays in
/// the running state until that refresh ends, then reloads, and asks nothing itself.
@MainActor @Test func aRefreshRunningElsewhereIsNotAnError() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    let model = AppModel(demo: false, path: path)
    model.frozenTime = 1000
    await model.start()
    #expect(model.emptyText == "Nothing here yet.\nRefresh to fetch the first items.")
    let other = try Store(path: path)
    let (release, releaseNow) = AsyncStream.makeStream(of: Void.self)
    let (started, startedNow) = AsyncStream.makeStream(of: Void.self)
    let slow = Gate(source: "openai") {
        startedNow.yield()
        for await _ in release { break }
    }
    let cli = Task { try await Refresh.run(store: other, http: Answers(), adapters: [slow]) }
    for await _ in started { break }

    let http = Recorder()
    model.http = http
    let app = Task { await model.refresh() }
    while !model.refreshing { await Task.yield() }
    try await Task.sleep(for: .seconds(1.5))
    #expect(model.refreshing)
    // Said, not silent: the status and the menu bar icon's menu both name the wait.
    #expect(model.waitingForOtherRefresh)
    #expect(model.statusText == "Waiting for another refresh")
    // The first fetch is running: the empty list says so instead of asking for a refresh.
    for tab in [Tab.news, .papers, .github] {
        model.select(tab)
        #expect(model.entries.isEmpty)
        #expect(model.emptyText == "Fetching the first items.\nThis can take about a minute.")
    }
    let refresh = AppDelegate.menu(model, bundled: false, now: Date(), target: nil).items[1]
    #expect(!refresh.isEnabled && refresh.subtitle == "Waiting for another refresh to finish")
    releaseNow.yield()
    _ = try await cli.value
    await app.value
    #expect(!model.refreshing && !model.waitingForOtherRefresh)
    #expect(model.errorText == nil)
    #expect(await http.urls.isEmpty)
}

private struct Gate: SourceAdapter {
    let source: String
    let wait: @Sendable () async -> Void
    func fetch(since: Date, http: HTTPClient, state: SourceState?) async throws -> FetchResult {
        await wait()
        return FetchResult(items: [])
    }
}

/// The menu bar icon's right-click menu is built from the model's state: the data's refresh
/// and the app's update are two items, and the refresh says when it runs and when it last ran.
@MainActor @Test func theRightClickMenuFollowsTheModel() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let now = Date()
    func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }

    let idle = AppDelegate.menu(model, bundled: true, now: now, target: nil)
    #expect(titles(idle) == ["AiNews \(Constants.version)", "Refresh news, papers and repositories",
                             "Check for app updates", "Settings…", "-", "Quit AiNews"])
    #expect(idle.items.map(\.isEnabled) == [false, true, true, true, false, true])
    #expect(idle.items[1].subtitle == model.updatedText(now: now))
    #expect(idle.items[3].keyEquivalent == "," && idle.items[3].keyEquivalentModifierMask == .command)
    // Outside a bundle there is no app to update.
    #expect(!titles(AppDelegate.menu(model, bundled: false, now: now, target: nil)).contains("Check for app updates"))

    model.checkingForUpdates = true
    let checking = AppDelegate.menu(model, bundled: true, now: now, target: nil).items[2]
    #expect(checking.title == "Checking for app updates…" && !checking.isEnabled)
    model.checkingForUpdates = false

    let running = Task { await model.refresh() }
    while !model.refreshing { await Task.yield() }
    let refresh = AppDelegate.menu(model, bundled: true, now: now, target: nil).items[1]
    #expect(refresh.title == "Refreshing news, papers and repositories…" && !refresh.isEnabled)
    #expect(refresh.subtitle == "Updating")
    await running.value
    #expect(AppDelegate.menu(model, bundled: true, now: now, target: nil).items[1].isEnabled)
}

/// A refresh from the menu that no source answers leaves the popover's text for the alert,
/// and the refresh item says nothing was updated.
@MainActor @Test func aFailedRefreshLeavesItsTextForTheMenu() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(demo: false, path: directory.appending(path: "ainews.sqlite").path)
    model.frozenTime = 1000
    await model.start()
    model.http = Answers()
    await model.refresh()
    #expect(model.errorText == "No source answered. Check the connection, then try Refresh again.")
    #expect(AppDelegate.menu(model, bundled: false, now: Date(), target: nil).items[1].subtitle == "Not updated yet")
}

/// The settings window and the gear and topic menus switch through the same bindings, so a
/// change in one is the store's and shows in the others.
@MainActor @Test func settingsBindingsWriteTheSameState() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    let labs = model.sources(in: .labs)
    let section = model.enabled(labs, name: "Labs")
    #expect(section.wrappedValue)
    section.wrappedValue = false
    await settle { model.sources(in: .labs).allSatisfy { !$0.enabled } }
    #expect(Set(try await store.disabledSources()) == Set(labs.map(\.id)))
    #expect(!section.wrappedValue)
    // One source of the section is its own switch, read from the same lines.
    let one = try #require(labs.first)
    #expect(!model.enabled([one], name: one.name).wrappedValue)

    let topic = try #require(Topic.allCases.first)
    let tick = model.shown(topic)
    tick.wrappedValue = true
    await settle { model.topics == [topic] }
    #expect(try await store.shownTopics() == [topic])
    #expect(tick.wrappedValue)
    tick.wrappedValue = false
    await settle { model.topics.isEmpty }
    #expect(try await store.shownTopics().isEmpty)
}

// MARK: Refresh settings

/// The waits of the background loop, recorded instead of waited out.
@MainActor private final class Pauses {
    var values: [TimeInterval] = []
    /// How many waits were cut short, by a rescheduled or stopped loop.
    var cancelled = 0
}

/// A live (not demo) model on a fresh database in its own folder, asking `Recorder`, its
/// background loop recording each wait. `settings` are stored before the model starts.
@MainActor private func liveModel(_ settings: RefreshSettings? = nil) async throws -> (AppModel, Recorder, Pauses, URL) {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    let path = directory.appending(path: "ainews.sqlite").path
    if let settings { try await Store(path: path).setRefreshSettings(settings) }
    let model = AppModel(demo: false, path: path)
    let http = Recorder(), pauses = Pauses()
    model.http = http
    model.pause = { seconds in
        pauses.values.append(seconds)
        try? await Task.sleep(for: .seconds(86_400))
        if Task.isCancelled { pauses.cancelled += 1 }
    }
    await model.start()
    return (model, http, pauses, directory)
}

/// Waits until `condition` holds, for at most 20 seconds.
@MainActor private func until(_ condition: () async -> Bool) async throws {
    for _ in 0..<2000 where !(await condition()) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await condition())
}

/// Each background choice replaces the running loop at once: the old wait ends and the
/// new one has the new interval. A refresh just ran, so a shorter interval fires none.
@MainActor @Test func eachBackgroundChoiceReschedulesTheTimerWithoutABurst() async throws {
    let (model, http, pauses, directory) = try await liveModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The defaults are today's behaviour: a refresh at start, then an hour.
    #expect(model.refreshSettings == .defaults && model.backgroundInterval == 3600)
    try await until { pauses.values == [3600] }
    let asked = await http.urls.count
    #expect(asked > 0)

    // Weekly, then the shortest: the refresh just attempted counts, so no burst.
    let choices: [TimeInterval] = [604_800, 1800, 86_400, 10_800, 21_600, 3600]
    for choice in choices {
        var settings = model.refreshSettings
        settings.background = choice
        await model.setRefreshSettings(settings)
        #expect(model.backgroundInterval == choice)
        try await until { pauses.values.last == choice }
    }
    // One wait per schedule: every old loop stopped when it was replaced.
    #expect(pauses.values == [3600] + choices)
    try await until { pauses.cancelled == choices.count }
    #expect(await http.urls.count == asked)
    #expect(try await model.store?.refreshSettings().background == 3600)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: true, openAge: 900))
}

/// The background loop waits for the next refresh by the stored last fetch, not a whole
/// interval from launch: a day after the last refresh, across a restart.
@MainActor @Test func aDailyRefreshIsDueByTheLastFetchAcrossARestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "ainews.sqlite").path
    let store = try Store(path: path)
    try await store.setRefreshSettings(RefreshSettings(background: 86_400, onOpen: false, openAge: 900))
    func fetched(hoursAgo: Double) async throws {
        for adapter in Adapters.all {
            try await store.setSourceState(SourceState(source: adapter.source, lastFetch: Date().addingTimeInterval(-hoursAgo * 3600)))
        }
    }
    func launch() async -> (AppModel, Recorder, Pauses) {
        let model = AppModel(demo: false, path: path)
        let http = Recorder(), pauses = Pauses()
        model.http = http
        model.pause = { seconds in
            pauses.values.append(seconds)
            try? await Task.sleep(for: .seconds(86_400))
        }
        await model.start()
        return (model, http, pauses)
    }

    // Last refreshed 23 hours ago: nothing now, and the wait is the hour left.
    try await fetched(hoursAgo: 23)
    var (model, http, pauses) = await launch()
    try await until { !pauses.values.isEmpty }
    #expect(await http.urls.isEmpty)
    #expect(pauses.values[0] == 3600)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: false, openAge: 900))

    // Restarted 2 hours later (25 hours since): it refreshes at once. (Stopping the first
    // model's loop stored Off, so daily is stored again.)
    try await store.setRefreshSettings(RefreshSettings(background: 86_400, onOpen: false, openAge: 900))
    try await fetched(hoursAgo: 25)
    (model, http, pauses) = await launch()
    try await until { !pauses.values.isEmpty }
    #expect(await !http.urls.isEmpty)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: false, openAge: 900))
}

/// Off runs no background loop, and Refresh still refreshes.
@MainActor @Test func offStopsBackgroundRefreshButNotManualRefresh() async throws {
    let (model, http, pauses, directory) = try await liveModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    try await until { pauses.values == [3600] }
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: true, openAge: 900))
    #expect(model.backgroundInterval == nil)
    try await until { pauses.cancelled == 1 }
    let asked = await http.urls.count
    try await Task.sleep(for: .milliseconds(200))
    #expect(pauses.values == [3600])
    #expect(await http.urls.count == asked)

    await model.refresh()
    #expect(await http.urls.count > asked)
    #expect(pauses.values == [3600])
}

/// Opening the popover refreshes only with the toggle on, and only when the data is older
/// than the age chosen.
@MainActor @Test func refreshOnOpenRespectsTheToggleAndTheAge() async throws {
    let (model, http, _, directory) = try await liveModel(RefreshSettings(background: 0, onOpen: false, openAge: 900))
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try #require(model.store)
    #expect(model.backgroundInterval == nil)
    func open() async { await model.opened()?.value; model.closed() }

    // Never fetched, but the toggle is off: no request.
    await open()
    #expect(await http.urls.isEmpty)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: true, openAge: 900))
    await open()
    let asked = await http.urls.count
    #expect(asked > 0)

    // Every source fetched 10 minutes ago: 15 minutes is not due, 5 minutes is.
    for adapter in Adapters.all {
        try await store.setSourceState(SourceState(source: adapter.source, lastFetch: Date().addingTimeInterval(-600)))
    }
    model.lastAttempt = .distantPast
    await open()
    #expect(await http.urls.count == asked)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: true, openAge: 300))
    await open()
    #expect(await http.urls.count > asked)
}

/// "Only when I click Refresh" stops the background loop and the refresh on open, and
/// nothing else: Refresh and turning a source on still fetch. Switching back restores the
/// interval and the open age chosen before, which manual mode kept.
@MainActor @Test func manualModeStopsOnlyTheAutomaticRefreshes() async throws {
    let (model, http, pauses, directory) = try await liveModel(RefreshSettings(background: 10_800, onOpen: true, openAge: 300))
    defer { try? FileManager.default.removeItem(at: directory) }
    func open() async { await model.opened()?.value; model.closed() }
    try await until { pauses.values == [10_800] }
    let chosen = model.refreshSettings

    var manual = chosen
    manual.manual = true
    await model.setRefreshSettings(manual)
    #expect(model.backgroundInterval == nil)
    try await until { pauses.cancelled == 1 }
    #expect(try await model.store?.refreshSettings() == manual)

    // Data older than the open age: opening fetches nothing.
    for adapter in Adapters.all {
        try await model.store?.setSourceState(SourceState(source: adapter.source, lastFetch: Date().addingTimeInterval(-86_400)))
    }
    model.lastAttempt = .distantPast
    var asked = await http.urls.count
    await open()
    try await Task.sleep(for: .milliseconds(200))
    #expect(await http.urls.count == asked)
    #expect(pauses.values == [10_800])

    // Refresh still fetches, and so does turning a source on.
    await model.refresh()
    #expect(await http.urls.count > asked)
    await model.setEnabled(false, source: "openai")
    asked = await http.urls.count
    await model.setEnabled(true, source: "openai")
    #expect(await http.urls.count > asked)

    // Back to automatic: the earlier choices, and the loop at the earlier interval.
    var automatic = model.refreshSettings
    automatic.manual = false
    await model.setRefreshSettings(automatic)
    #expect(model.refreshSettings == chosen)
    #expect(model.backgroundInterval == 10_800)
    try await until { pauses.values.last == 10_800 && pauses.values.count == 2 }
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: false, openAge: 900))
}

/// The help under Background refresh is short, and warns about missed news only for a day
/// or a week. The open ages read as plain durations.
@MainActor @Test func refreshHelpWarnsOnlyForLongIntervals() {
    for interval in RefreshSettings.backgroundChoices {
        #expect(SettingsView.backgroundHelp(interval).contains("missed") == (interval >= 86_400))
    }
    #expect(RefreshSettings.openAgeChoices.map(SettingsView.age)
        == ["5 minutes", "15 minutes", "30 minutes", "1 hour", "3 hours", "6 hours", "12 hours", "1 day"])
}

// MARK: Appearance

/// The lightest and darkest glass measured in the staged captures (as for the chips) and
/// the solid grounds: the system window ground that Solid paints, and the ground of Reduce
/// Transparency. Text and chips must read on all of them.
private let lightGrounds: [Hex] = [0x8992EC, 0xD3D0E6, 0xFFFFFF, Theme.light.solid]
private let darkGrounds: [Hex] = [0x474E91, 0x7E7C8C, 0x1E1E1E, Theme.dark.solid]

/// The defaults are the old look: no theme forced, the popover's own glass with nothing
/// painted behind it, the system's accent, focus colour and neutral segment selection.
@MainActor @Test func theDefaultAppearanceIsTheOldLook() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    #expect(model.appearance == .defaults)
    #expect(Appearance.defaults.scheme.nsAppearance == nil)
    #expect(Appearance.defaults.glass == .regular)
    #expect(Appearance.defaults.accent.color == nil)
    #expect(Appearance.defaults.accent.focus == Color(nsColor: .keyboardFocusIndicatorColor))
    #expect(Appearance.Glass.solidGround == Color(nsColor: .windowBackgroundColor))
}

/// Each setting goes through the store and back, and the theme reaches the whole app at once.
@MainActor @Test func appearanceIsStoredAndTheThemeAppliesAtOnce() async throws {
    _ = NSApplication.shared
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    defer { NSApp.appearance = nil }
    func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }
    model.appearanceSetting(\.scheme).wrappedValue = .dark
    await settle { model.appearance.scheme == .dark }
    #expect(NSApp.appearance?.name == .darkAqua)
    model.appearanceSetting(\.glass).wrappedValue = .solid
    model.appearanceSetting(\.accent).wrappedValue = .green
    // Shown at once, both changes kept, and stored.
    #expect(model.appearance == Appearance(scheme: .dark, glass: .solid, accent: .green))
    try await until { (try? await store.appearance()) == Appearance(scheme: .dark, glass: .solid, accent: .green) }
    model.appearanceSetting(\.scheme).wrappedValue = .system
    await settle { model.appearance.scheme == .system }
    #expect(NSApp.appearance == nil)
}

/// Reduce Transparency is the system's and wins: Settings shows Solid and cannot change it,
/// and the stored choice is kept for when it is off again.
@MainActor @Test func reduceTransparencyForcesSolid() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let forced = model.glassSetting(reduceTransparency: true)
    #expect(forced.wrappedValue == .solid)
    forced.wrappedValue = .regular
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.appearance.glass == .regular)
    #expect(model.glassSetting(reduceTransparency: false).wrappedValue == .regular)
}

/// The label on the selected segment, for every theme, glass and accent. With an accent the
/// system fills the segment with it (measured in `--stage`: about 85% over the glass, so it
/// is composited at 0.85 here, which is the darker, worse case for black lettering) and
/// letters it white in light and black in dark. The system accent leaves the system's own
/// neutral selection, which is the system's to keep. Chips are held on the solid grounds
/// by `chipsPassContrastOnTheGlassTheyCanSitOn` and here for the window ground Solid paints.
@Test func everyAccentKeepsTheSelectedLabelReadable() {
    var worst = (ratio: Double.infinity, what: "")
    for accent in Appearance.Accent.allCases {
        guard let hex = accent.hex else { continue }
        for (fill, ink, grounds, scheme) in [(hex.light, Hex(0xFFFFFF), lightGrounds, "light"),
                                             (hex.dark, Hex(0x000000), darkGrounds, "dark")] {
            for ground in grounds {
                let ratio = ink.contrast(ground.under(fill, 0.85))
                if ratio < worst.ratio { worst = (ratio, "\(accent.title) \(scheme) on \(String(ground.value, radix: 16))") }
                #expect(ratio >= 4.5, "\(accent.title) \(scheme) on \(String(ground.value, radix: 16)): \(ratio)")
            }
        }
    }
    print("worst selected label: \(worst.what) \(worst.ratio)")
    for (theme, grounds) in [(Theme.light, lightGrounds), (.dark, darkGrounds)] {
        for tint in Tint.all {
            #expect(grounds.allSatisfy { theme.chipText(tint).contrast(theme.chip(tint, on: $0)) >= 4.5 })
        }
    }
}

/// Liquid Glass does not fade: at partial opacity it draws dark until it settles, which
/// showed as black controls while the popover opened. No view that holds glass may sit
/// inside the entrance. Each case requires every mark it lays out to have been seen, the
/// empty state's "Turn on" button included (a tab whose sources are off), so moving one under
/// the entrance cannot pass because it was never mounted.
@MainActor @Test(.serialized, arguments: [(AiNewsBar.Tab.news, false), (.papers, false), (.saved, false), (.github, true)])
func glassIsNeverPartOfTheEntrance(tab: AiNewsBar.Tab, off: Bool) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    if off { await model.setEnabled(false, sources: model.sources(feeding: tab).map(\.id), name: tab.title) }
    model.pose(tab: tab, period: .weekly)
    model.openSearch()
    HoldsGlass.seen = [:]
    let host = NSHostingView(rootView: RootView().environmentObject(model))
    host.frame = CGRect(origin: .zero, size: Layout.popover)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    // The marks were drawn, so the check is not empty.
    let marks = ["header", "tabs", "footer", "search"] + (tab == .papers ? ["topics"] : []) + (off ? ["turn on"] : [])
    #expect(marks.allSatisfy { HoldsGlass.seen[$0] != nil }, "\(HoldsGlass.seen)")
    #expect(HoldsGlass.seen.filter(\.value).isEmpty, "\(HoldsGlass.seen.filter(\.value).keys.sorted())")
}

/// The repository ranking: one binding for the gear menu and Settings; choosing Trendshift
/// stores it, makes it GitHub's one source and refreshes once, asking Trendshift and not
/// GitHub's trending pages.
@MainActor @Test func choosingTrendshiftFetchesItInsteadOfGitHubTrending() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(demo: false, path: directory.appending(path: "ainews.sqlite").path)
    model.frozenTime = 1000
    await model.start()
    #expect(model.rankingSetting.wrappedValue == .github)
    #expect(model.sources(feeding: .github).map(\.id) == ["github_trending"])

    let http = Recorder()
    model.http = http
    await model.setRepoRanking(.trendshift)
    #expect(model.rankingSetting.wrappedValue == .trendshift)
    #expect(try await model.store?.repoRanking() == .trendshift)
    #expect(model.sources(feeding: .github).map(\.id) == ["trendshift"])
    #expect(model.sources.count == requested && !model.sources.contains { $0.id == "github_trending" })
    let urls = await http.urls.map(\.absoluteString)
    #expect(urls.contains("https://trendshift.io/") && !urls.contains { $0.hasPrefix("https://github.com/trending") })
    // Its failure is Trendshift's, by name.
    let trendshift = try #require(model.sources(feeding: .github).first)
    #expect(model.statusLine(trendshift).hasPrefix("Trendshift: "))
}

/// A ranking change shows at once: while its refresh runs, the GitHub tab is not the old
/// ranking's list and the source lines are the new ranking's. A change that lands after the
/// core refresh returned, while the turning symbol stays on screen, is still fetched before
/// that refresh ends.
@MainActor @Test func aRankingChangeShowsAtOnceAndIsFetchedEvenLateInARefresh() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ainews-bar-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(demo: false, path: directory.appending(path: "ainews.sqlite").path)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    let url = "https://github.com/o/r"
    try await store.upsert([Item(id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: "o/r",
                                 url: url, publishedAt: Date(), score: 5, extra: ["stars_weekly": "3"], fetchedAt: Date())])
    try await store.setSourceState(SourceState(source: "github_trending", lastFetch: Date()))
    await model.reload(animated: false)
    #expect(model.repos[.weekly]?.map(\.title) == ["o/r"])

    let http = Recorder()
    model.http = http
    let choosing = Task { await model.setRepoRanking(.trendshift) }
    try await until { model.refreshing }
    #expect(model.repos.values.allSatisfy { $0.isEmpty })
    #expect(model.sources(feeding: .github).map(\.id) == ["trendshift"])
    await choosing.value

    // Every source fails here, so the core refresh has returned once the error is set; the
    // turning symbol is still on screen.
    model.errorText = nil
    let running = Task { await model.refresh() }
    try await until { model.refreshing && model.errorText != nil }
    let asked = await http.urls.count
    await model.setRepoRanking(.github)
    #expect(model.refreshing)
    await running.value
    #expect(await http.urls.dropFirst(asked).contains { $0.absoluteString.hasPrefix("https://github.com/trending") })
    #expect(!model.refreshing)
}

/// Two refresh settings changed in quick succession both land: each change writes only its
/// own key, so the second, made from the settings shown before the first was stored, does
/// not write the first one back.
@MainActor @Test func twoQuickRefreshSettingChangesBothLand() async throws {
    let (model, _, _, directory) = try await liveModel(RefreshSettings(background: 0, onOpen: true, openAge: 900))
    defer { try? FileManager.default.removeItem(at: directory) }
    model.refreshSetting(\.background).wrappedValue = 86_400
    model.refreshSetting(\.openAge).wrappedValue = 300
    let both = RefreshSettings(background: 86_400, onOpen: true, openAge: 300)
    try await until { model.refreshSettings == both }
    #expect(try await model.store?.refreshSettings() == both)
    #expect(model.backgroundInterval == 86_400)
    await model.setRefreshSettings(RefreshSettings(background: 0, onOpen: false, openAge: 900))
}

// MARK: Export from Saved

/// A demo model on Saved, and a temporary folder to export into.
@MainActor private func savedModel() async throws -> (AppModel, URL) {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.select(AiNewsBar.Tab.saved)
    let folder = FileManager.default.temporaryDirectory.appending(path: "ainews-export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (model, folder)
}

/// The file is what `ainews export <id>` prints, the story's other sources included.
@MainActor @Test func exportWritesTheStoryToTheChosenFile() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    let story = try #require((model.news[.monthly] ?? []).first { !$0.others.isEmpty })
    if !model.isSaved(story.item) { await model.togglePin(story.item).value }
    let url = folder.appending(path: "my story.md")
    var suggested: String?
    model.chooseFile = { suggested = $0; return url }

    await model.export(story.item).value
    #expect(suggested == Markdown.fileName(story.item.title))
    let stored = try #require(try await model.store?.item(id: story.id))
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(text == Markdown.item(Story(item: stored, others: story.others)))
    #expect(text.contains("Other sources:"))
    #expect(model.notice == "Exported my story.md")
    // Good news is not an error: the right-click refresh shows `errorText` as its failure.
    #expect(model.errorText == nil)
}

@MainActor @Test func aCancelledExportWritesNothing() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    var asked = 0
    model.chooseFile = { _ in asked += 1; return nil }
    await model.export(try #require(model.saved.first)).value
    #expect(asked == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    #expect(model.notice == nil && model.errorText == nil)
}

@MainActor @Test func aFailedExportSaysSo() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    var reported: String?
    model.exportFailed = { reported = model.errorText }
    model.chooseFile = { folder.appending(path: "missing/\($0)") }
    await model.export(try #require(model.saved.first)).value
    #expect(model.errorText?.hasPrefix("Could not write") == true)
    // The app delegate hears of it with the text in place, for the alert.
    #expect(reported == model.errorText && model.notice == nil)
}

/// As for a pin: the store no longer has the row, so the lists reload and a notice says so.
@MainActor @Test func exportingARowTheStoreNoLongerHasSaysSo() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try #require(model.store)
    let paper = try #require(model.saved.first { $0.kind == .paper })
    try await store.setSaved(false, id: paper.id)
    try await store.cleanup(now: Date().addingTimeInterval(90 * 86_400))
    var asked = 0
    model.chooseFile = { _ in asked += 1; return nil }
    await model.export(paper).value
    #expect(asked == 0)
    #expect(model.errorText?.hasPrefix("Could not export this: it is no longer stored") == true)
    #expect(!model.saved.contains { $0.id == paper.id })
}

@MainActor @Test func eExportsTheSelectedRowOnSavedOnly() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    var names: [String] = []
    model.chooseFile = { names.append($0); return nil }
    for tab in [AiNewsBar.Tab.news, .papers, .github] {
        model.select(tab)
        #expect(model.handle(key: .downArrow, characters: "") && model.cursorID != nil)
        #expect(!model.handle(key: KeyEquivalent("e"), characters: "e"))
    }
    model.select(AiNewsBar.Tab.saved)
    // No row selected: nothing to export.
    _ = model.handle(key: KeyEquivalent("e"), characters: "e")
    #expect(model.handle(key: .downArrow, characters: ""))
    #expect(model.handle(key: KeyEquivalent("e"), characters: "e"))
    try await until { !names.isEmpty }
    #expect(names == [Markdown.fileName(try #require(model.entries.first).item.title)])
}

/// Only rows on Saved have the export button.
@MainActor @Test(arguments: AiNewsBar.Tab.allCases) func onlySavedRowsHaveTheExportButton(tab: AiNewsBar.Tab) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.pose(tab: tab, period: .monthly)
    Row.made = []
    ExportButton.made = []
    let host = NSHostingView(rootView: RootView().environmentObject(model))
    host.frame = CGRect(origin: .zero, size: Layout.popover)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    #expect(!Row.made.isEmpty)
    #expect(ExportButton.made.isEmpty == (tab != .saved))
}

// MARK: Search

/// A demo model with a few items of its own to search for, in memory like any other row.
@MainActor private func searchModel() async throws -> AppModel {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    func item(_ key: String, _ kind: Kind, _ source: String, _ title: String, summary: String? = nil, score: Int, extra: [String: String] = [:]) -> Item {
        let url = "https://example.com/\(key)"
        return Item(id: Item.makeID(canonicalKey: url), kind: kind, source: source, title: title, url: url,
                    summary: summary, publishedAt: Date(), score: score, extra: extra)
    }
    try await #require(model.store).upsert([
        item("a", .news, "mit_tech_review", "Café Zürich opens", score: 1),
        item("b", .paper, "hf_papers", "Zürich maps, naïvely", summary: "about quokkas", score: 1),
    ])
    await model.reload(animated: false)
    return model
}

/// The text is looked for in the title, whatever the case and the accents, in a news row's
/// source name and in a repository's description, on the tab's rows in memory.
@MainActor @Test func searchFiltersTheRowsInMemory() async throws {
    let model = try await searchModel()
    let all = model.entries.map(\.id)
    model.openSearch()
    // Open but empty: every row.
    #expect(model.entries.map(\.id) == all)
    for text in ["cafe zurich", "CAFÉ", "  Zürich "] {
        model.search = text
        #expect(model.entries.map(\.item.title) == ["Café Zürich opens"], "\(text)")
    }
    // The source's display name, not its id.
    model.search = "technology rev"
    #expect(!model.entries.isEmpty && model.entries.allSatisfy { $0.item.source == "mit_tech_review" })
    model.search = "mit_tech"
    #expect(model.entries.isEmpty)

    // Changing the tab keeps the text. A paper's abstract is not searched, and neither is the
    // one source all papers share, which no row shows.
    model.search = "zurich"
    model.select(Tab.papers)
    #expect(model.search == "zurich" && model.entries.map(\.item.title) == ["Zürich maps, naïvely"])
    for text in ["quokkas", "hugging face papers"] {
        model.search = text
        #expect(model.entries.isEmpty, "\(text)")
    }

    // A repository's description.
    model.search = nil
    model.select(Tab.github)
    let repo = try #require(model.entries.last { $0.item.summary?.isEmpty == false })
    model.search = String(try #require(repo.item.summary).uppercased().prefix(24))
    #expect(model.entries.map(\.id).contains(repo.id) && model.entries.count < 5)
}

/// A row keeps the rank it has in the full list.
@MainActor @Test(arguments: [AiNewsBar.Tab.papers, .github]) func searchKeepsTheRank(tab: AiNewsBar.Tab) async throws {
    let model = try await searchModel()
    model.select(tab)
    let last = try #require(model.entries.last)
    #expect(last.rank == model.entries.count && model.entries.count > 1)
    model.search = last.item.title
    #expect(model.entries.map(\.id) == [last.id] && model.entries.first?.rank == last.rank)
}

/// Saved is searched across its sections: a section without a match has no header, the
/// header counts the rows under it, and the keyboard walks only what is shown.
@MainActor @Test func searchFiltersSavedAcrossItsSections() async throws {
    let model = try await searchModel()
    let zurich = [try #require((model.news[.daily] ?? []).first { $0.item.title.hasPrefix("Café") }?.item),
                  try #require((model.papers[.daily] ?? []).first { $0.title.hasPrefix("Zürich") })]
    for item in zurich { await model.togglePin(item).value }
    model.select(Tab.saved)
    #expect(model.savedSections.count == 3)
    model.search = "zurich"
    #expect(model.lines.map(\.id) == ["header-News", zurich[0].id, "header-Papers", zurich[1].id])
    #expect(model.savedSections.map(\.items.count) == [1, 1])
    for id in [zurich[0].id, zurich[1].id, zurich[1].id] {
        #expect(model.handle(key: .downArrow, characters: ""))
        #expect(model.cursorID == id)
    }
}

@MainActor @Test func noMatchIsOnePlainLine() async throws {
    let model = try await searchModel()
    for tab in AiNewsBar.Tab.allCases {
        model.select(tab)
        model.search = " qqzz "
        #expect(model.lines.isEmpty && model.emptyText == "No matches for \"qqzz\".")
    }
    // A tab whose sources are off says that instead: it is why nothing is there.
    await model.setEnabled(false, source: "github_trending")
    model.select(Tab.github)
    #expect(model.emptyText.hasPrefix("GitHub is off."))
}

/// `/` opens the search; while its field has the keyboard, every other key is the field's
/// but up, down, return and escape. The field's focus gone, the shortcuts are back.
@MainActor @Test func typingInTheSearchFieldTriggersNoShortcut() async throws {
    let model = try await searchModel()
    #expect(model.handle(key: .downArrow, characters: ""))
    let cursor = try #require(model.cursorID)
    let saved = model.savedIDs
    func press(_ characters: String) -> Bool { model.handle(key: KeyEquivalent(characters.first!), characters: characters) }

    #expect(press("/"))
    #expect(model.search == "" && model.searchFocused)
    for tab in AiNewsBar.Tab.allCases {
        model.select(tab)
        for key in ["p", "r", "d", "w", "m", "e", "c", "h", "1", "2", "3", "4", "/", " "] { #expect(!press(key), "\(key)") }
        // The caret's keys.
        #expect(!model.handle(key: .leftArrow, characters: "") && !model.handle(key: .rightArrow, characters: ""))
        #expect(model.tab == tab)
    }
    #expect(model.savedIDs == saved && model.period == .weekly && model.savedKind == .saved)
    #expect(!model.refreshing && model.expanded.isEmpty && model.search == "")

    // Up and down still walk the rows.
    model.select(Tab.news)
    #expect(model.handle(key: .downArrow, characters: "") && model.cursorID == cursor)
    // Clicked away: the text stays and the shortcuts work again.
    model.searchFocused = false
    #expect(press("d") && model.period == .daily && model.search == "")
}

/// Escape clears and closes the search, then folds, then clears the topic filter, then is
/// the popover's. Closing the popover clears the search.
@MainActor @Test func escapeClosesTheSearchFirst() async throws {
    let model = try await searchModel()
    model.select(Tab.papers)
    await model.setTopics([.llm, .agents])
    model.toggleExpanded(try #require(model.entries.first).id)
    model.openSearch()
    model.search = "a"
    #expect(model.handle(key: .escape, characters: ""))
    #expect(model.search == nil && !model.searchFocused && !model.expanded.isEmpty)
    #expect(model.handle(key: .escape, characters: ""))
    #expect(model.expanded.isEmpty && !model.topics.isEmpty)
    #expect(model.handle(key: .escape, characters: ""))
    try await until { model.topics.isEmpty }
    #expect(!model.handle(key: .escape, characters: ""))

    model.frozenTime = nil
    model.opened()
    model.openSearch()
    model.search = "a"
    model.closed()
    #expect(model.search == nil && !model.searchFocused)
}

/// The popover's content in a window that is never put on screen.
@MainActor private func offscreen(_ model: AppModel) -> (window: NSWindow, host: NSView) { offscreen(model, in: NSWindow.self) }

@MainActor private func offscreen<Window: NSWindow>(_ model: AppModel, in _: Window.Type) -> (window: Window, host: NSView) {
    let host = NSHostingView(rootView: RootView().environmentObject(model))
    host.frame = CGRect(origin: .zero, size: Layout.popover)
    let window = Window(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    return (window, host)
}

@MainActor private func scrollView(in view: NSView) -> NSScrollView? {
    (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
}

@MainActor private func textField(in view: NSView) -> NSTextField? {
    (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(textField).first
}

@MainActor private func keyDown(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow, repeats: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                  context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
}

/// One at a time: SwiftUI moves its focus between two windows of one process that both hold a
/// focused field, or say they are the key window. The app has one such window.
@MainActor @Suite(.serialized) struct SearchFieldTests {
    /// Both ways a key reaches the model, with real key events and the real field: the app
    /// delegate's monitor, which sees an event first, then the window, whose root view has
    /// `onKeyPress`. Letters land in the field; the monitor takes up, down, return and escape
    /// from it, and Command-F opens the search from anywhere.
    @Test func keysInTheRealSearchFieldType() async throws {
        _ = NSApplication.shared
        let model = try await searchModel()
        model.pose(tab: .news)
        let (window, host) = offscreen(model)
        func send(_ event: NSEvent) -> Bool {
            if AppDelegate.takes(event, in: window, model) { return true }
            window.sendEvent(event)
            return false
        }
        #expect(textField(in: host) == nil)
        #expect(send(try keyDown("f", .command, in: window)))
        #expect(model.search == "" && model.searchFocused)
        try await until { host.layoutSubtreeIfNeeded(); return textField(in: host) != nil }
        let field = try #require(textField(in: host))
        // It takes the keyboard by itself.
        try await until { field.currentEditor() != nil && window.firstResponder is NSText }

        let saved = model.savedIDs
        for key in ["p", "r", "d", "w", "m", "e", "c", "h", "1", "4", "/", " ", "x"] { #expect(!send(try keyDown(key, in: window)), "\(key)") }
        try await until { model.search == "prdwmech14/ x" }
        #expect(model.savedIDs == saved && model.period == .weekly && model.tab == .news && !model.refreshing)
        // Command-Z is the field's own undo, and the list follows the text it leaves. With
        // nothing left to undo it does nothing.
        for _ in 0..<2 {
            #expect(send(try keyDown("z", .command, in: window)))
            try await until { model.search == "" && field.currentEditor()?.string == "" }
        }
        #expect(model.searchFocused)
        #expect(!send(try keyDown("q", in: window)))
        try await until { model.search == "q" }

        model.search = ""
        #expect(send(try keyDown("\u{F701}", code: 125, .function, in: window)))
        #expect(model.cursorID == model.entries.first?.id)
        #expect(send(try keyDown("\u{1B}", code: 53, in: window)))
        #expect(model.search == nil)
        try await until { host.layoutSubtreeIfNeeded(); return textField(in: host) == nil }
        // The field went without reopening the search, and the shortcuts are back.
        #expect(model.search == nil && !model.searchFocused)
        #expect(send(try keyDown("d", in: window)) || model.period == .daily)
        #expect(model.period == .daily)
    }

    /// The field paints no ground of its own: every bezel the system has for a text field is
    /// opaque (near-black in dark), a box on the popover's glass. Neither does its editor.
    @Test func theFieldHasNoOpaqueBox() async throws {
        _ = NSApplication.shared
        let model = try await searchModel()
        model.pose(tab: .news)
        let (window, host) = offscreen(model)
        model.openSearch()
        try await until { host.layoutSubtreeIfNeeded(); return textField(in: host)?.currentEditor() != nil }
        let field = try #require(textField(in: host))
        #expect(!field.isBezeled && !field.isBordered && !field.drawsBackground)
        #expect((window.firstResponder as? NSTextView)?.drawsBackground == false)
    }

    /// Walking far down the list scrolls to the row and leaves the field, scrolled away by
    /// then, the keyboard: typing on must not become shortcuts.
    @Test func theFieldKeepsTheKeyboardWhileTheListScrolls() async throws {
        _ = NSApplication.shared
        let model = AppModel(demo: true)
        model.frozenTime = 1000
        await model.start()
        model.pose(tab: .papers, period: .monthly)
        let (window, host) = offscreen(model)
        model.openSearch()
        try await until { host.layoutSubtreeIfNeeded(); return textField(in: host)?.currentEditor() != nil }
        #expect(model.handle(key: .upArrow, characters: "") && model.cursorID == model.entries.last?.id)
        try await until { host.layoutSubtreeIfNeeded(); return (scrollView(in: host)?.contentView.bounds.minY ?? 0) > Layout.popover.height }
        try await Task.sleep(for: .milliseconds(300))
        #expect(textField(in: host)?.currentEditor() != nil && window.firstResponder is NSText && model.searchFocused)
    }

    /// With the real rows: the pointer's row reaches the model, and H hides row after row under a
    /// pointer that does not move, each time the one that slid under it. Off the rows, nothing.
    @Test func hHidesRowAfterRowUnderAStillPointer() async throws {
        _ = NSApplication.shared
        let model = AppModel(demo: true)
        model.frozenTime = 1000
        await model.start()
        model.pose(tab: .github)
        for item in model.entries.map(\.item) where model.isSaved(item) { await model.togglePin(item).value }
        let (window, host) = offscreen(model, in: PointerWindow.self)
        for hidden in 1...3 {
            let first = try #require(model.entries.first).id
            try await until { host.layoutSubtreeIfNeeded(); return model.hoverID == first }
            try #require(model.hoverID == first && model.cursorID == nil)
            // As the app does: the monitor sees a key first, then the window.
            let h = try keyDown("h", in: window)
            if !AppDelegate.takes(h, in: window, model) { window.sendEvent(h) }
            try await until { model.hiddenCount == hidden }
            #expect(!model.entries.contains { $0.id == first })
        }
        // The header bar.
        try window.move(to: NSPoint(x: 60, y: 612))
        try await until { model.hoverID == nil }
        #expect(model.hoverID == nil)
    }
}

// MARK: The list's scroller

/// The list has overlay scrollers (no track down its edge, the full width for the rows)
/// whatever "Show scroll bars" says, also after AppKit puts the system's kind back, which it
/// does when that setting changes or a mouse comes. The settings window keeps the system's.
@MainActor @Test func theListsScrollerIsAlwaysTheOverlayKind() async throws {
    _ = NSApplication.shared
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.pose(tab: .papers, period: .monthly)
    let (shown, host) = offscreen(model)
    let list = try #require(scrollView(in: host))
    #expect(list.window === shown)
    for _ in 0..<2 {
        try await until { list.scrollerStyle == .overlay }
        host.layoutSubtreeIfNeeded()
        #expect(list.scrollerStyle == .overlay && list.verticalScroller?.scrollerStyle == .overlay)
        #expect(list.contentView.frame.width == Layout.popover.width && list.hasVerticalScroller)
        list.scrollerStyle = .legacy
    }
    model.select(Tab.saved)
    try await until { list.scrollerStyle == .overlay }
    #expect(scrollView(in: host) === list)

    let settings = NSHostingView(rootView: SettingsView().environmentObject(model))
    settings.frame = CGRect(x: 0, y: 0, width: 480, height: 640)
    let window = NSWindow(contentRect: settings.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = settings
    settings.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    #expect(try #require(scrollView(in: settings)).scrollerStyle == NSScroller.preferredScrollerStyle)
}

// MARK: The row under the pointer

/// P, C, H, E and space act on the row chosen with the arrows, else on the row under the
/// pointer, else on nothing.
@MainActor @Test(arguments: ["p", "c", "h", "e", " "], [(hover: true, keyboard: false), (false, true), (true, true), (false, false)])
func theLettersActOnTheKeyboardsRowThenThePointers(key: String, chosen: (hover: Bool, keyboard: Bool)) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var copied: [String] = [], exported: [String] = []
    model.copy = { copied.append($0) }
    model.chooseFile = { exported.append($0); return nil }
    model.select(key == "e" ? Tab.saved : .papers)
    let rows = model.entries.filter { key == "e" || !model.isSaved($0.item) }
    let pointed = try #require(rows.first), walked = try #require(rows.dropFirst().first)
    #expect(pointed.unfolds && walked.unfolds)
    if chosen.hover { model.hoverID = pointed.id }
    if chosen.keyboard { model.cursorID = walked.id }
    let expected = chosen.keyboard ? walked : chosen.hover ? pointed : nil
    let saved = model.savedIDs

    _ = model.handle(key: KeyEquivalent(Character(key)), characters: key)
    // H and E finish in a task.
    if expected != nil, key == "h" { try await until { model.hiddenCount == 1 } }
    if expected != nil, key == "e" { try await until { !exported.isEmpty } }
    if expected == nil { try await Task.sleep(for: .milliseconds(100)) }
    #expect(model.savedIDs == (key == "p" ? saved.union([expected?.id].compactMap { $0 }) : saved))
    #expect(copied == (key == "c" ? [expected?.item.url].compactMap { $0 } : []))
    #expect(exported == (key == "e" ? [expected.map { Markdown.fileName($0.item.title) }].compactMap { $0 } : []))
    #expect(model.expanded == (key == " " ? Set([expected?.id].compactMap { $0 }) : []))
    #expect(rows.filter { row in !model.entries.contains { $0.id == row.id } }.map(\.id) == (key == "h" ? [expected?.id].compactMap { $0 } : []))
}

/// A row the pointer was over that is not in the list any more is nothing.
@MainActor @Test func aRowNoLongerListedIsNotUnderThePointer() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var copied: [String] = []
    model.copy = { copied.append($0) }
    model.hoverID = try #require(model.entries.first).id
    model.select(Tab.github)
    _ = model.handle(key: KeyEquivalent("c"), characters: "c")
    #expect(copied.isEmpty && model.notice == nil)
}

/// A window that is never put on screen but tells SwiftUI it is, with a pointer of its own,
/// so hover works as in the open popover. The pointer starts over the list's first row: a
/// made-up mouseEntered does not bring it in.
private final class PointerWindow: NSWindow {
    var pointer = NSPoint(x: 200, y: 530)
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }

    /// What the content's tracking area hears; `sendEvent` does not pass a made-up move on.
    func move(to point: NSPoint) throws {
        pointer = point
        contentView?.mouseMoved(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
    }
}

// MARK: Copy and the row menu

/// C copies the url return opens, through the model's closure (never the real pasteboard),
/// and says so for a moment. Nothing selected, or a url that is not a web url: nothing.
@MainActor @Test func cCopiesTheSelectedRowsLink() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var copied: [String] = []
    model.copy = { copied.append($0) }
    // On screen: a notice goes by itself only then.
    model.pose(tab: .news)
    _ = model.handle(key: KeyEquivalent("c"), characters: "c")
    #expect(copied.isEmpty && model.notice == nil)

    for tab in AiNewsBar.Tab.allCases {
        model.select(tab)
        #expect(model.handle(key: .downArrow, characters: ""))
        #expect(model.handle(key: KeyEquivalent("c"), characters: "c"))
        #expect(copied.last == model.entries.first?.item.url && model.notice == "Link copied")
    }
    #expect(copied.count == 4)
    // Brief: it goes by itself, and only itself.
    try await until { model.notice == nil }
    model.copyLink(try #require(model.entries.first).item)
    model.notice = "Exported a.md"
    try await Task.sleep(for: .seconds(2.5))
    #expect(model.notice == "Exported a.md")

    copied = []
    model.notice = nil
    for bad in ["file:///Applications/Calculator.app", "x-myapp://run?cmd=1", "https://", ""] {
        model.copyLink(Item(id: "x", kind: .news, source: "openai", title: "t", url: bad, publishedAt: .now))
    }
    #expect(copied.isEmpty && model.notice == nil)
}

/// Copy as Markdown is the text of the export, the story's other sources included.
@MainActor @Test func copyAsMarkdownIsTheExportsText() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    var copied: [String] = []
    model.copy = { copied.append($0) }
    let story = try #require((model.news[.monthly] ?? []).first { !$0.others.isEmpty })
    await model.copyMarkdown(story.item).value
    #expect(model.notice == "Copied as Markdown" && copied.count == 1)
    let url = folder.appending(path: "a.md")
    model.chooseFile = { _ in url }
    await model.export(story.item).value
    #expect(try String(contentsOf: url, encoding: .utf8) == copied.first)
    #expect(copied.first?.contains("Other sources:") == true)

    // Gone from the store: nothing is copied, and a notice says why.
    let paper = try #require((model.papers[.monthly] ?? []).first { !model.isSaved($0) })
    try await #require(model.store).cleanup(now: Date().addingTimeInterval(90 * 86_400))
    await model.copyMarkdown(paper).value
    #expect(copied.count == 1 && model.errorText?.hasPrefix("Could not copy this: it is no longer stored") == true)
}

/// The menu a right click in the offscreen popover gives, found as AppKit finds it
/// (`NSView.rightMouseDown`): the view under the pointer first, then up the responder chain.
@MainActor private func rowMenu(_ model: AppModel, y: CGFloat) throws -> NSMenu? {
    try rowMenu(in: offscreen(model).window, y: y)
}

@MainActor private func rowMenu(in window: NSWindow, y: CGFloat) throws -> NSMenu? {
    let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 200, y: y), modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    var responder: NSResponder? = window.contentView?.superview?.hitTest(event.locationInWindow)
    while let view = responder as? NSView {
        if let menu = view.menu(for: event) { return menu }
        responder = view.nextResponder
    }
    return nil
}

/// The menu acts on the row that was clicked: down the list, each row's Copy link gives that
/// row's url, in the list's order, whatever the keyboard has chosen.
@MainActor @Test func theRowMenuActsOnTheClickedRow() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var copied: [String] = []
    model.copy = { if copied.last != $0 { copied.append($0) } }
    model.pose(tab: .github, cursor: model.repos[.weekly]?.last?.id)
    let window = offscreen(model).window
    for y in stride(from: 540.0, to: 90, by: -20) {
        let menu = try #require(try rowMenu(in: window, y: y))
        #expect(menu.items.first?.title == "Open")
        menu.performActionForItem(at: 1)
    }
    #expect(copied.count > 3 && copied == model.entries.prefix(copied.count).map(\.item.url))
}

/// A right click on a row gives the row's menu, elsewhere the gear's. Only Saved exports.
@MainActor @Test func aRowHasItsOwnMenu() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var copied: [String] = []
    model.copy = { copied.append($0) }
    func titles(_ menu: NSMenu?) -> [String] { (menu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title) }
    let always = ["Open", "Copy link", "Copy as Markdown"]

    model.pose(tab: .papers)
    let menu = try #require(try rowMenu(model, y: 400))
    #expect(titles(menu) == always + ["Pin", "Hide"])
    #expect(menu.items.last?.isEnabled == true)
    menu.performActionForItem(at: 1)
    #expect(copied.count == 1 && model.entries.contains { $0.item.url == copied.first })
    model.pose(tab: .saved)
    #expect(titles(try rowMenu(model, y: 400)) == always + ["Unpin", "Export as Markdown…"])
    // A pinned row cannot be hidden: the item is there, disabled.
    for entry in model.entries { await model.togglePin(entry.item).value }
    model.pose(tab: .papers)
    for entry in model.entries { await model.togglePin(entry.item).value }
    let pinned = try #require(try rowMenu(model, y: 400))
    #expect(titles(pinned) == always + ["Unpin", "Hide"] && pinned.items.last?.isEnabled == false)
    // The header bar.
    #expect(titles(try rowMenu(model, y: 620)).last == "Quit AiNews")
}

// MARK: Hide

/// H hides the selected row on News, Papers and GitHub, the next row is selected, and the
/// notice offers Undo. Not on Saved, not for a pinned row, and not again while H is held.
@MainActor @Test(arguments: [AiNewsBar.Tab.news, .papers, .github]) func hHidesTheSelectedRow(tab: AiNewsBar.Tab) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let store = try #require(model.store)
    let h = KeyEquivalent("h")
    model.select(tab)
    for item in model.entries.prefix(3).map(\.item) where model.isSaved(item) { await model.togglePin(item).value }
    let rows = model.entries.map(\.id)
    #expect(rows.count > 3)
    // No row selected: nothing to hide.
    _ = model.handle(key: h, characters: "h")
    model.cursorID = rows[1]
    // A repeat of a held key hides nothing: the next row is selected after each.
    _ = model.handle(key: h, characters: "h", repeats: true)
    #expect(model.cursorID == rows[1])
    #expect(model.handle(key: h, characters: "h"))
    #expect(model.cursorID == rows[2])
    try await until { model.notice == "Hidden" }
    #expect(!model.entries.contains { $0.id == rows[1] } && model.hiddenCount == 1)
    #expect(try await store.item(id: rows[1]) != nil)

    // Undo brings it back where it was.
    #expect(model.hiddenID == rows[1])
    await model.undoHide().value
    #expect(model.entries.map(\.id) == rows && model.notice == nil && model.hiddenID == nil && model.hiddenCount == 0)

    // Pinned: H does nothing until it is unpinned.
    let pinned = try #require(model.entries.first).item
    await model.togglePin(pinned).value
    model.cursorID = pinned.id
    _ = model.handle(key: h, characters: "h")
    await model.hide(pinned).value
    #expect(model.hiddenCount == 0 && model.entries.contains { $0.id == pinned.id } && model.notice == nil)
    model.select(Tab.saved)
    #expect(model.handle(key: .downArrow, characters: ""))
    #expect(!model.handle(key: h, characters: "h"))
    #expect(try await store.hiddenCount() == 0)
}

/// From another source of an unfolded story, H hides the story: its row is what goes. Show
/// all again (Settings) brings back everything. Another notice takes the Undo with it.
@MainActor @Test func hidingAnotherSourceHidesTheStoryAndShowAllBringsItBack() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let rows = model.entries.map(\.id)
    let story = try #require(model.entries.first { !$0.others.isEmpty && !model.isSaved($0.item) })
    model.toggleExpanded(story.id)
    model.cursorID = story.others[0].id
    #expect(model.handle(key: KeyEquivalent("h"), characters: "h"))
    try await until { model.hiddenCount == 1 }
    #expect(!model.entries.contains { $0.id == story.id || story.others.map(\.id).contains($0.id) })
    #expect(model.hiddenID == story.id)

    model.notice = "Exported a.md"
    #expect(model.hiddenID == nil)
    model.select(Tab.papers)
    await model.hide(try #require(model.entries.first { !model.isSaved($0.item) }).item).value
    #expect(model.hiddenCount == 2)
    await model.showHiddenAgain()
    #expect(model.hiddenCount == 0 && model.notice == nil)
    model.select(Tab.news)
    #expect(model.entries.map(\.id) == rows)
}

/// The store no longer has the row (a cleanup removed it): as for a pin, a notice says so.
@MainActor @Test func hidingARowTheStoreNoLongerHasSaysSo() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    let paper = try #require((model.papers[.monthly] ?? []).first { !model.isSaved($0) })
    try await #require(model.store).cleanup(now: Date().addingTimeInterval(90 * 86_400))
    await model.hide(paper).value
    #expect(model.errorText?.hasPrefix("Could not hide this: it is no longer stored") == true && model.notice == nil)
}

/// Command-Z in the popover undoes the last hide of this session, also after its notice is
/// gone, then the one before it. Nothing to undo: nothing happens. While the search field has
/// the keyboard it is the field's.
@MainActor @Test func commandZUndoesTheLastHide() async throws {
    _ = NSApplication.shared
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.pose(tab: .github)
    for item in model.entries.map(\.item) where model.isSaved(item) { await model.togglePin(item).value }
    let window = offscreen(model).window
    let z = try keyDown("z", .command, in: window)
    let rows = model.entries.map(\.id)
    // Nothing hidden yet.
    #expect(AppDelegate.takes(z, in: window, model))
    await model.undoHide().value
    #expect(model.entries.map(\.id) == rows && model.errorText == nil && model.notice == nil)

    for id in rows.prefix(3) { await model.hide(try #require(model.entries.first { $0.id == id }).item).value }
    #expect(model.hiddenItems.map(\.id) == rows.prefix(3).reversed() && model.hiddenCount == 3)
    model.notice = nil
    // Typing: it is the field's.
    model.openSearch()
    _ = AppDelegate.takes(z, in: window, model)
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.hiddenCount == 3)
    model.search = nil
    #expect(AppDelegate.takes(z, in: window, model))
    try await until { model.hiddenCount == 2 }
    #expect(model.hiddenItems.map(\.id) == [rows[1], rows[0]] && model.entries.contains { $0.id == rows[2] })

    // Shown again in Settings: not Command-Z's any more.
    await model.showAgain(rows[1])
    #expect(AppDelegate.takes(z, in: window, model))
    try await until { model.hiddenCount == 0 }
    #expect(model.entries.map(\.id) == rows)

    // At once after H, and twice in a row: each waits for what came before it.
    for id in rows.prefix(2) { model.hide(try #require(model.entries.first { $0.id == id }).item) }
    model.undoHide()
    await model.undoHide().value
    #expect(model.hiddenCount == 0 && model.entries.map(\.id) == rows)
    #expect(try await #require(model.store).hiddenCount() == 0)
}

/// Settings brings back one hidden thing, a story with all its sources, and the lists follow at
/// once, the popover open or closed. The notice goes with the one it is about only.
@MainActor @Test(arguments: [true, false]) func settingsShowsOneHiddenThingAgain(open: Bool) async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    if open { model.opened() }
    let rows = model.entries.map(\.id)
    let story = try #require(model.entries.first { !$0.others.isEmpty && !model.isSaved($0.item) })
    let other = try #require(model.entries.first { $0.id != story.id && !model.isSaved($0.item) })
    await model.hide(story.item).value
    await model.hide(other.item).value
    // A story is one row, by its title; the second line is the source's name.
    #expect(model.hiddenItems.map(\.title) == [other.item.title, story.item.title])
    await model.showAgain(story.id)
    #expect(model.entries.map(\.id) == rows.filter { $0 != other.id })
    #expect(model.entries.first { $0.id == story.id }?.others.count == story.others.count)
    #expect(model.hiddenItems.map(\.id) == [other.id] && model.hiddenCount == 1 && model.notice == "Hidden")
    await model.showAgain(other.id)
    #expect(model.entries.map(\.id) == rows && model.hiddenItems.isEmpty && model.notice == nil)
}

@MainActor @Test func hiddenThingsNoLongerStoredAreOneLine() {
    #expect(SettingsView.notListed(0, more: true) == nil)
    #expect(SettingsView.notListed(1, more: true) == "1 more is no longer in the lists and stays hidden.")
    #expect(SettingsView.notListed(3, more: true) == "3 more are no longer in the lists and stay hidden.")
    #expect(SettingsView.notListed(3, more: false) == "3 are no longer in the lists and stay hidden.")
}

// MARK: Notice

/// Good news goes by itself, later with an Undo; an error stays until dismissed, and Undo
/// stays while VoiceOver is on.
@Test func howLongANoticeStaysGoesByItsKind() {
    for voiceOver in [false, true] {
        #expect(NoticeKind.done.seconds(voiceOver: voiceOver) == 2)
        #expect(NoticeKind.error.seconds(voiceOver: voiceOver) == nil)
        #expect(NoticeKind.hidden.seconds(voiceOver: voiceOver) == (voiceOver ? nil : 5))
    }
}

/// How many of the recorded waits are over.
@MainActor private final class Ended { var count = 0 }

/// The notice's time: 2 seconds, 5 with Undo; started over once the pointer has left it and by
/// the next notice; not running while the popover is closed, so the news of an export waits
/// for the next open. Each wait is recorded instead of waited out, and ended by hand.
@MainActor @Test func theNoticesTimeRunsWhileItCanBeRead() async throws {
    let (model, folder) = try await savedModel()
    defer { try? FileManager.default.removeItem(at: folder) }
    var waits: [TimeInterval] = []
    let ended = Ended()
    model.pause = { seconds in
        waits.append(seconds)
        let wait = waits.count
        while ended.count < wait, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
    model.voiceOver = { false }
    let item = try #require((model.papers[.weekly] ?? []).first { !model.isSaved($0) })

    // The save panel closed the popover.
    let url = folder.appending(path: "a.md")
    model.chooseFile = { _ in url }
    await model.export(try #require(model.saved.first)).value
    try await Task.sleep(for: .milliseconds(50))
    #expect(model.notice == "Exported a.md" && model.noticeKind == .done && waits.isEmpty)
    model.opened()
    try await until { waits == [2] }
    ended.count = 1
    try await until { model.notice == nil }

    await model.hide(item).value
    #expect(model.notice == "Hidden" && model.noticeKind == .hidden)
    try await until { waits == [2, 5] }
    // Under the pointer it stays, whatever the time; once left, the time starts over.
    model.noticeHovered = true
    ended.count = 2
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.notice == "Hidden" && waits == [2, 5])
    model.noticeHovered = false
    try await until { waits == [2, 5, 5] }
    // The next notice has its own time.
    model.copyLink(item)
    #expect(model.noticeKind == .done)
    try await until { waits == [2, 5, 5, 2] }
    ended.count = 3
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.notice == "Link copied")
    // An error covers it and stays when it goes.
    model.errorText = "Could not."
    #expect(model.noticeKind == .error)
    ended.count = 4
    try await until { model.notice == nil }
    #expect(model.errorText == "Could not." && waits.count == 4)
    model.errorText = nil

    // With VoiceOver Undo does not run away.
    model.voiceOver = { true }
    await model.undoHide().value
    await model.hide(item).value
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.notice == "Hidden" && waits.count == 4)
}

/// VoiceOver hears a notice once, when it is on screen.
@MainActor @Test func aNoticeIsAnnouncedOnce() async throws {
    _ = NSApplication.shared
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    var heard: [String] = []
    model.announce = { heard.append($0) }
    model.voiceOver = { true }
    model.errorText = "Could not."
    let (window, host) = offscreen(model)
    try await Task.sleep(for: .milliseconds(100))
    #expect(heard.isEmpty && window.contentView === host)
    model.pose(tab: .papers)
    try await until { host.layoutSubtreeIfNeeded(); return heard == ["Could not."] }
    model.errorText = nil
    await model.hide(try #require(model.entries.first { !model.isSaved($0.item) }).item).value
    try await until { host.layoutSubtreeIfNeeded(); return heard.count == 2 }
    // What redraws the popover does not say it again.
    await model.reload()
    model.select(Tab.github)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(heard == ["Could not.", "Hidden"])
    // Another hide is another notice, with the same words.
    await model.hide(try #require(model.entries.first { !model.isSaved($0.item) }).item).value
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(heard == ["Could not.", "Hidden", "Hidden"])
}

/// The notice lies inside the popover, as wide as a row's highlight. It used to be laid out on
/// the header's width, which is more than the popover's, so it ran off both sides and lost its
/// corners. Its ground is opaque: the pixels are its colour, over whatever row is under it.
@MainActor @Test(arguments: [ColorScheme.light, .dark]) func theNoticeIsAsWideAsARow(scheme: ColorScheme) async throws {
    _ = NSApplication.shared
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.pose(tab: .papers)
    model.errorText = "Short"
    let (window, host) = offscreen(model)
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    try await Task.sleep(for: .milliseconds(400))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / Layout.popover.width
    let ground = try #require(NSColor((scheme == .dark ? Theme.dark : Theme.light).notice.c).usingColorSpace(.sRGB))
    // Just inside its lower edge, below the text.
    let y = Int((Layout.popover.height - 28 - Layout.rowInset - 4) * scale)
    let columns = (0..<bitmap.pixelsWide).filter { x in
        // Its numbers are sRGB, whatever space it names: converting them would shift the dark ones.
        guard let pixel = bitmap.colorAt(x: x, y: y) else { return false }
        return abs(pixel.redComponent - ground.redComponent) < 0.02 && abs(pixel.blueComponent - ground.blueComponent) < 0.02
            && pixel.alphaComponent > 0.99
    }
    let left = CGFloat(try #require(columns.first)) / scale, right = CGFloat(try #require(columns.last) + 1) / scale
    #expect(abs(left - Layout.rowInset) < 4 && abs(Layout.popover.width - Layout.rowInset - right) < 4, "\(left) to \(right)")
    // One piece: no row shows through.
    #expect(columns.count >= Int((right - left) * scale) - 2)
}
