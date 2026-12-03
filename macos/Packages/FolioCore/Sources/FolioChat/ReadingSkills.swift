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

    /// The citation format every answer uses; the panel turns these into links that open the page.
    public static let citationRule = """
    Ground every statement about the papers in the text. After it, cite the page in square brackets:
    `[p.5]`, or with the words it rests on, copied exactly and at most 25 words: `[p.5 "attention weights are computed as"]`.
    When the chat has several papers, put the paper's label first: `[P2 p.5 "…"]`. Page numbers are the ones in the
    `<!-- page N -->` markers of the context files (the PDF's page index, not the number printed on the page).
    If the papers do not say something, say so plainly instead of guessing, and keep what the paper states apart from
    your own explanation or opinion ("The paper reports … [p.6]. My reading is …").
    """

    public static let all: [Skill] = [
        Skill(id: "folio-grounding",
              description: "How to answer about the papers in this chat: cite pages with exact quotes, never invent content. Always applies.",
              body: """
              # Grounded answers

              \(citationRule)

              - Read the context files before answering a question about their content; do not answer from memory of a paper with a similar title.
              - Quote exactly. If you paraphrase, cite the page without quotation marks.
              - Numbers (scores, sizes, p-values) always come with their page.
              - For figures and tables, say which one (`Figure 3`, `Table 2`) and its page.
              - When the user's selection is quoted in their message, it is from the page given with it.
              """, action: nil, needsSeveralPapers: false),
        Skill(id: "explain-paper",
              description: "Explain a paper clearly and in depth: its contribution, the problem, the method, the evidence and the limits. Use when the user asks to explain, summarise, walk through or 精读/讲解 a paper.",
              body: """
              # Explaining a paper

              Work through the paper in three passes, then write the explanation.

              1. **One sentence**: what the paper contributes, in plain words.
              2. **The problem**: what was missing before, why it matters, what the authors assume.
              3. **The method**: the idea first (an intuition or analogy), then the mechanics, step by step. Define every
                 symbol and term the first time it appears. Point to the figure that shows the architecture or pipeline.
              4. **The evidence**: datasets, baselines, metrics, the main numbers — and whether they support the claims.
                 Note ablations and what they show.
              5. **Limits**: what the authors admit, and what they do not test.
              6. **Takeaways**: two or three things to remember, and what to read next if it is cited.

              Adapt to the reader: if they did not say, assume a graduate student in a neighbouring field. Use headings and
              short paragraphs; cite pages throughout (see folio-grounding).
              """, action: "精读讲解", needsSeveralPapers: false, place: .reader),
        Skill(id: "figure-table",
              description: "Read a figure or table of a paper with the user: what it shows, how to read it, what it supports. Use for questions about Figure N / Table N / 图 / 表.",
              body: """
              # Reading a figure or table

              Find the figure or table (its caption and the paragraphs that refer to it) in the context files.

              1. **What it is**: the caption in your words; what is compared or plotted.
              2. **How to read it**: axes and units, rows and columns, what each line, bar, colour or marker means;
                 whether higher or lower is better.
              3. **The key numbers**: the comparisons that matter, with the values.
              4. **What it supports**: which claim of the paper rests on it, and whether it really shows that
                 (scales, missing baselines, error bars, cherry-picking).

              The figure itself is an image the text files do not contain: say so when the question needs the picture,
              and work from the caption, the text around it and any numbers given.
              """, action: "解读图表", needsSeveralPapers: false, place: .reader),
        Skill(id: "math-derivation",
              description: "Derive or explain an equation of a paper step by step, filling in skipped steps. Use for questions about a formula, equation, proof or 公式推导.",
              body: """
              # Working through the math

              1. Quote the equation and its page. List every symbol with its meaning and shape or domain.
              2. Derive it step by step from what the paper states before it; fill in the steps the paper skips and say
                 which rule each step uses. Write math in LaTeX (`$…$` inline, `$$…$$` for display).
              3. Explain the intuition: what the equation does, what happens in limiting cases, why this form.
              4. Connect it back to the text: where it is used next.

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
    public static func actions(paperCount: Int, inLibrary: Bool = false) -> [Skill] {
        all.filter { skill in
            skill.action != nil && (!skill.needsSeveralPapers || paperCount > 1)
                && (skill.place == .both || (skill.place == .library) == inLibrary)
        }
    }

    /// What a quick action sends.
    public static func prompt(for skill: Skill) -> String {
        "Use the \(skill.id) skill (.agents/skills/\(skill.id)/SKILL.md)."
    }
}
