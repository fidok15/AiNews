import AiNewsCore
import Foundation

let usage = """
    usage: ainews refresh
           ainews list papers [daily|weekly|monthly] [label]
           ainews list news|repos [daily|weekly|monthly]
           ainews list saved
           ainews save <id>
           ainews unsave <id>
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func show(_ items: [Item], store: Store, period: Period? = nil) async throws {
    if items.isEmpty { print("nothing here") }
    // Cluster id to how many stored items share it.
    let clustered = try await store.items(since: .distantPast).compactMap(\.clusterID)
    let clusterSizes = Dictionary(clustered.map { ($0, 1) }, uniquingKeysWith: +)
    let day = Date.ISO8601FormatStyle().year().month().day()
    for item in items {
        let score = item.score.map { " \($0)\(item.kind == .repo ? "★" : "▲")" } ?? ""
        // Repos lists: stars gained in the listed period, next to the total.
        let gained = period.flatMap { item.extra["stars_\($0.rawValue)"] }.map { " +\($0)★ \(period!.rawValue)" } ?? ""
        let saved = item.saved ? " [saved]" : ""
        let others = (item.clusterID.flatMap { clusterSizes[$0] } ?? 1) - 1
        let similar = others > 0 ? " [+\(others) similar]" : ""
        print("\(item.id)  \(item.publishedAt.formatted(day))  \(item.source)\(score)\(gained)\(saved)\(similar)")
        print("    \(item.title)")
        if !item.topics.isEmpty { print("    \(item.topics.map(\.name).joined(separator: " · "))") }
        print("    \(item.url)")
        // The discussion behind the points, also on a company post that Hacker News links to.
        if let discussion = item.extra["hn_url"], discussion != item.url {
            print("    Hacker News \(item.extra["hn_points"] ?? "?")▲ \(item.extra["hn_comments"] ?? "?") comments: \(discussion)")
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())

do {
    // AINEWS_DB points the CLI at another database file, for trying things out.
    let store = try Store(path: ProcessInfo.processInfo.environment["AINEWS_DB"] ?? Store.defaultPath)

    switch (args.first, args.dropFirst().first, args.count) {
    case ("refresh", nil, 1):
        // Adapters are registered in Sources/AiNewsCore/SourceAdapter.swift (`Adapters.all`).
        let summary = try await Refresh.run(store: store, http: URLSessionHTTPClient(), adapters: Adapters.all)
        for result in summary.sources {
            print("\(result.source): \(result.itemCount.map { "\($0) items" } ?? "failed: \(result.error ?? "")")")
        }
        for source in try await store.disabledSources().sorted() { print("\(source): off") }
        print("removed \(summary.removed) old items")
        if let error = summary.categoriesError { print("arxiv categories: failed: \(error)") }
    case ("list", "papers"?, 2...4):
        // A period and a label, each optional. A label is a key: `ainews list papers monthly audio`.
        var period = Period.weekly
        var topic: Topic?
        for (index, arg) in args.dropFirst(2).enumerated() {
            if index == 0, let given = Period(rawValue: arg) {
                period = given
            } else if topic == nil, let given = Topic(rawValue: arg) {
                topic = given
            } else {
                fail("\(usage)\nlabels: \(Topic.allCases.map(\.rawValue).joined(separator: " "))")
            }
        }
        try await show(store.papers(period: period, topic: topic), store: store)
    case ("list", let view?, 2...3) where ["news", "repos"].contains(view):
        guard let period = args.count == 2 ? .weekly : Period(rawValue: args[2]) else { fail(usage) }
        if view == "news" {
            try await show(store.news(period: period), store: store)
        } else {
            try await show(store.repos(period: period), store: store, period: period)
        }
    case ("list", "saved"?, 2):
        try await show(store.saved(), store: store)
    case ("save", let id?, 2), ("unsave", let id?, 2):
        let saved = args[0] == "save"
        guard try await store.setSaved(saved, id: id) else { fail("no item with id \(id)") }
        print("\(saved ? "saved" : "unsaved") \(id)")
    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}
