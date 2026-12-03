import AiNewsCore
import AppKit
import SwiftUI

/// The settings window: the settings the popover has, bound to the same model
/// (`AppModel.enabled`, `AppModel.shown`), so a change in one place shows in the other at
/// once, and the two that only live here, how the app refreshes by itself
/// (`AppModel.refreshSetting`). A system `Form` of system controls in a standard window;
/// its look is the system's.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Form {
            if let text = model.errorText {
                Section {
                    Text(text)
                    Button("Dismiss") { model.errorText = nil }
                }
            }
            Section("General") {
                if model.canLaunchAtLogin {
                    Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                }
                LabeledContent("Version", value: Constants.version)
                if let check = model.checkForAppUpdates {
                    Button(model.checkingForUpdates ? "Checking for app updates…" : "Check for app updates", action: check)
                        .disabled(model.checkingForUpdates)
                }
                if let path = model.store?.path {
                    LabeledContent("Database") {
                        Text(path).textSelection(.enabled).truncationMode(.middle).lineLimit(2)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                    }
                }
            }
            Section("Hidden") {
                let items = model.hiddenItems, shown = Self.hiddenShown
                ForEach(items.prefix(shown), content: hidden)
                // The system's own way to keep a long list short: it folds.
                if items.count > shown {
                    DisclosureGroup("Show \(items.count - shown) more") { ForEach(items.dropFirst(shown), content: hidden) }
                }
                if let text = Self.notListed(model.hiddenCount - items.count, more: !items.isEmpty) { Text(text).foregroundStyle(.secondary) }
                LabeledContent("Hidden items: \(model.hiddenCount)") {
                    Button("Show all again") { Task { await model.showHiddenAgain() } }
                        .disabled(model.hiddenCount == 0)
                }
            }
            Section("Appearance") {
                Picker("Theme", selection: model.appearanceSetting(\.scheme)) {
                    ForEach(Appearance.Scheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                // Reduce Transparency is the system's and wins: the popover is solid then,
                // whatever is picked here.
                Picker(selection: model.glassSetting(reduceTransparency: reduceTransparency)) {
                    ForEach(Appearance.Glass.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Popover background")
                    Text(reduceTransparency
                        ? "Solid while Reduce Transparency is on in System Settings, Accessibility, Display."
                        : "Regular is the system's Liquid Glass. Solid is an opaque ground, as with Reduce Transparency.")
                }
                .disabled(reduceTransparency)
                Picker("Accent colour", selection: model.appearanceSetting(\.accent)) {
                    ForEach(Appearance.Accent.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("Refresh") {
                let manual = model.refreshSettings.manual
                Picker(selection: model.refreshSetting(\.manual)) {
                    Text("Automatically").tag(false)
                    Text("Only when I click Refresh").tag(true)
                } label: {
                    Text("Refresh")
                    Text("Clicking Refresh or turning a source on always fetches new data.")
                }
                .pickerStyle(.radioGroup)
                Picker(selection: model.refreshSetting(\.background)) {
                    ForEach(RefreshSettings.backgroundChoices, id: \.self) { Text(Self.every($0)).tag($0) }
                } label: {
                    Text("Background refresh")
                    Text(Self.backgroundHelp(model.refreshSettings.background))
                }
                .disabled(manual)
                Toggle(isOn: model.refreshSetting(\.onOpen)) {
                    Text("Refresh when the popover opens")
                    Text("Only when the data is older than the age below.")
                }
                .disabled(manual)
                if model.refreshSettings.onOpen {
                    Picker("When older than", selection: model.refreshSetting(\.openAge)) {
                        ForEach(RefreshSettings.openAgeChoices, id: \.self) { Text(Self.age($0)).tag($0) }
                    }
                    .disabled(manual)
                }
            }
            Section("Sources") {
                ForEach([Tab.papers, .github], id: \.self) { tab in
                    ForEach(model.sources(feeding: tab)) { source in
                        toggle(tab.title, outcome: model.outcome(source), isOn: model.enabled([source], name: source.name))
                    }
                }
                Picker(selection: model.rankingSetting) {
                    ForEach(RepoRanking.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Repository ranking")
                    Text("Only the chosen one is fetched. Trendshift's week and month are the calendar week and month so far.")
                }
                let news = model.sources(feeding: .news)
                toggle("News", outcome: StatusMenu.state(news), isOn: model.enabled(news, name: "news"))
            }
            ForEach(SourceGroup.allCases, id: \.self) { group in
                let lines = model.sources(in: group).filter { model.sources(feeding: .news).contains($0) }
                if !lines.isEmpty {
                    Section("News: \(group.rawValue)") {
                        toggle("All \(group.rawValue)", outcome: StatusMenu.state(lines), isOn: model.enabled(lines, name: group.rawValue))
                        ForEach(lines) { source in
                            toggle(source.name, outcome: model.outcome(source), isOn: model.enabled([source], name: source.name))
                        }
                    }
                }
            }
            Section("Paper topics") {
                Button("Show all") { Task { await model.setTopics([]) } }
                    .disabled(model.topics.isEmpty)
                ForEach(Topic.allCases, id: \.self) { topic in
                    Toggle(topic.name, isOn: model.shown(topic))
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, minHeight: 520)
    }

    /// The newest hidden things are rows of the section; the rest are behind "Show N more".
    static let hiddenShown = 5

    /// One hidden thing: its title, its source as the app names it, and the way back.
    private func hidden(_ item: Hidden) -> some View {
        LabeledContent {
            Button("Show again") { Task { await model.showAgain(item.id) } }
                .accessibilityLabel("Show \(item.title) again")
        } label: {
            Text(item.title).lineLimit(2)
            Text(Fmt.sourceName(item.source))
        }
    }

    /// What is hidden but no longer stored (a repository that left trending) has no title to
    /// show; nil when there is none. `more`: it follows rows.
    static func notListed(_ count: Int, more: Bool) -> String? {
        guard count > 0 else { return nil }
        return "\(count)\(more ? " more" : "") " + (count == 1 ? "is no longer in the lists and stays hidden."
            : "are no longer in the lists and stay hidden.")
    }

    /// "Every hour", or "Off" for 0.
    static func every(_ seconds: TimeInterval) -> String {
        switch Int(seconds) {
        case 0: "Off"
        case 86_400: "Once a day"
        case 7 * 86_400: "Once a week"
        case 3600: "Every hour"
        case let s where s % 3600 == 0: "Every \(s / 3600) hours"
        case let s: "Every \(s / 60) minutes"
        }
    }

    /// The help under Background refresh: why 30 minutes is the shortest, and with a day
    /// or a week, what a long interval misses.
    static func backgroundHelp(_ seconds: TimeInterval) -> String {
        let help = "Every 30 minutes is the most often: the sources change slowly."
        guard seconds >= 86_400 else { return help }
        return help + " Busy news feeds list only their latest posts, so some news can be missed."
    }

    static func age(_ seconds: TimeInterval) -> String {
        switch Int(seconds) {
        case 86_400: "1 day"
        case 3600: "1 hour"
        case let s where s % 3600 == 0: "\(s / 3600) hours"
        case let s: "\(s / 60) minutes"
        }
    }

    /// A switch with what it switches and, beneath, its state or the last outcome.
    private func toggle(_ title: String, outcome: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            Text(outcome)
        }
    }
}
