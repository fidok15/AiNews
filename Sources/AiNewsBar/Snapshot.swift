import AiNewsCore
import SwiftUI

/// `AiNewsBar --snapshot <dir>`: renders the main states of the popover to PNG, in both
/// appearances, from the demo data (or from the database AINEWS_DB names). It draws an offscreen hosting view into a bitmap, so
/// it needs no screen recording permission. This is how the design gets looked at.
@MainActor
enum Snapshot {
    static func run(directory: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await render(into: URL(fileURLWithPath: directory))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("snapshot failed: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
        exit(0)
    }

    private static func render(into directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        // With AINEWS_DB set, the same states are rendered from that database instead.
        let demo = ProcessInfo.processInfo.environment["AINEWS_DB"] == nil
        let model = AppModel(demo: demo)
        model.frozenTime = 1000
        await model.start()

        func shoot(_ name: String) async throws {
            for scheme in [ColorScheme.dark, .light] {
                let url = directory.appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png")
                try await capture(RootView().environmentObject(model), scheme: scheme, to: url)
                print(url.path)
            }
        }

        let weekly = model.papers[.weekly] ?? []
        model.pose(tab: .papers)
        try await shoot("papers")
        model.pose(tab: .papers, hover: weekly.dropFirst(3).first?.id)
        try await shoot("papers-hover")
        model.pose(tab: .papers, period: .monthly)
        try await shoot("papers-monthly")
        model.pose(tab: .papers, detail: weekly.first)
        try await shoot("detail")
        model.pose(tab: .github)
        try await shoot("github")
        model.pose(tab: .github, detail: model.repos[.weekly]?.first)
        try await shoot("detail-repository")
        let story = (model.news[.weekly] ?? []).flatMap(\.rows).first { !$0.others.isEmpty }
        model.pose(tab: .news, expanded: Set([story?.id].compactMap { $0 }))
        try await shoot("news-cluster")
        model.pose(tab: .news, period: .monthly)
        try await shoot("news-monthly")
        model.pose(tab: .saved)
        try await shoot("saved")
        guard demo else { return }
        for item in model.saved { model.togglePin(item) }
        try await Task.sleep(for: .milliseconds(200))
        model.pose(tab: .saved)
        try await shoot("saved-empty")
    }

    private static func capture(_ view: some View, scheme: ColorScheme, to url: URL) async throws {
        let size = Layout.popover
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
    }
}
