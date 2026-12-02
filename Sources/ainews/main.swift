import AiNewsCore
import Foundation
import Synchronization

// AINEWS_DB points the CLI at another database file, for trying things out.
let databasePath = ProcessInfo.processInfo.environment["AINEWS_DB"] ?? Store.defaultPath

let help = """
    AiNews \(Constants.version): a menu bar app with what is important in AI right now:
    the most upvoted papers, posts from the big AI companies and research labs, AI
    coverage from the tech press, analysis newsletters, the AI stories on Hacker News
    and Lobsters, and the repositories trending on GitHub.

    Usage: ainews [command]

      start, or no command    start the menu bar app
      quit                    stop the menu bar app
      refresh                 fetch every source that is on now
      list news [period]      the top AI stories
      list papers [period] [label]
                              the \(Constants.paperListLimit) most upvoted papers, optionally on one label
      list repos [period]     at most \(Constants.repoListLimit(.daily)), \(Constants.repoListLimit(.weekly)) or \(Constants.repoListLimit(.monthly)) trending repositories, in the ranking set
                              in the app: GitHub trending (by stars gained) or Trendshift
                              (in its own rank order)
      list saved              everything you pinned, by kind
      save <id>               pin an item (ids are in the lists)
      unsave <id>             unpin an item
      export <id>             print an item as Markdown
      export saved            print everything you pinned as one Markdown document
      update                  install the newest release
      install                 copy this AiNews.app to ~/Applications and link ainews
      version                 print the version
      help                    print this help

      period: daily, weekly (default) or monthly
      label:  \(Topic.allCases.map(\.rawValue).joined(separator: " "))

    Data: \(databasePath)
    Set AINEWS_DB to use another database file\(databasePath == Store.defaultPath ? "" : " (it is set now)").
    """

/// What went wrong, with the help after it, on stderr; exit code 1.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func show(_ items: [Item], store: Store, period: Period? = nil) async throws {
    if items.isEmpty { print("nothing here") }
    // Cluster id to how many items share it among those the lists can show: inside the
    // window (no expired saved items) and from a source that is on.
    let off = try await store.disabledSources()
    let clustered = try await store.items(since: Constants.windowStart())
        .filter { !off.contains($0.source) }.compactMap(\.clusterID)
    let clusterSizes = Dictionary(clustered.map { ($0, 1) }, uniquingKeysWith: +)
    let day = Date.ISO8601FormatStyle().year().month().day()
    for item in items {
        // A news row's score is Hacker News's points, also on a row another source owns:
        // its discussion line carries them, under its name.
        let score = item.kind == .news ? "" : item.score.map { " \($0)\(item.kind == .repo ? "★" : "▲")" } ?? ""
        // Repos lists: stars gained in the listed period, next to the total.
        let gained = period.flatMap { item.extra["stars_\($0.rawValue)"] }.map { " +\($0)★ \(period!.rawValue)" } ?? ""
        let saved = item.saved ? " [saved]" : ""
        let others = (item.clusterID.flatMap { clusterSizes[$0] } ?? 1) - 1
        let similar = others > 0 ? " [+\(others) similar]" : ""
        // Titles, links and sources are remote text: no terminal controls reach the terminal.
        print("\(item.id)  \(item.publishedAt.formatted(day))  \(printable(item.source))\(score)\(gained)\(saved)\(similar)")
        print("    \(printable(item.title))")
        if !item.topics.isEmpty { print("    \(item.topics.map(\.name).joined(separator: " · "))") }
        print("    \(printable(item.url))")
        discussionLines(item, off: off).forEach { print($0) }
    }
}

func unknown(_ id: String) -> Never {
    fail("ainews: no item with id \(id). The ids are the first column of ainews list.")
}

let args = Array(CommandLine.arguments.dropFirst())

/// A command that was not understood: say which, then the help.
func usage(_ problem: String) -> Never {
    fail("ainews: \(problem)\n\n\(help)")
}

do {
    // Commands that do not need the database come first, so they never create one.
    switch AppControl.Command(args) {
    case .start?:
        try await AppControl.start()
        exit(0)
    case .help?:
        print(help)
        exit(0)
    case .version?:
        print("ainews \(Constants.version)")
        exit(0)
    case .quit?:
        print(try await AppControl.quit() ? "AiNews has quit." : "AiNews is not running.")
        exit(0)
    case .install?:
        try await AppControl.install()
        exit(0)
    case .update?:
        try await AppControl.update()
        exit(0)
    case nil:
        break
    }

    let store = try Store(path: databasePath)

    switch (args.first, args.dropFirst().first, args.count) {
    case ("refresh", nil, 1):
        // Adapters are registered in Sources/AiNewsCore/SourceAdapter.swift (`Adapters.all`).
        // A first refresh takes about a minute: progress on stderr as each source answers,
        // so stdout stays the summary below.
        // Off, or the repository ranking that is not chosen (`RepoRanking`): not requested.
        let off = try await store.inactiveSources()
        let pending = Mutex(Adapters.all.count { !off.contains($0.source) })
        let summary: RefreshSummary
        do {
            summary = try await Refresh.run(store: store, http: URLSessionHTTPClient(), adapters: Adapters.all) { source in
            var line = "\(source.source) \(source.error == nil ? "done" : "failed")\n"
            // The arXiv lookup after the last source can take a few more seconds.
            if pending.withLock({ $0 -= 1; return $0 }) == 0, !off.contains(HFPapersAdapter().source) {
                line += "arxiv categories...\n"
            }
            FileHandle.standardError.write(Data(line.utf8))
            }
        } catch is RefreshBusy {
            // Not a failure: the other refresh (the app or another ainews) stores the same.
            // EX_TEMPFAIL, so a script can tell it from an error (1).
            FileHandle.standardError.write(Data("ainews: a refresh is already running (the app or another ainews); its results will be in the lists when it ends\n".utf8))
            exit(75)
        }
        for result in summary.sources { print("\(result.source): \(printable(result.outcome))") }
        let unchosen = try await store.repoRanking().other.source
        for source in try await store.disabledSources().subtracting([unchosen]).sorted() { print("\(source): off") }
        print("removed \(summary.removed) old items")
        if let error = summary.categoriesError { print("arxiv categories: \(printable(error))") }
    case ("list", "papers"?, 2...4):
        // A period and a label, each optional. A label is a key: `ainews list papers monthly audio`.
        var period = Period.weekly
        var topic: Topic?
        for (index, arg) in args.dropFirst(2).enumerated() {
            if index == 0, let given = Period(rawValue: arg) {
                period = given
            } else if topic == nil, let given = Topic(rawValue: arg) {
                topic = given
            } else if index == 0 {
                usage("\(arg) is not a period or a label")
            } else {
                // The help lists the labels.
                usage("unknown label: \(arg)")
            }
        }
        try await show(store.papers(period: period, topics: Set([topic].compactMap { $0 })), store: store)
    case ("list", let view?, 2...3) where ["news", "repos"].contains(view):
        guard let period = args.count == 2 ? .weekly : Period(rawValue: args[2]) else {
            usage("\(args[2]) is not a period; use daily, weekly or monthly")
        }
        if view == "news" {
            try await show(store.news(period: period).map(\.item), store: store)
        } else {
            try await show(store.repos(period: period), store: store, period: period)
        }
    case ("list", "saved"?, 2):
        // In the app's sections: News, Papers, GitHub, each most recently saved first.
        let saved = try await store.saved()
        if saved.isEmpty { print("nothing here") }
        var first = true
        for (kind, name) in Kind.sections {
            let items = saved.filter { $0.kind == kind }
            guard !items.isEmpty else { continue }
            print("\(first ? "" : "\n")\(name) (\(items.count))")
            first = false
            try await show(items, store: store)
        }
    case ("save", let id?, 2), ("unsave", let id?, 2):
        let saved = args[0] == "save"
        guard try await store.setSaved(saved, id: id) else {
            unknown(id)
        }
        print("\(saved ? "saved" : "unsaved") \(id)")
    case ("export", let what?, 2):
        let items = what == "saved" ? try await store.saved() : try await [store.item(id: what)].compactMap { $0 }
        if items.isEmpty {
            guard what == "saved" else { unknown(what) }
            FileHandle.standardError.write(Data("ainews: nothing saved\n".utf8))
            exit(0)
        }
        // Read as the app does for a saved story's other sources.
        let clusters = try await Dictionary(grouping: store.stories(Set(items.compactMap(\.clusterID)).sorted()), by: \.clusterID)
        let stories = items.map { item in
            Story(item: item, others: item.clusterID.flatMap { clusters[$0] }?.filter { $0.id != item.id } ?? [])
        }
        let off = try await store.disabledSources()
        print(what == "saved" ? Markdown.saved(stories, off: off) : Markdown.item(stories[0], off: off))
    default:
        usage("unknown command: \(args.joined(separator: " "))")
    }
} catch {
    // The app's own messages say what to do and may name paths: in full. Others in one line.
    fail("ainews: \((error as? AppControl.Failure)?.description ?? Refresh.reason(error))")
}
