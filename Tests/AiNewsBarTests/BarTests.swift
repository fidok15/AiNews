import AppKit
import AiNewsCore
import Combine
import Foundation
import Testing
@testable import AiNewsBar

/// Text is the system's label colours on the system's glass, so its contrast is the
/// system's to keep. The chips are the colours made here: they are checked on
/// `Theme.solid`, a fixed test input standing for the ground the glass becomes under
/// Reduce Transparency and Increase Contrast. Nothing is rendered here.
@Test func chipsPassContrastOnTheSolidGround() {
    for theme in [Theme.dark, .light] {
        for tint in Tint.all {
            let chip = theme.solid.under(tint, theme.chipFill)
            #expect(theme.chipText(tint).contrast(chip) >= 4.5, "chip \(String(tint.value, radix: 16))")
        }
    }
}

@MainActor @Test func topicsFilterPapersAndClear() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()
    model.select(Tab.papers)
    let all = model.entries
    #expect(all.allSatisfy { $0.item.topics.count <= Topic.maximumLabels })
    let topic = try #require(all.flatMap(\.item.topics).first { topic in all.contains { !$0.item.topics.contains(topic) } })
    // The filtered list is the store's top of the period within the topic, ranked from 1.
    await model.filter(topic: topic)
    #expect(!model.entries.isEmpty && model.entries.allSatisfy { $0.item.topics.contains(topic) })
    #expect(model.entries.map(\.rank) == Array(1...model.entries.count))
    #expect(model.entries.map(\.id) == (try await model.store?.papers(period: .weekly, topic: topic).map(\.id)))
    // The same topic again clears the filter.
    await model.filter(topic: topic)
    #expect(model.entries.map(\.id) == all.map(\.id))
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
}

@MainActor @Test func demoModelFillsEveryTabAndPinsRoundTrip() async throws {
    let model = AppModel(demo: true)
    model.frozenTime = 1000
    await model.start()

    // The three periods differ, and none has more than ten papers or repositories.
    let papers = Period.allCases.map { model.papers[$0] ?? [] }
    let repos = Period.allCases.map { model.repos[$0] ?? [] }
    #expect(Set(papers.map { $0.map(\.id) }).count == 3)
    #expect(Set(repos.map { $0.map(\.id) }).count == 3)
    #expect((papers + repos).allSatisfy { !$0.isEmpty && $0.count <= Constants.paperListLimit })

    // A company post leads its cluster, with the community threads folded under it.
    let rows = (model.news[.weekly] ?? []).flatMap(\.rows)
    let story = try #require(rows.first { $0.item.source == "openai" })
    #expect(Set(story.others.map(\.source)) == ["hackernews", "reddit"])
    #expect(!rows.contains { $0.item.source == "reddit" && $0.item.clusterID != nil })
    let monthly = (model.news[.monthly] ?? []).flatMap(\.rows).count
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
    #expect(model.sources.count == Adapters.all.count)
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
            guard let topic = model.topic else { return }
            if papers.values.joined().contains(where: { !$0.topics.contains(topic) }) { mixed = true }
        }
    }
    // The second pick lands after 0, 1, 2... of the first reload's questions to the store:
    // each wait here is one round trip to the same actor the reload is queued on.
    for answered in 0..<14 {
        await model.filter(topic: nil)
        let picking = Task { await model.filter(topic: first) }
        await Task.yield()
        for _ in 0..<answered { _ = try await store.saved() }
        if model.topic != second { await model.filter(topic: second) }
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
    #expect(model.statusText == "\(Adapters.all.count) sources failed")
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
    let rows = Period.allCases.flatMap { (model.news[$0] ?? []).flatMap(\.rows) }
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
}

@Test func discussionsComeFromEachCommunitysKeys() throws {
    func news(_ source: String, score: Int? = nil, _ extra: [String: String]) -> Item {
        Item(id: "x", kind: .news, source: source, title: "t", url: "https://example.com", publishedAt: .now, score: score, extra: extra)
    }
    let lobsters = try #require(news("lobsters", ["lobsters_url": "https://lobste.rs/s/abc"]).discussion)
    #expect(lobsters.community == "Lobsters" && lobsters.url == "https://lobste.rs/s/abc")
    #expect(lobsters.points == nil && lobsters.comments == nil)
    #expect(news("lobsters", [:]).isCommunity)

    // A company row that both communities link to shows Hacker News, with its numbers.
    let merged = news("simon_willison", score: 420, ["hn_url": "https://news.ycombinator.com/item?id=1", "hn_comments": "77", "lobsters_url": "https://lobste.rs/s/abc"])
    let hn = try #require(merged.discussion)
    #expect(hn.community == "Hacker News" && hn.points == 420 && hn.comments == 77)
    #expect(!merged.isCommunity)
    #expect(news("openai", [:]).discussion == nil)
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
