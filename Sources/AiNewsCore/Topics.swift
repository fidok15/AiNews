import Foundation

/// What a paper is about. The raw value is the stable key stored in `extra["topics"]`;
/// `name` is what the interface shows. Cases are ordered most specific first, which is
/// also the order a paper's labels are listed in.
///
/// The vocabulary was settled on 940 real papers (30 days of HF Daily Papers, November
/// 2026): every label is on at least 27 of them. `xai` was split out of `safety` later and is
/// rarer: 26 of 3174 papers (September to November 2026). It sits just before `safety`
/// because it is the narrower field and often the means to a safety end.
public enum Topic: String, CaseIterable, Sendable {
    case audio, robotics
    case threeD = "3d"
    case world, generation, multimodal, vision, code, agents, retrieval, rl, efficiency
    case training, eval, xai, safety, science, architecture, llm

    /// Short enough for a small chip.
    public var name: String {
        switch self {
        case .audio: "Audio"
        case .robotics: "Robotics"
        case .threeD: "3D"
        case .world: "World models"
        case .generation: "Image & video gen"
        case .multimodal: "Multimodal"
        case .vision: "Vision"
        case .code: "Code"
        case .agents: "Agents"
        case .retrieval: "Retrieval"
        case .rl: "RL"
        case .efficiency: "Edge & efficiency"
        case .training: "Training"
        case .eval: "Benchmarks"
        case .xai: "XAI"
        case .safety: "Safety"
        case .science: "Science & math"
        case .architecture: "Architecture"
        case .llm: "LLM"
        }
    }

    /// The labels stored in `extra["topics"]` (keys separated by commas). Unknown keys,
    /// from a newer or older vocabulary, are skipped.
    public static func list(_ stored: String?) -> [Topic] {
        (stored ?? "").split(separator: ",").compactMap { Topic(rawValue: String($0)) }
    }

    // MARK: Rules

    /// Words and phrases that say a paper is about this topic, separated by commas.
    /// Lower case, no hyphens ("text to image"); a plural matches its singular. Only terms
    /// that mean the topic on their own belong here: "alignment", "mobile", "attention" and
    /// "forecasting" were all tried and labelled the wrong papers. So were "sae" (a semantic
    /// autoencoder), "explainable" and "activation steering" for XAI; "xai" alone is the
    /// company too, since the text is in lower case.
    private var terms: String {
        switch self {
        case .audio:
            "speech, audio, music, voice, tts, asr, speaker, spoken, acoustic, singing, full duplex, text to speech, speech recognition, vocoder"
        case .robotics:
            "robot, robotic, vla, vision language action, manipulation, embodied, humanoid, locomotion, dexterous, teleoperation, world action model, bimanual, cross embodiment, autonomous driving, self driving, robot navigation, language navigation, quadruped"
        case .threeD:
            "3d, 4d, gaussian splatting, 3dgs, nerf, point cloud, novel view synthesis, view synthesis, mesh, radiance field, depth estimation, camera pose, multi view geometry, cad"
        case .world:
            "world model, world modeling, world simulator, world action model, interactive world, world generation, jepa, video world"
        case .generation:
            "video generation, image generation, text to image, text to video, image to video, diffusion transformer, video diffusion, image editing, video editing, diffusion model, flow matching, few step, video generator, image synthesis, video synthesis, visual generation, rectified flow, visual tokenizer, super resolution, image restoration, image model, video model, generative video, texture generation, style transfer, text synthesis, dit"
        case .multimodal:
            "multimodal, vision language model, vlm, mllm, omni, omnimodal, visual question answering, vqa, cross modal, image text, video understanding, video llm, audio visual, vision language"
        case .vision:
            "segmentation, object detection, tracking, pose estimation, optical flow, vision transformer, vit, visual representation, image classification, ocr, visual perception, egocentric, face recognition, deepfake, text detection, visual grounding, gui grounding, image encoder, vision encoder, computer vision, remote sensing, satellite imagery"
        case .code:
            "coding agent, code generation, software engineering, swe bench, program synthesis, code review, coding, repository, compiler, code llm, pull request, code completion, text to sql, source code"
        case .agents:
            "agent, agentic, multi agent, tool use, tool calling, computer use, gui agent, web agent, agent harness, harness, mcp, deep research, agent memory"
        case .retrieval:
            "retrieval, rag, retrieval augmented, retriever, embedding model, text embedding, reranker, reranking, dense retrieval, recommender, recommendation system, information retrieval, late interaction"
        case .rl:
            "reinforcement learning, rl, policy gradient, ppo, grpo, offline rl, q learning, policy optimization, actor critic, imitation learning, bandit"
        case .efficiency:
            "quantization, quantized, pruning, edge device, on device, edge ai, consumer device, speculative decoding, kv cache, inference cost, latency, model compression, low bit, efficient inference, throughput, token pruning, sparsity, memory footprint, speedup, inference speed, tinyml, microcontroller, embedded, early exit, faster inference, energy consumption, inference acceleration, edge, compute cost, computational cost"
        case .training:
            "distillation, fine tuning, pre training, pretraining, post training, optimizer, lora, low rank adaptation, self distillation, training recipe, synthetic data, curriculum, continual learning, data curation, supervised fine tuning, self supervised, contrastive learning, training dynamic, learning rate, model merging, policy distillation, federated learning, adapter, training data"
        case .eval:
            "benchmark, benchmarking, bench, leaderboard, llm judge, evaluation framework, evaluation suite, evaluation environment, auditing, large scale study"
        case .xai:
            "explainability, explainable ai, explainable ai xai, explainable artificial intelligence, artificial intelligence xai, xai method, xai technique, xai approach, xai explanation, interpretable, interpretability, mechanistic interpretability, mechanistic study, mechanistic analysis, mechanistic interpretation, sparse autoencoder, sae feature, sae latent, sae activation, crosscoder, monosemantic, monosemanticity, feature attribution, attribution map, attribution graph, attention attribution, integrated gradient, saliency map, grad cam, shap, shap and lime, lime and shap, concept bottleneck, concept activation vector, concept based explanation, counterfactual explanation, post hoc explanation, faithful explanation, explanation faithfulness, faithfulness of explanation, explanation method, cot faithfulness, probing classifier, probe direction, probing and steering, circuit discovery, circuit tracing, neuron circuit, causal tracing, activation patching, attribution patching, path patching, logit lens, tuned lens, steering vector, directional ablation"
        case .safety:
            "directional ablation, safety, jailbreak, red teaming, adversarial attack, misalignment, deception, backdoor, privacy, guardrail, prompt injection, watermark, unlearning, harmful, sabotage, scheming, vulnerability, oversight, sycophancy, ai control, misuse, ai generated text, security"
        case .science:
            "medical, clinical, biology, protein, chemistry, molecule, molecular, drug, scientific discovery, material science, physics simulation, healthcare, genomic, weather, climate, medicine, radiology, pathology, patient, theorem proving, ai scientist, biomedical, mri, ehr, dna, rna, astronomy, spectra, theorem, mathematical, mathematic, eeg, ecg, biosignal"
        case .architecture:
            "attention mechanism, new architecture, looped transformer, looped, loop residual, state space model, mamba, recurrent, hyper connection, positional encoding, mixture of experts, linear attention, attention head, attention layer, transformer architecture, residual connection, architecture, moe, normalization layer, sequence model, graph neural network, gnn"
        case .llm:
            "llm, language model, large language model, in context learning, text generation, instruction tuning, long context, context window, prompt, prompting, decision model, machine translation, translation, autoregressive language"
        }
    }

    /// The topic an arXiv category stands for. A primary category is enough for the label
    /// on its own; a cross-listing only supports what the text says.
    private static func topic(category: String) -> Topic? {
        switch category {
        case "cs.RO": .robotics
        case "cs.SD", "eess.AS": .audio
        case "cs.CV": .vision
        case "cs.IR": .retrieval
        case "cs.SE": .code
        case "cs.CR": .safety
        case "cs.MA": .agents
        case "cs.CL": .llm
        default:
            ["q-bio", "physics", "astro-ph", "cond-mat"].contains(String(category.prefix { $0 != "." })) ? .science : nil
        }
    }

    /// A label needs this many points.
    private static let minimumScore = 5
    /// A term in the title. Not enough alone: the abstract has to mention the topic too.
    private static let titlePoints = 4
    /// A term scores one point per mention in the abstract, up to this many, so one word
    /// repeated all over an abstract is not enough either.
    private static let abstractCap = 3
    private static let crossListPoints = 2
    public static let maximumLabels = 3

    private static let compiled: [(topic: Topic, terms: [String])] = allCases.map { topic in
        (topic, topic.terms.split(separator: ",").map { words(String($0)).joined(separator: " ") })
    }
    private static let longestTerm = compiled.flatMap(\.terms).map { $0.split(separator: " ").count }.max() ?? 1

    /// At most `maximumLabels` labels for a paper, most specific first; none when nothing
    /// is clear. `categories` are the paper's arXiv categories, primary first, and may be
    /// empty (not fetched yet). Pure: no network, no clock.
    ///
    /// ponytail: keyword counting, no understanding. It cannot label a paper whose title
    /// and abstract avoid the usual words, and it mislabels one that uses a topic's words
    /// for something else ("Vision-Language-Action model for game agents" is Robotics). On
    /// the 940 papers it was tuned on, about 1 label in 10 was arguable and 8% of papers
    /// got none. If that is not good enough, the upgrade is a model (embeddings or an LLM
    /// call per paper), not more terms.
    public static func label(title: String, summary: String?, categories: [String] = []) -> [Topic] {
        var inTitle = grams(words(title))
        // "ProxyGenBench", "WeaveVLA": the parts of a camel case name count as title words.
        for piece in camelPieces(title) { inTitle[piece, default: 0] += 1 }
        let inAbstract = grams(words(summary ?? ""))

        var scores: [Topic: Int] = [:]
        for (topic, terms) in compiled {
            var score = 0
            for term in terms {
                if inTitle[term] != nil { score += titlePoints }
                score += min(inAbstract[term] ?? 0, abstractCap)
            }
            if let primary = categories.first, Self.topic(category: primary) == topic {
                // cs.CL is all of language processing, so it only supports LLM.
                score += topic == .llm ? 3 : minimumScore
            } else if categories.dropFirst().contains(where: { Self.topic(category: $0) == topic }) {
                score += crossListPoints
            }
            if score >= minimumScore { scores[topic] = score }
        }
        // Vision is the general label; a narrower visual one says more.
        if scores[.generation] != nil || scores[.threeD] != nil || scores[.multimodal] != nil {
            scores[.vision] = nil
        }
        let order = allCases
        let rank = { (topic: Topic) in order.firstIndex(of: topic)! }
        return scores.keys
            .sorted { (scores[$0]!, -rank($0)) > (scores[$1]!, -rank($1)) }
            .prefix(maximumLabels)
            .sorted { rank($0) < rank($1) }
    }

    // MARK: Text

    /// Lower case words; everything that is not a letter or digit separates. A trailing
    /// "s" is dropped ("agents" is "agent"), for terms and text alike.
    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map { word in
            word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : String(word)
        }
    }

    /// How often every run of 1 to `longestTerm` words occurs.
    private static func grams(_ words: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for length in 1...longestTerm where length <= words.count {
            for start in 0...(words.count - length) {
                counts[words[start..<(start + length)].joined(separator: " "), default: 0] += 1
            }
        }
        return counts
    }

    /// "ProxyGenBench" gives "proxy", "gen", "bench": a capital after a lower case letter
    /// or digit starts a new word.
    private static func camelPieces(_ text: String) -> [String] {
        var spaced = ""
        var previous: Character = " "
        for character in text {
            if character.isUppercase, previous.isLowercase || previous.isNumber { spaced.append(" ") }
            spaced.append(character)
            previous = character
        }
        return words(spaced)
    }
}

extension Item {
    /// The paper's labels, most specific first. Empty for news and repositories, and for
    /// a paper the refresh has not labelled yet.
    public var topics: [Topic] { Topic.list(extra["topics"]) }

    /// The paper's arXiv categories, primary first. Empty until the refresh fetched them.
    var arxivCategories: [String] {
        (extra["arxiv_categories"] ?? "").split(separator: " ").map(String.init)
    }
}
