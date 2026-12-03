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
    /// The same symbols head the sections of Saved.
    var symbol: String {
        switch self {
        case .news: Kind.news.symbol
        case .papers: Kind.paper.symbol
        case .github: Kind.repo.symbol
        case .saved: "pin"
        }
    }
    /// The kind of item the tab lists; Saved holds every kind.
    var kind: Kind? {
        switch self {
        case .news: .news
        case .papers: .paper
        case .github: .repo
        case .saved: nil
        }
    }
    /// News, Papers and GitHub share the period switch; Saved has no period.
    var hasPeriod: Bool { self != .saved }
    /// In the switch Saved shows instead of the period: `.saved` is every kind.
    var savedTitle: String { self == .saved ? "All" : title }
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

/// What the notice above the footer says: something was done, something was hidden (it
/// offers Undo), or something failed.
enum NoticeKind {
    case done, hidden, error

    /// Good news goes by itself, later when there is an Undo to reach; an error stays until it
    /// is dismissed. So does Undo while VoiceOver is on: getting to it takes longer.
    func seconds(voiceOver: Bool) -> TimeInterval? {
        switch self {
        case .done: 2
        case .hidden: voiceOver ? nil : 5
        case .error: nil
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let store: Store?
    let demo: Bool

    @Published private(set) var tab: Tab = .news
    @Published private(set) var period: Period = .weekly
    /// Which kind Saved shows: one of News, Papers and GitHub, or `.saved` for all three.
    @Published private(set) var savedKind: Tab = .saved
    @Published private(set) var papers: [Period: [Item]] = [:]
    @Published private(set) var repos: [Period: [Item]] = [:]
    /// The top stories of each period, each with its other sources (`Store.news`).
    @Published private(set) var news: [Period: [Story]] = [:]
    /// Every saved item, each kind most recently saved first (`Store.saved`).
    @Published private(set) var saved: [Item] = []
    @Published private(set) var savedIDs: Set<String> = []
    @Published private(set) var now = Date()

    /// The labels ticked for Papers, as stored; empty shows every paper.
    @Published private(set) var topics: Set<Topic> = []
    @Published var cursorID: String?
    /// The row under the pointer, the one that shows its hover highlight (set by `Row`).
    /// Not published: nothing is drawn from it, the row draws its own highlight.
    var hoverID: String?
    /// Rows unfolded in place: a paper's abstract, a story's other sources.
    @Published var expanded: Set<String> = []
    /// Every source, with the outcome of the last refresh.
    @Published private(set) var sources: [SourceLine] = []
    @Published private(set) var refreshing = false
    /// Set while a refresh waits for another process's (`ainews refresh`, another copy).
    @Published private(set) var waitingForOtherRefresh = false
    /// Set by the app delegate while `ainews update` runs from the menu or Settings.
    @Published var checkingForUpdates = false
    /// Set by the app delegate: open the settings window, check for app updates (nil
    /// outside a bundle, which cannot update itself).
    var openSettings: () -> Void = {}
    var checkForAppUpdates: (() -> Void)?
    /// Set by the app delegate: asks where to save a file of this name (nil when cancelled),
    /// and shows `errorText` after a failed export when the popover is closed.
    var chooseFile: (String) async -> URL? = { _ in nil }
    var exportFailed: () -> Void = {}
    /// Set by the app delegate: puts text on the pasteboard.
    var copy: (String) -> Void = { _ in }
    @Published private(set) var developed = false
    @Published var errorText: String?
    /// Good news, shown where `errorText` is until it goes by itself (`say`) or the popover
    /// closes. Apart from it, because the right-click refresh shows `errorText` as its own failure.
    @Published var notice: String? { didSet { hiddenID = nil; noticeClock?.cancel() } }
    /// The pointer is over the notice, which keeps it up.
    var noticeHovered = false { didSet { if noticeHovered != oldValue { startNoticeClock() } } }
    private var noticeClock: Task<Void, Never>?
    /// Whether VoiceOver is on, and how it is told of a notice; the tests answer for it.
    var voiceOver: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    var announce: (String) -> Void = {
        var text = AttributedString($0)
        // The list changes at the same moment, which VoiceOver would speak over it.
        text.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(text).post()
    }
    /// What the notice "Hidden" is about, for its Undo; any other notice takes it away.
    private(set) var hiddenID: String?
    /// How many items (a story is one) the user hid, for Settings.
    @Published private(set) var hiddenCount = 0
    /// The ones that are still stored, newest first; the rest are only counted.
    @Published private(set) var hiddenItems: [Hidden] = []
    /// What the search field holds; nil while the search is closed. It narrows the lists in
    /// memory: no store query, no request.
    @Published var search: String? { didSet { if search == nil { searchFocused = false } } }
    /// The search field has the keyboard, so keys type in it (`handle`). Set as it opens, not
    /// when the focus arrives, so a key typed in between is no shortcut either.
    @Published var searchFocused = false
    @Published private(set) var isOpen = false { didSet { startNoticeClock() } }
    /// Set by the snapshot tool and the tests: nothing refreshes in the background.
    var frozenTime: TimeInterval?
    /// Why each source failed in the last refresh; empty when every source answered.
    private var failures: [String: String] = [:]
    /// Sources that answered the last refresh but have nothing inside the 30 day window.
    private(set) var empty: Set<String> = []
    /// Demo mode fetches nothing, so it says when it last pretended to.
    private var demoFetched = Date().addingTimeInterval(-12 * 60)

    /// The stories of the saved news items, for their other sources.
    private var clusters: [String: [Item]] = [:]
    /// Counts reloads, so one that a newer reload overtook publishes nothing.
    private var reloads = 0

    /// `path` is set only by `--stage`, which brings its own temporary database.
    init(demo: Bool, path: String? = nil) {
        self.demo = demo
        // AINEWS_DB points the app at another database file, as it does for the CLI.
        let path = path ?? (demo
            ? NSTemporaryDirectory() + "ainews-demo-\(UUID().uuidString).sqlite"
            : ProcessInfo.processInfo.environment["AINEWS_DB"] ?? Store.defaultPath)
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
        do { refreshSettings = try await store.refreshSettings() } catch { report(error) }
        do { appearance = try await store.appearance() } catch { report(error) }
        await reload(animated: false)
        scheduleBackground()
    }

    // MARK: Appearance

    /// The appearance as stored (`Store.appearance`). The theme is the whole app's
    /// (`NSApp.appearance`: popover, Settings, menus, alerts), set here so it follows at
    /// once; the glass and the accent are read by the popover's views.
    @Published private(set) var appearance = Appearance.defaults {
        didSet { NSApp?.appearance = appearance.scheme.nsAppearance }
    }

    /// Shows `new` at once and stores it. Two quick changes each start from the one before,
    /// so neither undoes the other. When the store refuses, the stored look comes back.
    func setAppearance(_ new: Appearance) async {
        guard let store else { return }
        appearance = new
        do {
            try await store.setAppearance(new)
        } catch {
            errorText = "Could not save the appearance (\(error)). Try again."
            if let stored = try? await store.appearance() { appearance = stored }
        }
    }

    /// A binding to one appearance setting, for the settings window.
    func appearanceSetting<Value>(_ key: WritableKeyPath<Appearance, Value>) -> Binding<Value> {
        Binding(get: { [self] in appearance[keyPath: key] },
                set: { [self] value in
                    var new = appearance
                    new[keyPath: key] = value
                    appearance = new
                    Task { await setAppearance(new) }
                })
    }

    /// The glass setting for Settings: Solid and fixed while Reduce Transparency is on,
    /// which the system enforces whatever is stored; the stored choice stays for later.
    func glassSetting(reduceTransparency: Bool) -> Binding<Appearance.Glass> {
        reduceTransparency ? .constant(.solid) : appearanceSetting(\.glass)
    }

    // MARK: Refresh settings

    /// The refresh settings as stored (`Store.refreshSettings`), shown in Settings.
    @Published private(set) var refreshSettings = RefreshSettings.defaults
    /// The background loop, and the interval it runs at; nil while none runs.
    private var background: Task<Void, Never>?
    private(set) var backgroundInterval: TimeInterval?
    /// How the background loop and the notice wait; the tests record the time instead of waiting.
    var pause: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    /// Stores what changed from the settings shown and reschedules the background loop at
    /// once. Only the changed keys are written and taken over, so two changes whose writes
    /// overlap (both started from the same settings) both land instead of one undoing the other.
    func setRefreshSettings(_ settings: RefreshSettings) async {
        guard let store else { return }
        let old = refreshSettings
        do {
            try await store.setRefreshSettings(settings, from: old)
        } catch {
            errorText = "Could not save the refresh settings (\(error)). Try again."
            return
        }
        var merged = refreshSettings
        if settings.background != old.background { merged.background = settings.background }
        if settings.onOpen != old.onOpen { merged.onOpen = settings.onOpen }
        if settings.openAge != old.openAge { merged.openAge = settings.openAge }
        if settings.manual != old.manual { merged.manual = settings.manual }
        refreshSettings = merged
        scheduleBackground()
    }

    /// A binding to one refresh setting, for the settings window.
    func refreshSetting<Value>(_ key: WritableKeyPath<RefreshSettings, Value>) -> Binding<Value> {
        Binding(get: { [self] in refreshSettings[keyPath: key] },
                set: { [self] value in
                    var settings = refreshSettings
                    settings[keyPath: key] = value
                    Task { await setRefreshSettings(settings) }
                })
    }

    /// Replaces the background loop with one at the current interval, or none when Off or
    /// when the user refreshes only by hand (`RefreshSettings.manual`).
    /// The new loop first refreshes only if the data is older than its interval, and a
    /// refresh attempted within that interval counts (`refreshIfDue`), so shortening the
    /// interval brings at most one refresh, never a burst. It then waits until the next
    /// refresh is due by the stored last fetch (`secondsUntilDue`), not a whole interval
    /// from now: after a restart a daily refresh comes a day after the last one, not a day
    /// after launch. The wait is on the continuous clock, which runs while the Mac sleeps,
    /// so a refresh due during sleep comes on waking.
    private func scheduleBackground() {
        background?.cancel()
        background = nil
        backgroundInterval = nil
        let interval = refreshSettings.backgroundInterval
        guard !demo, frozenTime == nil, interval > 0 else { return }
        backgroundInterval = interval
        background = Task {
            while !Task.isCancelled {
                // Its own task: rescheduling cancels the loop, never a refresh it started.
                await Task { await refreshIfDue(minimumAge: interval) }.value
                guard !Task.isCancelled else { return }
                await pause(await secondsUntilDue(interval))
            }
        }
    }

    // MARK: Loading

    func reload(animated: Bool = true) async {
        guard let store else { return }
        // Only what is shown is read: the capped lists and the stories of saved news.
        reloads += 1
        let reload = reloads
        do {
            let now = Date()
            // The labels are read once: every period is asked for the same ones.
            let topics = try await store.shownTopics()
            var papers: [Period: [Item]] = [:], repos: [Period: [Item]] = [:], news: [Period: [Story]] = [:]
            for period in Period.allCases {
                papers[period] = try await store.papers(period: period, topics: topics, now: now)
                repos[period] = try await store.repos(period: period, now: now)
                news[period] = try await store.news(period: period, now: now)
            }
            let pinned = try await store.saved()
            let keys = Set(pinned.filter { $0.kind == .news }.compactMap(\.clusterID))
            let stories = try await store.stories(keys.sorted(), now: now)
            // The repository ranking that is not chosen is not a source here: no line, no status.
            let off = try await store.inactiveSources()
            let ranking = try await store.repoRanking()
            let hidden = try await store.hidden()
            let hiddenCount = try await store.hiddenCount()
            var lines: [SourceLine] = []
            for adapter in Adapters.all where adapter.source != ranking.other.source {
                let fetched = demo ? demoFetched : try await store.sourceState(for: adapter.source)?.lastFetch
                lines.append(SourceLine(
                    id: adapter.source, name: Fmt.sourceName(adapter.source),
                    lastFetch: fetched, error: failures[adapter.source], enabled: !off.contains(adapter.source)
                ))
            }
            // A newer reload has started, with the labels as they are now: this one is obsolete.
            guard reload == reloads else { return }
            withAnimation(animated ? Motion.reload : nil) {
                self.now = now
                clusters = Dictionary(grouping: stories, by: { $0.clusterID ?? "" })
                self.topics = topics
                self.papers = papers
                self.repos = repos
                self.news = news
                repoRanking = ranking
                hiddenItems = hidden
                self.hiddenCount = hiddenCount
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

    // MARK: What is on screen

    var stories: [Story] { (news[period] ?? []).filter { matches($0.item) } }

    /// The ranked list for Papers and GitHub.
    var ranked: [Item] {
        switch tab {
        case .papers: papers[period] ?? []
        case .github: repos[period] ?? []
        case .news, .saved: []
        }
    }

    /// What the arrows walk: the rows, and on News the other sources of an unfolded story.
    var cursorList: [Item] {
        entries.flatMap { [$0.item] + (tab == .news && expanded.contains($0.id) ? $0.others : []) }
    }

    /// The text searched for; empty shows every row.
    var query: String { (search ?? "").trimmingCharacters(in: .whitespaces) }

    /// Whether the search leaves a row: its title, a news row's source name or a repository's
    /// description contains the text, case and diacritics ignored. Papers and repositories
    /// show no source: all rows of a tab share one, so "face" would find every Hugging Face paper.
    func matches(_ item: Item) -> Bool {
        let text = query
        let shown = [item.title, item.kind == .news ? Fmt.sourceName(item.source) : "", item.kind == .repo ? item.summary ?? "" : ""]
        return text.isEmpty || shown.contains { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Saved in sections, in the order of the tabs; a kind with nothing saved has none.
    /// With one kind picked (`savedKind`), only that kind's section; only what the search leaves.
    var savedSections: [(tab: Tab, items: [Item])] {
        [Tab.news, .papers, .github].compactMap { tab in
            guard savedKind == .saved || savedKind == tab else { return nil }
            let items = saved.filter { $0.kind == tab.kind && matches($0) }
            return items.isEmpty ? nil : (tab, items)
        }
    }

    func isSaved(_ item: Item) -> Bool { savedIDs.contains(item.id) }

    /// The discussion lines under a row: every community thread on the story, one per
    /// community, Hacker News first, without the communities that are off. A community's
    /// own row already has its thread in its facts line.
    func discussions(_ entry: Entry) -> [Discussion] {
        let off = Set(sources.filter { !$0.enabled }.map(\.id))
        var seen = Set([entry.item.ownDiscussion?.source].compactMap { $0 })
        return ([entry.item] + entry.others).flatMap(\.discussions)
            .filter { !off.contains($0.source) && seen.insert($0.source).inserted }
    }

    func others(for item: Item) -> [Item] {
        (item.clusterID.flatMap { clusters[$0] } ?? []).filter { $0.id != item.id }
    }

    func starsGained(_ item: Item) -> Int? {
        Int(item.extra["stars_\(period.rawValue)"] ?? "")
    }

    /// The sources that are on. One that is off is neither fetched nor counted as failed.
    var enabledSources: [SourceLine] { sources.filter(\.enabled) }
    /// When any source that is on last answered.
    var lastUpdated: Date? { enabledSources.compactMap(\.lastFetch).max() }
    var failedSources: [SourceLine] { enabledSources.filter { $0.error != nil } }

    /// "Updated 12m ago", in the footer and under Refresh in the menu bar icon's menu.
    func updatedText(now: Date) -> String {
        guard let date = lastUpdated else { return "Not updated yet" }
        return refreshing ? "Updating" : "Updated \(Fmt.ago(date, now: max(now, date)))"
    }

    /// A switch for a set of sources: on while any of them is on; switched, all follow, and
    /// turning on refreshes. The gear menu and the settings window share it, so both show
    /// the same state.
    func enabled(_ lines: [SourceLine], name: String) -> Binding<Bool> {
        let ids = lines.map(\.id)
        return Binding(get: { [self] in sources.contains { ids.contains($0.id) && $0.enabled } },
                       set: { [self] on in Task { await setEnabled(on, sources: ids, name: name) } })
    }

    /// A topic label's tick, for the topic menu in Papers and the settings window.
    func shown(_ topic: Topic) -> Binding<Bool> {
        Binding(get: { [self] in topics.contains(topic) },
                set: { [self] on in Task { await setTopic(topic, shown: on) } })
    }

    /// Turns a source on or off for the app and the CLI alike. On fetches it right away
    /// (the days it missed, by its last fetch); off only takes its items out of the lists.
    func setEnabled(_ enabled: Bool, source: String) async {
        await setEnabled(enabled, sources: [source], name: Fmt.sourceName(source))
    }

    /// Turns several sources on or off at once: a section of the gear menu, or every source
    /// behind a tab. Turned on, they are fetched in one refresh, not one per source.
    func setEnabled(_ enabled: Bool, sources ids: [String], name: String) async {
        guard let store else { return }
        do {
            for id in ids { try await store.setEnabled(enabled, source: id) }
        } catch {
            errorText = "Could not turn \(name) \(enabled ? "on" : "off") (\(error)). Try again."
            await reload()
            return
        }
        guard enabled else { return await reload() }
        if refreshing {
            // The running refresh fetches them, in its follow-up pass (`Refresh.run`) or, when
            // that has passed, before it ends (`pending`).
            pending.formUnion(ids)
            await reload()
        } else {
            await refresh()
        }
    }

    /// The sources of one section of the gear menu.
    func sources(in group: SourceGroup) -> [SourceLine] {
        sources.filter { (Sources.all[$0.id]?.group ?? .companies) == group }
    }

    /// The sources that feed a tab: Papers and GitHub have one each (GitHub the chosen
    /// ranking's), News all the others. Saved is fed by none: it keeps what was pinned.
    func sources(feeding tab: Tab) -> [SourceLine] {
        let papers = HFPapersAdapter().source, github = Set(RepoRanking.allCases.map(\.source))
        return switch tab {
        case .papers: sources.filter { $0.id == papers }
        case .github: sources.filter { github.contains($0.id) }
        case .news: sources.filter { $0.id != papers && !github.contains($0.id) }
        case .saved: []
        }
    }

    // MARK: Repository ranking

    /// Where the GitHub tab's ranking comes from (`Store.repoRanking`).
    @Published private(set) var repoRanking = RepoRanking.defaults

    /// The ranking for the gear menu and the settings window, so a change in one shows in
    /// the other at once.
    var rankingSetting: Binding<RepoRanking> {
        Binding(get: { [self] in repoRanking }, set: { [self] ranking in Task { await setRepoRanking(ranking) } })
    }

    /// Chooses the ranking and fetches it once, like turning a source on: the new source's
    /// snapshot replaces the old one's unsaved rows (`Store.cleanup`). The lists and the
    /// source lines follow at once: the GitHub tab is empty until the new ranking's snapshot
    /// is stored, never the old one's under the new name. A refresh that is running fetches
    /// it before it ends (`pending`), whenever in it the change lands. With GitHub off
    /// nothing is fetched: the new source is off too.
    func setRepoRanking(_ ranking: RepoRanking) async {
        guard let store, ranking != repoRanking else { return }
        repoRanking = ranking
        do {
            try await store.setRepoRanking(ranking)
        } catch {
            errorText = "Could not change the repository ranking (\(error)). Try again."
            await reload()
            return
        }
        let on = (try? await store.inactiveSources().contains(ranking.source)) == false
        pending.remove(ranking.other.source)
        await reload()
        guard on else { return }
        if refreshing { pending.insert(ranking.source) } else { await refresh() }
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

    /// Saved shows one kind, or all of them (`.saved`).
    func selectSaved(_ kind: Tab) {
        guard kind != savedKind else { return }
        cursorID = nil
        withAnimation(Motion.period) { savedKind = kind }
    }

    /// Ticks or unticks one label of the Papers filter: one insert or delete in the store,
    /// so two toggles in quick succession both land, whatever the cached set says.
    func setTopic(_ topic: Topic, shown: Bool) async {
        guard let store else { return }
        cursorID = nil
        do {
            try await store.setTopic(topic, shown: shown)
        } catch {
            errorText = "Could not change the topics (\(error)). Try again."
            return
        }
        await reload()
    }

    /// A topic chip on a row: Papers shows only that label; the same chip again, when it
    /// is the only one ticked, shows every paper.
    func showOnly(_ topic: Topic) async {
        await setTopics(topics == [topic] ? [] : [topic])
    }

    /// Stores the labels Papers shows, for the app and the CLI alike; empty shows all.
    func setTopics(_ topics: Set<Topic>) async {
        guard let store else { return }
        cursorID = nil
        do {
            try await store.setShownTopics(topics)
        } catch {
            errorText = "Could not change the topics (\(error)). Try again."
            return
        }
        await reload()
    }

    /// Unfolds a row in place, or folds it back.
    func toggleExpanded(_ id: String) {
        withAnimation(Motion.calm ? Motion.fade : Motion.unfold) {
            if expanded.remove(id) == nil { expanded.insert(id) }
        }
    }

    func openURL(_ item: Item) { Self.openWeb(item.url) }

    func openDiscussion(_ discussion: Discussion?) { Self.openWeb(discussion?.url) }

    /// The only way remote text reaches `NSWorkspace`: http or https with a host, nothing
    /// else, so a feed cannot make a click open a file, mount a share or call another app.
    @discardableResult
    static func openWeb(_ raw: String?, open: (URL) -> Bool = NSWorkspace.shared.open) -> Bool {
        guard let raw, Canonical.isWebURL(raw), let url = URL(string: raw) else { return false }
        return open(url)
    }

    // MARK: Popover lifecycle

    /// Returns the reload and refresh it starts, for the tests.
    @discardableResult
    func opened() -> Task<Void, Never>? {
        guard !isOpen else { return nil }
        isOpen = true
        guard frozenTime == nil else { return nil }
        // The entrance plays from the first frame the popover is on screen.
        developed = false
        opens += 1
        let open = opens
        entrance = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            // Closed in the meantime, or opened again: that open plays its own entrance.
            guard isOpen, open == opens else { return }
            self.developed = true
        }
        return Task {
            await reload(animated: false)
            if let age = refreshSettings.openRefreshAge { await refreshIfDue(minimumAge: age) }
        }
    }

    /// Counts opens, so a delayed entrance belongs to one open of the popover.
    private var opens = 0
    /// The delayed start of the last open's entrance; the tests wait for it instead of a clock.
    private(set) var entrance: Task<Void, Never>?

    func closed() {
        guard frozenTime == nil else { return }
        isOpen = false
        developed = false
        notice = nil
        noticeHovered = false
        search = nil
    }

    // MARK: Refresh

    /// Sources turned on, or a ranking chosen, while a refresh runs. The core refresh's
    /// follow-up pass fetches what is turned on during it, but not what is turned on after it
    /// returned (while the turning symbol stays on screen), nor a ranking chosen again after
    /// it was fetched and switched away from. So the refresh ends only when none is left: it
    /// asks the ones it did not fetch after they were turned on.
    private var pending: Set<String> = []

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        let started = Date()
        var only: Set<String>?
        while true {
            let offAtStart = (try? await store?.inactiveSources()) ?? []
            do {
                let fetched = try await runRefresh(only: only)
                // Off when this pass started and fetched by it: fetched after they were turned on.
                pending.subtract(fetched.intersection(offAtStart))
            } catch is RefreshBusy {
                // The CLI is refreshing the same database: not an error. Stay in the running
                // state until it ends, then show what it stored.
                waitingForOtherRefresh = true
                if let store { while Refresh.isRunning(store.path) { try? await Task.sleep(for: .seconds(1)) } }
                waitingForOtherRefresh = false
                // That refresh was not asked for them.
                if let only { pending.formUnion(only) }
            } catch {
                errorText = "Refresh did not finish (\(error)). Check the connection and try Refresh again."
            }
            // Keep the turning symbol on screen long enough to read as one refresh.
            let remaining = 1.1 - Date().timeIntervalSince(started)
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            await reload()
            // Nothing awaits between this check and the end, so no change can slip past it.
            guard !pending.isEmpty else { break }
            only = pending
            pending = []
        }
        refreshing = false
    }

    /// REFRESH HOOK. The one place the UI asks for new data: the core refresh, which runs
    /// off the main actor. A source that fails does not fail the refresh; the footer counts
    /// the failures and the status list names them. In demo mode nothing is fetched: the seeded data is nudged instead, so the
    /// refresh animation has something to show.
    /// `only` limits it to those sources (`pending`); their outcomes replace theirs alone.
    /// Returns the sources it fetched.
    private func runRefresh(only: Set<String>? = nil) async throws -> Set<String> {
        guard let store else { return [] }
        if demo {
            try await DemoData.simulateRefresh(store, now: Date())
            demoFetched = Date()
            return Set(Adapters.all.map(\.source))
        }
        lastAttempt = Date()
        let adapters = only.map { only in Adapters.all.filter { only.contains($0.source) } } ?? Adapters.all
        let summary = try await Refresh.run(store: store, http: http, adapters: adapters)
        let fetched = Set(summary.sources.map(\.source))
        let reasons = Dictionary(
            summary.sources.compactMap { result in result.error.map { (result.source, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let nothing = Set(summary.sources.filter { $0.windowCount == 0 }.map(\.source))
        if only == nil {
            failures = reasons
            empty = nothing
            if !summary.sources.isEmpty, failures.count == summary.sources.count {
                errorText = "No source answered. Check the connection, then try Refresh again."
            }
        } else {
            failures = failures.filter { !fetched.contains($0.key) }.merging(reasons) { $1 }
            empty = empty.subtracting(fetched).union(nothing)
        }
        return fetched
    }

    /// When the app last started a refresh; the tests set it back.
    var lastAttempt = Date.distantPast
    /// Where the refresh asks; the tests answer from fixtures.
    var http: HTTPClient = URLSessionHTTPClient()

    /// Refreshes when the oldest source is older than `minimumAge`: the background interval,
    /// or the age set for opening the popover (`RefreshSettings`).
    func refreshIfDue(minimumAge: TimeInterval) async {
        // A source that always fails never gets a last fetch; the attempt time stops it
        // from triggering a refresh on every open.
        guard store != nil, !demo, Date().timeIntervalSince(lastAttempt) >= minimumAge else { return }
        if Refresh.isDue(oldestLastFetch: await oldestLastFetch(), minimumAge: minimumAge) { await refresh() }
    }

    /// The oldest stored last fetch among the sources that are on; nil when one was never
    /// fetched, `distantFuture` when every source is off (nothing is due).
    private func oldestLastFetch() async -> Date? {
        guard let store else { return nil }
        let off = (try? await store.inactiveSources()) ?? []
        var oldest: Date? = off.count < Adapters.all.count ? .distantFuture : Date()
        for adapter in Adapters.all where !off.contains(adapter.source) {
            let fetched = try? await store.sourceState(for: adapter.source)?.lastFetch
            oldest = fetched.flatMap { fetched in oldest.map { min($0, fetched) } }
        }
        return oldest
    }

    /// Seconds until `refreshIfDue(minimumAge: interval)` would refresh: when both the
    /// oldest last fetch and the last attempt are `interval` old, rounded up to a whole
    /// minute. At least a minute, so a source that keeps failing is not asked in a loop, and
    /// at most `interval`.
    func secondsUntilDue(_ interval: TimeInterval, now: Date = Date()) async -> TimeInterval {
        let byFetch = (await oldestLastFetch()).map { $0.addingTimeInterval(interval).timeIntervalSince(now) } ?? 0
        let byAttempt = lastAttempt.addingTimeInterval(interval).timeIntervalSince(now)
        let wait = (max(byFetch, byAttempt) / 60).rounded(.up) * 60
        return min(interval, max(60, wait))
    }

    // MARK: Pinning

    @discardableResult
    func togglePin(_ item: Item) -> Task<Void, Never> {
        guard let store else { return Task {} }
        let pin = !isSaved(item)
        withAnimation(pin ? Motion.pin : Motion.unpin) {
            if pin {
                savedIDs.insert(item.id)
                // Just saved, so first in its section.
                saved.insert(item, at: 0)
            } else {
                savedIDs.remove(item.id)
                saved.removeAll { $0.id == item.id }
            }
        }
        return Task {
            do {
                // No row to save: the window cleanup (another refresh, the CLI) removed it
                // while it was on screen. Undo the pin by reading what is stored.
                guard try await store.setSaved(pin, id: item.id) else {
                    errorText = Self.notStored(pin ? "pin" : "unpin")
                    return await reload()
                }
            } catch {
                errorText = "Could not \(pin ? "pin" : "unpin") this (\(error)). Try again."
                await reload()
            }
        }
    }

    // MARK: Hide

    /// Hides an item for good (`Store.hide`), a story as a whole, also from one of its other
    /// sources. A pinned one is not hidden. The next row is selected when this one was.
    @discardableResult
    func hide(_ item: Item) -> Task<Void, Never> {
        let rows = entries
        let index = rows.firstIndex { $0.id == item.id || $0.others.contains { $0.id == item.id } }
        let row = index.map { rows[$0].item } ?? item
        guard let store, !isSaved(item), !isSaved(row) else { return Task {} }
        if let index, cursorID == item.id {
            cursorID = (rows.dropFirst(index + 1).first ?? rows.prefix(index).last)?.id
        }
        let task = Task {
            do {
                let hidden = try await store.hide(id: row.id)
                if hidden { hides.append(row.id) }
                // Not hidden: the row is gone, or was pinned meanwhile (the CLI), which the reload shows.
                if !hidden, try await store.item(id: row.id) == nil { errorText = Self.notStored("hide") }
                await reload()
                guard hidden else { return }
                say("Hidden", undoes: row.id)
            } catch {
                errorText = "Could not hide this (\(error)). Try again."
            }
        }
        hiding = task
        return task
    }

    /// What was hidden since the app started and not shown again, the last one last.
    private var hides: [String] = []
    /// The last hide or undo, which the next undo waits for: Command-Z right after H undoes
    /// that H, and twice in a row two hides.
    private var hiding: Task<Void, Never>?

    /// Undoes the last hide of this session, whether its notice is still up or not: the
    /// notice's Undo and Command-Z. Nothing to undo: nothing happens.
    @discardableResult
    func undoHide() -> Task<Void, Never> {
        let before = hiding
        let task = Task {
            await before?.value
            if let id = hides.last { await showAgain(id) }
        }
        hiding = task
        return task
    }

    /// Settings: one hidden thing (`Hidden.id`) is back, a story with all its sources.
    func showAgain(_ id: String) async { await unhide(id) { try await $0.unhide(id: id) } }

    /// Settings: everything hidden is back.
    func showHiddenAgain() async { await unhide(nil) { try await $0.unhideAll() } }

    /// `id` is what comes back, nil for everything.
    private func unhide(_ id: String?, _ change: (Store) async throws -> Void) async {
        guard let store else { return }
        do {
            try await change(store)
            hides.removeAll { id == nil || $0 == id }
            if let shown = hiddenID, id == nil || shown == id { notice = nil }
        } catch {
            errorText = "Could not show this again (\(error)). Try again."
        }
        await reload()
    }

    // MARK: Export

    /// Asks where to write one item as Markdown and writes it there: what `ainews export <id>`
    /// prints. Cancelling does nothing.
    @discardableResult
    func export(_ item: Item) -> Task<Void, Never> {
        guard let store else { return Task {} }
        return Task {
            var name: String?
            do {
                guard let (title, text) = try await markdown(item, store) else {
                    errorText = Self.notStored("export")
                    return await reload()
                }
                guard let url = await chooseFile(Markdown.fileName(title)) else { return }
                name = url.lastPathComponent
                // Not atomic: that writes a second file beside this one, and the panel gave
                // access to this one only (Downloads is a protected folder).
                try Data(text.utf8).write(to: url)
                say("Exported \(url.lastPathComponent)")
            } catch {
                errorText = name.map {
                    "Could not write \($0) (\(error.localizedDescription)). Export it again and choose another folder."
                } ?? "Could not export this (\(error)). Try again."
                exportFailed()
            }
        }
    }

    /// The item read again from the store, with its story's other sources; nil when it is gone.
    private func markdown(_ item: Item, _ store: Store) async throws -> (title: String, text: String)? {
        guard let stored = try await store.item(id: item.id) else { return nil }
        return (stored.title, Markdown.item(try await store.withOthers([stored])[0], off: try await store.disabledSources()))
    }

    // MARK: Copy

    /// Copies the url return opens, under the same rule (`openWeb`).
    func copyLink(_ item: Item) {
        guard Canonical.isWebURL(item.url) else { return }
        copy(item.url)
        say("Link copied")
    }

    /// Copies what `export` writes.
    @discardableResult
    func copyMarkdown(_ item: Item) -> Task<Void, Never> {
        guard let store else { return Task {} }
        return Task {
            do {
                guard let (_, text) = try await markdown(item, store) else {
                    errorText = Self.notStored("copy")
                    return await reload()
                }
                copy(text)
                say("Copied as Markdown")
            } catch {
                errorText = "Could not copy this (\(error)). Try again."
            }
        }
    }

    // MARK: Notice

    /// What the notice on screen is; an error covers good news.
    var noticeKind: NoticeKind { errorText != nil ? .error : hiddenID != nil ? .hidden : .done }

    /// Good news that goes by itself (`NoticeKind.seconds`), unless another notice takes its
    /// place. `undoes` is what was hidden.
    private func say(_ text: String, undoes id: String? = nil) {
        // The same words again (one hide after another) are no change the popover could announce.
        if isOpen, errorText == nil, notice == text { announce(text) }
        notice = text
        hiddenID = id
        startNoticeClock()
    }

    /// Starts the time of the good news over. It runs only while the popover is open, so the
    /// news of an export, whose panel closes the popover, waits for the next open, and not
    /// under the pointer.
    private func startNoticeClock() {
        noticeClock?.cancel()
        let kind: NoticeKind = hiddenID == nil ? .done : .hidden
        guard notice != nil, isOpen, !noticeHovered, let seconds = kind.seconds(voiceOver: voiceOver()) else { return }
        noticeClock = Task {
            await pause(seconds)
            if !Task.isCancelled { notice = nil }
        }
    }

    /// The window cleanup (another refresh, the CLI) removed the row while it was on screen.
    private static func notStored(_ verb: String) -> String {
        "Could not \(verb) this: it is no longer stored, because it left the "
            + "\(Constants.windowDays) day window. The lists now show what is stored."
    }

    // MARK: Keyboard

    /// Arrow keys move through the list and between tabs, return opens the link, C copies it, P pins,
    /// H hides (not on Saved),
    /// space unfolds a row, D, W and M pick the period, on Saved 1 to 4 pick All, News,
    /// Papers or GitHub and E exports the row, R refreshes, / opens the search, escape closes
    /// the search, then folds everything back, then clears the topic filter. C, P, H, E and
    /// space act on the row the arrows chose, else on the one under the pointer (`hoverID`).
    func handle(_ press: KeyPress) -> Bool {
        // With a modifier it is not a shortcut of the list; the key monitor has Command-F.
        press.modifiers.isDisjoint(with: [.command, .control, .option])
            && handle(key: press.key, characters: press.characters, repeats: press.phase == .repeat)
    }

    /// The same keys by value, for the app delegate's key monitor, which has no `KeyPress`.
    /// Both ways in end here, so this is the one place that keeps typing apart from the
    /// shortcuts: while the search field has the keyboard, every key is the field's but up,
    /// down, return and escape.
    /// `repeats` is a key held down: H selects the next row, so it must not hide that one too.
    func handle(key: KeyEquivalent, characters: String, repeats: Bool = false) -> Bool {
        if searchFocused, ![.upArrow, .downArrow, .return, .escape].contains(key) { return false }
        let current = cursorList.first { $0.id == cursorID }
        // Return is the arrows' alone: in the search field it must not open the row the pointer rests on.
        let row = current ?? entries.first { $0.id == hoverID }?.item
        switch key {
        case .downArrow: moveCursor(1)
        case .upArrow: moveCursor(-1)
        case .rightArrow: if let next = Tab(rawValue: tab.rawValue + 1) { select(next) }
        case .leftArrow: if let previous = Tab(rawValue: tab.rawValue - 1) { select(previous) }
        case .return: if let current { openURL(current) }
        case .space:
            // Only a row with something to unfold; else escape would fold an invisible change.
            guard let entry = entries.first(where: { $0.id == row?.id }), entry.unfolds else { return false }
            toggleExpanded(entry.id)
        case .escape:
            if search != nil {
                search = nil
            } else if !expanded.isEmpty {
                withAnimation(Motion.calm ? Motion.fade : Motion.unfold) { expanded = [] }
            } else if tab == .papers, !topics.isEmpty {
                Task { await setTopics([]) }
            } else {
                // Nothing to fold back: the popover takes escape and closes.
                return false
            }
        default:
            switch characters {
            case "p": if let row { togglePin(row) }
            case "c": if let row { copyLink(row) }
            case "h" where tab != .saved: if let row, !repeats { hide(row) }
            case "e" where tab == .saved: if let row { export(row) }
            case "r": Task { await refresh() }
            case "/": openSearch()
            case "d" where tab.hasPeriod: select(Period.daily)
            case "w" where tab.hasPeriod: select(Period.weekly)
            case "m" where tab.hasPeriod: select(Period.monthly)
            case "1" where tab == .saved: selectSaved(.saved)
            case "2" where tab == .saved: selectSaved(.news)
            case "3" where tab == .saved: selectSaved(.papers)
            case "4" where tab == .saved: selectSaved(.github)
            default: return false
            }
        }
        return true
    }

    /// Shows the search field, with its text if it was open already, and gives it the keyboard.
    func openSearch() {
        search = search ?? ""
        searchFocused = true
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
    /// 412, 1.2k, 48k. Rounded by quotient and remainder, so no `Int` overflows.
    static func compact(_ n: Int) -> String {
        if n < 1000 { return String(n) }
        if n < 10_000 {
            let tenths = (n + 50) / 100
            return tenths % 10 == 0 ? "\(tenths / 10)k" : "\(tenths / 10).\(tenths % 10)k"
        }
        let (thousands, rest) = n.quotientAndRemainder(dividingBy: 1000)
        return "\(thousands + (rest >= 500 ? 1 : 0))k"
    }

    /// 12m ago, 3h ago, 5d ago.
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }

    static func sourceName(_ source: String) -> String {
        Sources.all[source]?.name ?? source.replacingOccurrences(of: "_", with: " ").capitalized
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
