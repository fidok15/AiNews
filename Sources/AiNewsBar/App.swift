import AiNewsCore
import SwiftUI
import UniformTypeIdentifiers

/// Entry point. `--demo` runs on a temporary, seeded database; `--snapshot <dir>` renders
/// the main states to PNG and exits; `--stage [<dir>]` shows the real popover over a painted
/// backdrop on a temporary database and, with a folder, photographs it; `--inspect` opens the popover, prints which system
/// glass and material views are in it, and exits.
@main
enum Main {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot") {
            Snapshot.run(directory: arguments.dropFirst(flag + 1).first ?? "docs/design")
        }
        if let flag = arguments.firstIndex(of: "--stage") {
            Staging.run(directory: arguments.dropFirst(flag + 1).first.flatMap { $0.hasPrefix("--") ? nil : $0 })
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
                  Self.takes(event, in: window, model) else { return event }
            return nil
        }
        // Never shown (no Dock icon, no menu bar of its own): it gives the search field
        // Command-X, C, V and A, which AppKit takes from the main menu.
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", #selector(NSText.cut), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a")] {
            edit.submenu?.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(edit)
        Task {
            await model.start()
            if CommandLine.arguments.contains("--inspect") { inspect() }
        }
        Task { announceUpdate() }
        model.chooseFile = { [unowned self] in await chooseFile(named: $0) }
        model.exportFailed = { [unowned self] in alertError("AiNews could not export") }
        model.copy = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        }
        model.openSettings = { [unowned self] in showSettings() }
        if Self.bundled { model.checkForAppUpdates = { [unowned self] in checkForUpdates() } }
    }

    /// Whether the model takes a key from the popover's window before the window sees it:
    /// Command-F always; Command-Z, which brings back what was hidden last, and in the search
    /// field is the field's own undo; the list's keys while a control, the search field or
    /// nothing has the keyboard. From the search field the model takes only up, down,
    /// return and escape (`AppModel.handle`), and none while an input method composes: they are
    /// its keys then.
    static func takes(_ event: NSEvent, in window: NSWindow, _ model: AppModel) -> Bool {
        guard let character = event.charactersIgnoringModifiers?.first else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, character == "f" {
            model.openSearch()
            return true
        }
        let responder = window.firstResponder
        if modifiers == .command, character == "z" {
            if !model.searchFocused {
                model.undoHide()
            } else if let editor = responder as? NSTextView, !editor.hasMarkedText() {
                editor.undoManager?.undo()
                // Its undo says nothing, so SwiftUI would keep the list narrowed to the old text.
                editor.didChangeText()
            }
            return true
        }
        guard responder is NSControl || responder is NSText || responder === window,
              (responder as? NSTextView)?.hasMarkedText() != true,
              modifiers.isDisjoint(with: [.command, .control, .option]), character != " " else { return false }
        return model.handle(key: KeyEquivalent(character), characters: String(character), repeats: event.isARepeat)
    }

    /// A right click (or control-click) opens the menu (`menu`); a left click the popover.
    @objc private func clicked() {
        guard Self.wantsMenu(NSApp.currentEvent) else { return toggle() }
        if popover.isShown { popover.performClose(nil) }
        // Set only for this click: a menu left on the item would take the left click too.
        item.menu = Self.menu(model, bundled: Self.bundled, now: Date(), target: self)
        item.button?.performClick(nil)
        item.menu = nil
    }

    static let bundled = Bundle.main.bundleURL.pathExtension == "app"

    /// The version, Refresh (the data) with when it last updated, Check for app updates (the
    /// app itself), Settings, Quit. Built from the model's state on every right click.
    static func menu(_ model: AppModel, bundled: Bool, now: Date, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // The version, for bug reports.
        menu.addItem(withTitle: "AiNews \(Constants.version)", action: nil, keyEquivalent: "").isEnabled = false
        // The same refresh as the popover's button, its state the same model's.
        let refresh = menu.addItem(
            withTitle: model.refreshing ? "Refreshing news, papers and repositories…" : "Refresh news, papers and repositories",
            action: #selector(refreshData), keyEquivalent: "")
        refresh.target = target
        refresh.isEnabled = !model.refreshing
        refresh.subtitle = model.waitingForOtherRefresh ? "Waiting for another refresh to finish" : model.updatedText(now: now)
        // Only a bundle can update itself; after swift build there is nothing to replace.
        if bundled {
            let update = menu.addItem(
                withTitle: model.checkingForUpdates ? "Checking for app updates…" : "Check for app updates",
                action: #selector(checkForUpdates), keyEquivalent: "")
            update.target = target
            update.isEnabled = !model.checkingForUpdates
        }
        // Command-comma, as in every Mac app; the menu shows it, and it works while the menu is open.
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = target
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit AiNews", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return menu
    }

    /// Refreshes without opening the popover. The popover shows a failure at its top; it is
    /// closed here, so the same text comes as an alert instead of going unseen.
    @objc private func refreshData() {
        Task {
            await model.refresh()
            alertError("AiNews could not refresh")
        }
    }

    /// Shows the popover's error text as an alert when the popover is closed.
    private func alertError(_ title: String) {
        guard !popover.isShown, let text = model.errorText else { return }
        model.errorText = nil
        alert(title, text)
    }

    // MARK: - Export

    private var savePanel: NSSavePanel?

    /// The system save panel, in Downloads. A transient popover may or may not close by itself
    /// when a panel opens (AppKit does not say), and it would float over the panel, so it is
    /// closed first, as for Settings; the app activates so the panel comes to the front. Not
    /// `runModal`, which would hold up the main actor, and a running refresh with it.
    private func chooseFile(named name: String) async -> URL? {
        if popover.isShown { popover.performClose(nil) }
        NSApp.activate()
        // One at a time: a held E key, or a panel left behind another window, comes back here.
        if let savePanel {
            savePanel.makeKeyAndOrderFront(nil)
            return nil
        }
        let panel = NSSavePanel()
        savePanel = panel
        defer { savePanel = nil }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = [.markdown, .plainText]
        panel.nameFieldStringValue = name
        return await panel.begin() == .OK ? panel.url : nil
    }

    // MARK: - Settings

    private var settings: NSWindow?

    /// One settings window, made on first use and brought forward after. An accessory app
    /// is not active by itself, so it activates first or the window opens behind others.
    /// Closing it only hides it (`isReleasedWhenClosed`), and the app keeps running.
    @objc private func showSettings() {
        if popover.isShown { popover.performClose(nil) }
        let window = settings ?? {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environmentObject(model)))
            window.title = "AiNews Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 480, height: 640))
            window.center()
            settings = window
            return window
        }()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Update

    /// Set while an update runs. The update quits this app and starts the new one, which
    /// reads the old version from here and says what happened.
    private static let updateFromKey = "updateFrom"

    /// Runs `ainews update` from this bundle, the same update as in the terminal, without
    /// blocking the menu bar, and says the result in an alert. On success the updater quits
    /// this app and starts the new one, which shows "Updated" (`announceUpdate`).
    @objc private func checkForUpdates() {
        model.checkingForUpdates = true
        UserDefaults.standard.set(Constants.version, forKey: Self.updateFromKey)
        Task {
            let (status, output) = await Self.runUpdate()
            model.checkingForUpdates = false
            UserDefaults.standard.removeObject(forKey: Self.updateFromKey)
            // Still running after a successful update: the newest version was already here.
            let installed = NSDictionary(contentsOf: Bundle.main.bundleURL.appending(path: "Contents/Info.plist"))?[
                "CFBundleShortVersionString"] as? String ?? Constants.version
            if status == 0, installed == Constants.version {
                alert("AiNews is up to date", "AiNews \(Constants.version) is the newest version.")
            } else if status == 0 {
                alert("AiNews was updated to \(installed)", "Quit AiNews and start it again to use the new version.")
            } else {
                // The last line is the error, and it says what to do (the earlier lines are progress).
                let error = output.split(separator: "\n").last.map { String($0).replacing("AiNews installer: ", with: "") }
                // 3: no release is published yet (install.sh), which is not a failure.
                alert(status == 3 ? "No update available" : "AiNews could not update",
                      error ?? "The updater stopped with code \(status). Run ainews update in Terminal to see why.")
            }
        }
    }

    /// The bundle's `ainews update`, its output (stdout and stderr) written to a file, not a
    /// pipe: the updater outlives this app when it restarts it, and a pipe without a reader
    /// would kill it.
    nonisolated private static func runUpdate() async -> (Int32, String) {
        let log = FileManager.default.temporaryDirectory.appending(path: "ainews-update-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        guard FileManager.default.createFile(atPath: log.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: log) else {
            return (1, "Could not create \(log.path).")
        }
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appending(path: "Contents/MacOS/ainews")
        process.arguments = ["update"]
        process.standardOutput = handle
        process.standardError = handle
        let status: Int32 = await withCheckedContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                try? handle.write(contentsOf: Data("Could not run \(process.executableURL!.path): \(error.localizedDescription)".utf8))
                done.resume(returning: 1)
            }
        }
        try? handle.close()
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return (status, output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// After an update from the menu, the new app says which version it is. When the new
    /// app did not start, the updater put this one back and started it with the reason.
    private func announceUpdate() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--update-failed") {
            UserDefaults.standard.removeObject(forKey: Self.updateFromKey)
            return alert("AiNews could not update", arguments.dropFirst(flag + 1).first ?? "The new version did not start.")
        }
        guard let from = UserDefaults.standard.string(forKey: Self.updateFromKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.updateFromKey)
        guard from != Constants.version else { return }
        alert("AiNews was updated to \(Constants.version)", "It was \(from). AiNews restarted by itself.")
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        // A menu bar app is not active by itself; the alert would open behind other windows.
        NSApp.activate()
        alert.runModal()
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
