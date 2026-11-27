import AiNewsCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var calm
    @FocusState private var focused: Bool

    var body: some View {
        let t = scheme == .dark ? Theme.dark : Theme.light
        ZStack(alignment: .top) {
            t.ground.c
            VStack(spacing: 0) {
                Header()
                if model.tab.hasPlate {
                    VStack(spacing: 0) {
                        PlateView().padding(.top, 6)
                        Group {
                            if model.tab == .news { NewsList() } else { RankedList() }
                        }
                        .id(model.tab)
                        .transition(slide)
                    }
                    .transition(slide)
                } else {
                    SavedList().transition(slide)
                }
            }
            DetailLayer()
            if let text = model.errorText {
                Notice(text: text).frame(maxHeight: .infinity, alignment: .bottom).transition(.opacity)
            }
        }
        .frame(width: Layout.popover.width, height: Layout.popover.height)
        .clipped()
        .coordinateSpace(name: "popover")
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
        .contextMenu {
            Button("Refresh") { Task { await model.refresh() } }
            Button("Quit AiNews") { NSApplication.shared.terminate(nil) }
        }
        .animation(Motion.fade, value: model.errorText)
    }

    /// Tabs sit side by side: the new one comes in from the side it lives on.
    private var slide: AnyTransition {
        if calm { return .opacity }
        let shift: CGFloat = model.forward ? 26 : -26
        return .asymmetric(
            insertion: .offset(x: shift).combined(with: .opacity),
            removal: .offset(x: -shift).combined(with: .opacity)
        )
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

// MARK: Developing

/// Hidden means not yet developed: no image, and soft where it starts to show.
struct Undeveloped: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).blur(radius: hidden ? 6 : 0)
    }
}

extension AnyTransition {
    static var develop: AnyTransition {
        .modifier(active: Undeveloped(hidden: true), identity: Undeveloped(hidden: false))
    }
}

/// Brings a row up with the rest of the print, a little after the plate, top row first.
struct Develops: ViewModifier {
    let index: Int
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        content
            .modifier(Undeveloped(hidden: !model.developed))
            .animation(
                !model.developed ? nil
                    : calm ? Motion.fade
                    : Motion.develop(row: index),
                value: model.developed
            )
    }
}

// MARK: Header

struct Header: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm
    @Namespace private var underline
    @Stored private var bumps = 0

    var body: some View {
        HStack(spacing: 24) {
            ForEach(Tab.allCases) { tab in
                let selected = model.tab == tab
                Button { model.select(tab) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(tab.title)
                            .font(Face.tab)
                            .foregroundStyle(selected ? t.ink.c : t.quiet.c)
                        if tab == .saved, !model.saved.isEmpty {
                            // The Saved tab acknowledges a pin: its count jumps.
                            Text("\(model.saved.count)")
                                .font(Face.caption)
                                .foregroundStyle(t.brass.c)
                                .contentTransition(.numericText(value: Double(model.saved.count)))
                                .keyframeAnimator(initialValue: Bump(), trigger: bumps) { view, bump in
                                    view.scaleEffect(bump.scale).offset(y: bump.y)
                                } keyframes: { _ in
                                    KeyframeTrack(\.scale) {
                                        SpringKeyframe(1.9, duration: 0.14, spring: .snappy)
                                        SpringKeyframe(1, duration: 0.5, spring: Motion.bump)
                                    }
                                    KeyframeTrack(\.y) {
                                        SpringKeyframe(-4, duration: 0.14, spring: .snappy)
                                        SpringKeyframe(0, duration: 0.5, spring: Motion.bump)
                                    }
                                }
                        }
                    }
                    .frame(height: Layout.header)
                    .overlay(alignment: .bottom) {
                        if selected {
                            Rectangle().fill(t.ink.c).frame(height: 1.5)
                                .matchedGeometryEffect(id: "underline", in: underline)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            RefreshButton()
        }
        .padding(.leading, Layout.margin)
        .padding(.trailing, 12)
        .frame(height: Layout.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(t.quiet.c.opacity(0.22)).frame(height: 1)
        }
        .onChange(of: model.pinPulse) { if !calm { bumps += 1 } }
    }

    private struct Bump {
        var scale: CGFloat = 1
        var y: CGFloat = 0
    }
}

struct RefreshButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Button { Task { await model.refresh() } } label: {
            ZStack {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(t.quiet.c)
                    .opacity(model.refreshing ? 0 : 1)
                    .rotationEffect(.degrees(model.refreshing && !calm ? 180 : 0))
                if model.refreshing { Exposing() }
            }
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
            .animation(Motion.expose, value: model.refreshing)
        }
        .buttonStyle(.plain)
        .help("Refresh")
        .accessibilityLabel(model.refreshing ? "Refreshing" : "Refresh")
    }

    /// Exposure in progress: light leaving a small sun.
    private struct Exposing: View {
        @Environment(\.theme) private var t
        @Environment(\.accessibilityReduceMotion) private var calm
        @Stored private var out = false

        var body: some View {
            ZStack {
                Circle().fill(t.ink.c).frame(width: 7, height: 7)
                Circle().strokeBorder(t.ink.c, lineWidth: 1.25)
                    .frame(width: 9, height: 9)
                    .scaleEffect(out ? 2.4 : 1)
                    .opacity(out ? 0 : 1)
            }
            .transition(.opacity)
            .onAppear {
                guard !calm else { return }
                withAnimation(Motion.exposing) { out = true }
            }
        }
    }
}

// MARK: Rows

struct PinButton: View {
    let item: Item
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let saved = model.isSaved(item)
        Button { model.togglePin(item) } label: {
            PinMark(saved: saved).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(saved || model.isHot(item) ? 1 : 0)
        .help(saved ? "Unpin" : "Pin")
        .accessibilityLabel(saved ? "Unpin" : "Pin")
    }
}

/// What every row shares: its hit area, the highlight it shares with the plate, the keyboard
/// focus outline, and opening the detail.
struct RowChrome: ViewModifier {
    let item: Item
    var vertical: CGFloat = 10
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    func body(content: Content) -> some View {
        let saved = model.isSaved(item)
        content
            .padding(.vertical, vertical)
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(t.surface.c.opacity(model.isHot(item) ? 1 : 0)))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(t.ink.c.opacity(model.cursorID == item.id ? 0.85 : 0), lineWidth: 1.25)
            )
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    model.hoverFromPlate = false
                    model.hoverID = item.id
                } else if model.hoverID == item.id {
                    model.hoverID = nil
                }
            }
            .onTapGesture { model.openDetail(item) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("popover")) } action: { model.rowFrames[item.id] = $0 }
            .animation(Motion.hover, value: model.isHot(item))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.openDetail(item) }
            .accessibilityAction(named: saved ? "Unpin" : "Pin") { model.togglePin(item) }
    }
}

/// Papers and repositories: the number they are ranked by, then what they are.
struct RankedList: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(model.ranked.enumerated()), id: \.element.id) { index, item in
                        RankedRow(item: item)
                            .modifier(Develops(index: index))
                            .id(item.id)
                            .transition(.develop)
                    }
                }
                .padding(.vertical, 8)
            }
            .onChange(of: model.hoverID) { _, id in
                if model.hoverFromPlate, let id { withAnimation(Motion.scroll) { proxy.scrollTo(id) } }
            }
            .onChange(of: model.cursorID) { _, id in
                if let id { withAnimation(Motion.scroll) { proxy.scrollTo(id) } }
            }
        }
        .opacity(model.refreshing ? 0.45 : 1)
        .animation(Motion.expose, value: model.refreshing)
    }
}

struct RankedRow: View {
    let item: Item
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        let value = model.value(item)
        HStack(alignment: .firstTextBaseline, spacing: Layout.gap) {
            Text(Fmt.compact(value))
                .font(Face.number)
                .foregroundStyle(model.rising(item) ? t.madder.c : t.ink.c)
                .contentTransition(.numericText(value: Double(value)))
                .frame(width: 44, alignment: .trailing)
                .accessibilityLabel(numberLabel(value))
            VStack(alignment: .leading, spacing: 4) {
                if item.sort == .repo {
                    Text(item.title).font(Face.name).foregroundStyle(t.ink.c).lineLimit(1)
                    if let about = item.summary {
                        Text(about).font(Face.body).lineSpacing(3).lineLimit(2).foregroundStyle(t.ink.c.opacity(0.9))
                    }
                } else {
                    Text(item.title).font(Face.title).lineSpacing(3).lineLimit(3).foregroundStyle(t.ink.c)
                }
                Text(model.meta(item)).font(Face.meta).foregroundStyle(t.quiet.c).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PinButton(item: item)
        }
        .modifier(RowChrome(item: item))
    }

    private func numberLabel(_ value: Int) -> String {
        (item.sort == .repo ? "\(value) stars gained \(model.period.phrase)" : "\(value) upvotes")
            + (model.rising(item) ? ", rising fast" : "")
    }
}

extension AppModel {
    /// The quiet line under a title.
    func meta(_ item: Item) -> String {
        switch item.sort {
        case .paper:
            return [
                Fmt.authors(item, limit: 2),
                Fmt.ago(item.publishedAt, now: now),
                Int(item.extra["github_stars"] ?? "").map { "\(Fmt.compact($0)) stars" },
            ].compactMap { $0 }.joined(separator: ", ")
        case .repo:
            return [
                item.extra["language"],
                Int(item.extra["stars_total"] ?? "").map { "\(Fmt.compact($0)) stars" },
                starsGained(item).map { "\($0.formatted()) new \(period.phrase)" },
            ].compactMap { $0 }.joined(separator: ", ")
        case .news:
            // A community post says where it is from and how it scored; a company post only when.
            let subreddit = item.extra["subreddit"].map { $0.hasPrefix("r/") ? $0 : "r/" + $0 }
            return [
                subreddit,
                item.score.map { "\(Fmt.compact($0)) \(item.source == "reddit" ? "upvotes" : "points")" },
                Int(item.extra["hn_comments"] ?? item.extra["num_comments"] ?? "").map { "\(Fmt.compact($0)) comments" },
                Fmt.ago(item.publishedAt, now: now),
            ].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

/// Company news, grouped by day. A story several sources carry shows once and unfolds.
struct NewsList: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.newsDays.enumerated()), id: \.element.id) { index, day in
                        Text(Fmt.day(day.day))
                            .font(Face.label)
                            .foregroundStyle(t.quiet.c)
                            .padding(.leading, Layout.margin)
                            .padding(.top, index == 0 ? 10 : 20)
                            .padding(.bottom, 2)
                            .modifier(Develops(index: index * 3))
                        ForEach(day.rows) { row in
                            NewsRowView(row: row)
                                .modifier(Develops(index: index * 3 + 1))
                                .id(row.id)
                        }
                    }
                }
                .padding(.bottom, 10)
            }
            .onChange(of: model.cursorID) { _, id in
                if let id { withAnimation(Motion.scroll) { proxy.scrollTo(id) } }
            }
        }
        .opacity(model.refreshing ? 0.45 : 1)
        .animation(Motion.expose, value: model.refreshing)
    }
}

struct NewsRowView: View {
    let row: NewsRow
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    private let nameWidth: CGFloat = 74

    var body: some View {
        let open = model.expanded.contains(row.id)
        VStack(alignment: .leading, spacing: 0) {
            line(row.item, lead: true).modifier(RowChrome(item: row.item, vertical: 9))
            if !row.others.isEmpty {
                Button { model.toggleCluster(row.id) } label: {
                    HStack(spacing: 7) {
                        Text("\(row.others.count)")
                            .font(Face.caption)
                            .foregroundStyle(t.ink.c)
                            .frame(width: 17, height: 17)
                            .overlay(Circle().strokeBorder(t.ink.c.opacity(open ? 0.35 : 1), lineWidth: 1))
                        Text(open ? "Hide them" : row.others.count == 1 ? "other source carries this" : "other sources carry this")
                            .font(Face.label)
                            .foregroundStyle(t.quiet.c)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, Layout.margin + nameWidth + Layout.gap)
                .padding(.bottom, 6)
                .accessibilityLabel(open ? "Hide the other sources" : "Show \(row.others.count) other sources that carry this")
                if open {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(row.others, id: \.id) { other in
                            line(other, lead: false).modifier(RowChrome(item: other, vertical: 6)).id(other.id)
                        }
                    }
                    .overlay(alignment: .leading) {
                        // The thread that ties the copies to the story.
                        Rectangle().fill(t.quiet.c.opacity(0.5)).frame(width: 1).padding(.leading, Layout.margin + nameWidth).padding(.vertical, 6)
                    }
                    .padding(.bottom, 6)
                    .transition(.develop)
                }
            }
        }
    }

    private func line(_ item: Item, lead: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Layout.gap) {
            Text(Fmt.sourceName(item.source))
                .font(Face.label)
                .foregroundStyle(t.quiet.c)
                .frame(width: nameWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(lead ? Face.title : Face.note).lineSpacing(3).lineLimit(3).foregroundStyle(t.ink.c)
                if lead || item.isCommunity {
                    Text(model.meta(item)).font(Face.meta).foregroundStyle(t.quiet.c)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PinButton(item: item)
        }
    }
}

// MARK: Saved

/// The user's own collection: cards pinned to the ground, each a little off square.
struct SavedList: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        if model.saved.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "pin")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(t.brass.c)
                Text("Nothing pinned yet.\nPin a paper to keep it here.")
                    .font(Face.title)
                    .lineSpacing(5)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(t.quiet.c)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: -30)
            .modifier(Develops(index: 0))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(Array(model.saved.enumerated()), id: \.element.id) { index, item in
                            SavedCard(item: item, index: index)
                                .modifier(Develops(index: index))
                                .id(item.id)
                                .transition(.develop)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 20)
                }
                .onChange(of: model.cursorID) { _, id in
                    if let id { withAnimation(Motion.scroll) { proxy.scrollTo(id) } }
                }
            }
        }
    }
}

struct SavedCard: View {
    let item: Item
    let index: Int
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hot = model.isHot(item)
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(item.sort == .repo ? Face.tab : Face.title)
                .lineSpacing(3)
                .lineLimit(3)
                .foregroundStyle(t.ink.c)
            HStack(alignment: .center, spacing: 8) {
                KindGlyph(sort: item.sort)
                    .stroke(t.quiet.c, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                    .frame(width: 11, height: 11)
                Text(kindLine).font(Face.label).foregroundStyle(t.quiet.c).lineLimit(1)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 38)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(t.surface.c)
        .overlay(Rectangle().strokeBorder(t.ink.c.opacity(model.cursorID == item.id ? 0.85 : 0), lineWidth: 1.25))
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: hot ? 7 : 3, y: hot ? 4 : 2)
        .overlay(alignment: .topTrailing) {
            Button { model.togglePin(item) } label: {
                PinMark(saved: true, size: 17).frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: -6, y: -9)
            .help("Unpin")
            .accessibilityLabel("Unpin")
        }
        .rotationEffect(.degrees(hot ? 0 : index.isMultiple(of: 2) ? -0.7 : 0.6))
        .animation(Motion.lift, value: hot)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hoverID = item.id } else if model.hoverID == item.id { model.hoverID = nil }
        }
        .onTapGesture { model.openDetail(item) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("popover")) } action: { model.rowFrames[item.id] = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openDetail(item) }
        .accessibilityAction(named: "Unpin") { model.togglePin(item) }
    }

    /// Says which kind of thing is pinned, in words as well as by the glyph.
    private var kindLine: String {
        switch item.sort {
        case .paper:
            ["Paper", item.score.map { "\(Fmt.compact($0)) upvotes" }, Fmt.ago(item.publishedAt, now: model.now)]
                .compactMap { $0 }.joined(separator: ", ")
        case .repo:
            ["Repository", item.extra["language"], Int(item.extra["stars_total"] ?? "").map { "\(Fmt.compact($0)) stars" }]
                .compactMap { $0 }.joined(separator: ", ")
        case .news:
            "News from \(Fmt.sourceName(item.source)), \(Fmt.ago(item.publishedAt, now: model.now))"
        }
    }
}

// MARK: Detail

/// The detail grows out of the mark or row that was opened, into a sheet inside the popover.
struct DetailLayer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        if let item = model.detail {
            let open = model.detailOpen
            let origin = model.detailOrigin
            let rect = open || calm ? Layout.sheet : origin
            let radius: CGFloat = open || calm ? 6 : min(origin.width, origin.height) / 2
            ZStack(alignment: .topLeading) {
                t.ground.c.opacity(open ? 0.6 : 0)
                    .onTapGesture { model.closeDetail() }
                DetailContent(item: item)
                    .frame(width: Layout.sheet.width, height: Layout.sheet.height)
                    .opacity(open ? 1 : 0)
                    .frame(width: rect.width, height: rect.height)
                    .background(t.surface.c)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(t.ink.c.opacity(0.4), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(open ? 0.3 : 0), radius: 18, y: 8)
                    .opacity(open ? 1 : 0)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .frame(width: Layout.popover.width, height: Layout.popover.height, alignment: .topLeading)
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
        }
    }
}

struct DetailContent: View {
    let item: Item
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        let saved = model.isSaved(item)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                if item.sort != .news { badge }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(facts, id: \.self) { fact in
                        Text(fact).font(Face.label).foregroundStyle(t.quiet.c)
                    }
                    if model.rising(item) {
                        Text("Rising fast").font(Face.label).foregroundStyle(t.madder.c)
                    }
                }
                .padding(.top, item.sort == .news ? 0 : 8)
                Spacer(minLength: 0)
                Button("Close") { model.closeDetail() }
                    .buttonStyle(.plain)
                    .font(Face.label)
                    .foregroundStyle(t.quiet.c)
            }
            Text(item.title)
                .font(item.sort == .repo ? Face.display : Face.heading)
                .lineSpacing(3)
                .foregroundStyle(t.ink.c)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)
            if let byline {
                Text(byline)
                    .font(Face.byline)
                    .lineSpacing(3)
                    .foregroundStyle(t.quiet.c)
                    .lineLimit(3)
                    .padding(.top, 8)
            }
            Rectangle().fill(t.quiet.c.opacity(0.3)).frame(height: 1).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.summary?.isEmpty == false ? item.summary ?? "" : missing)
                        .font(Face.body)
                        .lineSpacing(5)
                        .foregroundStyle(t.ink.c.opacity(0.94))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    let others = model.others(for: item)
                    if !others.isEmpty {
                        Text("Also carried by " + Set(others.map { Fmt.sourceName($0.source) }).sorted().formatted(.list(type: .and)))
                            .font(Face.label)
                            .foregroundStyle(t.quiet.c)
                    }
                }
                .padding(.vertical, 16)
            }
            HStack(spacing: 10) {
                Button { model.openURL(item) } label: {
                    Text(openLabel)
                        .font(Face.button)
                        .foregroundStyle(t.surface.c)
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(t.ink.c, in: Capsule())
                }
                if let discussion = item.discussionURL.flatMap(URL.init(string:)) {
                    Button { NSWorkspace.shared.open(discussion) } label: {
                        Text("Open discussion")
                            .font(Face.button)
                            .foregroundStyle(t.ink.c)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(Capsule().stroke(t.quiet.c.opacity(0.7), lineWidth: 1.25).padding(1))
                            .contentShape(Capsule())
                    }
                }
                Button { model.togglePin(item) } label: {
                    HStack(spacing: 6) {
                        PinMark(saved: saved, size: 12)
                        Text(saved ? "Unpin" : "Pin").font(Face.button).foregroundStyle(saved ? t.brass.c : t.ink.c)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Capsule().stroke(saved ? t.brass.c : t.quiet.c.opacity(0.7), lineWidth: 1.25).padding(1))
                    .contentShape(Capsule())
                }
                Spacer()
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
        }
        .padding(22)
    }

    /// The mark the sheet grew from, kept as the item's sign.
    private var badge: some View {
        let value = model.value(item)
        return ZStack {
            if item.sort == .repo {
                KindGlyph(sort: .repo)
                    .stroke(t.ink.c, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                    .frame(width: 58, height: 58)
            } else {
                Circle().strokeBorder(t.ink.c, lineWidth: 1.25).frame(width: 64, height: 64)
            }
            if model.rising(item), item.sort == .paper {
                Circle().strokeBorder(t.madder.c, lineWidth: 1.5).frame(width: 74, height: 74)
            }
            Text(Fmt.compact(value))
                .font(Face.display)
                .foregroundStyle(t.ink.c)
                .contentTransition(.numericText(value: Double(value)))
        }
        .frame(width: 74, height: 74)
        .accessibilityHidden(true)
    }

    private var facts: [String] {
        switch item.sort {
        case .paper:
            return ["upvotes on Hugging Face"] + [Int(item.extra["github_stars"] ?? "").map { "\(Fmt.compact($0)) stars on GitHub" }].compactMap { $0 }
        case .repo:
            return [
                model.starsGained(item) == nil ? "stars in total" : "stars gained \(model.period.phrase)",
                model.starsGained(item) == nil ? nil : Int(item.extra["stars_total"] ?? "").map { "\(Fmt.compact($0)) stars in total" },
                item.extra["language"],
            ].compactMap { $0 }
        case .news:
            return [Fmt.sourceName(item.source)] + model.meta(item).components(separatedBy: ", ")
        }
    }

    private var byline: String? {
        switch item.sort {
        case .paper:
            [Fmt.authors(item, limit: 6), "Featured \(Fmt.ago(item.publishedAt, now: model.now))"]
                .compactMap { $0 }.joined(separator: ". ")
        case .repo, .news: nil
        }
    }

    private var missing: String {
        switch item.sort {
        case .paper: "No abstract came with this paper. Open it to read more."
        case .repo: "This repository has no description. Open it to see what it is."
        case .news: "No summary came with this article. Open it to read it."
        }
    }

    private var openLabel: String {
        switch item.sort {
        case .paper: "Open paper"
        case .repo: "Open repository"
        case .news: "Open article"
        }
    }
}

// MARK: Notice

/// Says what went wrong and what to do about it.
struct Notice: View {
    let text: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Layout.gap) {
            Text(text).font(Face.note).lineSpacing(3).foregroundStyle(t.ink.c)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss") { model.errorText = nil }
                .buttonStyle(.plain)
                .font(Face.label)
                .foregroundStyle(t.quiet.c)
        }
        .padding(14)
        .background(t.surface.c)
        .overlay(Rectangle().strokeBorder(t.ink.c.opacity(0.4), lineWidth: 1))
        .padding(10)
    }
}
