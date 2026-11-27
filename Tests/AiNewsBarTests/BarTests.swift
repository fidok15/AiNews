import AiNewsCore
import Foundation
import Testing
@testable import AiNewsBar

@Test func textColoursPassContrastOnBothGrounds() {
    for theme in [Theme.dark, .light] {
        for colour in [theme.ink, theme.quiet, theme.brass, theme.madder] {
            #expect(colour.contrast(theme.ground) >= 4.5)
            #expect(colour.contrast(theme.surface) >= 4.5)
        }
    }
}

@Test func relaxedMarksDoNotOverlapAndStayOnThePlate() {
    let values = [640, 590, 480, 388, 310, 270, 226, 205, 164, 148]
    let k = PlateSim.scale(for: values)
    let radii = values.map { k * sqrt(CGFloat($0)) }
    var points = values.indices.map { PlateSim.seed("paper-\($0)") }
    PlateSim.relax(&points, radii: radii)
    for i in points.indices {
        #expect(points[i].x - radii[i] >= 0 && points[i].x + radii[i] <= Layout.field.width)
        #expect(points[i].y - radii[i] >= 0 && points[i].y + radii[i] <= Layout.field.height)
        for j in points.indices where j > i {
            let distance = hypot(points[i].x - points[j].x, points[i].y - points[j].y)
            #expect(distance >= radii[i] + radii[j])
        }
    }
    // Area is proportional to value.
    #expect(abs(radii[0] * radii[0] / (radii[9] * radii[9]) - 640.0 / 148.0) < 0.001)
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

    // The plate follows the tab and the period.
    model.select(Tab.papers)
    #expect(model.plateItems.map(\.id) == papers[1].map(\.id))
    model.select(Period.daily)
    #expect(model.sim.marks.map(\.item.id) == papers[0].map(\.id))
    model.select(Tab.news)
    #expect(model.plateItems.allSatisfy { $0.shape == .rules })
}
