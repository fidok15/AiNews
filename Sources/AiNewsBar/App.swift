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
            Image(nsImage: MenuIcon.image).accessibilityLabel("AiNews")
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

/// Three discs from the plate, as a template image so the menu bar tints it.
@MainActor
enum MenuIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            for (x, y, radius) in [(6.5, 7.5, 5.0), (14.0, 12.5, 2.6), (14.2, 4.6, 1.6)] {
                let ring = NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                ring.lineWidth = 1.3
                ring.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
