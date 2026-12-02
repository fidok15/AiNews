import Foundation

/// Remote text made safe to print: control characters (C0, DEL, C1, among them the escape
/// that starts a terminal sequence) and the bidirectional overrides that reorder what a line
/// shows are removed; line breaks and tabs become spaces, so one field stays one line.
public func printable(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar in
        switch scalar.value {
        case 0x09, 0x0A, 0x0D: " "
        case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: nil
        default: scalar
        }
    }))
}

extension Kind {
    /// The sections of everything saved, in the app's order and with its tab names.
    public static let sections: [(kind: Kind, name: String)] = [(.news, "News"), (.paper, "Papers"), (.repo, "GitHub")]
}

/// Stored items as Markdown, for `ainews export` and the app's Export as Markdown. Every
/// field is remote text: it goes through `printable` and is escaped, so it can neither reach
/// the terminal nor change the document.
public enum Markdown {
    /// One item: title, url, facts, further links, summary and, for a story, its other
    /// sources. Only what exists. `off` are the sources that are off: a community among them
    /// adds nothing, as in the lists.
    public static func item(_ story: Story, off: Set<String> = [], heading: String = "#") -> String {
        let item = story.item
        var blocks = ["\(heading) \(escape(item.title))"]
        if let url = link(item.url) { blocks.append(url) }
        blocks.append(facts(item, off: off).map(escape).joined(separator: " · "))

        var links: [(String, String?)] = []
        if !off.contains("hackernews") { links.append(("Hacker News", item.extra["hn_url"])) }
        if !off.contains("lobsters") { links.append(("Lobsters", item.extra["lobsters_url"])) }
        links += [("Hugging Face", item.extra["hf_url"]), ("Code", item.extra["github_url"])]
        blocks.append(links.compactMap { name, url in url.flatMap(link).map { "- \(name): \($0)" } }.joined(separator: "\n"))

        blocks.append(escape(item.summary ?? ""))

        let others = story.others.compactMap { other in
            link(other.url).map { "- \(escape(other.title)) (\(escape(other.source))): \($0)" }
        }
        if !others.isEmpty { blocks += ["Other sources:", others.joined(separator: "\n")] }
        return blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Everything saved as one document, in the order given within each section.
    public static func saved(_ stories: [Story], off: Set<String> = []) -> String {
        Kind.sections.flatMap { kind, name in
            let items = stories.filter { $0.item.kind == kind }
            return items.isEmpty ? [] : ["# \(name)"] + items.map { item($0, off: off, heading: "##") }
        }.joined(separator: "\n\n")
    }

    /// A file name for a title, which is remote text: no path separator (`/`, and `:`, which
    /// Finder shows as one), no control character or bidi override, not hidden by a leading
    /// dot, at most 80 characters and short of the file system's 255 bytes.
    public static func fileName(_ title: String) -> String {
        let scalars = printable(title).unicodeScalars.map { $0 == "/" || $0 == ":" ? "-" : $0 }
        let line = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var name = String(String(line.unicodeScalars.drop { $0 == "." || $0 == " " }).prefix(80))
        while name.utf8.count > 240 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "AiNews item" : name) + ".md"
    }

    private static func facts(_ item: Item, off: Set<String>) -> [String] {
        let day = item.publishedAt.formatted(Date.ISO8601FormatStyle().year().month().day())
        func count(_ value: String?, _ word: String) -> String? {
            value.map { "\($0) \(word)\($0 == "1" ? "" : "s")" }
        }
        let score = item.score.map(String.init)
        let facts: [String?]
        switch item.kind {
        case .paper:
            // A paper's date is the day Hugging Face featured it.
            facts = ["featured \(day)", count(score, "upvote"), item.extra["authors"],
                     item.topics.isEmpty ? nil : item.topics.map(\.name).joined(separator: ", ")]
        case .repo:
            facts = ["first seen trending \(day)", item.extra["language"], count(score, "star"), count(item.extra["forks"], "fork")]
        case .news:
            // Points and comments are Hacker News's, also on a row another source owns.
            let numbers = item.extra["hn_url"] == nil || off.contains("hackernews") ? [] : [
                count(item.extra["hn_points"] ?? score, "point"), count(item.extra["hn_comments"], "comment"),
            ].compactMap { $0 }
            facts = ["published \(day)", numbers.isEmpty ? nil : numbers.joined(separator: ", ") + " on Hacker News"]
        }
        return [item.source] + facts.compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// `<url>`, or nil for one that is not a web URL. Nothing in it can end the link early.
    private static func link(_ raw: String) -> String? {
        let url = printable(raw)
        guard Canonical.isWebURL(url) else { return nil }
        return "<" + url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: " ", with: "%20") + ">"
    }

    /// Remote text as one line of plain Markdown text.
    private static func escape(_ raw: String) -> String {
        let line = printable(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return [
            // Code, emphasis, links, html, strikethrough; `_` inside a word and a lone `&` are plain.
            (#"[\\`*\[\]<>~]|(?<![\p{L}\p{N}])_|_(?![\p{L}\p{N}])|&(?=#?\w+;)"#, #"\\$0"#),
            // At the start: a heading, a list, a rule. At the end: what closes a heading.
            (#"^[#+-]|(?<= )#+$"#, #"\\$0"#),
            (#"^(\d+)([.)])(?= |$)"#, #"$1\\$2"#),
        ].reduce(line) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }
}
