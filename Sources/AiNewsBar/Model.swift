import AiNewsCore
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
    /// News, Papers and GitHub share the plate and the period scale.
    var hasPlate: Bool { self != .saved }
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

    @Published var hoverID: String?
    @Published var cursorID: String?
    @Published private(set) var detail: Item?
    @Published private(set) var detailOpen = false
    @Published private(set) var detailOrigin = CGRect.zero
    @Published var expanded: Set<String> = []
    @Published private(set) var refreshing = false
    @Published private(set) var developed = false
    @Published var errorText: String?
    @Published private(set) var pinPulse = 0
    @Published private(set) var isOpen = false
    /// Direction of the last tab change, for the slide.
    private(set) var forward = true

    /// True when the hover came from the plate, so the list may scroll to the row.
    var hoverFromPlate = false
    var rowFrames: [String: CGRect] = [:]
    /// Set by the snapshot tool: freezes the plate at one instant.
    var frozenTime: TimeInterval?
    let sim = PlateSim()

    private var clusters: [String: [Item]] = [:]
    private var newsByID: [String: Item] = [:]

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

    var clock: TimeInterval { frozenTime ?? Date.timeIntervalSinceReferenceDate }

    // MARK: Loading

    func reload(animated: Bool = true) async {
        guard let store else { return }
        do {
            let now = Date()
            let all = try await store.items(since: Constants.windowStart(now: now))
            var papers: [Period: [Item]] = [:], repos: [Period: [Item]] = [:], news: [Period: [Item]] = [:]
            for period in Period.allCases {
                papers[period] = try await store.papers(period: period, now: now)
                repos[period] = try await store.repos(period: period, now: now)
                news[period] = try await store.news(period: period, now: now)
            }
            let pinned = try await store.saved()
            withAnimation(animated ? Motion.reload : nil) {
                self.now = now
                clusters = Dictionary(grouping: all.filter { $0.clusterID != nil }, by: { $0.clusterID ?? "" })
                    .mapValues { $0.sorted { $0.publishedAt < $1.publishedAt } }
                self.papers = papers
                self.repos = repos
                self.news = news.mapValues(days)
                newsByID = Dictionary(all.filter { $0.sort == .news }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                saved = pinned
                savedIDs = Set(pinned.map(\.id))
            }
            syncPlate()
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
        tab == .papers ? papers[period] ?? [] : tab == .github ? repos[period] ?? [] : []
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

    /// ponytail: a guess from what the store holds today. Papers: under two days old and
    /// already past 250 upvotes. Repositories: gained 5% of their stars in a day. Replace
    /// with a real velocity once the refresh records score history.
    func rising(_ item: Item) -> Bool {
        switch item.sort {
        case .paper:
            return now.timeIntervalSince(item.publishedAt) < 2 * 86_400 && (item.score ?? 0) >= 250
        case .repo:
            guard let day = Int(item.extra["stars_daily"] ?? ""), let total = Int(item.extra["stars_total"] ?? ""),
                  total > 0 else { return false }
            return Double(day) / Double(total) >= 0.05
        case .news:
            return false
        }
    }

    /// Marks to highlight on the plate: the hovered and keyboard rows, and in News their company.
    var hotMarks: Set<String> {
        var hot: Set<String> = []
        for id in [hoverID, cursorID].compactMap({ $0 }) {
            hot.insert(id)
            if tab == .news, let item = newsByID[id] { hot.insert("source:" + item.source) }
        }
        return hot
    }

    func isHot(_ item: Item) -> Bool {
        hoverID == item.id || cursorID == item.id || (tab == .news && hoverID == "source:" + item.source)
    }

    var plateItems: [PlateItem] {
        switch tab {
        case .news:
            let items = newsDays.flatMap(\.rows).map(\.item)
            return Dictionary(grouping: items, by: \.source)
                .map { source, items in
                    PlateItem(id: "source:" + source, title: Fmt.sourceName(source), value: items.count,
                              rising: false, saved: false, shape: .rules)
                }
                .sorted { ($0.value, $1.title) > ($1.value, $0.title) }
        case .papers, .github:
            return ranked.map {
                PlateItem(id: $0.id, title: $0.title, value: value($0), rising: rising($0),
                          saved: isSaved($0), shape: $0.sort == .repo ? .brackets : .disc)
            }
        case .saved:
            return []
        }
    }

    var plateCaption: String {
        if refreshing { return demo ? "Exposing" : "Checking \(Adapters.all.count) sources" }
        return switch (tab, period) {
        case (.news, .daily): "Who published in the last 24 hours"
        case (.news, .weekly): "Who published in the last 7 days"
        case (.news, .monthly): "Who published in the last 30 days"
        case (.papers, .daily): "Most upvoted on the latest day"
        case (.papers, .weekly): "Most upvoted in the last 7 days"
        case (.papers, .monthly): "Most upvoted in the last 30 days"
        case (.github, _): "Most stars gained \(period.phrase)"
        case (.saved, _): ""
        }
    }

    private func syncPlate() {
        if tab.hasPlate { sim.sync(plateItems, at: clock) }
    }

    // MARK: Navigation

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        forward = tab.rawValue > self.tab.rawValue
        hoverID = nil
        cursorID = nil
        withAnimation(Motion.tab) { self.tab = tab }
        syncPlate()
    }

    func select(_ period: Period) {
        guard period != self.period else { return }
        hoverID = nil
        cursorID = nil
        withAnimation(Motion.period) { self.period = period }
        syncPlate()
    }

    func toggleCluster(_ id: String) {
        withAnimation(Motion.unfold) {
            if expanded.remove(id) == nil { expanded.insert(id) }
        }
    }

    /// A tap on a company mark jumps to its newest headline.
    func plateTapped(_ markID: String) {
        if let item = ranked.first(where: { $0.id == markID }) {
            openDetail(item)
        } else if let first = newsDays.flatMap(\.rows).map(\.item).first(where: { "source:" + $0.source == markID }) {
            cursorID = first.id
        }
    }

    func openDetail(_ item: Item) {
        if NSEvent.modifierFlags.contains(.command) { return openURL(item) }
        let fallback = CGRect(x: Layout.popover.width / 2 - 20, y: Layout.popover.height / 2 - 20, width: 40, height: 40)
        detailOrigin = sim.frame(of: item.id).map {
            tab.hasPlate ? $0.offsetBy(dx: Layout.plateOrigin.x, dy: Layout.plateOrigin.y) : fallback
        } ?? rowFrames[item.id] ?? fallback
        detail = item
        detailOpen = false
        // The sheet has to exist at its origin for one frame before it can grow from it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(Motion.sheetOpen) { self.detailOpen = true }
        }
    }

    func closeDetail() {
        withAnimation(Motion.sheetClose) { detailOpen = false }
    }

    func openURL(_ item: Item) {
        if let url = URL(string: item.url) { NSWorkspace.shared.open(url) }
    }

    // MARK: Popover lifecycle and developing

    func opened() {
        guard !isOpen else { return }
        isOpen = true
        guard frozenTime == nil else { return }
        develop()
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

    /// The signature moment: everything comes up out of the blue, largest mark first.
    private func develop() {
        developed = false
        sim.developAll(at: clock)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            self.developed = true
        }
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
        // Keep the exposure on screen long enough to read as one.
        let remaining = 1.1 - Date().timeIntervalSince(started)
        if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        await reload()
        refreshing = false
    }

    /// REFRESH HOOK. The one place the UI asks for new data: the core refresh, which runs
    /// off the main actor. A source that fails does not fail the refresh; it is named in the
    /// notice. In demo mode nothing is fetched: the seeded data is nudged instead, so the
    /// refresh animation has something to show.
    private func runRefresh() async throws {
        guard let store else { return }
        if demo { return try await DemoData.simulateRefresh(store, now: Date()) }
        lastAttempt = Date()
        let summary = try await Refresh.run(store: store, http: URLSessionHTTPClient(), adapters: Adapters.all)
        let failed = summary.sources.filter { $0.error != nil }.map { Fmt.sourceName($0.source) }
        if failed.count == summary.sources.count {
            errorText = "No source answered. Check the connection, then try Refresh again."
        } else if !failed.isEmpty {
            errorText = "\(failed.formatted(.list(type: .and))) did not answer this time. Everything else is up to date."
        }
    }

    private var lastAttempt = Date.distantPast

    /// Refreshes when the oldest source is older than `minimumAge`, as CLAUDE.md asks:
    /// 15 minutes when the popover opens, an hour in the background.
    func refreshIfDue(minimumAge: TimeInterval) async {
        // A source that always fails never gets a last fetch; the attempt time stops it
        // from triggering a refresh on every open.
        guard let store, !demo, Date().timeIntervalSince(lastAttempt) >= minimumAge else { return }
        var oldest: Date? = .distantFuture
        for adapter in Adapters.all {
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
                pinPulse += 1
            } else {
                savedIDs.remove(item.id)
                saved.removeAll { $0.id == item.id }
            }
        }
        syncPlate()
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

    /// Arrow keys move through the list, return opens, P pins, space unfolds a story,
    /// D, W and M pick the period, R refreshes, escape closes the detail.
    func handle(_ press: KeyPress) -> Bool {
        if detailOpen, let detail {
            switch press.key {
            case .escape: closeDetail()
            case .return: openURL(detail)
            default:
                guard press.characters == "p" else { return true }
                togglePin(detail)
            }
            return true
        }
        let current = cursorList.first { $0.id == cursorID }
        switch press.key {
        case .downArrow: moveCursor(1)
        case .upArrow: moveCursor(-1)
        case .rightArrow: if let next = Tab(rawValue: tab.rawValue + 1) { select(next) }
        case .leftArrow: if let previous = Tab(rawValue: tab.rawValue - 1) { select(previous) }
        case .return: if let current { openDetail(current) }
        case .space: if let current, !others(for: current).isEmpty { toggleCluster(current.id) }
        default:
            switch press.characters {
            case "p": if let current { togglePin(current) }
            case "r": Task { await refresh() }
            case "d" where tab.hasPlate: select(Period.daily)
            case "w" where tab.hasPlate: select(Period.weekly)
            case "m" where tab.hasPlate: select(Period.monthly)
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
    func pose(tab: Tab, period: Period = .weekly, hover: String? = nil, detail: Item? = nil, expanded: Set<String> = []) {
        self.tab = tab
        self.period = period
        hoverID = hover
        cursorID = nil
        self.expanded = expanded
        developed = true
        isOpen = true
        sim.reset()
        syncPlate()
        sim.developAll(at: clock - 10)
        self.detail = detail
        detailOpen = detail != nil
        if let detail { detailOrigin = sim.frame(of: detail.id) ?? .zero }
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

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func ago(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: now)
    }

    private static let dayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter
    }()

    static func day(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return dayFormat.string(from: day)
    }

    private static let names = [
        "openai": "OpenAI", "deepmind": "Google DeepMind", "google_deepmind": "Google DeepMind",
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
