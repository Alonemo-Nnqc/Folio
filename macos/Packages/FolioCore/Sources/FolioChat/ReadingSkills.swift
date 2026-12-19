import Foundation

/// The reading skills Folio gives every chat (CHAT-10), in the open Agent Skills format. They live in the chat's own
/// folder, never in the user's global configuration. The texts are the same on Windows (ReadingSkills.cs), byte for
/// byte; `ReadingSkillsTests` checks the two match.
public enum ReadingSkills {
    public struct Skill: Sendable, Hashable, Identifiable {
        public var id: String
        public var description: String
        public var body: String
        /// The quick action that starts it (nil: always on).
        public var action: String?
        /// Shown only when the chat has more than one paper.
        public var needsSeveralPapers: Bool
        /// Where its quick action is offered: the reader's chat, the library's (CHAT-17), or both.
        public var place: Place = .both

        public enum Place: String, Sendable { case reader, library, both }

        public var markdown: String {
            "---\nname: \(id)\ndescription: \(description)\n---\n\n\(body)\n"
        }
    }

    /// What Folio needs from every answer to show it well — citations it can open, math it can typeset, figures it can
    /// draw — and nothing about how to write: the agent's own way of explaining is left alone.
    public static let citationRule = """
    - **Page citations.** When you rely on what a paper says, cite the page in square brackets right after it, with a
      few words copied exactly from that page so Folio can find the spot: `[p.5 "attention weights are computed as"]`.
      Several pages: `[p.3, p.7]`. When the chat has several papers, put the paper's label first: `[P2 p.5 "…"]`. Page
      numbers count the PDF's pages from 1 (not the number printed on the page).
      Folio turns citations into links that open the page at those words.
    - **Math** in LaTeX: `$…$` in a sentence, `$$…$$` on lines of their own.
    - **Figures.** To show a figure of a paper with its parts marked, write a `folio-figure` block (see
      `.agents/skills/figure-tour/SKILL.md`).
    - Say so when the papers do not answer something, and keep what they state apart from your own reading.
    - Change files or the user's library only when the user asks.
    """

    /// The same for a chat without papers: only what still applies.
    public static let generalRule = """
    - **Math** in LaTeX: `$…$` in a sentence, `$$…$$` on lines of their own.
    - Change files or the user's library only when the user asks.
    """

    public static let all: [Skill] = [
        Skill(id: "explain-paper",
              description: "Help the user really understand a paper: the tension it resolves, its key idea, why each part of the method works, and the evidence. Use when the user asks to explain, walk through, understand or 精读/讲解 a paper or its method.",
              body: """
              # Understanding a paper

              The aim is not a summary but understanding: afterwards the reader can say why the method is built the way it
              is, and predict what happens when a part of it changes. Follow the paper's own logic rather than a fixed
              outline, and choose the moves below that this paper and this reader need. A pointed question gets a pointed
              answer with only the context it needs; "explain this paper" gets the whole journey.

              ## First, read it all

              Read the method, the experiments and the appendix before explaining. Find four things: the problem, what
              made it hard, the one idea that resolves it, and the evidence that the idea is what helps.

              ## Moves that build understanding

              1. **The tension.** What did earlier methods fail at, concretely — an input where they break, a cost they
                 cannot pay? Which constraint makes the problem hard? A reader who feels the problem half understands
                 the solution.
              2. **The key idea, in one breath.** The insight that makes the method work, in plain words, before any
                 detail. An analogy only if it is accurate — and say where it stops holding.
              3. **The map.** When the paper has an architecture or pipeline figure, show it with its parts marked (a
                 `folio-figure` block, see figure-tour), then walk the parts in the order the data flows.
              4. **Each part: purpose, mechanism, why it works, evidence.**
                 - *Purpose*: what would go wrong without it.
                 - *Mechanism*: its inputs, the operation and its outputs, with shapes or types, and the equation it is.
                 - *Why it works*: the principle underneath — an inductive bias, a property of the loss or the
                   optimisation, a statistical argument, a trade-off the authors chose. Summaries skip this; spend your
                   effort here.
                 - *Evidence*: the ablation that removes or replaces it, with its numbers and page.
              5. **Follow one example.** Trace one concrete input through the whole method — step, operation,
                 shape or values — so that the reader can run the method in their head.
              6. **The diff from what came before.** "This is X, plus A, minus B": what changed relative to the closest
                 earlier method, and which change buys how much.
              7. **Counterfactuals.** What would break if a choice were different (no frozen encoder, another loss, a
                 smaller model)? Answer from the paper's ablations where they exist; mark your own predictions as yours.
              8. **The code.** If the paper links its code, the code-walkthrough skill shows how the method really runs.
              9. **Limits.** What the evidence does not show, and where the method should fail.

              ## Explaining

              - Concretely: not "uses attention to enhance the features" but where queries, keys and values come from,
                over which dimension it attends, what comes out and where it goes.
              - Define each symbol and term when it first appears.
              - Cite the paper as you go, in its own words for its claims.
              - Explain as you would at a whiteboard, and stop when the explanation is complete.
              """, action: "精读讲解", needsSeveralPapers: false, place: .reader),
        Skill(id: "figure-tour",
              description: "Show a figure of a paper (usually the method's architecture or pipeline) with numbered marks on its parts, and explain each part. Use for the framework / architecture / 框架图 / 结构图 of a method, or whenever a figure's parts need explaining.",
              body: """
              # A tour of a figure

              Folio shows a figure of the paper in the chat with a dashed box around each of its parts, and the part's
              explanation beside the figure (on a canvas: the camera goes to the part, the explanation stays next to
              it). Use it for the method's architecture or pipeline figure, or any figure whose parts need explaining.

              1. Find the figure: its caption ("Figure 2: …") and its page in the PDF. Look at the figure itself: in the PDF attached
                 to the chat, or its page as an image from the `folio` tool `view_page` (without it: render that page of the
                 PDF listed in AGENTS.md, at most 1500 pixels long); do not search the disk for the paper. Read the method section that describes the figure, and the code when
                 the chat has it: the explanation is built from them.
              2. Write the block — valid JSON, nothing else inside the fence (double the backslashes of any LaTeX):

              ```folio-figure
              {"page": 3, "figure": "Figure 2",
               "parts": [
                {"anchor": "Image Encoder", "name": "Frozen image encoder", "note": "Turns the image into 64×64 patch features.",
                 "flow": ["Patch embedding 16×16", "24 × Transformer block", "Neck: 1×1 conv + LayerNorm"]},
                {"anchor": ["MLP1", "MLP2"], "name": "Two-stage MLP head", "note": "Refines fused features into a mask.",
                 "flow": ["Linear + ReLU", "Linear + ReLU", "Sigmoid"]}
               ]}
              ```

                 - `anchor`: the words printed inside the figure for this part — usually the name in its box — copied
                   exactly as they are printed (unique on that page). Folio outlines the box drawn around them.
                   A part that is a group of labelled boxes may give several: `"anchor": ["Adapter-E", "Adapter-I"]`.
                   When the figure has no words of its own, use its label ("Figure 2") and say in `note` where the part is.
                 - `name`: the part as you call it. `note`: one sentence on what it does.
                 - `flow`: the operations inside the part, in the order the data goes through them (short names, as the
                   figure or the paper writes them: "LayerNorm", "Multi-head self-attention", "× (gate)", "+ residual").
                   Folio draws them as numbered steps. Leave it out for a part with no inner steps.
                 - The parts in the order the data flows, from input to output; at most about eight. A part drawn in
                   detail elsewhere in the figure (an inset showing a block's inside) is one part: anchor its name.
                 - Add `"paper": "P2"` when the chat has several papers.
              3. Then one section per part, in the same order, headed with its number: `### ① Frozen image encoder`.
                 Folio shows each section beside the figure, next to the part's box, so the reader never scrolls back up.
                 Each section explains the part completely, in this order:
                 - **作用** — what the part is for in the whole method, in one or two sentences.
                 - **输入** — what comes in, from which part, and its shape (e.g. $B\\times C\\times H\\times W$).
                 - **处理过程** — the steps of `flow`, numbered the same way, one by one: what each operation does to
                   the data, its parameters (sizes, heads, ratios), how the shape changes, and the equation the paper
                   gives for it ($\\hat{x} = \\mathrm{LN}(x + \\mathrm{MSA}(x))$). Say which weights are trained
                   and which are frozen, and where branches split and merge (concatenation, addition, gating).
                 - **输出** — what goes out, its shape, and which part receives it.
                 - **为什么这样设计** — the reason the paper gives (or the evident one), what it replaces, and the
                   evidence: the ablation that removes or changes it, with its numbers and page.
                 - **代码对应** — when the chat has the code: the file and function, and any difference from the paper.
                 Cite pages as everywhere. Skip a heading only when the paper has nothing for it.
              4. After the sections, a short heading of its own (such as `### 数据如何流过整张图`): one paragraph that
                 follows a single input through all the parts, step by step, with the shapes along the way.
              """, action: "框架图导览", needsSeveralPapers: false, place: .reader),
        Skill(id: "code-walkthrough",
              description: "Explain a paper's method through its official code: map each part, equation and loss to the files and functions that implement it, and note where code and paper differ. Use when the user asks how the method is implemented, for 代码, 实现, 源码 or to read the code with the paper.",
              body: """
              # The method, through its code

              An implementation settles what prose leaves vague. Use it when the paper has official code.

              1. **Find the code**: a repository link in the paper (abstract, footnotes, the end of the introduction,
                 "code is available at"), in the item's details, or on the project page. Prefer the authors' own
                 repository; if there is none, say so rather than quietly using someone else's.
              2. **Get it**: clone it shallowly into the working folder (`git clone --depth 1 <url> code/<name>`). If the
                 network or the user's permission is not there, read it online, and say what you could not see.
              3. **Find the path the method takes**: the entry points for training and for inference, the model
                 definition, the loss, and the configuration with the hyper-parameters the paper reports.
              4. **Map paper to code**, part by part in the order the data flows:
                 - the part (and its mark, if you showed a figure tour), with its equation or section and page;
                 - `path/to/file.py:line` and the class or function;
                 - the few lines that implement it, with comments tying variables to the paper's symbols and shapes;
                 - what the code makes clear that the paper does not, and every place where they differ (a constant, an
                   extra normalisation, a trick in the training loop, a default that changes a result).
              5. **Run it small**, if the repository allows: the command and configuration for the smallest example.

              Keep three things apart throughout: what the paper says, what the code does, and what you infer.
              """, action: "对照代码讲解", needsSeveralPapers: false, place: .reader),
        Skill(id: "figure-table",
              description: "Read a figure or table of a paper with the user: what it shows, how to read it, what it supports. Use for questions about Figure N / Table N / 图 / 表.",
              body: """
              # Reading a figure or table

              Find the figure or table in the paper's PDF: look at it, and read its caption and the paragraphs that refer to
              it. When you need its page as an image, the `folio` tool `view_page` gives it, also enlarged in part.

              1. **What it is**: the caption in your words; what is compared or plotted.
              2. **How to read it**: axes and units, rows and columns, what each line, bar, colour or marker means;
                 whether higher or lower is better.
              3. **The key numbers**: the comparisons that matter, with the values.
              4. **What it supports**: which claim of the paper rests on it, and whether it really shows that
                 (scales, missing baselines, error bars, cherry-picking).

              Say so when you could not look at the picture itself, or cannot read a value from it with certainty. For a
              figure with named parts, a `folio-figure` block shows it with its parts marked (see figure-tour).
              """, action: "解读图表", needsSeveralPapers: false, place: .reader),
        Skill(id: "math-derivation",
              description: "Derive or explain an equation of a paper step by step, filling in skipped steps. Use for questions about a formula, equation, proof or 公式推导.",
              body: """
              # Working through the math

              1. Quote the equation and its page. List every symbol with its meaning and shape or domain.
              2. Derive it step by step from what the paper states before it; fill in the steps the paper skips and say
                 which rule each step uses. Write math in LaTeX (`$…$` inline, `$$…$$` for display).
              3. Explain the intuition: what the equation does, what happens in limiting cases, why this form and not
                 a simpler one.
              4. Check it on a tiny example: small numbers or shapes plugged in, so the reader sees it behave as the
                 intuition says.
              5. Connect it back to the text: where it is used next.

              If the extracted text garbled the formula, reconstruct it from context and say that you did.
              """, action: "推导公式", needsSeveralPapers: false, place: .reader),
        Skill(id: "critical-review",
              description: "Review a paper the way a careful peer reviewer would: novelty, soundness, evidence, reproducibility. Use when the user asks to critique, review, find weaknesses or 审稿.",
              body: """
              # Reviewing a paper

              Write a fair review, citing pages for every point.

              - **Summary**: what the paper claims, in three sentences.
              - **Strengths**: what is new and well supported.
              - **Weaknesses**: assumptions that may not hold; missing or weak baselines; ablations that are absent;
                statistics (variance, seeds, significance); data leakage; claims larger than the evidence.
              - **Reproducibility**: what is missing to re-run it (code, data, hyper-parameters, compute).
              - **Questions for the authors**: specific and answerable.
              - **Verdict**: how convincing the main claim is, and what would change your mind.

              Separate what is wrong from what is merely unexplored.
              """, action: "审稿视角", needsSeveralPapers: false, place: .reader),
        Skill(id: "compare-papers",
              description: "Compare several papers side by side: problem, method, data, results, limits, and how they relate. Use when the chat has more than one paper and the user asks to compare or 对比.",
              body: """
              # Comparing papers

              Use each paper's label (P1, P2, …) throughout.

              1. A table with one column per paper and rows for: problem, approach, key idea, data, metrics, main result,
                 limitations. Keep cells short; cite pages.
              2. How they relate: does one build on, compete with or complement another? Where do they disagree, and why
                 (different data, metrics, assumptions)?
              3. Which to use when, for the user's purpose if they gave one.

              Only compare numbers measured the same way; say when results are not comparable.
              """, action: "对比论文", needsSeveralPapers: true),
        Skill(id: "glossary",
              description: "Build a glossary of the terms and abbreviations of a paper, with their meaning in this paper and where they first appear. Use for 术语表, glossary, abbreviations.",
              body: """
              # Glossary

              List the paper's technical terms and abbreviations, in the order they first appear:

              | Term | Meaning in this paper | First appears |
              | --- | --- | --- |

              Give the meaning the paper uses (it may differ from the usual one), expand abbreviations, and add the usual
              translation when the user writes in another language than the paper. Cite the page in the last column.
              """, action: "术语表", needsSeveralPapers: false, place: .reader),
        Skill(id: "reading-notes",
              description: "Write structured reading notes on a paper, ready to keep in Folio. Use when the user asks for notes, a summary to save, or 读书笔记.",
              body: """
              # Reading notes

              Write the notes in Markdown:

              ```
              # <title> (<first author>, <year>)
              **One line**: …
              ## Problem
              ## Method
              ## Results
              ## Limitations
              ## My questions
              ## Quotes worth keeping
              ```

              Cite pages as everywhere (`[p.5 "…"]`). Show the notes in your answer first. The user can insert them into
              the paper's note with one click; write them into Folio yourself (the `set_note` tool) only if the user asks
              you to, and never overwrite an existing note without saying so — append instead.
              """, action: "生成笔记", needsSeveralPapers: false, place: .reader),
        Skill(id: "literature-review",
              description: "Write a short literature review of the papers in this chat: the themes they share, how the approaches differ and develop, and what remains open. Use when the user asks to review, survey or 综述 several papers.",
              body: """
              # Reviewing several papers

              Use each paper's label (P1, P2, …) and cite pages throughout.

              1. **Scope**: one paragraph on what these papers are about together, and the question they address.
              2. **Themes**: group the papers by approach or claim, not one paper after another. For each theme, what the
                 papers propose, how they differ, and the evidence each gives.
              3. **Development**: what builds on what (by year and by citation where the papers say so).
              4. **Agreement and tension**: results that support each other, and results that conflict — with the likely
                 reason (data, metrics, assumptions).
              5. **Open questions**: what none of them settles, and what would be worth reading or trying next.

              Keep it to what the papers say; mark your own synthesis as such.
              """, action: "综述所选论文", needsSeveralPapers: true, place: .library),
        Skill(id: "organize-library",
              description: "Propose groups and tags for the user's library (or the papers in this chat) by topic, and apply them only if the user agrees. Use when the user asks to organise, sort, group or 整理 their papers.",
              body: """
              # Organising papers by topic

              1. List the papers: those in this chat, or else the library (`list_items`, `list_collections` from the
                 `folio` tools). Read titles, abstracts and existing groups and tags (`get_item`).
              2. Propose an organisation: a few groups (at most two levels) or tags, each with a one-line description and
                 the papers it would hold. Reuse the user's existing groups and tags where they fit; say which papers fit
                 nowhere.
              3. Show the proposal as a list and ask the user to confirm or adjust it. Do not change the library before
                 they agree.
              4. Once they agree, apply it with `create_group`, `set_groups`, `create_tag`, `set_tags`, and report what
                 changed.
              """, action: "按主题整理分组", needsSeveralPapers: false, place: .library),
        Skill(id: "find-related",
              description: "Find papers in the user's library related to a topic or to the papers in this chat, especially ones the user has not read yet. Use when the user asks what else to read, or for related / unread papers.",
              body: """
              # Finding related papers in the library

              1. Work out the topic: the user's words, or the main ideas of the papers in this chat.
              2. Search the library with the `folio` tools (`search_library` with several phrasings and key terms,
                 `list_items` for a group or tag). Leave out the papers already in this chat.
              3. For each candidate, check the title and abstract (`get_item`) and say in one line how it relates.
                 Mark whether the user has read it (its reading status), and put unread ones first.
              4. Give a short list (about five to ten), most relevant first. If the library has little on the topic, say
                 so; you may suggest what kind of paper to look for, but do not invent titles.
              """, action: "找出相关但未读的论文", needsSeveralPapers: false, place: .library),
        Skill(id: "reading-list",
              description: "Turn papers into an ordered reading list with why and how to read each. Use when the user asks for a reading list, a reading order or 阅读清单.",
              body: """
              # A reading list

              Take the papers in this chat; if there are none, ask the user for a topic and find papers in the library
              with the `folio` tools (`search_library`, `list_items`).

              1. Order them so that each builds on the ones before: foundations and surveys first, then methods, then
                 recent or specialised work.
              2. For each paper: one line on what it contributes, why it is at this place in the order, and how to read it
                 (which sections matter, what can be skimmed). Note the reading status where known.
              3. End with an estimate of the time it takes and what the reader will understand afterwards.

              Use the papers' labels or titles so the user can find them.
              """, action: "生成阅读清单", needsSeveralPapers: false, place: .library),
    ]

    /// Quick actions for a chat with `paperCount` papers, in display order: in the reader's chat, or the library's.
    public static func actions(paperCount: Int, inLibrary: Bool = false, disabled: Set<String> = []) -> [Skill] {
        all.filter { skill in
            skill.action != nil && !disabled.contains(skill.id) && (!skill.needsSeveralPapers || paperCount > 1)
                && (skill.place == .both || (skill.place == .library) == inLibrary)
        }
    }

    /// Quick actions for the chat as it is (CHAT-21): about no paper yet, the library's; about papers, those that read them
    /// first, then the library's.
    public static func offered(paperCount: Int, disabled: Set<String> = []) -> [Skill] {
        let library = actions(paperCount: paperCount, inLibrary: true, disabled: disabled)
        guard paperCount > 0 else { return library }
        let reading = actions(paperCount: paperCount, disabled: disabled)
        return reading + library.filter { skill in !reading.contains { $0.id == skill.id } }
    }

    /// What is sent for a message that starts with a skill ("/paper-quiz about section 3"): agents have their own ways to
    /// call one, some have none, and some answer without reading its file, so the skill itself goes along (`folders`: the
    /// user's skills). Nil for any other message.
    public static func prompt(calling text: String, folders: [URL]) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        let name = String(text.dropFirst().prefix { !$0.isWhitespace })
        guard let folder = folders.first(where: { $0.lastPathComponent == name }),
              let skill = try? String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8) else { return nil }
        let request = text.dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
        let place = ".agents/skills/\(name)"
        // A very long one is left to the agent to read.
        let use = skill.utf8.count > 40_000 ? "Use the \(name) skill: read \(place)/SKILL.md and follow it."
            : "Use the \(name) skill. This is its SKILL.md; the files it mentions are in \(place)/, read them where it says so.\n\n<skill name=\"\(name)\">\n\(skill)\n</skill>"
        return use + (request.isEmpty ? "" : "\n\n" + request)
    }

    /// What a quick action sends.
    public static func prompt(for skill: Skill) -> String {
        "Use the \(skill.id) skill (.agents/skills/\(skill.id)/SKILL.md)."
    }
}
