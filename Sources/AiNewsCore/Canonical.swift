import Foundation

/// Dedupe step 1: the one place that turns an item as an adapter produced it into its
/// canonical form, so the same article always gets the same `url` and `id`.
public enum Canonical {
    /// Query parameters that only track where a click came from.
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "igshid",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "ref_src", "ref_url", "cmpid", "ocid",
    ]

    /// Lower case scheme and host, no tracking parameters, no fragment, no trailing slash.
    /// Other query parameters are kept, in their original order. A string that is not a
    /// URL comes back trimmed and otherwise unchanged.
    public static func normaliseURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed), parts.host != nil else { return trimmed }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.fragment = nil
        let kept = (parts.percentEncodedQueryItems ?? []).filter {
            let name = $0.name.lowercased()
            return !name.hasPrefix("utm_") && !trackingParameters.contains(name)
        }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path
        return parts.string ?? trimmed
    }

    /// Links kept in `extra` that the app opens.
    static let linkKeys = ["hn_url", "lobsters_url", "hf_url", "github_url"]

    /// True only for an http or https URL with a host. Every URL from a source is remote
    /// text: a `file:`, `smb:` or app scheme must never be stored or opened.
    public static func isWebURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Counts kept in `extra`: stars, forks, ranks, points, comments.
    static let countKeys = ["stars_total", "forks", "github_stars", "hn_points", "hn_comments", "num_comments"]
        + Period.allCases.flatMap { ["stars_\($0.rawValue)", "rank_\($0.rawValue)"] }

    /// A count from a source is remote text too: kept only when it is a whole number from 0
    /// to `Constants.maxCount`.
    static func count(_ value: Int?) -> Int? {
        value.flatMap { (0...Constants.maxCount).contains($0) ? $0 : nil }
    }

    /// The items of one fetch as they are stored: each goes through `item`, then one whose
    /// url is not a web URL is dropped, and so is a link in `extra` that is not one, and a
    /// score or a count in `extra` that is negative, absurd or not a whole number.
    public static func items(_ items: [Item]) -> [Item] {
        items.map(item).filter { isWebURL($0.url) }.map { item in
            var item = item
            for key in linkKeys where item.extra[key].map(isWebURL) == false { item.extra[key] = nil }
            for key in countKeys where item.extra[key] != nil && count(item.extra[key].flatMap { Int($0) }) == nil {
                item.extra[key] = nil
            }
            item.score = count(item.score)
            return item
        }
    }

    /// News: `url` becomes the normalised URL and `id` its hash. Papers are keyed by
    /// `extra["arxiv_id"]` and already carry the id made from it, so they pass through.
    public static func item(_ item: Item) -> Item {
        guard item.kind == .news else { return item }
        var item = item
        item.url = normaliseURL(item.url)
        item.id = Item.makeID(canonicalKey: item.url)
        return item
    }
}
