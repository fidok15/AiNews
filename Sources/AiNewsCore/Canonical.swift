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
