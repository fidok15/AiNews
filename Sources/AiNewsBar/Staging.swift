import AiNewsCore
import ScreenCaptureKit
import SwiftUI

/// `AiNewsBar --stage [<dir>]`: the real popover, with its real Liquid Glass, over a
/// backdrop window of its own that paints `Wallpaper`, on a temporary database filled by a
/// real refresh, with a few items pinned. With a directory it photographs the main states
/// to PNG there and exits; without one it stays up for pictures taken by hand.
///
/// The pictures come from ScreenCaptureKit, restricted to this process's own windows (the
/// backdrop and the popover), so nothing of another app, the menu bar, the
/// Dock or the desktop can be in them. Capturing is attempted only when
/// `CGPreflightScreenCaptureAccess` says it is already allowed: the request API is never
/// called, so no permission dialog can appear.
@MainActor
enum Staging {
    /// Painted backdrop around the popover: enough for the glass to sample from on all sides.
    static let backdropMargin: CGFloat = 140
    /// Backdrop kept in each picture around the popover.
    static let cropMargin: CGFloat = 40

    private static var keep: [AnyObject] = []

    static func run(directory: String?) -> Never {
        // A wrong option stops here, before the refresh.
        _ = (option("--theme", Appearance.Scheme.self), glasses, option("--accent", Appearance.Accent.self))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // Never the user's database: a fresh folder, removed again on the way out.
        var template = Array((NSTemporaryDirectory() + "ainews-stage-XXXXXX").utf8CString)
        guard let folder = mkdtemp(&template).map({ String(cString: $0) }) else { fail("could not create a temporary folder") }
        let model = AppModel(demo: false, path: folder + "/ainews.sqlite")
        let done: (Int32) -> Never = { code in
            try? FileManager.default.removeItem(atPath: folder)
            exit(code)
        }
        for signal in [SIGINT, SIGTERM] {
            Foundation.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
            source.setEventHandler { done(0) }
            source.resume()
            keep.append(source as AnyObject)
        }
        Task { @MainActor in
            do {
                // Pictures taken: done. Otherwise the stage stays up for pictures by hand.
                if try await stage(model, into: directory.map { URL(fileURLWithPath: $0) }) { done(0) }
            } catch {
                FileHandle.standardError.write(Data("stage failed: \(error)\n".utf8))
                done(1)
            }
        }
        app.run()
        done(0)
    }

    private static func fail(_ text: String) -> Never {
        FileHandle.standardError.write(Data("stage failed: \(text)\n".utf8))
        exit(1)
    }

    /// `--theme light`, `--glass solid`, `--accent orange`: a choice by its title, the
    /// first (the default) when the option is missing; an unknown title stops the stage.
    private static func option<Choice: CaseIterable & Titled>(_ name: String, _: Choice.Type) -> Choice {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: name) else { return Choice.allCases.first! }
        let value = arguments.dropFirst(flag + 1).first ?? ""
        guard let choice = Choice.allCases.first(where: { $0.title.lowercased() == value.lowercased() }) else {
            fail("\(name) takes one of " + (name == "--glass" ? "all, " : "") + Choice.allCases.map { $0.title.lowercased() }.joined(separator: ", "))
        }
        return choice
    }

    /// `--glass regular|solid`, or `all` for each in turn.
    private static var glasses: [Appearance.Glass] {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--glass"), arguments.dropFirst(flag + 1).first == "all" {
            return Appearance.Glass.allCases
        }
        return [option("--glass", Appearance.Glass.self)]
    }

    private static func say(_ text: String) {
        FileHandle.standardError.write(Data("stage: \(text)\n".utf8))
    }

    /// Returns whether it took the pictures.
    private static func stage(_ model: AppModel, into directory: URL?) async throws -> Bool {
        guard let store = model.store else { throw StageError("no database") }
        say("refreshing every source into a temporary database")
        await model.refresh()
        // A few pinned, so Saved has all three sections.
        let picks = (model.news[.weekly] ?? []).prefix(3).map(\.item.id)
            + (model.papers[.weekly] ?? []).prefix(2).map(\.id)
            + (model.repos[.weekly] ?? []).prefix(2).map(\.id)
        for id in picks.reversed() { try await store.setSaved(true, id: id) }
        await model.reload(animated: false)
        await model.setAppearance(Appearance(scheme: .system, glass: glasses[0], accent: option("--accent", Appearance.Accent.self)))
        model.errorText = nil

        let (backdrop, popover) = show(model)
        keep += [backdrop, popover]
        try await Task.sleep(for: .seconds(2))
        let onScreen = "on screen. Control-C here to quit; the temporary database goes with it."
        guard let directory else {
            say(onScreen)
            return false
        }
        // Checked before anything that could ask: no dialog, ever.
        guard CGPreflightScreenCaptureAccess() else {
            say("this terminal has no Screen Recording permission, so no pictures were taken. Take them by hand. " + onScreen)
            return false
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        func shoot(_ name: String) async throws {
            // Nobody moves the mouse here: an event of the app's own wakes the run loop, so
            // SwiftUI draws the change, which once was still a step behind after a wait.
            for _ in 0..<4 {
                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(wake, atStart: false)
                }
                try await Task.sleep(for: .seconds(0.4))
                popover.contentViewController?.view.window?.displayIfNeeded()
            }
            let url = directory.appending(path: "\(name).png")
            try await capture(around: popover, to: url)
            print(url.path)
        }

        // Both themes, dark in full and light with News and GitHub (its language chips);
        // `--theme` takes one, in full.
        let schemes = switch option("--theme", Appearance.Scheme.self) {
        case .system: ["dark", "light"]
        case .light: ["light"]
        case .dark: ["dark"]
        }
        // `--glass all`: News in each glass, in each theme, and nothing else.
        if glasses.count > 1 {
            for scheme in schemes {
                NSApp.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
                for glass in glasses {
                    var look = model.appearance
                    look.glass = glass
                    await model.setAppearance(look)
                    model.select(Tab.news)
                    try await shoot("news-\(scheme)-\(glass.title.lowercased())")
                }
            }
            return true
        }
        for scheme in schemes {
            NSApp.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
            model.select(Tab.news)
            try await shoot("news-\(scheme)")
            guard scheme == schemes[0] else {
                model.select(Tab.github)
                try await shoot("github-\(scheme)")
                break
            }
            model.select(Tab.papers)
            // A filter on, by the label that has the most papers this week.
            let counts = Dictionary((model.papers[.weekly] ?? []).flatMap(\.topics).map { ($0, 1) }, uniquingKeysWith: +)
            if let top = counts.max(by: { $0.value < $1.value })?.key { await model.setTopics([top]) }
            try await shoot("papers-\(scheme)")
            await model.setTopics([])
            model.select(Tab.github)
            try await shoot("github-\(scheme)")
            model.select(Tab.saved)
            try await shoot("saved-\(scheme)")
        }
        return true
    }

    /// The backdrop window and, over it, the popover, anchored where a menu bar item would be.
    private static func show(_ model: AppModel) -> (NSWindow, NSPopover) {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: Layout.popover.width + backdropMargin * 2,
                          height: Layout.popover.height + backdropMargin * 2)
        let frame = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                           width: size.width, height: size.height).integral
        let backdrop = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.level = .floating
        backdrop.isReleasedWhenClosed = false
        backdrop.hasShadow = false
        let host = NSHostingView(rootView: Backdrop())
        backdrop.contentView = host
        // The hosting view is flipped: y counts from the top.
        let anchor = NSView(frame: CGRect(x: size.width / 2, y: backdropMargin - 12, width: 1, height: 1))
        host.addSubview(anchor)
        backdrop.orderFrontRegardless()

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.contentSize = Layout.popover
        popover.contentViewController = NSHostingController(rootView: RootView().environmentObject(model))
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.opened()
        return (backdrop, popover)
    }

    /// One picture of the popover and a margin of the backdrop, from this process's own
    /// windows only.
    private static func capture(around popover: NSPopover, to url: URL) async throws {
        guard let window = popover.contentViewController?.view.window, let screen = window.screen else {
            throw StageError("no popover on screen")
        }
        let content = try await SCShareableContent.currentProcess
        let pid = getpid()
        let windows = content.windows.filter { ($0.owningApplication?.processID ?? pid) == pid && $0.isOnScreen }
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) ?? content.displays.first else {
            throw StageError("no display in this process's shareable content")
        }
        let filter = SCContentFilter(display: display, including: windows)
        // Screen points with the origin at the display's top left, as ScreenCaptureKit wants.
        let rect = window.frame.insetBy(dx: -cropMargin, dy: -cropMargin)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                   width: rect.width, height: rect.height)
        config.width = Int(rect.width * screen.backingScaleFactor)
        config.height = Int(rect.height * screen.backingScaleFactor)
        config.showsCursor = false
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw StageError("could not encode \(url.lastPathComponent)")
        }
        try png.write(to: url)
    }

    /// The painted wallpaper, dimmed in the dark appearance as a dark desktop would be.
    private struct Backdrop: View {
        @Environment(\.colorScheme) private var scheme
        var body: some View { Wallpaper().overlay(.black.opacity(scheme == .dark ? 0.4 : 0)) }
    }

    struct StageError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
