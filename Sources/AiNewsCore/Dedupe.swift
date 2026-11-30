import Foundation

/// Dedupe step 2: grouping news about the same story. Pure: items in, cluster assignments out.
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

    /// How much each token says, from the titles being clustered: the inverse document
    /// frequency, log(titles / titles with the token). A model name or a version is in a
    /// few titles and weighs a lot; "ai" or "openai" is in many and weighs little.
    public static func weights(_ titles: [Set<String>]) -> [String: Double] {
        var count: [String: Int] = [:]
        for title in titles { for token in title { count[token, default: 0] += 1 } }
        let total = Double(titles.count)
        return count.mapValues { log(total / Double($0)) }
    }

    /// Weighted Jaccard similarity of two token sets, 0...1: the weight of the tokens they
    /// share over the weight of all their tokens. Sets with no weight match nothing.
    public static func similarity(_ a: Set<String>, _ b: Set<String>, weights: [String: Double]) -> Double {
        let all = a.union(b).reduce(0) { $0 + weights[$1, default: 0] }
        return all == 0 ? 0 : a.intersection(b).reduce(0) { $0 + weights[$1, default: 0] } / all
    }

    /// Maps item id to cluster id for every news item that shares a story with at least one
    /// other; an item with no match is absent (its `clusterID` is nil). Papers and
    /// repositories never take part: a paper is keyed by its arXiv id already, and
    /// "owner/name" titles say nothing about two repositories being the same thing.
    ///
    /// Two news items, published within `Constants.clusterMaxDaySpan` days of each other,
    /// are one story when
    /// - one cites the other (`extra["cites"]` is the other's url, see `RSSAdapter.cited`), or
    /// - their titles reach `Constants.clusterSimilarityThreshold` (`similarity`, weights
    ///   from the titles of all the news given) and they come from different sources. A
    ///   publisher does not post one story twice, so its two similar titles are two
    ///   releases ("datasette-charts 0.2a0" and "0.3a0"); a community's two posts can be
    ///   one story, two people submitting it.
    /// Matches are transitive. The thresholds are measured: `DedupeTests`, labelled pairs.
    ///
    /// The cluster id is the id of its lead: the earliest item of a company or lab
    /// (`Item.publishers`), else the earliest item another one cites, else the earliest
    /// (ties: smaller id). So the row opens the original, and the id does not change while
    /// the lead stays the same.
    public static func cluster(_ items: [Item]) -> [String: String] {
        let news = items.filter { $0.kind == .news }.sorted { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
        let titles = news.map { tokens($0.title) }
        let weights = weights(titles)
        let span = TimeInterval(Constants.clusterMaxDaySpan) * 86_400
        let cited = Set(news.compactMap { $0.extra["cites"] })

        var parent = Array(news.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        for i in news.indices {
            for j in news.indices.dropFirst(i + 1) {
                let (a, b) = (news[i], news[j])
                if b.publishedAt.timeIntervalSince(a.publishedAt) > span { break }
                let cites = a.extra["cites"] == b.url || b.extra["cites"] == a.url
                let alike = (a.source != b.source || Item.communities.contains(a.source))
                    && similarity(titles[i], titles[j], weights: weights) >= Constants.clusterSimilarityThreshold
                guard cites || alike else { continue }
                let (x, y) = (root(i), root(j))
                parent[max(x, y)] = min(x, y)
            }
        }

        let members = Dictionary(grouping: news.indices, by: root).filter { $0.value.count > 1 }
        var assignments: [String: String] = [:]
        for indices in members.values {
            // `indices` is in publication order, so `first` is the earliest.
            let lead = indices.first { Item.publishers.contains(news[$0].source) }
                ?? indices.first { cited.contains(news[$0].url) }
                ?? indices[0]
            for index in indices { assignments[news[index].id] = news[lead].id }
        }
        return assignments
    }
}
