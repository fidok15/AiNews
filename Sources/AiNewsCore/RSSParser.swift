import Foundation

/// One `<item>` (RSS 2.0) or `<entry>` (Atom), as found in the feed. Text is raw:
/// the adapter cleans it.
struct FeedEntry: Equatable {
    var title = ""
    var link = ""
    var summary = ""
    var date: Date?
    /// RSS 2.0 `<comments>`: where a community discusses the item (Lobsters).
    var comments = ""
    /// The `href`s in the entry's description, summary and content, raw, in order.
    var links: [String] = []
}

/// Parses RSS 2.0 and Atom feeds with Foundation's `XMLParser`.
enum RSSParser {
    static func parse(_ data: Data) throws -> [FeedEntry] {
        let delegate = FeedDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        return delegate.entries
    }

    /// RFC 822 (`Tue, 24 Nov 2026 13:00:00 GMT`, `... +0000`, weekday optional) and
    /// ISO 8601 with or without fractional seconds.
    static func date(from string: String) -> Date? {
        let string = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = try? Date(string, strategy: .iso8601) { return date }
        if let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    /// The `href` values of the HTML in `html`, entities decoded, in order of appearance.
    static func links(_ html: String) -> [String] {
        let pattern = /href\s*=\s*["']([^"']+)["']/.ignoresCase()
        return html.matches(of: pattern).map { decodeEntities(String($0.1)) }
    }

    /// Plain text from feed text: tags stripped, HTML entities decoded, whitespace collapsed.
    static func clean(_ text: String) -> String {
        decodeEntities(text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// `clean`, cut to about `limit` characters at a word boundary.
    static func summary(_ text: String, limit: Int = 300) -> String {
        let text = clean(text)
        guard text.count > limit else { return text }
        let cut = text.prefix(limit)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return cut[..<end] + "…"
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "hellip": "…", "mdash": "—", "ndash": "–",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“",
    ]

    /// XMLParser already decodes XML entities; this handles the HTML ones left inside
    /// CDATA or double-encoded text (`&#8217;`, `&nbsp;`, `&amp;`). Unknown names are kept.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            rest = rest[amp...]
            guard let semi = rest.prefix(12).firstIndex(of: ";") else {
                result += "&"
                rest = rest.dropFirst()
                continue
            }
            let name = rest[rest.index(after: amp)..<semi]
            var decoded = namedEntities[String(name)]
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                decoded = code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            if let decoded {
                result += decoded
                rest = rest[rest.index(after: semi)...]
            } else {
                result += "&"
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }
}

private final class FeedDelegate: NSObject, XMLParserDelegate {
    var entries: [FeedEntry] = []
    private var entry: FeedEntry?
    private var depth = 0
    private var entryDepth = 0
    /// The direct child of the entry being read, nil between fields.
    private var field: String?
    private var text = ""
    /// Rank of the date / summary element already taken, so `published` beats `updated`
    /// and `description` / `summary` beat `content`, whatever the order.
    private var dateRank = Int.max
    private var summaryRank = Int.max

    private static let dateElements = ["pubDate", "published", "dc:date", "updated"]
    private static let summaryElements = ["description", "summary", "content"]
    private static let linkElements: Set = ["description", "summary", "content", "content:encoded"]

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        depth += 1
        if name == "item" || name == "entry" {
            entry = FeedEntry()
            entryDepth = depth
            dateRank = .max
            summaryRank = .max
        } else if entry != nil, depth == entryDepth + 1 {
            // Only direct children: Google nests <og><title> and <author><title> in items.
            field = name
            text = ""
            // Atom: <link rel="alternate" href="..."/>, rel optional.
            if name == "link", let href = attributes["href"],
               entry?.link.isEmpty == true || attributes["rel"] == "alternate",
               ["alternate", nil].contains(attributes["rel"]) {
                entry?.link = href
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if field != nil { text += String(decoding: CDATABlock, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        if depth == entryDepth, let done = entry {
            entries.append(done)
            entry = nil
        } else if depth == entryDepth + 1, let name = field {
            field = nil
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            if Self.linkElements.contains(name) { entry?.links += RSSParser.links(value) }
            if name == "title" {
                entry?.title = value
            } else if name == "link" {
                entry?.link = value
            } else if name == "comments" {
                entry?.comments = value
            } else if let rank = Self.dateElements.firstIndex(of: name), rank < dateRank,
                      let date = RSSParser.date(from: value) {
                entry?.date = date
                dateRank = rank
            } else if let rank = Self.summaryElements.firstIndex(of: name), rank < summaryRank {
                entry?.summary = value
                summaryRank = rank
            }
        }
    }
}
