import AiNewsCore
import SwiftUI

/// Entry point. `--demo` runs on a temporary, seeded database; `--snapshot <dir>` renders
/// the main states to PNG and exits; `--inspect` opens the popover, prints which system
/// glass and material views are in it, and exits.
@main
enum Main {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot") {
            Snapshot.run(directory: arguments.dropFirst(flag + 1).first ?? "docs/design")
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // A bare SwiftPM executable has no Info.plist to say LSUIElement, so the policy is
        // set in code: a menu bar item, no Dock icon.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// The menu bar item and its popover. The popover is the system's own (`NSPopover`), so
/// its Liquid Glass ground, shape, shadow and dismissal are the system's too.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = AppModel(demo: CommandLine.arguments.contains("--demo"))
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An SF Symbol is a template image: the menu bar tints it.
        item.button?.image = NSImage(systemSymbolName: AppMark.symbol, accessibilityDescription: "AiNews")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        // The action fires for the right button too; `clicked` sorts the two out.
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = Layout.popover
        popover.contentViewController = NSHostingController(rootView: RootView().environmentObject(model))
        // The root view's key handler only hears keys while SwiftUI's focus is inside it. The
        // pickers are AppKit controls: one that holds the keyboard is the first responder
        // and keeps the keys, so the arrows would stop moving through rows and tabs. Then,
        // and when nothing holds the keyboard at all, the keys go to the model from here.
        // Space stays the control's.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            guard let window = event.window, window == popover.contentViewController?.view.window,
                  window.firstResponder is NSControl || window.firstResponder === window,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let character = event.charactersIgnoringModifiers?.first, character != " ",
                  model.handle(key: KeyEquivalent(character), characters: String(character)) else { return event }
            return nil
        }
        Task {
            await model.start()
            if CommandLine.arguments.contains("--inspect") { inspect() }
        }
    }

    /// A right click (or control-click) opens a menu with Quit; a left click the popover.
    @objc private func clicked() {
        guard Self.wantsMenu(NSApp.currentEvent) else { return toggle() }
        if popover.isShown { popover.performClose(nil) }
        let menu = NSMenu()
        // A title without an action is shown disabled: the version, for bug reports.
        menu.addItem(withTitle: "AiNews \(Constants.version)", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Quit AiNews", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        // Set only for this click: a menu left on the item would take the left click too.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    static func wantsMenu(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        return event.type == .rightMouseUp || event.modifierFlags.contains(.control)
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillShow(_ notification: Notification) { model.opened() }
    func popoverDidClose(_ notification: Notification) { model.closed() }

    /// Glass cannot be rendered offscreen, so this is the check that the system's parts are
    /// really there: the popover's glass, the scroll edge effect under each bar and the
    /// system controls, by class.
    private func inspect() {
        toggle()
        Task {
            try? await Task.sleep(for: .seconds(2))
            var counts: [String: Int] = [:]
            @MainActor func walk(_ view: NSView) {
                let name = String(describing: type(of: view))
                if name.contains("Glass") || name.contains("VisualEffect") || name.contains("Segmented")
                    || name.contains("Popover") || name.contains("ScrollPocket") { counts[name, default: 0] += 1 }
                view.subviews.forEach(walk)
            }
            // No popover on screen (it was dismissed, or never opened) is a failed
            // inspection, not an empty one.
            guard popover.isShown, let window = popover.contentViewController?.view.window,
                  let root = window.contentView?.superview else {
                FileHandle.standardError.write(Data("--inspect: no popover on screen to inspect\n".utf8))
                exit(1)
            }
            walk(root)
            print("popover window \(type(of: window)) \(Int(window.frame.width))x\(Int(window.frame.height))")
            for (name, count) in counts.sorted(by: { $0.key < $1.key }) { print("\(count) x \(name)") }
            exit(0)
        }
    }
}
