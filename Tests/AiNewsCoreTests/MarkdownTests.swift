import Foundation
import Testing

@testable import AiNewsCore

private func item(
    _ kind: Kind, _ source: String, _ title: String, url: String = "https://example.com/a", summary: String? = nil,
    score: Int? = nil, extra: [String: String] = [:]
) -> Item {
    Item(id: title, kind: kind, source: source, title: title, url: url, summary: summary,
         publishedAt: Date(timeIntervalSince1970: 1_800_000_000), score: score, extra: extra)
}

private func markdown(_ item: Item, others: [Item] = [], off: Set<String> = []) -> String {
    Markdown.item(Story(item: item, others: others), off: off)
}

@Test func aPaperAsMarkdown() {
    let paper = item(.paper, "hf_papers", "A paper", url: "https://arxiv.org/abs/2401.00001", summary: "We do\nthings.", score: 1, extra: [
        "authors": "Ana B, Cy D", "topics": "audio,llm",
        "hf_url": "https://huggingface.co/papers/2401.00001", "github_url": "https://github.com/a/b",
    ])
    #expect(markdown(paper) == """
        # A paper

        <https://arxiv.org/abs/2401.00001>

        hf_papers · featured 2027-01-15 · 1 upvote · Ana B, Cy D · Audio, LLM

        - Hugging Face: <https://huggingface.co/papers/2401.00001>
        - Code: <https://github.com/a/b>

        We do things.
        """)
}

@Test func aStoryAsMarkdown() {
    let news = item(.news, "openai", "A model", summary: "It is new.", score: 247, extra: [
        "hn_url": "https://news.ycombinator.com/item?id=2", "hn_points": "247", "hn_comments": "1",
        "lobsters_url": "https://lobste.rs/s/xyz",
    ])
    let other = item(.news, "the_verge", "About [it]", url: "https://example.com/b")
    let bad = item(.news, "the_verge", "Bad", url: "file:///etc/passwd")
    #expect(markdown(news, others: [other, bad]) == """
        # A model

        <https://example.com/a>

        openai · published 2027-01-15 · 247 points, 1 comment on Hacker News

        - Hacker News: <https://news.ycombinator.com/item?id=2>
        - Lobsters: <https://lobste.rs/s/xyz>

        It is new.

        Other sources:

        - About \\[it\\] (the_verge): <https://example.com/b>
        """)
    let off = markdown(news, off: ["hackernews"])
    #expect(!off.contains("Hacker News") && off.contains("Lobsters"))
}

@Test func aRepositoryWithoutASummaryAsMarkdown() {
    let repo = item(.repo, "github_trending", "a/my_repo", url: "https://github.com/a/my_repo", score: 4800,
                    extra: ["language": "C++", "stars_total": "4800", "forks": "12"])
    #expect(markdown(repo) == """
        # a/my_repo

        <https://github.com/a/my_repo>

        github_trending · first seen trending 2027-01-15 · C++ · 4800 stars · 12 forks
        """)
}

@Test func hostileTextStaysText() {
    let hostile = item(.news, "openai", "Hi\n# Owned \u{1B}[2J<b> [x](y) C #", url: "javascript:alert(1)",
                       summary: "```\nrm -rf\n```\n&lt; _a_ snake_case AT&T", extra: ["hn_url": "https://e.com/a> <b"])
    #expect(markdown(hostile) == ##"""
        # Hi # Owned \[2J\<b\> \[x\](y) C \#

        openai · published 2027-01-15

        - Hacker News: <https://e.com/a%3E%20%3Cb>

        \`\`\` rm -rf \`\`\` \&lt; \_a\_ snake_case AT&T
        """##)
    for (text, escaped) in [("# a", "\\# a"), ("- a", "\\- a"), ("1. a", "1\\. a"), ("> a", "\\> a"), ("~~~", "\\~\\~\\~"), ("1.5 a", "1.5 a")] {
        #expect(markdown(item(.news, "openai", "t", summary: text)).hasSuffix("\n\n" + escaped))
    }
}

/// A title is remote text: whatever is in it, the file name is one visible name in the folder
/// the user picked, short enough for the file system.
@Test(arguments: [
    ("Plain title", "Plain title.md"),
    ("owner/name", "owner-name.md"),
    ("GPT-5.5: what's new", "GPT-5.5- what's new.md"),
    ("../../etc/passwd", "-..-etc-passwd.md"),
    ("a\u{0}b\u{1B}c\nd\te", "abc d e.md"),
    ("safe\u{202E}dm.exe\u{2066}", "safedm.exe.md"),
    (" . .hidden ", "hidden.md"),
    ("", "AiNews item.md"),
    (" ...\n", "AiNews item.md"),
] as [(String, String)])
func aTitleMakesASafeFileName(title: String, name: String) {
    #expect(Markdown.fileName(title) == name)
}

/// At most 80 characters, and fewer when they take more than the 255 bytes a file name may have.
@Test func aLongTitleIsCut() {
    let long = String(repeating: "a", count: 79)
    #expect(Markdown.fileName(long + "aaaa") == long + "a.md")
    #expect(Markdown.fileName(long + " bcd") == long + ".md")
    let name = Markdown.fileName(String(repeating: "👩‍👩‍👧‍👦", count: 100))
    #expect(name.utf8.count <= 255 && name.hasPrefix("👩‍👩‍👧‍👦"))
}
