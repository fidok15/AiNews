import AiNewsCore
import Foundation
import Testing
@testable import AiNewsBar

/// Glass has no fixed ground, so text is checked where it is hardest to read: over the
/// wallpaper that works against it (white under dark glass, black under light), and on the
/// solid ground of Reduce Transparency.
@Test func textPassesContrastOnGlassAndOnTheSolidGround() {
    for theme in [Theme.dark, .light] {
        for ground in [theme.hardestGround, theme.solid] {
            #expect(theme.ink.contrast(ground) >= 4.5)
            #expect(ground.under(theme.ink, theme.dim).contrast(ground) >= 4.5)
            for tint in Tint.all {
                let chip = ground.under(tint, theme.chipFill)
                #expect(theme.chipText(tint).contrast(chip) >= 4.5, "chip \(String(tint.value, radix: 16))")
            }
        }
        #expect(theme.onAccent.contrast(theme.accent) >= 4.5)
        #expect(theme.onCapsule.contrast(theme.capsule) >= 4.5)
    }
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
