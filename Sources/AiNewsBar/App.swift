import SwiftUI

/// Entry point. `--demo` runs on a temporary, seeded database; `--snapshot <dir>` renders
/// the main states to PNG and exits.
@main
enum Main {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot") {
            Snapshot.run(directory: arguments.dropFirst(flag + 1).first ?? "docs/design")
        }
        AiNewsBarApp.main()
    }
}

struct AiNewsBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel(demo: CommandLine.arguments.contains("--demo"))

    var body: some Scene {
        MenuBarExtra {
            RootView().environmentObject(model)
        } label: {
            // An SF Symbol is a template image: the menu bar tints it.
            Image(systemName: AppMark.symbol).accessibilityLabel("AiNews")
                .task { await model.start() }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A bare SwiftPM executable has no Info.plist to say LSUIElement, so the policy is
        // set in code: a menu bar item, no Dock icon.
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}
