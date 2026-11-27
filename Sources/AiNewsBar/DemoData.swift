import AiNewsCore
import Foundation

/// Invented but plausible content for `--demo`, so the design can be judged before real
/// data flows. Nothing here is a real paper, post or repository.
enum DemoData {
    static func items(now: Date) -> [Item] {
        papers(now: now) + news(now: now) + repos(now: now)
    }

    /// In demo mode a refresh fetches nothing. It moves the newest papers' upvotes and
    /// brings in one more, so there is something to watch.
    static func simulateRefresh(_ store: Store, now: Date) async throws {
        var changed = try await store.papers(period: .weekly, now: now).filter { _ in Bool.random() }
        for index in changed.indices {
            changed[index].score = (changed[index].score ?? 0) + Int.random(in: 6...70)
        }
        changed.append(paper(
            "Sparse Autoencoders Find the Same Features Twice",
            "Ingrid Solberg, Tomasz Wrona, Bao Nguyen", 180 + Int.random(in: 0...120), 0, 640,
            "Two sparse autoencoders trained from different seeds on the same model recover dictionaries that match feature for feature far more often than chance. We measure the overlap across layers and sizes and use it as a cheap test of which features are worth interpreting.",
            now: now
        ))
        try await store.upsert(changed)
    }

    // MARK: Papers

    private static func paper(
        _ title: String, _ authors: String, _ upvotes: Int, _ daysAgo: Int, _ stars: Int?, _ abstract: String, now: Date
    ) -> Item {
        // A stable invented arXiv id, derived from the title.
        let arxiv = "2611." + String(Item.makeID(canonicalKey: title).unicodeScalars.map { String($0.value % 10) }.joined().prefix(5))
        var extra = ["arxiv_id": arxiv, "authors": authors]
        // Invented topic labels, in the form the core will write them (see `Topics`).
        let words = (title + " " + abstract).lowercased()
        let topics = [
            ("vision", ["vision", "image", "vit "]), ("audio", ["speech", "audio"]), ("robotics", ["robot"]),
            ("efficiency", ["tiny", "small", "cheap", "distill", "quantiz", "edge"]),
            ("llm", ["language model", "token", "retrieval", "fine-tun", "judge"]),
        ].filter { $0.1.contains(where: words.contains) }.map(\.0)
        extra["topics"] = (topics.isEmpty ? ["llm"] : topics).prefix(3).joined(separator: ",")
        if let stars {
            extra["github_stars"] = String(stars)
            extra["github_url"] = "https://github.com/example/" + arxiv
        }
        return Item(
            id: Item.makeID(canonicalKey: arxiv), kind: .paper, source: "hf_papers", title: title,
            url: "https://huggingface.co/papers/" + arxiv, summary: abstract,
            // Papers are stamped at midnight UTC of the day they were featured.
            publishedAt: Constants.dayStart(daysBefore: daysAgo, now: now), score: upvotes, extra: extra, fetchedAt: now
        )
    }

    private static func papers(now: Date) -> [Item] {
        let rows: [(String, String, Int, Int, Int?, String)] = [
            ("Latent Rollouts: Planning in the Residual Stream Without Decoding",
             "Mira Okonkwo, Daniel Reyes, Sana Iqbal, Felix Brandt, Yuki Tanabe", 310, 0, 2140,
             "Language models that plan by writing out their reasoning pay for every token of it. We let the model roll its plan forward inside the residual stream instead, decoding only the final answer. On multi-step arithmetic and tool-use benchmarks this matches chain-of-thought accuracy at a fifth of the generated tokens."),
            ("A Thousand Small Judges: Calibrated Evaluation With Ensembles of Tiny Models",
             "Priya Raman, Lukas Feld", 205, 0, nil,
             "Large judge models are expensive and disagree with people in systematic ways. An ensemble of a thousand distilled 30M-parameter judges, each trained on a different slice of human ratings, is cheaper, better calibrated and exposes where raters themselves disagree."),
            ("Do Vision Transformers Count? A Mechanistic Study",
             "Hannah Oyelaran, Marco Bellini, Chen Wei", 148, 0, 310,
             "We trace how a ViT answers how-many questions and find a small circuit that accumulates object tokens in a single direction. Ablating it removes counting while leaving recognition intact."),
            ("Gradient Routing for Modular Fine-Tuning", "Aiko Mori, Stefan Lindqvist", 96, 0, nil,
             "Masking gradients by data source confines new skills to chosen parameters, so a fine-tune can later be removed without retraining."),
            ("Benchmarking Retrieval Under Distribution Drift", "Omar Haddad, Lena Fischer, Raj Patel", 62, 0, 88,
             "Retrieval benchmarks are static; corpora are not. We release a benchmark whose documents change monthly and show that most gains reported on static sets vanish within a quarter."),
            ("Tokenizer-Free Speech Language Models", "Camille Durand, Ben Achterberg", 44, 0, nil,
             "A speech model that predicts continuous frames directly, without a discrete codec, closes most of the gap to tokenized systems."),
            ("Self-Verifying Agents: Proof-Carrying Tool Calls",
             "Nadia Petrov, Samuel Adeyemi, Ines Carvalho, Jonas Weber, Li Na, Tariq Aziz, Greta Holm", 640, 1, 5320,
             "Agents that act through tools fail quietly: a wrong call looks the same as a right one until something breaks downstream. We ask the agent to attach a machine-checkable certificate to every tool call, a short proof that the arguments satisfy the tool's stated precondition. A lightweight checker rejects calls whose certificates do not verify, and the rejection is fed back as an observation. Across 1,200 tasks in software maintenance and data analysis, proof-carrying calls cut silent failures by 71 percent and raise end-to-end success from 54 to 68 percent, at a cost of 9 percent more tokens. The certificates also turn out to be a useful training signal: fine-tuning on verified traces improves an agent that never produces proofs at all."),
            ("Mixture-of-Depths: Skipping Layers per Token", "Elif Kaya, Mateus Rocha", 132, 1, 420,
             "A learned router lets easy tokens leave the network early. At equal quality, inference cost falls by 38 percent."),
            ("What Synthetic Data Forgets", "Rosa Lindgren, Kwame Mensah, Julia Novak", 480, 2, nil,
             "Models trained on the output of other models lose the tails of the distribution first. We measure which facts and styles disappear after each generation and show that mixing in 10 percent human text is enough to stop the collapse."),
            ("Compact World Models for Legged Robots", "Hiro Nakamura, Anna Kowalczyk", 75, 2, 1210,
             "A 4M-parameter world model trained on two hours of walking is enough to plan recoveries from pushes on real hardware."),
            ("Reading the Scratchpad: Faithfulness of Reasoning Traces at Scale",
             "Isabel Fontaine, Arjun Mehta, Zofia Wilk, Pedro Almeida", 388, 3, 960,
             "When a model shows its reasoning, is that the reasoning it used? We intervene on 40,000 reasoning traces and measure how often editing a step changes the answer. Faithfulness rises with task difficulty and falls sharply when the answer is hinted in the prompt."),
            ("Low-Rank Adapters Are Secretly Sparse", "Noor Rahimi, Viktor Soler", 118, 3, nil,
             "After training, most of a LoRA update lives in a few hundred coordinates. Pruning the rest costs nothing and halves adapter size."),
            ("Diffusion Without Noise Schedules", "Theo Marchetti, Sun-hee Park, Alan Brooks", 270, 4, 3050,
             "We replace the hand-tuned noise schedule with a learned, per-sample one and get the same image quality in half the sampling steps."),
            ("Open-Vocabulary Segmentation in Real Time on a Phone",
             "Lucia Romano, Dmitri Volkov, Amara Nwosu, Kenji Ito", 590, 5, 7800,
             "A segmentation model that accepts any text prompt and runs at 30 frames per second on a recent phone. The trick is a text-conditioned decoder small enough to rerun every frame while the image encoder runs every fifth."),
            ("How Much Context Is Enough? Measuring Effective Context Length",
             "Farah Siddiqui, Oskar Nyman", 164, 5, nil,
             "Advertised context windows overstate what models use. We define effective context length and find it is typically a third of the nominal one."),
            ("Reward Models That Explain Themselves", "Grace Otieno, Matteo Ricci, Hye-jin Cho", 226, 6, 140,
             "A reward model that must cite the span of the response it is scoring is harder to exploit and easier to audit."),
            ("One Model, Every Modality, No Adapters",
             "Sofia Lindahl, Rahul Verma, Emeka Obi, Clara Jansen, Wen Zhao, Paulo Mendes", 900, 9, 12400,
             "A single transformer trained from scratch on interleaved text, image, audio and video bytes, with no modality-specific encoders. It matches specialist models on eleven of fourteen benchmarks and transfers skills across modalities it was never asked to combine."),
            ("The Geometry of Refusal", "Maya Goldberg, Ivan Petrenko", 720, 12, 2260,
             "Refusal in chat models is mediated by a low-dimensional subspace that is shared across model families. We map it and show how fine-tuning moves it."),
            ("Faster Attention With Learned Hashing", "Bram de Vries, Aditi Rao", 40, 12, nil,
             "Learned locality-sensitive hashes give a 2x speed-up on long sequences with no measurable loss."),
            ("Curriculum by Compression", "Leila Haddad, Nils Bergstrom, Tunde Bakare", 530, 15, 480,
             "Ordering training data by how well the current model compresses it yields a curriculum for free, and reaches the same loss with 22 percent fewer steps."),
            ("Agents in the Wild: A Year of Production Traces",
             "Carmen Vidal, Jun Watanabe, Ali Demir, Freya Nilsen", 815, 18, 1830,
             "We analyse 3.1 million agent runs from production systems. Most failures are not reasoning errors but stale context, and most recoveries are a retry. We release the anonymised traces."),
            ("Protein Design With Discrete Flow Matching", "Eva Lorenz, Sanjay Kulkarni", 345, 21, 2900,
             "Discrete flow matching over sequence and structure jointly designs binders that fold as predicted in 61 percent of wet-lab tests."),
            ("Small Models, Long Thoughts", "Abena Owusu, Henrik Dahl, Mei Lin", 660, 24, 4100,
             "A 3B-parameter model given a large reasoning budget matches a 70B model on competition mathematics. The gap is thinking time, not parameters."),
            ("Quantisation-Aware Pretraining", "Yusuf Kaplan, Bianca Costa", 455, 27, 1560,
             "Training with 4-bit weights from the first step removes the accuracy drop usually paid when quantising afterwards."),
            ("A Survey of Memory in Language Agents", "Dana Levy, Koji Murata, Tess Whitfield", 88, 27, nil,
             "We organise 180 papers on agent memory into four designs and compare them on a common benchmark."),
        ]
        var items = rows.map { paper($0.0, $0.1, $0.2, $0.3, $0.4, $0.5, now: now) }
        items[10].saved = true  // "Reading the Scratchpad"
        return items
    }

    // MARK: News

    private static func news(now: Date) -> [Item] {
        // source, headline, hours ago, summary, score, comments, subreddit
        let rows: [(String, String, Double, String?, Int?, Int?, String?)] = [
            ("openai", "A new reasoning model for long-running tasks", 3,
             "Today we are releasing a model built to work on a single problem for hours: it plans, checks its own work and picks up where it left off. It is available in the API from today.", nil, nil, nil),
            ("hackernews", "OpenAI releases a reasoning model for long-running tasks", 2.5, nil, 842, 396, nil),
            ("reddit", "New OpenAI reasoning model for long tasks: first impressions thread", 2, nil, 1260, 418, "LocalLLaMA"),
            ("anthropic", "What we learned from a year of agent deployments", 6,
             "A look at how teams run agents in production, the failures we saw most often and the changes we made in response.", nil, nil, nil),
            ("huggingface_blog", "Run the new open reasoning weights locally in four lines", 9,
             "The weights are on the Hub. This post shows how to load them, the memory you need and how to serve them.", nil, nil, nil),
            ("hackernews", "Show HN: I trained a 30M-parameter model that plays chess from pixels", 14, nil, 311, 127, nil),
            ("nvidia", "Faster inference for long-context models on a single workstation", 20,
             "New kernels and a smarter cache halve the time to first token for prompts over 200,000 tokens.", nil, nil, nil),
            ("deepmind", "Weather forecasts fifteen days out, in under a minute", 29,
             "Our new forecasting model produces a global fifteen-day forecast in 40 seconds and beats the leading operational system on 94 percent of targets.", nil, nil, nil),
            ("google_ai", "Our new weather model: fifteen-day forecasts in under a minute", 31,
             "How the model works, where it is already being used and how researchers can get access.", nil, nil, nil),
            ("mistral", "A small model for code review, open weights", 52,
             "A 7B model tuned to read diffs. It runs on a laptop and is released under Apache 2.0.", nil, nil, nil),
            ("reddit", "What is everyone using for local code review?", 75, nil, 430, 212, "MachineLearning"),
            ("meta_ai", "An open dataset of ten million annotated video clips", 98,
             "The clips cover everyday activities filmed from the wearer's point of view, with dense annotations for actions and objects.", nil, nil, nil),
            ("anthropic", "Interpretability tools, now open source", 150,
             "We are releasing the tools our team uses to trace how a model arrives at an answer.", nil, nil, nil),
            ("openai", "Lower prices for batch workloads", 220, "Batch requests now cost half the standard price across all models.", nil, nil, nil),
            ("nvidia", "Robots that learn a task from a single demonstration", 300,
             "A simulation-first pipeline turns one teleoperated demonstration into a policy that works on the real robot.", nil, nil, nil),
            ("hackernews", "The case against ever-larger context windows", 340, nil, 578, 301, nil),
            ("deepmind", "A model that reads the genome's regulatory code", 410,
             "It predicts how single-letter changes in DNA affect gene activity across hundreds of cell types.", nil, nil, nil),
            ("google_ai", "Notebook tools for researchers, generally available", 480, nil, nil, nil, nil),
            ("mistral", "Our enterprise platform adds private fine-tuning", 560,
             "Customers can now fine-tune on their own data inside their own cloud account.", nil, nil, nil),
            ("huggingface_blog", "The state of open models, autumn edition", 650,
             "Downloads, licences and sizes: what a quarter of activity on the Hub says about where open models are going.", nil, nil, nil),
        ]
        var items = rows.map { source, title, hours, summary, score, comments, subreddit -> Item in
            let slug = title.lowercased().filter { $0.isLetter || $0 == " " }.replacingOccurrences(of: " ", with: "-")
            let url = "https://example.com/\(source)/\(slug)"
            var extra: [String: String] = [:]
            if let comments { extra[source == "hackernews" ? "hn_comments" : "num_comments"] = String(comments) }
            if let subreddit { extra["subreddit"] = subreddit }
            if source == "hackernews" { extra["hn_url"] = "https://news.ycombinator.com/item?id=\(abs(slug.count * 7919))" }
            if source == "reddit" { extra["reddit_url"] = "https://www.reddit.com/r/\(subreddit ?? "")/comments/\(slug.prefix(12))" }
            return Item(
                id: Item.makeID(canonicalKey: url), kind: .news, source: source, title: title, url: url,
                summary: summary, publishedAt: now.addingTimeInterval(-hours * 3600), score: score, extra: extra, fetchedAt: now
            )
        }
        // A company post with the community threads about it, and one story on two blogs.
        // A cluster's id is the id of its earliest item.
        for (lead, members) in [(0, [0, 1, 2]), (8, [7, 8])] {
            for member in members { items[member].clusterID = items[lead].id }
        }
        items[3].saved = true  // the Anthropic post
        return items
    }

    // MARK: Repositories

    private static func repos(now: Date) -> [Item] {
        // name, description, language, total stars, gained today, this week, this month
        let rows: [(String, String, String, Int, Int?, Int?, Int?)] = [
            ("fernhollow/loom", "A terminal multiplexer that agents can drive", "Rust", 18_420, 1240, 4310, nil),
            ("quietriver/pgvectorscale-lite", "Vector search inside Postgres, without the extension zoo", "C", 9_870, 880, nil, nil),
            ("brightmoss/tinytrainer", "Train a language model on a laptop in an afternoon", "Python", 31_200, 760, 5120, 11_900),
            ("oddlantern/shelf", "A local-first read-it-later app", "Swift", 6_140, 540, 1980, nil),
            ("northgate-labs/sandcastle", "Disposable sandboxes for running untrusted code", "Go", 22_750, 495, 3640, 8200),
            ("palewave/typeset", "A layout engine for the terminal", "Zig", 4_310, 410, nil, nil),
            ("kestrel-io/flightdeck", "One dashboard for every agent you run", "TypeScript", 12_980, 330, 2870, 6400),
            ("hollowpine/audiogrep", "Search hours of audio like you search text", "Python", 7_760, 290, 1450, nil),
            ("copperfield/dotenv-vault-rs", "Encrypted environment files that work offline", "Rust", 3_020, 260, nil, nil),
            ("marrowbone/slate", "A spreadsheet that is a single HTML file", "JavaScript", 15_600, 210, 2210, 4900),
            ("tidewater/evalkit", "Evaluations as plain test files", "Python", 8_450, 175, 1320, 5300),
            ("lowtide/mapcss", "Style vector maps with ordinary CSS", "TypeScript", 5_390, 140, nil, 2700),
            ("ashgrove/ctxpack", "Pack a repository into one prompt, sensibly", "Go", 27_300, nil, 3980, 13_800),
            ("wrenfield/open-notebook", "Notebooks that diff and merge", "Python", 41_900, nil, 1760, 9600),
            ("saltmarsh/ferrofs", "A filesystem in user space with snapshots built in", "Rust", 11_240, nil, 1090, nil),
            ("greywether/protoview", "Read any binary format with a schema you write in ten lines", "C++", 6_880, nil, 940, 3100),
            ("lanternfish/webrender-mini", "A browser engine small enough to read in a weekend", "Rust", 52_600, nil, nil, 15_200),
            ("mossbank/offline-llm", "Run open models with no network, on any machine", "C++", 68_300, nil, nil, 10_700),
            ("stillwater/calmcron", "Cron with retries, history and a sense of time zones", "Go", 9_120, nil, nil, 4100),
            ("driftwood/paperclip", "Reference manager for people who dislike reference managers", "Kotlin", 4_700, nil, nil, 2300),
        ]
        var items = rows.map { name, about, language, total, day, week, month -> Item in
            var extra = ["language": language, "stars_total": String(total)]
            if let day { extra["stars_daily"] = String(day) }
            if let week { extra["stars_weekly"] = String(week) }
            if let month { extra["stars_monthly"] = String(month) }
            let url = "https://github.com/" + name
            return Item(
                id: Item.makeID(canonicalKey: url), kind: .repo, source: "github_trending", title: name,
                url: url, summary: about, publishedAt: now, score: total, extra: extra, fetchedAt: now
            )
        }
        items[4].saved = true  // northgate-labs/sandcastle
        return items
    }
}
