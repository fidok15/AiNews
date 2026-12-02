import AiNewsCore
import Darwin
import Foundation
import Synchronization
import Testing

@testable import ainews

private let identifier = "io.github.fidok15.AiNews.test"

/// A folder in the temporary directory, removed after `body`.
private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ainews-install-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

/// A bundle with an Info.plist and a marker file that says which copy it is.
@discardableResult
private func makeBundle(_ url: URL, id: String? = identifier, version: String, marker: String) throws -> URL {
    let contents = url.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var plist: [String: String] = ["CFBundleShortVersionString": version]
    plist["CFBundleIdentifier"] = id
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
    try Data(marker.utf8).write(to: contents.appending(path: "marker"))
    return url
}

private func marker(_ app: URL) -> String? {
    (try? Data(contentsOf: app.appending(path: "Contents/marker"))).map { String(decoding: $0, as: UTF8.self) }
}

/// Everything in the folder but the target: staging copies and backups.
private func leftovers(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != "AiNews.app" && $0 != "source" }
}

/// Records the steps the installer takes, each one can be made to fail.
private final class Recorder: Sendable {
    let calls = Mutex<[String]>([])
    func record(_ call: String) { calls.withLock { $0.append(call) } }
}

private struct Refused: Error, CustomStringConvertible { let description: String }

private func steps(
    _ recorder: Recorder, running: Bool = true, quitFails: Bool = false, startFails: Bool = false,
    failSwap: Int? = nil
) -> AppControl.Steps {
    let swaps = Mutex(0)
    return AppControl.Steps(
        quit: { _ in
            recorder.record("quit")
            if quitFails { throw Refused(description: "AiNews did not quit within 5 seconds.") }
            return running
        },
        start: { _ in
            recorder.record("start")
            if startFails { throw Refused(description: "it quit right after starting") }
        },
        launch: { _, arguments in recorder.record("launch \(arguments.first ?? "")") },
        swap: { a, b in
            let number = swaps.withLock { $0 += 1; return $0 }
            recorder.record("swap")
            if number == failSwap { return EIO }
            return AppControl.Steps.live.swap(a, b)
        }
    )
}

@Test func installRefusesAnOccupantThatIsNotAiNews() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let other = try makeBundle(folder.appending(path: "AiNews.app"), id: "com.example.Other", version: "9.9", marker: "other")
        let recorder = Recorder()
        await #expect(throws: (any Error).self) {
            try await AppControl.place(source, in: folder, steps: steps(recorder))
        }
        #expect(marker(other) == "other")
        #expect(try leftovers(folder).isEmpty)
        #expect(recorder.calls.withLock { $0 }.isEmpty)
    }
}

@Test func installRefusesAFolderWithoutABundleIdentifier() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let other = folder.appending(path: "AiNews.app")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: other.appending(path: "notes.txt"))
        do {
            try await AppControl.place(source, in: folder, steps: steps(Recorder()))
            Issue.record("installed over a folder that is not AiNews")
        } catch {
            #expect("\(error)".contains("is not AiNews"))
        }
        #expect(FileManager.default.fileExists(atPath: other.appending(path: "notes.txt").path))
    }
}

@Test func updateQuitsBeforeSwappingAndRestartsTheNewApp() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let target = try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        let recorder = Recorder()
        try await AppControl.place(source, in: folder, steps: steps(recorder))
        #expect(recorder.calls.withLock { $0 } == ["quit", "swap", "start"])
        #expect(marker(target) == "new")
        #expect(try leftovers(folder).isEmpty)
    }
}

@Test func anAppThatDoesNotQuitIsLeftAsItWas() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let target = try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        let recorder = Recorder()
        await #expect(throws: (any Error).self) {
            try await AppControl.place(source, in: folder, steps: steps(recorder, quitFails: true))
        }
        #expect(recorder.calls.withLock { $0 } == ["quit"])
        #expect(marker(target) == "old")
        #expect(try leftovers(folder).isEmpty)
    }
}

@Test func aNewAppThatDoesNotStartIsRolledBack() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let target = try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        let recorder = Recorder()
        await #expect(throws: (any Error).self) {
            try await AppControl.place(source, in: folder, steps: steps(recorder, startFails: true))
        }
        #expect(recorder.calls.withLock { $0 } == ["quit", "swap", "start", "swap", "launch --update-failed"])
        #expect(marker(target) == "old")
        #expect(try leftovers(folder).isEmpty)
    }
}

@Test func aFailedRollbackKeepsThePreviousAppAndSaysWhere() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        do {
            try await AppControl.place(source, in: folder, steps: steps(Recorder(), startFails: true, failSwap: 2))
            Issue.record("a failed rollback reported success")
        } catch {
            let kept = try leftovers(folder)
            #expect(kept.count == 1)
            let backup = folder.appending(path: kept[0])
            #expect(marker(backup) == "old")
            #expect("\(error)".contains(backup.path))
        }
    }
}

@Test func aFailedSwapRestartsTheAppThatWasQuit() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let target = try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        let recorder = Recorder()
        await #expect(throws: (any Error).self) {
            try await AppControl.place(source, in: folder, steps: steps(recorder, failSwap: 1))
        }
        #expect(recorder.calls.withLock { $0 } == ["quit", "swap", "launch "])
        #expect(marker(target) == "old")
        #expect(try leftovers(folder).isEmpty)
    }
}

@Test func anAppThatWasNotRunningIsReplacedWithoutStarting() async throws {
    try await withFolder { folder in
        let source = try makeBundle(folder.appending(path: "source/AiNews.app"), version: Constants.version, marker: "new")
        let target = try makeBundle(folder.appending(path: "AiNews.app"), version: "0.0.1", marker: "old")
        let recorder = Recorder()
        try await AppControl.place(source, in: folder, steps: steps(recorder, running: false))
        #expect(recorder.calls.withLock { $0 } == ["quit", "swap"])
        #expect(marker(target) == "new")
        #expect(try leftovers(folder).isEmpty)
    }
}

// The stored link and the new target can name one file by two paths (/var and /private/var
// on macOS); that is not a reason to relink and print the PATH advice again.
@Test func aLinkToTheSameFileByAnotherPathNeedsNoRelink() async throws {
    try await withFolder { folder in
        let cli = folder.appending(path: "AiNews.app/Contents/MacOS/ainews")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: cli)
        let alias = folder.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let link = folder.appending(path: "bin/ainews")
        let otherSpelling = alias.appending(path: "AiNews.app/Contents/MacOS/ainews").path
        #expect(otherSpelling != cli.path)
        #expect(AppControl.link(otherSpelling, at: link, reaches: cli))
        #expect(AppControl.link("../AiNews.app/Contents/MacOS/ainews", at: link, reaches: cli))
        #expect(!AppControl.link(folder.appending(path: "Other.app/Contents/MacOS/ainews").path, at: link, reaches: cli))
        #expect(!AppControl.link(nil, at: link, reaches: cli))
    }
}

@Test func updateRefusesARenamedBundle() throws {
    #expect(try AppControl.updateFolder(for: URL(fileURLWithPath: "/Users/x/Applications/AiNews.app")).path
        == "/Users/x/Applications")
    #expect(throws: (any Error).self) {
        try AppControl.updateFolder(for: URL(fileURLWithPath: "/Users/x/Applications/Work News.app"))
    }
}

@Test func startIsAnAppCommandAndNoAppCommandOpensTheDatabase() {
    #expect(AppControl.Command([]) == .start)
    #expect(AppControl.Command(["start"]) == .start)
    #expect(AppControl.Command(["--help"]) == .help)
    #expect(AppControl.Command(["version"]) == .version)
    #expect(AppControl.Command(["quit"]) == .quit)
    #expect(AppControl.Command(["update"]) == .update)
    #expect(AppControl.Command(["install"]) == .install)
    #expect(AppControl.Command(["list", "saved"]) == nil)
    #expect(AppControl.Command(["export", "saved"]) == nil)
}

@Test func remoteTextLosesTerminalControls() {
    #expect(printable("Hi\u{1B}]0;owned\u{07} there\u{1B}[2J") == "Hi]0;owned there[2J")
    #expect(printable("a\nb\tc\u{9B}d\u{202E}e") == "a b cde")
    #expect(printable("Plain — text ▲") == "Plain — text ▲")
}

/// Every curl command in the installer, the README and the release notes skips the user's
/// curl config: `-q` only works as the very first option.
@Test func curlNeverReadsTheUsersConfig() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    for file in ["scripts/install.sh", "README.md", "scripts/release.sh", ".github/workflows/release.yml"] {
        let text = try String(contentsOf: root.appending(path: file), encoding: .utf8)
        let commands = text.components(separatedBy: "curl -").dropFirst()
        #expect(!commands.isEmpty, "\(file) has no curl command")
        for command in commands { #expect(command.hasPrefix("q ") || command.hasPrefix("q`"), "\(file): curl -\(command.prefix(30))") }
    }
}

/// The installer with a curl config that would leave a trace file: with `-q` it is ignored.
@Test func installerIgnoresTheCurlConfig() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let home = FileManager.default.temporaryDirectory.appending(path: "ainews-curlrc-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let trace = home.appending(path: "trace")
    try Data("trace-ascii = \"\(trace.path)\"\n".utf8).write(to: home.appending(path: ".curlrc"))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [root.appending(path: "scripts/install.sh").path]
    // A file:// release folder with nothing in it: the installer stops with 3, no network.
    process.environment = [
        "HOME": home.path, "CURL_HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "AINEWS_RELEASES": home.appending(path: "releases").absoluteString,
    ]
    process.standardError = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 3)
    #expect(!FileManager.default.fileExists(atPath: trace.path))
}

/// `ainews list news`: each community's discussion under its own name with its own numbers,
/// also on a row another community owns, and none for a community that is off.
@Test func discussionLinesNameTheirOwnCommunity() {
    let extra = ["hn_url": "https://news.ycombinator.com/item?id=2", "hn_points": "247", "hn_comments": "246",
                 "lobsters_url": "https://lobste.rs/s/xyz"]
    for source in ["lobsters", "hackernews"] {
        let item = Item(id: "x", kind: .news, source: source, title: "t", url: "https://example.com/a",
                        publishedAt: .now, score: 247, extra: extra)
        #expect(discussionLines(item, off: []) == [
            "    Hacker News 247▲ 246 comments: https://news.ycombinator.com/item?id=2",
            "    Lobsters: https://lobste.rs/s/xyz",
        ])
        #expect(discussionLines(item, off: ["hackernews"]) == ["    Lobsters: https://lobste.rs/s/xyz"])
        #expect(discussionLines(item, off: ["lobsters"]).count == 1)
    }
}

private final class Here {}

/// Runs the built `ainews` on a database of its own.
private func runCLI(_ arguments: [String], database: URL) throws -> (out: String, err: String, status: Int32) {
    let process = Process()
    process.executableURL = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "ainews")
    process.arguments = arguments
    process.environment = ["AINEWS_DB": database.path]
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    let texts = [out, err].map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
    process.waitUntilExit()
    return (texts[0], texts[1], process.terminationStatus)
}

@Test func exportPrintsMarkdownInTheOrderOfSaved() async throws {
    try await withFolder { folder in
        let database = folder.appending(path: "test.sqlite")
        let store = try Store(path: database.path)
        let nothing = try runCLI(["export", "saved"], database: database)
        #expect(nothing.out.isEmpty && nothing.err == "ainews: nothing saved\n" && nothing.status == 0)
        let unknown = try runCLI(["export", "nope"], database: database)
        #expect(unknown.out.isEmpty && unknown.err.hasPrefix("ainews: no item with id nope") && unknown.status == 1)

        // Saved in this order, so each kind lists the later one first.
        let saved: [(String, Kind)] = [("r1", .repo), ("p1", .paper), ("n1", .news), ("n2", .news), ("p2", .paper)]
        let rows = (saved + [("other", .news), ("p3", .paper), ("n3", .news)]).map { id, kind in
            Item(id: id, kind: kind, source: "openai", title: id, url: "https://example.com/\(id)", publishedAt: .now,
                 clusterID: id == "n1" || id == "other" ? "n1" : nil)
        }
        try await store.upsert(rows)
        for (index, row) in saved.enumerated() {
            _ = try await store.setSaved(true, id: row.0, now: Date(timeIntervalSince1970: Double(1000 + index)))
        }
        let all = try runCLI(["export", "saved"], database: database)
        #expect(all.status == 0 && all.err.isEmpty)
        #expect(all.out.split(separator: "\n").filter { $0.hasPrefix("#") }
            == ["# News", "## n2", "## n1", "# Papers", "## p2", "## p1", "# GitHub", "## r1"])
        #expect(all.out.contains("- other (openai): <https://example.com/other>"))
        // A hidden item leaves its list, and its export still works.
        #expect(try runCLI(["list", "papers"], database: database).out.contains("p3"))
        #expect(try await store.hide(id: "p3"))
        let papers = try runCLI(["list", "papers"], database: database)
        #expect(papers.status == 0 && papers.out.contains("p1") && !papers.out.contains("p3"))
        #expect(try runCLI(["export", "p3"], database: database).out.hasPrefix("# p3\n"))
        #expect(try await store.hide(id: "n3"))
        #expect(try !runCLI(["list", "news"], database: database).out.contains("n3"))
        // Not saved is exported too.
        #expect(try runCLI(["export", "other"], database: database).out.hasPrefix("# other\n\n<https://example.com/other>\n"))
    }
}
