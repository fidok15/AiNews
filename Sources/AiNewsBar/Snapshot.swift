import AiNewsCore
import SwiftUI

/// `AiNewsBar --snapshot <dir>`: renders the main states of the popover to PNG, in both
/// appearances, from the demo data (or from the database AINEWS_DB names). It draws an
/// offscreen hosting view into a bitmap, so it needs no screen recording permission.
/// Liquid Glass does not draw offscreen: the popover is staged on a painted wallpaper with
/// a flat colour where its glass would be, and the glass buttons show their symbols only.
/// The renders check layout, type and colour; the glass itself has to be seen live.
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
        // With AINEWS_DB set, the same states are rendered from that database instead.
        let demo = ProcessInfo.processInfo.environment["AINEWS_DB"] == nil
        let model = AppModel(demo: demo)
        model.frozenTime = 1000
        await model.start()

        func shoot(_ name: String) async throws {
            for scheme in [ColorScheme.dark, .light] {
                let url = directory.appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png")
                try await capture(Stage().environmentObject(model), scheme: scheme, to: url)
                print(url.path)
            }
        }

        let weekly = model.papers[.weekly] ?? []
        let story = (model.news[.weekly] ?? []).first { !$0.others.isEmpty }
        model.pose(tab: .news)
        try await shoot("news")
        model.pose(tab: .news, period: .daily, expanded: Set([story?.id].compactMap { $0 }))
        try await shoot("news-unfolded")
        model.pose(tab: .news, period: .monthly, failing: ["meta_ai", "anthropic"])
        try await shoot("news-sources-failed")
        model.pose(tab: .papers)
        try await shoot("papers")
        model.pose(tab: .papers, cursor: weekly.dropFirst().first?.id, expanded: Set([weekly.first?.id].compactMap { $0 }))
        try await shoot("papers-abstract")
        model.pose(tab: .papers, period: .monthly)
        try await shoot("papers-monthly")
        // The labels are stored: with AINEWS_DB the user's own are put back afterwards.
        let ticked = model.topics
        await model.setTopics([.llm, .agents])
        model.pose(tab: .papers, period: .monthly)
        try await shoot("papers-topic")
        await model.setTopics(ticked)
        model.pose(tab: .github)
        try await shoot("github")
        model.pose(tab: .saved)
        try await shoot("saved")
        guard demo else { return }
        model.pose(tab: .news)
        if let item = model.entries.map(\.item).first(where: { !model.isSaved($0) }) { await model.hide(item).value }
        try await shoot("notice-hidden")
        if let item = model.entries.first?.item { model.copyLink(item) }
        try await shoot("notice-done")
        model.errorText = "No source answered. Check the connection, then try Refresh again."
        try await shoot("notice-error")
        model.errorText = nil
        await model.undoHide().value
        for item in model.saved { model.togglePin(item) }
        try await Task.sleep(for: .milliseconds(200))
        model.pose(tab: .saved)
        try await shoot("saved-empty")
    }

    private static func capture(_ view: some View, scheme: ColorScheme, to url: URL) async throws {
        let size = Stage.size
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

/// The popover on a desktop, as the mockup shows it.
private struct Stage: View {
    static let margin: CGFloat = 36
    static let size = CGSize(width: Layout.popover.width + margin * 2, height: Layout.popover.height + margin * 2)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            Wallpaper()
            RootView()
                .background((scheme == .dark ? Theme.dark : Theme.light).solid.c.opacity(0.7))
                .containerShape(shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// A bright, colourful desktop drawn in code: the hard case for white text on glass. The
/// renders here and the staged backdrop (`--stage`) share it. Sizes follow the frame, so
/// it looks the same at any size.
struct Wallpaper: View {
    var body: some View {
        GeometryReader { proxy in
            let r = max(proxy.size.width, proxy.size.height) / 710
            ZStack {
                LinearGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.80), Color(red: 0.16, green: 0.33, blue: 0.86)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(red: 1.0, green: 0.72, blue: 0.45), .clear], center: UnitPoint(x: 0.95, y: 0.55), startRadius: 0, endRadius: 330 * r)
                RadialGradient(colors: [Color(red: 0.93, green: 0.55, blue: 0.75), .clear], center: UnitPoint(x: 0.1, y: 0.12), startRadius: 0, endRadius: 300 * r)
                RadialGradient(colors: [Color(red: 0.25, green: 0.75, blue: 0.95).opacity(0.8), .clear], center: UnitPoint(x: 0.25, y: 0.95), startRadius: 0, endRadius: 280 * r)
                RadialGradient(colors: [.white.opacity(0.75), .clear], center: UnitPoint(x: 0.7, y: 0.2), startRadius: 0, endRadius: 200 * r)
            }
        }
    }
}
