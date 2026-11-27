import AiNewsCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        let t = scheme == .dark ? Theme.dark : Theme.light
        VStack(spacing: 0) {
            Header().modifier(Entrance(step: 0))
            TabBar().modifier(Entrance(step: 1))
            Rectangle().fill(t.separator).frame(height: 1).padding(.top, 10)
            ItemList()
            Footer().modifier(Entrance(step: 9))
        }
        .overlay(alignment: .bottom) {
            if let text = model.errorText {
                Notice(text: text).padding(.bottom, Layout.footer).transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .frame(width: Layout.popover.width, height: Layout.popover.height)
        .background(Ground())
        .clipped()
        .environment(\.theme, t)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { model.handle($0) ? .handled : .ignored }
        .background(WindowWatcher { visible in
            if visible { focused = true; model.opened() } else { model.closed() }
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focused = true
        }
        .contextMenu { StatusMenu() }
        .animation(Motion.fade, value: model.errorText)
    }
}

/// Tells when the popover is shown and hidden. The menu bar window keeps its view alive
/// between openings, so `onAppear` fires once only, and the window does not always become
/// key; whether it is on screen is the signal that holds.
struct WindowWatcher: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private let onChange: @MainActor (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            observer.map(NotificationCenter.default.removeObserver)
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            guard let window else { return }
            onChange(window.occlusionState.contains(.visible))
        }
    }
}

/// Opening the popover: each part settles into place a beat after the one above it.
/// Under Reduce Motion the parts only fade.
struct Entrance: ViewModifier {
    let step: Int
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        content
            .opacity(model.developed ? 1 : 0)
            .offset(y: model.developed || calm ? 0 : 10)
            .animation(!model.developed ? nil : calm ? Motion.fade : Motion.entrance(step: step), value: model.developed)
    }
}

// MARK: Header

struct Header: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: AppMark.symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(t.tint.c)
                .accessibilityHidden(true)
            Text("AiNews").font(Face.appName).foregroundStyle(t.ink.c).fixedSize()
            StatusDot().padding(.leading, 3)
            Spacer(minLength: 8)
            Segmented(
                values: Period.allCases, selected: model.period, fill: t.capsule.c, radius: 7, height: 24,
                select: { model.select($0) }
            ) { period, selected in
                Text(period.title).font(Face.segment).foregroundStyle(selected ? t.onCapsule.c : t.ink.c)
            }
            .disabled(!model.tab.hasPeriod)
            .opacity(model.tab.hasPeriod ? 1 : 0.35)
            .accessibilityLabel("Period")
            Menu { StatusMenu() } label: {
                Image(systemName: "gearshape").font(Face.icon).foregroundStyle(t.ink.c)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sources and quit")
            .accessibilityLabel("Sources and quit")
            RefreshButton()
        }
        .padding(.leading, Layout.margin)
        .padding(.trailing, 10)
        .frame(height: Layout.header)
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
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let colour = model.statusColour(t)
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
    func statusColour(_ t: Theme) -> Color {
        lastUpdated == nil ? t.secondary : failedSources.isEmpty ? t.ok.c : t.warn.c
    }

    var statusText: String {
        if refreshing { return demo ? "Refreshing" : "Checking \(sources.count) sources" }
        if lastUpdated == nil { return "Not refreshed yet" }
        let failed = failedSources.count
        return failed == 0 ? "All sources online" : failed == 1 ? "1 source failed" : "\(failed) sources failed"
    }

    func statusLine(_ source: SourceLine) -> String {
        if let error = source.error { return "\(source.name): failed (\(error.prefix(70)))" }
        guard let fetched = source.lastFetch else { return "\(source.name): not fetched yet" }
        return "\(source.name): fetched \(Fmt.ago(fetched, now: max(now, fetched)))"
    }
}

/// The gear's menu, also behind the footer's status: every source, then Refresh and Quit.
struct StatusMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("Sources at the last refresh") {
            ForEach(model.sources) { source in
                Label(model.statusLine(source), systemImage: source.error == nil ? "checkmark.circle" : "exclamationmark.triangle")
            }
        }
        Divider()
        Button("Refresh") { Task { await model.refresh() } }
        Button("Quit AiNews") { NSApplication.shared.terminate(nil) }
    }
}

struct RefreshButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Button { Task { await model.refresh() } } label: {
            Group {
                if model.refreshing, !calm { Turning() } else { symbol.opacity(model.refreshing ? 0.4 : 1) }
            }
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .help("Refresh")
        .accessibilityLabel(model.refreshing ? "Refreshing" : "Refresh")
    }

    private var symbol: some View {
        Image(systemName: "arrow.clockwise").font(Face.icon).foregroundStyle(t.ink.c)
    }

    private struct Turning: View {
        @Environment(\.theme) private var t
        @Stored private var turned = false

        var body: some View {
            Image(systemName: "arrow.clockwise").font(Face.icon).foregroundStyle(t.tint.c)
                .rotationEffect(.degrees(turned ? 360 : 0))
                .onAppear { withAnimation(Motion.spin) { turned = true } }
        }
    }
}

/// A row of choices in one glass bar. The fill behind the selected one slides to the next
/// with a spring; thin separators stand between the ones that are not selected.
struct Segmented<Value: Hashable, Label: View>: View {
    let values: [Value]
    let selected: Value
    let fill: Color
    let radius: CGFloat
    let height: CGFloat
    var equal = false
    let select: (Value) -> Void
    @ViewBuilder let label: (Value, Bool) -> Label
    @Environment(\.theme) private var t
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.element) { index, value in
                let on = value == selected
                Button { select(value) } label: {
                    label(value, on)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .frame(maxWidth: equal ? .infinity : nil)
                        .frame(height: height)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill)
                                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "selected", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .accessibilityAddTraits(on ? .isSelected : [])
                if index < values.count - 1 {
                    Rectangle().fill(t.ink.c.opacity(0.16))
                        .frame(width: 1, height: height * 0.5)
                        .opacity(on || values[index + 1] == selected ? 0 : 1)
                }
            }
        }
        .padding(3)
        .modifier(GlassBar(shape: RoundedRectangle(cornerRadius: radius + 3, style: .continuous)))
    }
}

struct TabBar: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Segmented(
            values: Tab.allCases, selected: model.tab, fill: t.accent.c, radius: 8, height: 30, equal: true,
            select: { model.select($0) }
        ) { tab, selected in
            HStack(spacing: 6) {
                Group {
                    if tab == .saved {
                        // The Saved tab acknowledges a pin: its symbol bounces.
                        Image(systemName: selected || !model.saved.isEmpty ? "pin.fill" : "pin")
                            .symbolEffect(.bounce, value: calm ? 0 : model.pinPulse)
                    } else {
                        Image(systemName: tab.symbol)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                Text(tab.title).font(Face.tab)
            }
            .foregroundStyle(selected ? t.onAccent.c : t.ink.c)
        }
        .padding(.horizontal, 12)
    }
}

// MARK: List

/// What one row of the list is.
struct Entry: Identifiable {
    let item: Item
    var others: [Item] = []
    var rank: Int?
    var id: String { item.id }
}

extension AppModel {
    /// The rows of the current tab and period. Every tab draws through one list, so a row
    /// that is in both the old and the new selection moves instead of being replaced.
    var entries: [Entry] {
        switch tab {
        case .news: newsDays.flatMap(\.rows).map { Entry(item: $0.item, others: $0.others) }
        case .papers, .github: ranked.enumerated().map { Entry(item: $1, rank: $0 + 1) }
        case .saved: saved.map { Entry(item: $0, others: others(for: $0)) }
        }
    }

    var emptyText: String {
        switch tab {
        case .saved: "Nothing pinned yet.\nPin a story, a paper or a repository to keep it here."
        case .news, .papers, .github:
            lastUpdated == nil ? "Nothing here yet.\nRefresh to fetch the first items." : "Nothing in this period.\nTry a longer one."
        }
    }
}

struct ItemList: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let entries = model.entries
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 4).id("top")
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        Row(entry: entry, last: index == entries.count - 1)
                            .modifier(Entrance(step: 2 + index))
                            .id(entry.id)
                            .transition(transition)
                    }
                }
                .padding(.bottom, 4)
            }
            .onChange(of: model.cursorID) { _, id in
                if let id { withAnimation(Motion.scroll) { proxy.scrollTo(id) } }
            }
            .onChange(of: model.tab) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.period) { proxy.scrollTo("top", anchor: .top) }
        }
        .overlay {
            if entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.tab.symbol).font(.system(size: 24, weight: .light))
                    Text(model.emptyText).font(Face.body).lineSpacing(3).multilineTextAlignment(.center)
                }
                .foregroundStyle(t.secondary)
                .padding(.horizontal, 40)
                .modifier(Entrance(step: 2))
                .transition(.opacity)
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
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint.c.opacity(t.chipFill)))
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
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let saved = model.isSaved(item)
        Button { model.togglePin(item) } label: {
            // Pinned, the pin fills and tilts in with a spring: it has been pushed in.
            Image(systemName: saved ? "pin.fill" : "pin")
                .font(Face.icon)
                .foregroundStyle(saved ? t.tint.c : t.secondary)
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

struct Row: View {
    let entry: Entry
    let last: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Stored private var hover = false
    @Stored private var pressed = false

    private var item: Item { entry.item }
    /// The summary is what unfolds, with the other sources of a story. A repository's
    /// description is always shown, so it only gets longer.
    private var unfolds: Bool { item.summary?.isEmpty == false || !entry.others.isEmpty }

    var body: some View {
        let open = model.expanded.contains(item.id)
        let saved = model.isSaved(item)
        HStack(alignment: .top, spacing: 8) {
            leading
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(Face.title).foregroundStyle(t.ink.c).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if item.kind == .repo, let about = item.summary, !about.isEmpty {
                    Text(about).font(Face.body).foregroundStyle(t.secondary).lineLimit(open ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                meta.font(Face.meta).foregroundStyle(t.secondary).lineLimit(1)
                if !item.isCommunity, let carrier = ([item] + entry.others).first(where: { $0.discussionURL != nil }) {
                    DiscussionLine(item: carrier)
                }
                if open { unfolded.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                PinButton(item: item)
                if unfolds, item.kind != .repo {
                    Button { model.toggleExpanded(item.id) } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(t.secondary)
                            .rotationEffect(.degrees(open ? 180 : 0))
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
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(t.ink.c.opacity(hover || model.cursorID == item.id ? 0.08 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(t.tint.c.opacity(model.cursorID == item.id ? 0.9 : 0), lineWidth: 1.5)
        )
        .scaleEffect(pressed ? 0.985 : 1)
        .padding(.horizontal, Layout.rowInset)
        .overlay(alignment: .bottom) {
            Rectangle().fill(t.separator).frame(height: 1).padding(.horizontal, Layout.margin).opacity(last ? 0 : 1)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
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
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openURL(item) }
        .accessibilityAction(named: saved ? "Unpin" : "Pin") { model.togglePin(item) }
    }

    private var unfoldLabel: String {
        item.kind == .paper ? "Show abstract" : entry.others.isEmpty ? "Show summary" : "Show summary and sources"
    }

    /// The rank in Papers and GitHub; the kind in Saved, with the tab's symbol.
    @ViewBuilder private var leading: some View {
        if model.tab == .saved {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(t.secondary)
                .frame(width: 20, height: 18)
                .accessibilityLabel(item.kind.name)
        } else if let rank = entry.rank {
            Text("\(rank)").font(Face.rank).foregroundStyle(t.secondary)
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
                if item.isCommunity, let points = item.score {
                    dot
                    Button { model.openDiscussion(item) } label: {
                        HStack(spacing: 5) {
                            HStack(spacing: 3) { Count(value: points); Text(item.pointsWord) }
                            if let comments = item.comments { dot; Text("\(comments) comments") }
                        }
                    }
                    .buttonStyle(Press())
                    .help("Open the discussion")
                }
            case .paper:
                Chip(tint: Tint.source("huggingface")) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrowtriangle.up.fill").font(.system(size: 7))
                        Count(value: item.score ?? 0).font(Face.number)
                    }
                }
                .accessibilityLabel("\(item.score ?? 0) upvotes")
                if let authors = Fmt.authors(item, limit: 2) { Text(authors).layoutPriority(-1) }
                dot
                Text(age).fixedSize()
                if let stars = Int(item.extra["github_stars"] ?? "") {
                    dot
                    stat("star.fill", stars, label: "stars on GitHub")
                }
            case .repo:
                if let language = item.extra["language"] {
                    Chip(tint: Tint.language(language)) { Text(language) }
                }
                if model.tab != .saved, let gained = model.starsGained(item) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        Count(value: gained).font(Face.number)
                        Text(model.period.phrase)
                    }
                    .foregroundStyle(t.ink.c)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(gained) stars gained \(model.period.phrase)")
                    dot
                }
                if let total = Int(item.extra["stars_total"] ?? "") { stat("star.fill", total, label: "stars in total") }
            }
        }
    }

    private var dot: some View { Text("•").accessibilityHidden(true) }

    private func stat(_ symbol: String, _ value: Int, label: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9))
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
                Text(summary).font(Face.body).lineSpacing(2.5).foregroundStyle(t.ink.c.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            ForEach(entry.others, id: \.id) { other in
                Button { model.openURL(other) } label: {
                    HStack(spacing: 6) {
                        Chip(tint: Tint.source(other.source)) { Text(Fmt.sourceName(other.source)) }
                        Text(other.title).font(Face.meta).foregroundStyle(t.ink.c.opacity(0.88)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(t.tint.c.opacity(model.cursorID == other.id ? 0.9 : 0), lineWidth: 1.5)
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

extension Item {
    var comments: Int? { Int(extra["hn_comments"] ?? extra["num_comments"] ?? "") }
    var pointsWord: String { source == "reddit" ? "upvotes" : "pts" }
}

/// The line that hangs under a story a community is discussing: a connector, the orange
/// triangle, the points and comments, and an arrow. It opens the discussion.
struct DiscussionLine: View {
    let item: Item
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        let hackerNews = item.extra["hn_url"] != nil
        let points = Int(item.extra["hn_points"] ?? "") ?? item.score
        Button { model.openDiscussion(item) } label: {
            HStack(spacing: 5) {
                Connector().stroke(t.ink.c.opacity(0.3), lineWidth: 1).frame(width: 9, height: 9).offset(y: -3)
                Image(systemName: "arrowtriangle.up.fill").font(.system(size: 8))
                    .foregroundStyle((hackerNews ? Tint.hackerNews : Tint.source("reddit")).c)
                Text(hackerNews ? "Hacker News:" : "Reddit:")
                if let points {
                    HStack(spacing: 3) { Count(value: points); Text(hackerNews ? "pts" : "upvotes") }
                }
                if let comments = item.comments { Text("•"); Text("\(comments) comments") }
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .medium))
            }
            .font(Face.meta)
            .foregroundStyle(t.secondary)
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
    @Environment(\.theme) private var t

    var body: some View {
        HStack(spacing: 6) {
            Text(updated + " • Local SQLite • Built with SwiftUI").lineLimit(1)
            Spacer(minLength: 4)
            if model.failedSources.isEmpty || model.refreshing {
                status
            } else {
                // Something failed: the count opens the list that says what.
                Menu { StatusMenu() } label: { status }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Show which sources failed")
            }
        }
        .font(Face.footer)
        .foregroundStyle(t.secondary)
        .padding(.horizontal, Layout.margin)
        .frame(height: Layout.footer)
        .overlay(alignment: .top) { Rectangle().fill(t.separator).frame(height: 1) }
    }

    private var status: some View {
        HStack(spacing: 5) {
            Text(model.statusText).fixedSize()
            Circle().fill(model.statusColour(t)).frame(width: 7, height: 7)
        }
    }

    private var updated: String {
        guard let date = model.lastUpdated else { return "Not updated yet" }
        return model.refreshing ? "Updating" : "Updated \(Fmt.ago(date, now: max(model.now, date)))"
    }
}

// MARK: Notice

/// Says what went wrong and what to do about it.
struct Notice: View {
    let text: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(text).font(Face.body).lineSpacing(2).foregroundStyle(t.ink.c)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss") { model.errorText = nil }
                .buttonStyle(Press())
                .font(Face.segment)
                .foregroundStyle(t.tint.c)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.solid.c.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.ink.c.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(10)
    }
}
