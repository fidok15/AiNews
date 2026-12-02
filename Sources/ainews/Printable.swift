import AiNewsCore

/// Every discussion the app shows under a news row, each under its own community's name with
/// its own numbers, also on a row another source owns; none for a community that is off.
/// Lobsters' feed has no points or comment counts.
func discussionLines(_ item: Item, off: Set<String>) -> [String] {
    var lines: [String] = []
    if let url = item.extra["hn_url"], !off.contains("hackernews") {
        let points = item.extra["hn_points"] ?? item.score.map(String.init) ?? "?"
        lines.append("    Hacker News \(printable(points))▲ \(printable(item.extra["hn_comments"] ?? "?")) comments: \(printable(url))")
    }
    if let url = item.extra["lobsters_url"], !off.contains("lobsters") {
        lines.append("    Lobsters: \(printable(url))")
    }
    return lines
}
