import AiNewsCore
import AppKit
import SwiftUI

/// The settings window: only the settings the popover already has, bound to the same model
/// (`AppModel.enabled`, `AppModel.shown`), so a change in one place shows in the other at
/// once. A system `Form` of system controls in a standard window; its look is the system's.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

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
            Section("Sources") {
                ForEach([Tab.papers, .github], id: \.self) { tab in
                    ForEach(model.sources(feeding: tab)) { source in
                        toggle(tab.title, outcome: model.outcome(source), isOn: model.enabled([source], name: source.name))
                    }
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

    /// A switch with what it switches and, beneath, its state or the last outcome.
    private func toggle(_ title: String, outcome: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            Text(outcome)
        }
    }
}
