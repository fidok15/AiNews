import Foundation

/// arXiv's own subject categories for papers, from the arXiv API. Not a source of items:
/// the refresh calls it for stored papers that have no `arxiv_categories` yet.
enum ArxivCategories {
    /// Ids per request. A response is about 3 kB per paper.
    static let batchSize = 200
    /// arXiv's API terms: no more than one request every three seconds, one connection.
    static let spacing: Duration = .seconds(3)

    /// Categories for `ids` (arXiv ids such as "2611.34923"), as "cs.CV cs.LG", primary
    /// first. An id arXiv answered for without an entry gets "", so it is not asked again.
    /// Never throws: ids of a batch that failed are missing from `found` and `error` says
    /// why in one line (`Refresh.reason`), so the caller keeps what it has and asks again on the next refresh.
    static func fetch(
        ids: [String], http: HTTPClient, spacing: Duration = spacing
    ) async -> (found: [String: String], error: String?) {
        var found: [String: String] = [:]
        var error: String?
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            if start > 0 { try? await Task.sleep(for: spacing) }
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            var components = URLComponents(string: "https://export.arxiv.org/api/query")!
            components.queryItems = [
                URLQueryItem(name: "id_list", value: batch.joined(separator: ",")),
                URLQueryItem(name: "max_results", value: String(batch.count)),
            ]
            do {
                let response = try await http.get(components.url!)
                guard response.status == 200 else { throw ScrapeError("arXiv answered HTTP \(response.status)") }
                let parsed = try parse(response.body)
                for id in batch { found[id] = parsed[id] ?? "" }
            } catch let failure {
                error = Refresh.reason(failure)
            }
        }
        return (found, error)
    }

    /// arXiv id to categories from one Atom response. Each `<entry>` has an
    /// `<id>http://arxiv.org/abs/2611.34923v2</id>`, one `<arxiv:primary_category term>`
    /// and a `<category term>` per category, the primary one among them.
    static func parse(_ data: Data) throws -> [String: String] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { throw parser.parserError ?? URLError(.cannotParseResponse) }
        return delegate.result
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var result: [String: String] = [:]
        private var inEntry = false
        private var text = ""
        private var id = ""
        private var primary: String?
        private var categories: [String] = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            text = ""
            switch name {
            case "entry": (inEntry, id, primary, categories) = (true, "", nil, [])
            case "arxiv:primary_category": primary = attributes["term"]
            case "category": if let term = attributes["term"] { categories.append(term) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "id", inEntry {
                // ".../abs/2611.34923v2" to "2611.34923".
                id = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: "/abs/").last?
                    .replacing(/v\d+$/, with: "") ?? ""
            } else if name == "entry" {
                inEntry = false
                let ordered = (primary.map { [$0] } ?? []) + categories.filter { $0 != primary }
                if !id.isEmpty, !ordered.isEmpty { result[id] = ordered.joined(separator: " ") }
            }
        }
    }
}
