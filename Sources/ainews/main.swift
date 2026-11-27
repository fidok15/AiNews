import AiNewsCore
import Foundation

let usage = """
    usage: ainews refresh
           ainews list papers|news|saved
           ainews save <id>
           ainews unsave <id>
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func show(_ items: [Item]) {
    if items.isEmpty { print("nothing here") }
    let day = Date.ISO8601FormatStyle().year().month().day()
    for item in items {
        let score = item.score.map { " \($0)▲" } ?? ""
        let saved = item.saved ? " [saved]" : ""
        print("\(item.id)  \(item.publishedAt.formatted(day))  \(item.source)\(score)\(saved)")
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
        // The refresh itself (fetch, upsert, cleanup, dedupe) is called from here once it exists.
        if Adapters.all.isEmpty {
            print("no adapters registered yet")
        } else {
            fail("refresh is not wired up yet")
        }
    case ("list", "papers", 2): show(try await store.papers())
    case ("list", "news", 2): show(try await store.news())
    case ("list", "saved", 2): show(try await store.saved())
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
