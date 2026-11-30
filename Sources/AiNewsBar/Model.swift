import AiNewsCore
import ServiceManagement
import SwiftUI

enum Tab: Int, CaseIterable, Identifiable {
    case news, papers, github, saved

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .news: "News"
        case .papers: "Papers"
        case .github: "GitHub"
        case .saved: "Saved"
        }
    }
    /// The same symbols mark the kind of a row in Saved.
    var symbol: String {
        switch self {
        case .news: Kind.news.symbol
        case .papers: Kind.paper.symbol
        case .github: Kind.repo.symbol
        case .saved: "pin"
        }
    }
    /// News, Papers and GitHub share the period switch; Saved has no period.
    var hasPeriod: Bool { self != .saved }
}

/// One source in the status list: whether it is on, when it last answered, and why it
/// failed if it did.
struct SourceLine: Identifiable, Equatable {
    let id: String
    let name: String
    let lastFetch: Date?
    let error: String?
    var enabled = true
}

/// A headline, with the other items that carry the same story.
struct NewsRow: Identifiable {
    let item: Item
    let others: [Item]
    var id: String { item.id }
}

struct NewsDay: Identifiable {
    let day: Date
    let rows: [NewsRow]
    var id: Date { day }
}

@MainActor
final class AppModel: ObservableObject {
    let store: Store?
    let demo: Bool

    @Published private(set) var tab: Tab = .news
    @Published private(set) var period: Period = .weekly
    @Published private(set) var papers: [Period: [Item]] = [:]
    @Published private(set) var repos: [Period: [Item]] = [:]
    @Published private(set) var news: [Period: [NewsDay]] = [:]
    @Published private(set) var saved: [Item] = []
    @Published private(set) var savedIDs: Set<String> = []
    @Published private(set) var now = Date()

    /// Papers shows only this topic while it is set: the top of each period within it.
    @Published private(set) var topic: Topic?
    @Published var cursorID: String?
    /// Rows unfolded in place: a paper's abstract, a story's other sources.
    @Published var expanded: Set<String> = []
    /// Every source, with the outcome of the last refresh.
    @Published private(set) var sources: [SourceLine] = []
    @Published private(set) var refreshing = false
    @Published private(set) var developed = false
    @Published var errorText: String?
    @Published private(set) var isOpen = false
    /// Set by the snapshot tool and the tests: nothing refreshes in the background.
    var frozenTime: TimeInterval?
    /// Why each source failed in the last refresh; empty when every source answered.
    private var failures: [String: String] = [:]
    /// Demo mode fetches nothing, so it says when it last pretended to.
    private var demoFetched = Date().addingTimeInterval(-12 * 60)

    private var clusters: [String: [Item]] = [:]
    /// Counts reloads, so one that a newer reload overtook publishes nothing.
    private var reloads = 0

    init(demo: Bool) {
        self.demo = demo
        // AINEWS_DB points the app at another database file, as it does for the CLI.
        let path = demo
            ? NSTemporaryDirectory() + "ainews-demo-\(UUID().uuidString).sqlite"
            : ProcessInfo.processInfo.environment["AINEWS_DB"] ?? Store.defaultPath
        do {
            store = try Store(path: path)
        } catch {
            store = nil
            errorText = "Could not open the database at \(path) (\(error)). "
                + "Check that the folder exists and is writable, then quit and reopen AiNews."
        }
    }

    func start() async {
        guard let store else { return }
        if demo {
            do { try await store.upsert(DemoData.items(now: Date())) } catch { report(error) }
        }
        await reload(animated: false)
        guard !demo, frozenTime == nil else { return }
        Task {
            while true {
                await refreshIfDue(minimumAge: Constants.backgroundRefreshInterval)
                try? await Task.sleep(for: .seconds(Constants.backgroundRefreshInterval))
            }
        }
    }

    // MARK: Loading

    func reload(animated: Bool = true) async {
        guard let store else { return }
        // The topic is read once: every period is asked for the same one, whatever is
        // picked while the store answers.
        reloads += 1
        let (reload, topic) = (reloads, topic)
        do {
            let now = Date()
            let all = try await store.items(since: Constants.windowStart(now: now))
            var papers: [Period: [Item]] = [:], repos: [Period: [Item]] = [:], news: [Period: [Item]] = [:]
            for period in Period.allCases {
                papers[period] = try await store.papers(period: period, topic: topic, now: now)
                repos[period] = try await store.repos(period: period, now: now)
                news[period] = try await store.news(period: period, now: now)
            }
            let pinned = try await store.saved()
            let off = try await store.disabledSources()
            var lines: [SourceLine] = []
            for adapter in Adapters.all {
                let fetched = demo ? demoFetched : try await store.sourceState(for: adapter.source)?.lastFetch
                lines.append(SourceLine(
                    id: adapter.source, name: Fmt.sourceName(adapter.source),
                    lastFetch: fetched, error: failures[adapter.source], enabled: !off.contains(adapter.source)
                ))
            }
            // A newer reload has started, with the topic as it is now: this one is obsolete.
            guard reload == reloads else { return }
            withAnimation(animated ? Motion.reload : nil) {
                self.now = now
                // A source that is off is not among a story's other sources either.
                clusters = Dictionary(grouping: all.filter { $0.clusterID != nil && !off.contains($0.source) }, by: { $0.clusterID ?? "" })
                    .mapValues { $0.sorted { $0.publishedAt < $1.publishedAt } }
                self.papers = papers
                self.repos = repos
                self.news = news.mapValues(days)
                saved = pinned
                savedIDs = Set(pinned.map(\.id))
                sources = lines
            }
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        errorText = "Could not read the stored items (\(error)). Try Refresh. If it keeps failing, quit and reopen AiNews."
    }

    /// NEWS ORDER. The one place that decides how headlines are ordered within a period:
    /// newest first, scored community posts and unscored company posts alike, as the store
    /// returns them. Change it here when core settles how the two kinds mix.
    private func ordered(_ items: [Item]) -> [Item] { items }

    /// Groups headlines by local day. A story carried by several sources shows once, with
    /// the rest folded beneath it. The company's own post leads when there is one, so a
    /// mixed cluster reads as the post with its discussion attached; otherwise the earliest.
    private func days(_ items: [Item]) -> [NewsDay] {
        var leads: [String: Item] = [:]
        for item in items.reversed() {
            guard let cluster = item.clusterID else { continue }
            if leads[cluster].map({ $0.isCommunity && !item.isCommunity }) ?? true { leads[cluster] = item }
        }
        let rows = ordered(items).compactMap { item -> NewsRow? in
            guard let cluster = item.clusterID else { return NewsRow(item: item, others: []) }
            guard leads[cluster]?.id == item.id else { return nil }
            return NewsRow(item: item, others: others(for: item))
        }
        return Dictionary(grouping: rows, by: { Calendar.current.startOfDay(for: $0.item.publishedAt) })
            .map { NewsDay(day: $0.key, rows: $0.value) }
            .sorted { $0.day > $1.day }
    }

    // MARK: What is on screen

    var newsDays: [NewsDay] { news[period] ?? [] }

    /// The ranked list for Papers and GitHub.
    var ranked: [Item] {
        switch tab {
        case .papers: papers[period] ?? []
        case .github: repos[period] ?? []
        case .news, .saved: []
        }
    }

    /// Rows in keyboard order for the current tab.
    var cursorList: [Item] {
        switch tab {
        case .news:
            newsDays.flatMap(\.rows).flatMap { row in
                [row.item] + (expanded.contains(row.id) ? row.others : [])
            }
        case .papers, .github: ranked
        case .saved: saved
        }
    }

    func isSaved(_ item: Item) -> Bool { savedIDs.contains(item.id) }

    func others(for item: Item) -> [Item] {
        (item.clusterID.flatMap { clusters[$0] } ?? []).filter { $0.id != item.id }
    }

    /// The number an item is ranked by: upvotes, or stars gained in the period.
    func value(_ item: Item) -> Int {
        switch item.sort {
        case .paper: item.score ?? 0
        case .repo: starsGained(item) ?? Int(item.extra["stars_total"] ?? "") ?? 0
        case .news: 0
        }
    }

    func starsGained(_ item: Item) -> Int? {
        Int(item.extra["stars_\(period.rawValue)"] ?? "")
    }

    /// The sources that are on. One that is off is neither fetched nor counted as failed.
    var enabledSources: [SourceLine] { sources.filter(\.enabled) }
    /// When any source that is on last answered.
    var lastUpdated: Date? { enabledSources.compactMap(\.lastFetch).max() }
    var failedSources: [SourceLine] { enabledSources.filter { $0.error != nil } }

    /// Turns a source on or off for the app and the CLI alike. On fetches it right away
    /// (the days it missed, by its last fetch); off only takes its items out of the lists.
    func setEnabled(_ enabled: Bool, source: String) async {
        guard let store else { return }
        do {
            try await store.setEnabled(enabled, source: source)
        } catch {
            errorText = "Could not turn \(Fmt.sourceName(source)) \(enabled ? "on" : "off") (\(error)). Try again."
            return
        }
        if enabled, !refreshing { await refresh() } else { await reload() }
    }

    // MARK: Launch at login

    /// A login item needs an app bundle; `swift run` has none, so the toggle is hidden there.
    let canLaunchAtLogin = Bundle.main.bundleURL.pathExtension == "app"
    /// On while registered, also while macOS waits for the user to allow it in System Settings.
    @Published private(set) var launchAtLogin = Bundle.main.bundleURL.pathExtension == "app"
        && [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)

    func setLaunchAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            errorText = "Could not turn launch at login \(on ? "on" : "off") (\(error.localizedDescription)). "
                + "Check Login Items in System Settings."
        }
        // Login items can be switched off in System Settings, which then asks the user.
        if on, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        launchAtLogin = [.enabled, .requiresApproval].contains(service.status)
    }

    // MARK: Navigation

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        cursorID = nil
        withAnimation(Motion.tab) { self.tab = tab }
    }

    func select(_ period: Period) {
        guard period != self.period else { return }
        cursorID = nil
        withAnimation(Motion.period) { self.period = period }
    }

    /// Filters Papers to a topic; the same topic again, or nil, clears the filter.
    func filter(topic key: Topic?) async {
        cursorID = nil
        topic = key == topic ? nil : key
        await reload()
    }

    /// Unfolds a row in place, or folds it back.
    func toggleExpanded(_ id: String) {
        withAnimation(Motion.calm ? Motion.fade : Motion.unfold) {
            if expanded.remove(id) == nil { expanded.insert(id) }
        }
    }

    func openURL(_ item: Item) { Self.openWeb(item.url) }

    func openDiscussion(_ item: Item) { Self.openWeb(item.discussionURL) }

    /// The only way remote text reaches `NSWorkspace`: http or https with a host, nothing
    /// else, so a feed cannot make a click open a file, mount a share or call another app.
    @discardableResult
    static func openWeb(_ raw: String?, open: (URL) -> Bool = NSWorkspace.shared.open) -> Bool {
        guard let raw, Canonical.isWebURL(raw), let url = URL(string: raw) else { return false }
        return open(url)
    }

    // MARK: Popover lifecycle

    func opened() {
        guard !isOpen else { return }
        isOpen = true
        guard frozenTime == nil else { return }
        // The entrance plays from the first frame the popover is on screen.
        developed = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            self.developed = true
        }
        Task {
            await reload(animated: false)
            await refreshIfDue(minimumAge: Constants.openRefreshMinimumAge)
        }
    }

    func closed() {
        guard frozenTime == nil else { return }
        isOpen = false
        developed = false
    }

    // MARK: Refresh

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        let started = Date()
        do {
            try await runRefresh()
        } catch {
            errorText = "Refresh did not finish (\(error)). Check the connection and try Refresh again."
        }
        // Keep the turning symbol on screen long enough to read as one refresh.
        let remaining = 1.1 - Date().timeIntervalSince(started)
        if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        await reload()
        refreshing = false
    }

    /// REFRESH HOOK. The one place the UI asks for new data: the core refresh, which runs
    /// off the main actor. A source that fails does not fail the refresh; the footer counts
    /// the failures and the status list names them. In demo mode nothing is fetched: the seeded data is nudged instead, so the
    /// refresh animation has something to show.
    private func runRefresh() async throws {
        guard let store else { return }
        if demo {
            try await DemoData.simulateRefresh(store, now: Date())
            return demoFetched = Date()
        }
        lastAttempt = Date()
        let summary = try await Refresh.run(store: store, http: URLSessionHTTPClient(), adapters: Adapters.all)
        failures = Dictionary(
            summary.sources.compactMap { result in result.error.map { (result.source, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        if !summary.sources.isEmpty, failures.count == summary.sources.count {
            errorText = "No source answered. Check the connection, then try Refresh again."
        }
    }

    private var lastAttempt = Date.distantPast

    /// Refreshes when the oldest source is older than `minimumAge`, as CLAUDE.md asks:
    /// 15 minutes when the popover opens, an hour in the background.
    func refreshIfDue(minimumAge: TimeInterval) async {
        // A source that always fails never gets a last fetch; the attempt time stops it
        // from triggering a refresh on every open.
        guard let store, !demo, Date().timeIntervalSince(lastAttempt) >= minimumAge else { return }
        let off = (try? await store.disabledSources()) ?? []
        // Every source off: nothing is due.
        var oldest: Date? = off.count < Adapters.all.count ? .distantFuture : Date()
        for adapter in Adapters.all where !off.contains(adapter.source) {
            let fetched = try? await store.sourceState(for: adapter.source)?.lastFetch
            oldest = fetched.flatMap { fetched in oldest.map { min($0, fetched) } }
        }
        if Refresh.isDue(oldestLastFetch: oldest, minimumAge: minimumAge) { await refresh() }
    }

    // MARK: Pinning

    func togglePin(_ item: Item) {
        guard let store else { return }
        let pin = !isSaved(item)
        withAnimation(pin ? Motion.pin : Motion.unpin) {
            if pin {
                savedIDs.insert(item.id)
                saved = (saved + [item]).sorted { $0.publishedAt > $1.publishedAt }
            } else {
                savedIDs.remove(item.id)
                saved.removeAll { $0.id == item.id }
            }
        }
        Task {
            do {
                try await store.setSaved(pin, id: item.id)
            } catch {
                errorText = "Could not \(pin ? "pin" : "unpin") this (\(error)). Try again."
                await reload()
            }
        }
    }

    // MARK: Keyboard

    /// Arrow keys move through the list and between tabs, return opens the link, P pins,
    /// space unfolds a row, D, W and M pick the period, R refreshes, escape folds
    /// everything back, then clears the topic filter.
    func handle(_ press: KeyPress) -> Bool { handle(key: press.key, characters: press.characters) }

    /// The same keys by value, for the app delegate's key monitor, which has no `KeyPress`.
    func handle(key: KeyEquivalent, characters: String) -> Bool {
        let current = cursorList.first { $0.id == cursorID }
        switch key {
        case .downArrow: moveCursor(1)
        case .upArrow: moveCursor(-1)
        case .rightArrow: if let next = Tab(rawValue: tab.rawValue + 1) { select(next) }
        case .leftArrow: if let previous = Tab(rawValue: tab.rawValue - 1) { select(previous) }
        case .return: if let current { openURL(current) }
        case .space: if let current { toggleExpanded(current.id) }
        case .escape:
            if !expanded.isEmpty {
                withAnimation(Motion.calm ? Motion.fade : Motion.unfold) { expanded = [] }
            } else if tab == .papers, topic != nil {
                Task { await filter(topic: nil) }
            } else {
                // Nothing to fold back: the popover takes escape and closes.
                return false
            }
        default:
            switch characters {
            case "p": if let current { togglePin(current) }
            case "r": Task { await refresh() }
            case "d" where tab.hasPeriod: select(Period.daily)
            case "w" where tab.hasPeriod: select(Period.weekly)
            case "m" where tab.hasPeriod: select(Period.monthly)
            default: return false
            }
        }
        return true
    }

    private func moveCursor(_ step: Int) {
        let list = cursorList
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == cursorID }.map { $0 + step } ?? (step > 0 ? 0 : list.count - 1)
        cursorID = list[min(max(index, 0), list.count - 1)].id
    }

    // MARK: Snapshot support

    /// Puts the model straight into a state, with no animation. Used only by `--snapshot`.
    func pose(
        tab: Tab, period: Period = .weekly, cursor: String? = nil, expanded: Set<String> = [], failing: [String] = [],
        neverFetched: Bool = false
    ) {
        self.tab = tab
        self.period = period
        cursorID = cursor
        self.expanded = expanded
        developed = true
        isOpen = true
        sources = sources.map {
            SourceLine(
                id: $0.id, name: $0.name, lastFetch: neverFetched ? nil : $0.lastFetch,
                error: failing.contains($0.id) ? "no answer" : nil, enabled: $0.enabled
            )
        }
    }
}

/// How numbers, dates and names are written.
@MainActor
enum Fmt {
    /// 412, 1.2k, 48k.
    static func compact(_ n: Int) -> String {
        if n < 1000 { return String(n) }
        if n < 10_000 {
            let tenths = (n + 50) / 100
            return tenths % 10 == 0 ? "\(tenths / 10)k" : "\(tenths / 10).\(tenths % 10)k"
        }
        return "\((n + 500) / 1000)k"
    }

    /// 12m ago, 3h ago, 5d ago.
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }

    private static let names = [
        "openai": "OpenAI", "deepmind": "DeepMind", "google_deepmind": "DeepMind",
        "google_ai": "Google AI", "google": "Google AI", "mistral": "Mistral",
        "hf_blog": "Hugging Face", "huggingface": "Hugging Face", "huggingface_blog": "Hugging Face",
        "nvidia": "NVIDIA", "anthropic": "Anthropic", "meta_ai": "Meta AI", "meta": "Meta AI",
        "hf_papers": "Hugging Face Papers", "hackernews": "Hacker News", "reddit": "Reddit", "github_trending": "GitHub",
    ]

    static func sourceName(_ source: String) -> String {
        names[source] ?? source.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// Up to `limit` names in full; beyond that, "Mira Okonkwo and 4 others".
    static func authors(_ item: Item, limit: Int) -> String? {
        guard let all = item.extra["authors"]?.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }),
              !all.isEmpty else { return nil }
        if all.count <= limit { return all.formatted(.list(type: .and)) }
        let rest = all.count - (limit - 1)
        return all.prefix(limit - 1).joined(separator: ", ") + " and \(rest) others"
    }
}
