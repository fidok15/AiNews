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

    /// Starts the app and checks it is still running a few seconds later, so an app that
    /// crashes at launch counts as not started.
    static func launchAndWait(bundle: URL) async throws {
        let pid = try await launch(bundle: bundle)
        try await Task.sleep(for: .seconds(3))
        // Launch Services gives -1 for an app that already quit; kill(-1, 0) would ask about every process.
        guard pid > 0, kill(pid, 0) == 0 else { throw Failure("it quit right after starting") }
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
        let target = folder.appending(path: "AiNews.app")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let installed = version(of: target)
        if samePlace(source)(target) {
            print("AiNews \(Constants.version) is installed at \(target.path).")
        } else if installed == Constants.version {
            print("AiNews \(Constants.version) is already installed at \(target.path). Nothing to update.")
        } else if let installed, installed.compare(Constants.version, options: .numeric) == .orderedDescending {
            // Never a downgrade: the newest release can be older than a local build.
            print("AiNews \(installed) at \(target.path) is newer than \(Constants.version). Nothing to update.")
        } else {
            // Only the copy being replaced restarts, not one installed somewhere else.
            let replaced = running(app: target)
            // Staged in the same folder, so the swap is a rename on one volume.
            let staged = folder.appending(path: ".AiNews-\(UUID().uuidString).app")
            defer { try? fileManager.removeItem(at: staged) }
            try fileManager.copyItem(at: source, to: staged)
            if fileManager.fileExists(atPath: target.path) {
                // After the swap `staged` holds the old app, which the defer removes.
                guard renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw Failure("Could not replace \(target.path): \(String(cString: strerror(errno))). "
                        + "The installed app was not changed.")
                }
            } else {
                try fileManager.moveItem(at: staged, to: target)
            }
            print(installed.map { "Updated AiNews \($0) to \(Constants.version) at \(target.path)." }
                ?? "Installed AiNews \(Constants.version) at \(target.path).")
            if !replaced.isEmpty {
                try await quit(replaced)
                do {
                    try await launchAndWait(bundle: target)
                    print("Restarted AiNews.")
                } catch {
                    // The new app did not start, and the user would be left with none. `staged`
                    // still holds the old app: swap it back and start it with the reason.
                    guard let installed, renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                        throw error
                    }
                    let reason = "AiNews \(Constants.version) did not start (\(error)). AiNews \(installed) was put back."
                    try await launch(bundle: target, arguments: ["--update-failed", reason])
                    throw Failure(reason)
                }
            }
        }

        let cli = target.appending(path: "Contents/MacOS/ainews")
        guard existingLink != cli.path else { return }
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
        let script = bundle.appending(path: "Contents/Resources/install.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        // Replace the app where it is, not a second copy in ~/Applications.
        var environment = environment
        environment["AINEWS_APPS"] = bundle.deletingLastPathComponent().path
        process.environment = environment
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    }

    /// The version in an installed bundle's Info.plist, read from the file so no cache is involved.
    static func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }
}
