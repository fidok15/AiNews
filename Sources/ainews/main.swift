import AiNewsCore
import Foundation

let usage = """
    usage: ainews refresh
           ainews list papers [daily|weekly|monthly]
           ainews list news|saved
           ainews save <id>
           ainews unsave <id>
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func show(_ items: [Item], store: Store) async throws {
    if items.isEmpty { print("nothing here") }
    // Cluster id to how many stored items share it.
    let clustered = try await store.items(since: .distantPast).compactMap(\.clusterID)
    let clusterSizes = Dictionary(clustered.map { ($0, 1) }, uniquingKeysWith: +)
    let day = Date.ISO8601FormatStyle().year().month().day()
    for item in items {
        let score = item.score.map { " \($0)▲" } ?? ""
        let saved = item.saved ? " [saved]" : ""
        let others = (item.clusterID.flatMap { clusterSizes[$0] } ?? 1) - 1
        let similar = others > 0 ? " [+\(others) similar]" : ""
        print("\(item.id)  \(item.publishedAt.formatted(day))  \(item.source)\(score)\(saved)\(similar)")
        print("    \(item.title)")
        print("    \(item.url)")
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
        print("removed \(summary.removed) old items")
    case ("list", "papers"?, 2), ("list", "papers"?, 3):
        guard let period = args.count == 2 ? .weekly : PaperPeriod(rawValue: args[2]) else { fail(usage) }
        try await show(store.papers(period: period), store: store)
    case ("list", let view?, 2) where ["news", "saved"].contains(view):
        try await show(view == "news" ? store.news() : store.saved(), store: store)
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
