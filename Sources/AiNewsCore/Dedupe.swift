import Foundation

/// Dedupe step 2: fuzzy grouping by title. Pure: items in, cluster assignments out.
public enum Dedupe {
    /// Words that carry no information about what a headline is about: announcement
    /// filler ("introducing", "now available") and plain stop words.
    static let filler: Set<String> = [
        "introducing", "introduces", "introduce", "announcing", "announces", "announce",
        "announcement", "launching", "launches", "launch", "releasing", "releases", "release",
        "unveiling", "unveils", "meet", "welcome", "available", "model", "models",
        "a", "an", "the", "and", "or", "of", "to", "in", "on", "for", "with", "from", "by", "at",
        "as", "is", "are", "be", "it", "its", "this", "that", "our", "your", "we", "you", "re",
        "how", "what", "why", "new", "now", "more", "most", "yet", "here",
    ]

    /// Normalised title: lower case, punctuation stripped, filler and single letters dropped.
    public static func tokens(_ title: String) -> Set<String> {
        Set(
            title.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { !filler.contains($0) && !($0.count == 1 && $0.first?.isLetter == true) }
        )
    }

    /// Token Jaccard similarity of two titles, 0...1. Titles with no tokens match nothing.
    public static func similarity(_ a: String, _ b: String) -> Double {
        jaccard(tokens(a), tokens(b))
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        let union = a.union(b).count
        return union == 0 ? 0 : Double(a.intersection(b).count) / Double(union)
    }

    /// Maps item id to cluster id for every item that shares a cluster with at least one
    /// other item; an item with no match is absent (its `clusterID` is nil).
    ///
    /// Two items match when they are of the same kind, were published within
    /// `Constants.clusterMaxDaySpan` days of each other and their titles reach
    /// `Constants.clusterSimilarityThreshold`. Matches are transitive. The cluster id is the
    /// id of the lead, the earliest published member (ties: smaller id), so it does not
    /// change while the lead stays the same. Repositories never take part: "owner/name"
    /// titles say nothing about two repositories being the same thing.
    public static func cluster(_ items: [Item]) -> [String: String] {
        let sorted = items.filter { $0.kind != .repo }.sorted { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
        let titles = sorted.map { tokens($0.title) }
        let span = TimeInterval(Constants.clusterMaxDaySpan) * 86_400

        // Union-find where a root is always the smallest index, which is the lead.
        var parent = Array(sorted.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        for i in sorted.indices {
            for j in sorted.indices.dropFirst(i + 1) {
                if sorted[j].publishedAt.timeIntervalSince(sorted[i].publishedAt) > span { break }
                guard sorted[i].kind == sorted[j].kind,
                      jaccard(titles[i], titles[j]) >= Constants.clusterSimilarityThreshold
                else { continue }
                let (a, b) = (root(i), root(j))
                parent[max(a, b)] = min(a, b)
            }
        }

        let roots = sorted.indices.map(root)
        let sizes = Dictionary(roots.map { ($0, 1) }, uniquingKeysWith: +)
        var assignments: [String: String] = [:]
        for (index, lead) in roots.enumerated() where sizes[lead, default: 1] > 1 {
            assignments[sorted[index].id] = sorted[lead].id
        }
        return assignments
    }
}
