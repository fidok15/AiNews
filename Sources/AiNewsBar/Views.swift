import AiNewsCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var calm
    @FocusState private var focused: Bool

    var body: some View {
        let notice = model.errorText ?? model.notice
        // The list is the content. The bars are registered with it as safe area bars, so
        // rows scroll beneath them under the system's scroll edge effect, with no
        // dividers or fills of our own. The ground is the popover's own Liquid Glass.
        ItemList()
            .safeAreaBar(edge: .top, spacing: 0) {
                // No entrance here: the bars hold glass, which must be whole from the
                // first frame (`HoldsGlass`). The popover opening is their entrance.
                VStack(spacing: 10) {
                    Header().modifier(HoldsGlass(name: "header"))
                    TabBar().modifier(HoldsGlass(name: "tabs"))
                }
                .padding(.horizontal, Layout.margin)
                .padding(.top, 14)
                .padding(.bottom, 10)
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { Footer().modifier(HoldsGlass(name: "footer")) }
            // Both bars carry plain text, which the hard style is for.
            .scrollEdgeEffectStyle(.hard, for: .vertical)
            .frame(width: Layout.popover.width, height: Layout.popover.height)
            // After the frame: the header is wider than its slot, so what is inside it is laid
            // out wider than the popover, and a notice there lost its ends and its corners.
            .overlay(alignment: .bottom) {
                if let notice {
                    Notice(text: notice, kind: model.noticeKind).padding(.bottom, 28)
                        .transition(calm ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            // Once, when it is on screen: an open popover gets a notice, or opens on one.
            .onChange(of: model.isOpen ? notice : nil, initial: true) { _, text in if let text { model.announce(text) } }
            // Solid, the user's choice: the system's opaque window ground instead of the
            // glass, as Reduce Transparency gives. Regular paints nothing (rule 2).
            .background { if model.appearance.glass == .solid { Appearance.Glass.solidGround.ignoresSafeArea() } }
            // The accent picked in Settings: the selected segment, the pins (`PinButton`).
            // nil leaves the system's neutral selection. The segmented control takes it only
            // from here, not from inside the bar. The tab picker's selection takes no tint.
            .tint(model.appearance.accent.color)
            .environment(\.theme, scheme == .dark ? Theme.dark : Theme.light)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { model.handle($0) ? .handled : .ignored }
            .onChange(of: model.isOpen, initial: true) { focused = model.isOpen }
            // The search field is gone: the keyboard is the list's again.
            .onChange(of: model.search == nil) { if model.search == nil, model.isOpen { focused = true } }
            .contextMenu { StatusMenu() }
            .animation(Motion.fade, value: model.errorText)
            .animation(Motion.fade, value: model.notice)
    }
}

/// Opening the popover: each row settles into place a beat after the one above it.
/// Under Reduce Motion the rows only fade. Content only: glass never fades (see
/// `HoldsGlass`), so the bars and their controls are whole from the first frame and the
/// popover's own animation is their entrance.
struct Entrance: ViewModifier {
    let step: Int
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        content
            .opacity(model.developed ? 1 : 0)
            .offset(y: model.developed || calm ? 0 : 10)
            .animation(!model.developed ? nil : calm ? Motion.fade : Motion.entrance(step: step), value: model.developed)
            .environment(\.entering, true)
    }
}

/// Marks a view that holds Liquid Glass (system glass buttons, pickers, bordered controls)
/// or is a bar the system draws glass effects in. Glass at partial opacity, or before its
/// backdrop is there, draws dark until it settles, so such a view must never be inside
/// `Entrance` or fade. In debug builds it records the ones that are, for the test.
struct HoldsGlass: ViewModifier {
    let name: String
    #if DEBUG
    /// Each marked view laid out, by name, and whether it was inside `Entrance`.
    static var seen: [String: Bool] = [:]
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        content.transformEnvironment(\.entering) { entering in
            Self.seen[name] = (Self.seen[name] ?? false) || entering
        }
        #else
        content
        #endif
    }
}

private struct EnteringKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside `Entrance`.
    var entering: Bool {
        get { self[EnteringKey.self] }
        set { self[EnteringKey.self] = newValue }
    }
}

// MARK: Header

struct Header: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            // The title and the status are not controls, so they carry no glass.
            Label("AiNews", systemImage: AppMark.symbol).font(Face.appName).fixedSize()
            StatusDot()
            Spacer(minLength: 8)
            // Saved has no period: in the same place it picks which kind it shows. Both
            // switches are laid out and only the tab's one is shown, so the slot is as wide
            // as the wider one and the title does not move when the tab changes.
            ZStack(alignment: .trailing) {
                Picker("Period", selection: Binding(get: { model.period }, set: { model.select($0) })) {
                    ForEach(Period.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                // Shown or hidden at once, outside the tab change's animation: glass
                // does not fade (`HoldsGlass`).
                .animation(nil) { $0.opacity(model.tab.hasPeriod ? 1 : 0) }
                .disabled(!model.tab.hasPeriod)
                .accessibilityHidden(!model.tab.hasPeriod)
                Picker("Show", selection: Binding(get: { model.savedKind }, set: { model.selectSaved($0) })) {
                    ForEach([Tab.saved, .news, .papers, .github]) { Text($0.savedTitle).tag($0) }
                }
                .animation(nil) { $0.opacity(model.tab.hasPeriod ? 0 : 1) }
                .disabled(model.tab.hasPeriod)
                .accessibilityHidden(model.tab.hasPeriod)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            // Glass samples what is around it, so buttons that sit together share a container.
            GlassEffectContainer {
                HStack(spacing: 6) {
                    Menu { StatusMenu() } label: { Image(systemName: "gearshape") }
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Sources and quit")
                        .accessibilityLabel("Sources and quit")
                    RefreshButton()
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                // The glass buttons stay monochrome (rule 10) whatever the accent.
                .tint(nil)
            }
        }

        // A popover is a dense layout: the small control size keeps the row inside 420.
        .controlSize(.small)
    }
}

/// The app's mark, in the menu bar and in the header.
enum AppMark {
    static let symbol = "brain"
}

/// Green when every source answered the last refresh, amber when some did not. It pulses
/// while a refresh runs.
struct StatusDot: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let colour = model.statusColour
        Circle().fill(colour).frame(width: 8, height: 8)
            .background { if model.refreshing, !calm { Ripple(colour: colour) } }
            .opacity(model.refreshing && calm ? 0.5 : 1)
            .animation(Motion.fade, value: model.refreshing)
            .accessibilityLabel(model.statusText)
    }

    private struct Ripple: View {
        let colour: Color
        @Stored private var out = false

        var body: some View {
            Circle().stroke(colour, lineWidth: 1.5)
                .scaleEffect(out ? 2.8 : 1)
                .opacity(out ? 0 : 0.9)
                .onAppear { withAnimation(Motion.pulse) { out = true } }
        }
    }
}

extension AppModel {
    /// System colours: they have their own variants for Increase Contrast.
    var statusColour: Color {
        // A failure is news even before any source has answered once.
        !failedSources.isEmpty ? .orange : lastUpdated == nil ? .secondary : .green
    }

    var statusText: String {
        if waitingForOtherRefresh { return "Waiting for another refresh" }
        if refreshing { return demo ? "Refreshing" : "Checking \(enabledSources.count) sources" }
        if enabledSources.isEmpty { return "All sources off" }
        let failed = failedSources.count
        if failed > 0 { return failed == 1 ? "1 source failed" : "\(failed) sources failed" }
        return lastUpdated == nil ? "Not refreshed yet" : "All sources online"
    }

    func statusLine(_ source: SourceLine) -> String { "\(source.name): \(outcome(source))" }

    /// The outcome of a source's last refresh, or "off".
    func outcome(_ source: SourceLine) -> String {
        if !source.enabled { return "off" }
        if let error = source.error { return "failed (\(error.prefix(70)))" }
        // Answered, but nothing recent (Meta AI's blog at times): neither failed nor fresh.
        if empty.contains(source.id) { return "no posts in the last \(Constants.windowDays) days" }
        guard let fetched = source.lastFetch else { return "not fetched yet" }
        return "fetched \(Fmt.ago(fetched, now: max(now, fetched)))"
    }
}

/// The gear's menu, also behind the footer's status, in three levels: the categories (the
/// tabs News, Papers and GitHub), the sections of News, then each source. Every switch only
/// writes `disabled_sources`, so what is off is not requested at all.
struct StatusMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // News has 21 sources in five sections, so it opens as a submenu.
        let news = model.sources(feeding: .news)
        Menu("News: \(Self.state(news))") {
            switchAll(news, name: "news", title: "all news")
            ForEach(SourceGroup.allCases, id: \.self) { group in
                let lines = model.sources(in: group).filter { news.contains($0) }
                if !lines.isEmpty {
                    Section("\(group.rawValue): \(Self.state(lines))") {
                        switchAll(lines, name: group.rawValue, title: "all \(group.rawValue)")
                        ForEach(lines) { source in toggle(source) }
                    }
                }
            }
        }
        // Papers and GitHub have one source each: the category is that source.
        ForEach([Tab.papers, .github], id: \.self) { tab in
            ForEach(model.sources(feeding: tab)) { source in toggle(source, category: tab.title) }
        }
        // Where the GitHub tab's ranking comes from; the same binding as in Settings.
        Picker("Repository ranking", selection: model.rankingSetting) {
            ForEach(RepoRanking.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Divider()
        if model.canLaunchAtLogin {
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
        }
        Button("Refresh") { Task { await model.refresh() } }
        Button("Settings…") { model.openSettings() }
        Button("Quit AiNews") { NSApplication.shared.terminate(nil) }
    }

    /// How much of a set of sources is on, at a glance.
    static func state(_ lines: [SourceLine]) -> String {
        let off = lines.filter { !$0.enabled }.count
        return off == 0 ? "all on" : off == lines.count ? "all off" : "\(off) of \(lines.count) off"
    }

    /// Turns a whole set off, or on when all of it is off. Turning on refreshes once.
    private func switchAll(_ lines: [SourceLine], name: String, title: String) -> some View {
        let on = model.enabled(lines, name: name)
        return Button(on.wrappedValue ? "Turn \(title) off" : "Turn \(title) on") { on.wrappedValue.toggle() }
    }

    /// One source as a checkmark item, with the outcome of its last refresh.
    private func toggle(_ source: SourceLine, category: String? = nil) -> some View {
        Toggle((category.map { "\($0): " } ?? "") + model.statusLine(source),
               isOn: model.enabled([source], name: source.name))
    }
}

struct RefreshButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Button { Task { await model.refresh() } } label: {
            // The symbol turns while a refresh runs; under Reduce Motion it dims instead.
            Image(systemName: "arrow.clockwise")
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.refreshing && !calm)
                .opacity(model.refreshing && calm ? 0.4 : 1)
        }
        .help("Refresh")
        .accessibilityLabel(model.refreshing ? "Refreshing" : "Refresh")
    }
}

/// The four sections, as the system's tab picker: its selection, its press response and
/// its movement between tabs are the system's own.
struct TabBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Picker("Section", selection: Binding(get: { model.tab }, set: { model.select($0) })) {
            ForEach(Tab.allCases) { tab in
                Label(tab.title, systemImage: tab == .saved && !model.saved.isEmpty ? "pin.fill" : tab.symbol).tag(tab)
            }
        }
        .pickerStyle(.tabs)
        .labelsHidden()
        .controlSize(.large)
    }
}

// MARK: List

/// What one row of the list is.
struct Entry: Identifiable {
    let item: Item
    var others: [Item] = []
    var rank: Int?
    var id: String { item.id }
    /// The summary is what unfolds, with the other sources of a story. A repository's
    /// description is always shown, so it only gets longer. The chevron and space share it.
    var unfolds: Bool { item.summary?.isEmpty == false || !others.isEmpty }
}

/// One line of the list: a row, or the header of a section of Saved.
enum Line: Identifiable {
    case header(Tab, count: Int)
    case row(Entry)

    var id: String {
        switch self {
        case .header(let tab, _): "header-\(tab.title)"
        case .row(let entry): entry.id
        }
    }
}

extension AppModel {
    /// The rows of the current tab and period, in keyboard order.
    var entries: [Entry] {
        lines.compactMap { if case .row(let entry) = $0 { entry } else { nil } }
    }

    /// The lines of the current tab and period. Every tab draws through one list, so a row
    /// that is in both the old and the new selection moves instead of being replaced.
    var lines: [Line] {
        switch tab {
        case .news: stories.map { .row(Entry(item: $0.item, others: $0.others)) }
        // Ranked before the search, so a row keeps its rank in the full list.
        case .papers, .github: ranked.enumerated().filter { matches($1) }.map { .row(Entry(item: $1, rank: $0 + 1)) }
        case .saved:
            // One kind picked: its rows alone, the switch already says what they are.
            savedSections.flatMap { section in
                (savedKind == .saved ? [Line.header(section.tab, count: section.items.count)] : [])
                    + section.items.map { .row(Entry(item: $0, others: others(for: $0))) }
            }
        }
    }

    var emptyText: String {
        // A tab whose sources are off says that: it is why nothing is there.
        if !query.isEmpty, !tabIsOff { return "No matches for \"\(query)\"." }
        return switch tab {
        case .saved:
            switch savedKind {
            case .news: "No saved news yet.\nPin a story to keep it here."
            case .papers: "No saved papers yet.\nPin a paper to keep it here."
            case .github: "No saved repositories yet.\nPin a repository to keep it here."
            case .saved: "Nothing pinned yet.\nPin a story, a paper or a repository to keep it here."
            }
        case .news, .papers, .github:
            enabledSources.isEmpty ? "Every source is off.\nTurn sources on in the gear menu."
                : tabIsOff ? (tab == .news ? "Every news source is off.\nTurn them on here or in the gear menu."
                    : "\(sources(feeding: tab).first?.name ?? "Its source") is off.\nTurn it on here or in the gear menu.")
                : (lastUpdated == nil ? (refreshing ? "Fetching the first items.\nThis can take about a minute."
                    : "Nothing here yet.\nRefresh to fetch the first items.")
                : tab == .papers && !topics.isEmpty ? "No papers on these topics in this period.\nShow all topics, or try a longer period."
                : "Nothing in this period.\nTry a longer one.")
        }
    }

    /// Every source that feeds the current tab is off; Saved is fed by none.
    var tabIsOff: Bool {
        let feeding = sources(feeding: tab)
        return !feeding.isEmpty && feeding.allSatisfy { !$0.enabled }
    }

    /// The button under an empty tab whose sources are off.
    var turnOnLabel: String {
        tab == .news ? "Turn on news sources" : "Turn on \(sources(feeding: tab).first?.name ?? "the source")"
    }
}

struct ItemList: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let lines = model.lines
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 4).id("top").background(OverlayScroller())
                    // Outside the lazy stack, which drops what scrolls away: the field keeps the
                    // keyboard while the arrows walk far down. No fade, as for the topics.
                    if model.search != nil { SearchField().modifier(HoldsGlass(name: "search")).transition(.identity) }
                    LazyVStack(spacing: 0) {
                        // Its menu and button are system controls: they come and go without a fade.
                        if model.tab == .papers { TopicFilter().modifier(HoldsGlass(name: "topics")).transition(.identity) }
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            Group {
                                switch line {
                                case .header(let tab, let count): SectionHeader(tab: tab, count: count)
                                case .row(let entry):
                                    // A row before a header or at the end has no divider under it.
                                    let next = lines.indices.contains(index + 1) ? lines[index + 1] : nil
                                    Row(entry: entry, last: next.map { if case .header = $0 { true } else { false } } ?? true)
                                }
                            }
                            .modifier(Entrance(step: 2 + index))
                            .id(line.id)
                            .transition(transition)
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            .onChange(of: model.cursorID) { _, id in
                // Under Reduce Motion the list jumps to the row instead of gliding.
                if let id { withAnimation(calm ? nil : Motion.scroll) { proxy.scrollTo(id) } }
            }
            .onChange(of: model.tab) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.period) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.savedKind) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.search) { proxy.scrollTo("top", anchor: .top) }
        }
        .overlay {
            if lines.isEmpty {
                VStack(spacing: 12) {
                    VStack(spacing: 12) {
                        Image(systemName: model.tab.symbol).font(.title.weight(.light))
                        Text(model.emptyText).font(Face.body).multilineTextAlignment(.center)
                    }
                    .modifier(Entrance(step: 2))
                    .transition(.opacity)
                    // A system button: outside the entrance and the fade (`HoldsGlass`).
                    if model.tabIsOff {
                        Button(model.turnOnLabel) {
                            let feeding = model.sources(feeding: model.tab)
                            Task { await model.setEnabled(true, sources: feeding.map(\.id), name: model.tab.title) }
                        }
                        .controlSize(.small)
                        .modifier(HoldsGlass(name: "turn on"))
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 40)
                // The text fades in through its own entrance; the button must not fade.
                .transition(.identity)
            }
        }
    }

    /// Rows arrive from above and leave by shrinking back, so a refresh reads as new rows
    /// sliding in at the top.
    private var transition: AnyTransition {
        calm ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -14)),
            removal: .opacity.combined(with: .scale(scale: 0.96))
        )
    }
}

/// The head of a section of Saved: the kind's symbol, its name and how many are saved.
/// Plain text on the list, like the rows: it is a title, not a control (rule 8).
struct SectionHeader: View {
    let tab: Tab
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            Label(tab.title, systemImage: tab.symbol)
            Count(value: count).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(Face.section)
        .foregroundStyle(.primary)
        .padding(.horizontal, Layout.margin)
        .padding(.top, 12)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tab.title), \(count) saved")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Gives the scroll view it lies in overlay scrollers, a thin knob and no track, whatever
/// "Show scroll bars" says: the other kind is an opaque track down the popover's glass.
/// SwiftUI can only show or hide the indicator, so this sets AppKit's `scrollerStyle`, and
/// again whenever AppKit puts the system's kind back (the setting changed, a mouse came).
struct OverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}

    final class Finder: NSView {
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = enclosingScrollView?.observe(\.scrollerStyle, options: .initial) { scroll, _ in
                MainActor.assumeIsolated { if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay } }
            }
        }
    }
}

/// The line above the list while the search is open: the system's text field without its
/// bezel, which is opaque in every style (near-black in dark), on the fill of a row under
/// the pointer and as wide. No glass of its own: it scrolls with the rows on the popover's
/// glass (rules 3 and 4).
struct SearchField: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            // As it goes, the field writes its text back once more: that must not reopen the search.
            TextField("Search", text: Binding(get: { model.search ?? "" }, set: { if model.search != nil { model.search = $0 } }),
                      prompt: Text("Search this list").foregroundStyle(.secondary))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($typing)
                .onAppear { typing = model.searchFocused }
                // `/` or Command-F again puts the keyboard back; a click elsewhere takes it away.
                .onChange(of: model.searchFocused) { typing = model.searchFocused }
                .onChange(of: typing) { model.searchFocused = typing }
        }
        .font(Face.body)
        .padding(.horizontal, Layout.margin - Layout.rowInset)
        .padding(.vertical, 6)
        .background(concentric(9).fill(Color.primary.opacity(0.08)))
        // The symbol and the edge are the field too.
        .contentShape(Rectangle())
        .onTapGesture { model.searchFocused = true }
        .padding(.horizontal, Layout.rowInset)
        .padding(.vertical, 2)
    }
}

/// The first line of Papers: which topic labels it shows, as a menu of every label to tick
/// or untick. The label says at a glance whether a filter is on and how many labels it has.
struct TopicFilter: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let ticked = Topic.allCases.filter { model.topics.contains($0) }
        HStack(spacing: 6) {
            Menu {
                Button("Show all") { Task { await model.setTopics([]) } }
                    .disabled(ticked.isEmpty)
                Divider()
                ForEach(Topic.allCases, id: \.self) { topic in
                    Toggle(topic.name, isOn: model.shown(topic))
                }
            } label: {
                Label(
                    ticked.isEmpty ? "All topics" : ticked.count == 1 ? "1 topic" : "\(ticked.count) topics",
                    systemImage: ticked.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
                )
            }
            .fixedSize()
            .help("Choose the topics Papers shows")
            .accessibilityLabel(ticked.isEmpty ? "Topics: all papers" : "Topics: \(ticked.count) of \(Topic.allCases.count) ticked")
            if !ticked.isEmpty {
                Text(ticked.map(\.name).joined(separator: ", ")).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("Show all") { Task { await model.setTopics([]) } }
                    .help("Show papers on every topic")
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(Face.meta)
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .padding(.horizontal, Layout.margin)
        .padding(.vertical, 6)
    }
}

// MARK: Rows

/// A small tinted rounded rectangle: a source, a language, a paper's upvotes.
struct Chip<Content: View>: View {
    let tint: Hex
    @ViewBuilder let content: Content
    @Environment(\.theme) private var t

    var body: some View {
        content
            .font(Face.chip)
            .foregroundStyle(t.chipText(tint).c)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(t.chipFill(tint).c.opacity(t.chipOpacity)))
    }
}

/// A number that counts to its new value when it changes.
struct Count: View {
    let value: Int
    var body: some View {
        Text(Fmt.compact(value)).monospacedDigit().contentTransition(.numericText(value: Double(value)))
    }
}

struct PinButton: View {
    let item: Item
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let saved = model.isSaved(item)
        Button { model.togglePin(item) } label: {
            // Pinned, the pin fills and tilts in with a spring: it has been pushed in.
            Image(systemName: saved ? "pin.fill" : "pin")
                .font(Face.icon)
                .foregroundStyle(saved ? AnyShapeStyle(model.appearance.accent.color ?? .accentColor) : AnyShapeStyle(.secondary))
                .rotationEffect(.degrees(saved && !calm ? 28 : 0))
                .scaleEffect(saved ? 1.1 : 1)
                .animation(calm ? Motion.fade : saved ? Motion.pin : Motion.unpin, value: saved)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .help(saved ? "Unpin" : "Pin")
        .accessibilityLabel(saved ? "Unpin" : "Pin")
    }
}

/// Saves the item as a Markdown file; only on Saved.
struct ExportButton: View {
    let item: Item
    #if DEBUG
    /// The buttons that were made, by item, for the test. Not in a release build.
    static var made: Set<String> = []
    #endif

    init(item: Item) {
        self.item = item
        #if DEBUG
        Self.made.insert(item.id)
        #endif
    }
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button { model.export(item) } label: {
            Image(systemName: "square.and.arrow.down")
                .font(Face.icon)
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .help("Export as Markdown")
        .accessibilityLabel("Export as Markdown")
    }
}

struct Row: View {
    let entry: Entry
    let last: Bool
    #if DEBUG
    /// The rows that were made, by id: the test that keeps the list lazy reads them. Not in
    /// a release build.
    static var made: Set<String> = []
    #endif

    init(entry: Entry, last: Bool) {
        self.entry = entry
        self.last = last
        #if DEBUG
        Self.made.insert(entry.id)
        #endif
    }
    @EnvironmentObject private var model: AppModel
    @Stored private var hover = false
    @Stored private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private var item: Item { entry.item }

    var body: some View {
        let open = model.expanded.contains(item.id)
        let saved = model.isSaved(item)
        HStack(alignment: .top, spacing: 8) {
            leading
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(Face.title).foregroundStyle(.primary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if item.kind == .repo, let about = item.summary, !about.isEmpty {
                    Text(about).font(Face.body).foregroundStyle(.secondary).lineLimit(open ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                meta.font(Face.meta).foregroundStyle(.secondary).lineLimit(1)
                if item.kind == .paper, !item.topics.isEmpty { topics }
                ForEach(model.discussions(entry), id: \.url) { DiscussionLine(discussion: $0) }
                if open { unfolded.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.tab == .saved {
                // Beside the pin, not under the chevron, so the row does not grow; quiet like
                // the chevron.
                ExportButton(item: item)
                    .opacity(hover || model.cursorID == item.id ? 1 : 0)
                    .padding(.trailing, -8)
            }
            VStack(spacing: 0) {
                PinButton(item: item)
                if entry.unfolds, item.kind != .repo {
                    Button { model.toggleExpanded(item.id) } label: {
                        // The chevron turns over; under Reduce Motion the symbol is swapped instead.
                        Image(systemName: open && calm ? "chevron.up" : "chevron.down")
                            .font(Face.glyph)
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open && !calm ? 180 : 0))
                            .frame(width: 26, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(Press())
                    // Quiet until the row is under the pointer or the keyboard.
                    .opacity(open || hover || model.cursorID == item.id ? 1 : 0)
                    .help(open ? "Show less" : unfoldLabel)
                    .accessibilityLabel(open ? "Show less" : unfoldLabel)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, Layout.margin - Layout.rowInset)
        .padding(.trailing, 4)
        .background(
            concentric(9)
                .fill(Color.primary.opacity(hover || model.cursorID == item.id ? 0.08 : 0))
        )
        .overlay(
            concentric(9)
                .stroke(model.appearance.accent.focus.opacity(model.cursorID == item.id ? 1 : 0), lineWidth: 1.5)
        )
        .scaleEffect(pressed ? 0.985 : 1)
        .padding(.horizontal, Layout.rowInset)
        .overlay(alignment: .bottom) {
            Divider().padding(.horizontal, Layout.margin).opacity(last ? 0 : 1)
        }
        .contentShape(Rectangle())
        .onHover { over in
            hover = over
            // For the keys. The next row may have said it is under the pointer already.
            if over { model.hoverID = item.id } else if model.hoverID == item.id { model.hoverID = nil }
        }
        // A press scales the row; letting go inside it opens the link.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in pressed = true }
                .onEnded { drag in
                    pressed = false
                    if abs(drag.translation.width) < 6, abs(drag.translation.height) < 6 { model.openURL(item) }
                }
        )
        .animation(Motion.hover, value: hover)
        .animation(Motion.hover, value: model.cursorID == item.id)
        .animation(Motion.press, value: pressed)
        // In place of the root view's menu. The system's menu, nothing drawn.
        .contextMenu {
            Button("Open") { model.openURL(item) }
            Button("Copy link") { model.copyLink(item) }
            Button("Copy as Markdown") { model.copyMarkdown(item) }
            Divider()
            Button(saved ? "Unpin" : "Pin") { model.togglePin(item) }
            if model.tab != .saved { Button("Hide") { model.hide(item) }.disabled(saved) }
            if model.tab == .saved { Button("Export as Markdown…") { model.export(item) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openURL(item) }
        .accessibilityAction(named: saved ? "Unpin" : "Pin") { model.togglePin(item) }
        .accessibilityActions {
            Button("Copy link") { model.copyLink(item) }
            if model.tab != .saved, !saved { Button("Hide") { model.hide(item) } }
            if model.tab == .saved { Button("Export as Markdown") { model.export(item) } }
        }
    }

    private var unfoldLabel: String {
        item.kind == .paper ? "Show abstract" : entry.others.isEmpty ? "Show summary" : "Show summary and sources"
    }

    /// The rank in Papers and GitHub. Saved has none: its section header names the kind.
    @ViewBuilder private var leading: some View {
        if let rank = entry.rank {
            Text("\(rank)").font(Face.rank).foregroundStyle(.secondary)
                .frame(width: 20, height: 18)
                .accessibilityLabel("Number \(rank)")
        }
    }

    /// The line under the title: a chip, then the facts, as in the mockup.
    @ViewBuilder private var meta: some View {
        let age = Fmt.ago(item.publishedAt, now: model.now)
        HStack(spacing: 5) {
            switch item.kind {
            case .news:
                Chip(tint: Tint.source(item.source)) { Text(Fmt.sourceName(item.source)) }
                Text(age)
                if !entry.others.isEmpty {
                    dot
                    Button { model.toggleExpanded(item.id) } label: { Text("\(entry.others.count + 1) sources") }
                        .buttonStyle(Press())
                        .accessibilityLabel("\(entry.others.count + 1) sources carry this")
                }
                if let discussion = item.ownDiscussion {
                    dot
                    Button { model.openDiscussion(discussion) } label: {
                        HStack(spacing: 5) {
                            if let points = discussion.points {
                                HStack(spacing: 3) { Count(value: points); Text(discussion.pointsWord) }
                            }
                            if let comments = discussion.comments {
                                if discussion.points != nil { dot }
                                Text("\(comments) comments")
                            }
                            // Lobsters' feed carries no numbers, only the thread.
                            if discussion.points == nil && discussion.comments == nil { Text("Discussion") }
                        }
                    }
                    .buttonStyle(Press())
                    .help("Open the discussion")
                }
            case .paper:
                // The upvotes open the paper's Hugging Face page, the stars its code.
                Button { AppModel.openWeb(item.extra["hf_url"]) } label: {
                    Chip(tint: Tint.source("huggingface")) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrowtriangle.up.fill").imageScale(.small)
                            Count(value: item.score ?? 0).font(Face.number)
                        }
                    }
                }
                .buttonStyle(Press())
                .disabled(item.extra["hf_url"] == nil)
                .help("Open on Hugging Face")
                .accessibilityLabel("\(item.score ?? 0) upvotes")
                .accessibilityHint("Opens the paper on Hugging Face")
                if let authors = Fmt.authors(item, limit: 2) { Text(authors).layoutPriority(-1) }
                dot
                Text(age).fixedSize()
                if let stars = Int(item.extra["github_stars"] ?? "") {
                    dot
                    Button { AppModel.openWeb(item.extra["github_url"]) } label: {
                        stat("star.fill", stars, label: "stars on GitHub")
                    }
                    .buttonStyle(Press())
                    .disabled(item.extra["github_url"] == nil)
                    .help("Open the code on GitHub")
                    .accessibilityHint("Opens the code on GitHub")
                }
            case .repo:
                if let language = item.extra["language"] {
                    // Tinted like a source chip, so Python, TypeScript and Go are told
                    // apart by more than a dot; the chip rule keeps the name readable.
                    Chip(tint: Tint.language(language)) { Text(language) }
                }
                if model.tab != .saved, let gained = model.starsGained(item) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.right").imageScale(.small)
                        Count(value: gained).font(Face.number)
                        Text(model.period.phrase)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(gained) stars gained \(model.period.phrase)")
                    dot
                }
                if let total = Int(item.extra["stars_total"] ?? "") { stat("star.fill", total, label: "stars in total") }
            }
        }
    }

    /// A paper's topic labels, on their own line so three of the longest fit. In Papers a
    /// label shows only papers with that label; again, it shows all. A paper without labels
    /// has no such line.
    private var topics: some View {
        HStack(spacing: 5) {
            ForEach(item.topics, id: \.self) { topic in
                let hint = model.topics == [topic] ? "Show all papers" : "Show only papers on \(topic.name)"
                Button { Task { await model.showOnly(topic) } } label: {
                    Chip(tint: Tint.topic(topic.rawValue)) { Text(topic.name) }
                }
                .buttonStyle(Press())
                .disabled(model.tab != .papers)
                .help(hint)
                .accessibilityLabel(hint)
            }
        }
    }

    private var dot: some View { Text("•").accessibilityHidden(true) }

    private func stat(_ symbol: String, _ value: Int, label: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).imageScale(.small)
            Count(value: value)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label)")
    }

    /// What a row unfolds to: the abstract or summary, and the other sources of the story.
    private var unfolded: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.kind != .repo, let summary = item.summary, !summary.isEmpty {
                Text(summary).font(Face.body).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            ForEach(entry.others, id: \.id) { other in
                Button { model.openURL(other) } label: {
                    HStack(spacing: 6) {
                        Chip(tint: Tint.source(other.source)) { Text(Fmt.sourceName(other.source)) }
                        Text(other.title).font(Face.meta).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(model.appearance.accent.focus.opacity(model.cursorID == other.id ? 1 : 0), lineWidth: 1.5)
                    )
                    .padding(.horizontal, -3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .id(other.id)
                .accessibilityLabel("\(Fmt.sourceName(other.source)): \(other.title)")
            }
        }
        .padding(.trailing, 4)
    }
}

/// The line that hangs under a story a community is discussing: a connector, the
/// community's triangle, the points and comments when it has them, and an arrow. It opens
/// the discussion.
struct DiscussionLine: View {
    let discussion: Discussion?
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button { model.openDiscussion(discussion) } label: {
            HStack(spacing: 5) {
                Connector().stroke(.tertiary, lineWidth: 1).frame(width: 9, height: 9).offset(y: -3)
                Image(systemName: "arrowtriangle.up.fill").imageScale(.small)
                    .foregroundStyle((discussion?.tint ?? Tint.neutral).c)
                let name = discussion?.community ?? "a community"
                // Lobsters has no numbers to follow the name.
                Text(discussion?.points == nil && discussion?.comments == nil ? "Discussed on \(name)" : "\(name):")
                if let points = discussion?.points {
                    HStack(spacing: 3) { Count(value: points); Text(discussion?.pointsWord ?? "pts") }
                }
                if let comments = discussion?.comments {
                    if discussion?.points != nil { Text("•") }
                    Text("\(comments) comments")
                }
                Image(systemName: "arrow.up.right").imageScale(.small)
            }
            .font(Face.meta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .padding(.leading, 2)
        .help("Open the discussion")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the discussion")
    }

    /// Down, then across: the line hangs from the row above it.
    private struct Connector: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX + 0.5, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX + 0.5, y: rect.maxY - 0.5))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 0.5))
            }
        }
    }
}

// MARK: Footer

struct Footer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Text(model.updatedText(now: model.now) + " • Local SQLite • Built with SwiftUI").lineLimit(1)
            Spacer(minLength: 4)
            if model.failedSources.isEmpty || model.refreshing {
                status
            } else {
                // Something failed: the count opens the list that says what.
                Menu { StatusMenu() } label: { status }
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Show which sources failed")
            }
        }
        .font(Face.footer)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Layout.margin)
        .padding(.vertical, 8)
    }

    private var status: some View {
        HStack(spacing: 5) {
            Text(model.statusText).fixedSize()
            Circle().fill(model.statusColour).frame(width: 7, height: 7)
        }
    }
}

// MARK: Notice

/// Says what went wrong and what to do about it, or what was done, with Undo after hiding.
/// It lies over the rows, as wide as a row's highlight and with its corners and its text
/// edge. Its ground is opaque, by the chip rule (`Theme.notice`), so it reads the same over
/// any row, on the glass and on Solid. Not a material, which takes the colour of the row under
/// it and greys; not glass, which would lie on the popover's glass (rule 3) and must not fade.
struct Notice: View {
    let text: String
    let kind: NoticeKind
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // The text says it too.
            Image(systemName: kind.symbol).foregroundStyle(kind.colour).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if kind == .hidden { action("Undo") { model.undoHide() } }
            // What does not go by itself.
            if kind.seconds(voiceOver: model.voiceOver()) == nil {
                // Only the one shown: an error covers the good news.
                action("Dismiss") { if kind == .error { model.errorText = nil } else { model.notice = nil } }
            }
        }
        .font(Face.body)
        .foregroundStyle(t.ink.c)
        .padding(.leading, Layout.margin - Layout.rowInset)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(minHeight: 32)
        .background(concentric(9).fill(t.notice.c))
        .overlay(concentric(9).stroke(.separator, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { model.noticeHovered = $0 }
        // Gone from under the pointer: the next one starts without it.
        .onDisappear { model.noticeHovered = false }
        .padding(Layout.rowInset)
    }

    /// A text button as in the rows (`Press`), semibold because it stands beside plain text.
    private func action(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).font(Face.action).padding(.horizontal, 6).frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(Press())
    }
}

extension NoticeKind {
    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .hidden: "eye.slash.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    /// The system's colours, as in the status dot.
    var colour: Color {
        switch self {
        case .done: .green
        case .hidden: .secondary
        case .error: .orange
        }
    }
}
