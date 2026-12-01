import AiNewsCore
import AppKit

/// Starting, stopping, installing and updating the menu bar app.
///
/// Layout: a release is `AiNews.app` with both executables in `Contents/MacOS` (`AiNewsBar`,
/// the bundle's main executable, and `ainews`) and `install.sh` in `Contents/Resources`.
/// `~/.local/bin/ainews` is a symlink to the `ainews` inside the bundle, so `ainews` finds
/// its bundle from its own resolved path. After `swift build` there is no bundle and
/// `ainews` starts the `AiNewsBar` next to it instead.
enum AppControl {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// This executable, symlinks resolved.
    static let executable = Bundle.main.executableURL!.resolvingSymlinksInPath()

    /// The app bundle this `ainews` sits in, nil when it runs from a SwiftPM build directory.
    static let bundle: URL? = {
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }()

    /// The menu bar app's executable: in the bundle, or next to `ainews` after `swift build`.
    static let appExecutable = (bundle?.appending(path: "Contents/MacOS") ?? executable.deletingLastPathComponent())
        .appending(path: "AiNewsBar")

    static var environment: [String: String] { ProcessInfo.processInfo.environment }
    /// HOME is read from the environment, so the install can be tried in a throwaway home.
    static var home: URL { URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory()) }

    /// Running copies of the app at one place: the bundle at `app` (this bundle by default),
    /// or, from a build directory, the `AiNewsBar` next to this `ainews`. Matched by path, so
    /// a copy elsewhere (another checkout, another install) is never touched.
    static func running(app: URL? = bundle) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { running in
            if let app {
                return running.bundleURL.map(samePlace(app)) ?? false
            }
            return running.executableURL.map(samePlace(appExecutable)) ?? false
        }
    }

    /// Compared by path: URLs to the same directory differ by a trailing slash.
    static func samePlace(_ a: URL) -> (URL) -> Bool {
        { $0.resolvingSymlinksInPath().path == a.resolvingSymlinksInPath().path }
    }

    // MARK: - Start and quit

    static func start() async throws {
        if !running().isEmpty {
            print("AiNews is already running. Click the brain in the menu bar to open it.")
            return
        }
        try await launch(bundle: bundle)
        print("AiNews is running. Click the brain in the menu bar to open it.")
    }

    /// Starts the app detached from the terminal: through Launch Services for a bundle, in a
    /// session of its own for a bare executable, so closing the terminal does not end it.
    @discardableResult
    static func launch(bundle: URL?, arguments: [String] = []) async throws -> pid_t {
        if let bundle {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.arguments = arguments
            if let db = environment["AINEWS_DB"] { configuration.environment = ["AINEWS_DB": db] }
            do {
                return try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
                    .processIdentifier
            } catch {
                throw Failure("Could not start \(bundle.path): \(error.localizedDescription)")
            }
        }
        let path = appExecutable.path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw Failure("The menu bar app is not built yet (no \(path)). Run swift build, then try again.")
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in 0...2 {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }
        var pid = pid_t()
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { free(argv[0]) }
        let result = posix_spawn(&pid, path, &actions, &attributes, argv, environ)
        guard result == 0 else {
            throw Failure("Could not start \(path): \(String(cString: strerror(result))).")
        }
        return pid
    }

    /// Starts the app and checks a few seconds later that it is still running from `bundle`,
    /// so an app that crashes at launch, or a different copy that Launch Services started
    /// instead, counts as not started.
    static func launchAndWait(bundle: URL) async throws {
        let pid = try await launch(bundle: bundle)
        try await Task.sleep(for: .seconds(3))
        // Launch Services gives -1 for an app that already quit; kill(-1, 0) would ask about every process.
        guard pid > 0, kill(pid, 0) == 0 else { throw Failure("it quit right after starting") }
        guard let running = NSRunningApplication(processIdentifier: pid)?.bundleURL, samePlace(bundle)(running) else {
            throw Failure("the copy that started is not the one at \(bundle.path)")
        }
    }

    /// Asks running copies (all of them by default) to quit and waits for them. Returns
    /// false when none was running.
    @discardableResult
    static func quit(_ apps: [NSRunningApplication] = running()) async throws -> Bool {
        guard !apps.isEmpty else { return false }
        apps.forEach { $0.terminate() }
        // NSRunningApplication updates on a run loop this tool does not run, so ask the kernel.
        let pids = apps.map(\.processIdentifier)
        for _ in 0..<50 where pids.contains(where: { kill($0, 0) == 0 }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !pids.contains(where: { kill($0, 0) == 0 }) else {
            throw Failure("AiNews did not quit within 5 seconds. Right-click its menu bar icon and choose Quit AiNews.")
        }
        return true
    }

    // MARK: - Install and update

    /// `~/.local/bin`: needs no sudo. Not on PATH by default, which `install` says.
    static var bin: URL { home.appending(path: ".local/bin") }
    static var link: URL { bin.appending(path: "ainews") }

    /// Whether a link that holds `destination` (relative to the link's folder or absolute)
    /// leads to `target`. Compared resolved, so `/var/...` and `/private/var/...` are one path.
    static func link(_ destination: String?, at link: URL, reaches target: URL) -> Bool {
        guard let destination else { return false }
        let resolved = URL(fileURLWithPath: destination, relativeTo: link.deletingLastPathComponent())
        return resolved.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path
    }

    /// Copies this bundle into the applications folder (`~/Applications`, or `AINEWS_APPS`)
    /// and links `ainews` into `~/.local/bin`. The old app is swapped for the new one in a
    /// single rename, so there is never a half-replaced app; if it was running, it restarts.
    static func install() async throws {
        guard let source = bundle else {
            throw Failure("ainews install installs a built AiNews.app. Run scripts/release.sh, "
                + "then dist/AiNews.app/Contents/MacOS/ainews install.")
        }
        let fileManager = FileManager.default
        // A file at the link's place that AiNews did not make stops the install before it starts.
        let existingLink = try? fileManager.destinationOfSymbolicLink(atPath: link.path)
        if let existingLink, !existingLink.hasSuffix("AiNews.app/Contents/MacOS/ainews") {
            throw Failure("\(link.path) links to \(existingLink), which is not AiNews. "
                + "Remove it and run the installer again. Nothing was installed.")
        }
        if existingLink == nil, fileManager.fileExists(atPath: link.path) {
            throw Failure("\(link.path) exists and is not from AiNews. Remove it and run the installer again. "
                + "Nothing was installed.")
        }

        let folder = URL(fileURLWithPath: environment["AINEWS_APPS"] ?? home.appending(path: "Applications").path)
        let target = try await place(source, in: folder)

        let cli = target.appending(path: "Contents/MacOS/ainews")
        guard !link(existingLink, at: link, reaches: cli) else { return }
        try fileManager.createDirectory(at: bin, withIntermediateDirectories: true)
        if existingLink != nil { try fileManager.removeItem(at: link) }
        try fileManager.createSymbolicLink(at: link, withDestinationURL: cli)
        print("Linked \(link.path).")
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        if path.contains(bin.path) {
            print("Type ainews to start the app, ainews help for the commands.")
        } else {
            print("""
                \(bin.path) is not on your PATH. Add it with:
                  echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
                then open a new terminal and type ainews to start the app.
                """)
        }
    }

    /// What installing does to running copies and to the folder, one step each, so a test can
    /// make any of them fail.
    struct Steps: Sendable {
        /// Quits the copies running from the bundle; true when one was running.
        var quit: @Sendable (URL) async throws -> Bool
        /// Starts the bundle and checks it stays up, running from that path.
        var start: @Sendable (URL) async throws -> Void
        /// Starts the bundle with arguments, no checks.
        var launch: @Sendable (URL, [String]) async throws -> Void
        /// Swaps two paths in one rename: 0, or the errno.
        var swap: @Sendable (URL, URL) -> Int32

        static let live = Steps(
            quit: { try await AppControl.quit(running(app: $0)) },
            start: { try await launchAndWait(bundle: $0) },
            launch: { try await AppControl.launch(bundle: $0, arguments: $1) },
            swap: { renamex_np($0.path, $1.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno }
        )
    }

    /// Puts the bundle at `source` into `folder` as `AiNews.app` and returns where it went.
    ///
    /// Whatever is at the destination must be AiNews (the same bundle identifier), or nothing
    /// happens. A copy running from there quits before anything changes; one that will not
    /// quit leaves everything as it was. The new app is staged next to the old one and
    /// swapped in by one rename. The old app is removed only once the new one is running from
    /// the destination (or when none was running). If the new app does not start, the old
    /// one is swapped back and started with the reason; if even that swap fails, the old app
    /// is kept and the error says where.
    @discardableResult
    static func place(_ source: URL, in folder: URL, steps: Steps = .live) async throws -> URL {
        let fileManager = FileManager.default
        let target = folder.appending(path: "AiNews.app")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        if samePlace(source)(target) {
            print("AiNews \(Constants.version) is installed at \(target.path).")
            return target
        }
        let occupied = (try? target.checkResourceIsReachable()) == true
            || (try? fileManager.destinationOfSymbolicLink(atPath: target.path)) != nil
        if occupied {
            let expected = identifier(of: source) ?? "io.github.fidok15.AiNews"
            let found = identifier(of: target)
            guard found == expected else {
                throw Failure("\(target.path) is not AiNews"
                    + (found.map { " (it is \($0))" } ?? " (it has no bundle identifier)")
                    + ". Move it elsewhere, or set AINEWS_APPS to another folder, and run the installer again. "
                    + "Nothing was installed.")
            }
        }
        let installed = occupied ? version(of: target) : nil
        if installed == Constants.version {
            print("AiNews \(Constants.version) is already installed at \(target.path). Nothing to update.")
            return target
        }
        if let installed, installed.compare(Constants.version, options: .numeric) == .orderedDescending {
            // Never a downgrade: the newest release can be older than a local build.
            print("AiNews \(installed) at \(target.path) is newer than \(Constants.version). Nothing to update.")
            return target
        }

        // Staged in the same folder, so the swap is a rename on one volume. After the swap it
        // holds the previous app, which is removed only when it is no longer needed.
        let staged = folder.appending(path: ".AiNews-\(UUID().uuidString).app")
        var keep = false
        defer { if !keep { try? fileManager.removeItem(at: staged) } }
        try fileManager.copyItem(at: source, to: staged)
        guard occupied else {
            try fileManager.moveItem(at: staged, to: target)
            print("Installed AiNews \(Constants.version) at \(target.path).")
            return target
        }

        // Quit first: an app that will not quit leaves the installed app as it was.
        let wasRunning: Bool
        do {
            wasRunning = try await steps.quit(target)
        } catch {
            throw Failure("\(error) The installed app was not changed.")
        }
        let swapped = steps.swap(staged, target)
        guard swapped == 0 else {
            if wasRunning { try? await steps.launch(target, []) }
            throw Failure("Could not replace \(target.path): \(String(cString: strerror(swapped))). "
                + "The installed app was not changed.")
        }
        let previous = installed.map { "AiNews \($0)" } ?? "The previous AiNews"
        print("Updated \(previous) to \(Constants.version) at \(target.path).")
        guard wasRunning else { return target }
        do {
            try await steps.start(target)
            print("Restarted AiNews.")
            return target
        } catch {
            let reason = "AiNews \(Constants.version) did not start (\(error))."
            let back = steps.swap(staged, target)
            guard back == 0 else {
                // Both apps are on disk: the new one at the destination, the old one staged.
                keep = true
                throw Failure("\(reason) Putting back \(previous) failed too (\(String(cString: strerror(back)))). "
                    + "\(previous) is kept at \(staged.path). To use it again, quit AiNews and run: "
                    + "rm -rf '\(target.path)' && mv '\(staged.path)' '\(target.path)'")
            }
            // `staged` now holds the new app that failed; the defer removes it.
            let message = "\(reason) \(previous) was put back."
            try? await steps.launch(target, ["--update-failed", message])
            throw Failure(message)
        }
    }

    /// The folder `ainews update` installs into: the one this bundle is in. A bundle renamed
    /// from AiNews.app would not be the one replaced, so it is refused before any download.
    static func updateFolder(for bundle: URL) throws -> URL {
        guard bundle.lastPathComponent == "AiNews.app" else {
            throw Failure("This AiNews runs from \(bundle.path), and an update only replaces an app named AiNews.app. "
                + "Rename it back to AiNews.app and update again. Nothing was downloaded.")
        }
        return bundle.deletingLastPathComponent()
    }

    /// Downloads and installs the newest release through the `install.sh` shipped in this
    /// bundle: the download is checked against the release's SHA-256 before anything in it runs.
    static func update() async throws {
        guard let bundle else {
            throw Failure("This ainews runs from a build directory. Update it with git pull and swift build.")
        }
        let prefixes = [environment["HOMEBREW_PREFIX"], "/opt/homebrew", "/usr/local"].compactMap { $0 }
        if prefixes.contains(where: { FileManager.default.fileExists(atPath: "\($0)/Caskroom/ainews") }) {
            throw Failure("AiNews was installed with Homebrew. Update it with: brew upgrade --cask ainews")
        }
        let folder = try updateFolder(for: bundle)
        let script = bundle.appending(path: "Contents/Resources/install.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        // Replace the app where it is, not a second copy in ~/Applications.
        var environment = environment
        environment["AINEWS_APPS"] = folder.path
        process.environment = environment
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    }

    /// The version in an installed bundle's Info.plist, read from the file so no cache is involved.
    static func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// The bundle identifier in a bundle's Info.plist, read from the file.
    static func identifier(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleIdentifier"] as? String
    }

    /// The commands that manage the app. None of them opens the database, so none creates one.
    enum Command: Equatable {
        case start, help, version, quit, install, update

        init?(_ args: [String]) {
            switch args.first {
            case nil, "start"?: self = .start
            case "help"?, "-h"?, "--help"?: self = .help
            case "version"?, "--version"?: self = .version
            case "quit"?: self = .quit
            case "install"?: self = .install
            case "update"?: self = .update
            default: return nil
            }
        }
    }
}
