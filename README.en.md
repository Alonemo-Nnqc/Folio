<div align="center">

<img src="assets/icon.png" width="128" alt="Folio icon">

# Folio

**An open-source reference manager built for reading research · One library for macOS and Windows**

Automatic metadata · Annotations saved in the PDF · Layout-preserving translation · Chat with papers · Figure tours · AI agent access

[![Latest release](https://img.shields.io/github/v/release/Alonemo-Nnqc/Folio)](https://github.com/Alonemo-Nnqc/Folio/releases/latest)
[![CI](https://github.com/Alonemo-Nnqc/Folio/actions/workflows/ci.yml/badge.svg)](https://github.com/Alonemo-Nnqc/Folio/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple)](#installation)
[![Windows](https://img.shields.io/badge/Windows-10%20%2F%2011-blue)](#installation)
[![License](https://img.shields.io/github/license/Alonemo-Nnqc/Folio)](LICENSE)

[Website](https://alonemo-nnqc.github.io/Folio/) · [Documentation](https://alonemo-nnqc.github.io/Folio/docs.html) · [Download](https://github.com/Alonemo-Nnqc/Folio/releases/latest) · [简体中文](README.md) | English

<img src="assets/screenshots/en/library.jpg" alt="The Folio library: groups, journal rankings and the metadata inspector" width="100%">

</div>

Folio brings reference management, PDF reading, full-paper translation and AI-assisted reading into one native app. It is designed for people who read papers every day: importing is a matter of dropping in a PDF, annotations are written into the file itself, translations keep the original layout, and the AI agents already installed on your computer are one click away while you read. The library is an ordinary folder in the same format on Mac and Windows. There is no account and no server.

## Highlights

- **Chat with papers.** The reader's sidebar talks to the 20 AI agents Folio can find on your computer (Claude Code, Codex, Gemini CLI and more). Page references in answers jump to the quoted sentence, and answers go into your notes with one click.
- **Figure tours.** An agent places the paper's framework figure in its answer, marks every module and explains them one by one, on a canvas you can expand, zoom and adjust.
- **Layout-preserving translation.** Equations, tables, text inside figures and the page layout stay as they were. 41 translation services, including the agents you are already signed in to, with no extra API key.
- **Annotations belong to the PDF.** Highlights, notes, text boxes, ink and rectangles are written into the PDF, visible in any reader. Notes are plain Markdown.
- **A library open to AI.** A built-in MCP server (32 tools) and the `folio-cli` command-line tool connect 19 agents with one switch each, read-only if you prefer.
- **Cross-platform and local-first.** The Mac and Windows apps match feature for feature; put the library in a synced folder to use it on both. No usage data is collected, and Folio is MIT-licensed.

## Chat with papers

<img src="assets/screenshots/en/chat.jpg" alt="Chat in the reader: the figure stays pinned at the top while each module is explained below" width="100%">

The reader's sidebar has two tabs, Note and Chat (⌘L / Ctrl+L). Chat uses the agents already installed and signed in on your computer — Codex, Claude Code, Gemini CLI, Antigravity, Pi, Grok CLI, Qwen Code, Kimi Code, DeepSeek, Amp and others, 20 in all — so there is no model or key to configure in Folio.

- **Full context.** The paper you are reading is offered above the message box; one click adds it. The agent gets the original document itself, with its figures, tables and equations, along with your annotations and notes. Add more papers with “@” or “+”, or drag items and groups from the library into the chat.
- **Answers you can check.** Page references such as `p.5` are links: they jump to the source and select the quoted sentence. Every page in a multi-page reference is clickable.
- **Clean structure.** The agent's thinking and tool calls fold into one summary line (for example “8 reads · 3 commands”), and long answers open with a table of contents. Equations, tables and highlighted code render properly.
- **Built-in reading skills.** Close reading, figures, equations, reviewer's view, code walkthrough, glossary and note drafting, plus skills of your own, added from a repository link or a folder.
- **Never interrupted.** Leave a chat mid-answer and it finishes and saves in the background. Switch agents at any point; the new agent picks up the conversation so far.
- **Into your notes.** Insert an answer into the paper's note with its LaTeX and clickable page links intact.
- **Library-wide chat.** The Chat tab of the library inspector reviews and compares several papers or organizes groups by topic, sharing its history with the reader.

## Figure tours

<img src="assets/screenshots/en/canvas.jpg" alt="The figure tour canvas: the camera moves to each module, with its explanation beside the figure" width="100%">

Ask an agent for a figure tour and it places the paper's entire framework figure in its answer, outlining each module with a dashed box traced from the borders drawn in the figure. Below the figure, the current module is explained in order: role → inputs → processing → outputs → design rationale (with ablation evidence) → corresponding code.

Click ⤢ to open the tour on a canvas of its own: the camera moves from module to module, the rest of the figure dims, and the explanation sits in a column beside it. Use ←/→ to switch modules, scroll to zoom and drag to pan. If a box is off, drag or resize it; the change is saved with the chat, and ↺ restores the detected box.

## Layout-preserving translation

<img src="assets/screenshots/en/parallel.jpg" alt="Parallel reading: the original on the left, the translation with its layout intact on the right" width="100%">

The translation engine is built into Folio; nothing else needs to be installed. Translations keep the original layout: equations are preserved glyph by glyph, tables are translated cell by cell, text inside figures is replaced in place, and centering, alignment and symmetry are unchanged. Citations and section links in the translation still work. You can start reading side by side while translation is in progress, and translate several papers in one batch.

- **Consistent terminology.** A language model first reads the title, abstract and captions to settle how each term is translated, then translates the paper. The glossary carries over to later papers, and your corrections are never overwritten.
- **Predictable cost.** Before using a paid service, Folio estimates the tokens and cost. Translated paragraphs are cached and never billed twice.
- **Reliable results.** Responses are streamed, so the progress bar reflects real progress. Paragraphs that come back untranslated or lose an equation are retranslated automatically.
- **Selection translation.** Select a sentence and press ⌥D / Alt+D; the translation appears beneath it and can go into your notes with the original.
- **Edit PDF text.** In edit mode, correct a word in the translation in place, in the original font, size and spacing; only the affected lines are reflowed.

## Reading and annotation

<img src="assets/screenshots/en/reader.jpg" alt="The reader: the annotation list on the left, highlights and notes on the page" width="100%">

Papers open in tabs; right-click a tab and choose Show in Library to return to the paper's place in your library. Highlights, underlines, strikethroughs, notes, text boxes, ink, rectangles and the eraser all write directly into the PDF, not into a proprietary database. Folio remembers where you stopped reading in every paper, and recognizes the text of scanned PDFs so they can be selected, searched and translated like any other paper.

## Your choice of services

<img src="assets/screenshots/en/settings.jpg" alt="Settings: translation service, languages and output layout" width="100%">

Translation services include free endpoints, local models such as Ollama, 17 language-model and machine-translation APIs, and the 20 agents signed in on your computer — 41 in all, plus offline Apple Translation on the Mac. Full-paper and selection translation can use different services. Settings are grouped into Folio itself and Services & Integrations, can be searched, and describe every option.

## Features

| | |
| --- | --- |
| **Adding papers** | Drop in a PDF and the title, authors, journal and DOI are found in seconds (Zotero's recognizer, Crossref, arXiv, OpenAlex, DBLP, CVF). Add by DOI, arXiv ID or ISBN, or match manually |
| **Organizing** | Groups up to four levels deep, colored tags, reading status, star ratings and a Trash. Full-text search covers PDF contents; one item can hold several files |
| **References and paper graph** | Link references and related papers to a paper, or find them online and add them in one go with their free PDFs; the graph shows which papers in the library cite each other |
| **Journal metrics** | With an easyScholar key, CAS and JCR quartiles, impact factor and CCF rank appear in the list and can be sorted |
| **Reading** | Tabs, remembered reading position, Quick Look with the space bar, OCR for scanned PDFs, from a tab to the paper's place in the library |
| **Annotation** | Highlight, underline, strikethrough, notes, text boxes, ink and rectangles, all saved in the PDF |
| **Translation** | Layout-preserving full-paper translation, batch translation, parallel reading, selection translation, glossary, cost estimates, paragraph cache |
| **PDF editing** | Edit PDF text in place in the original font and layout, with undo |
| **Notes** | One Markdown note per item, with typeset equations, a slash menu and draggable blocks |
| **Reading chat** | 20 local agents, clickable page references, figure tours, code walkthroughs, built-in and custom skills, background answers, insert into notes |
| **Citations and export** | GB/T 7714-2015, APA, IEEE, MLA, Chicago, Harvard, Vancouver, Nature and BibTeX; export BibTeX, RIS and CSL JSON |
| **Browser extension** | Chrome, Edge, Brave, Arc and Firefox, plus Safari on the Mac. Save one paper (with its PDF, references and related papers) or several from a search results page |
| **AI access** | MCP server (32 tools), `folio-cli` and the Folio skill; connect 19 agents with one switch each, optionally read-only |
| **Migration** | Import items, PDFs, groups, tags, annotations and notes from Zotero without changing Zotero's data |
| **Appearance and language** | Dark mode; Liquid Glass on macOS 26 and acrylic on Windows 11; English and Simplified Chinese interface |
| **Updates** | In-app update check, background download with verification, installed on restart |

## Installation

Download the installer for your system from [Releases](https://github.com/Alonemo-Nnqc/Folio/releases/latest). Later versions install through in-app updates.

| System | Requirements | Installer |
| --- | --- | --- |
| macOS | macOS 14 Sonoma or later, Apple silicon or Intel | `Folio-x.y.z-macOS.dmg` |
| Windows (Intel / AMD) | Windows 10 2004 or later | `Folio-x.y.z-Windows-x64-Setup.exe` |
| Windows (ARM) | Windows 10 2004 or later | `Folio-x.y.z-Windows-ARM64-Setup.exe` |

**macOS**: open the DMG and drag Folio to Applications. Folio isn't notarized by Apple yet, so the first time you open it, go to **System Settings ▸ Privacy & Security** and click **Open Anyway** at the bottom. Alternatively, run this in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Folio.app
```

**Windows**: run the installer. It needs no administrator rights and no separate .NET install. Folio isn't code-signed yet; if Windows shows “Windows protected your PC”, click **More info** ▸ **Run anyway**. See [windows/README.md](windows/README.md) for details.

## Getting started

On first launch, a welcome assistant offers a few optional steps: import your Zotero library, install the browser extension, connect the agents on your computer through MCP and the Folio skill, and choose a translation service.

1. **Add papers.** Drag PDFs into the window or press ⌘O / Ctrl+O. Press ⇧⌘O / Ctrl+Shift+O to add by DOI, arXiv ID or ISBN.
2. **Read and annotate.** Double-click an item to open it in a tab, and annotate from the toolbar.
3. **Translate.** Right-click an item ▸ Translate Paper…, and start reading side by side as soon as it begins. To get a system notification when a manual translation finishes, turn on **Notify when PDF translations finish** under **Settings ▸ Translation**.
4. **Chat.** In the reader, press ⌘L / Ctrl+L, choose an agent and ask.

| | macOS | Windows |
| --- | --- | --- |
| Add files | ⌘O | Ctrl+O |
| Add by DOI / arXiv / ISBN | ⇧⌘O | Ctrl+Shift+O |
| Open chat | ⌘L | Ctrl+L |
| Selection translation (default) | ⌥D | Alt+D |
| Show in Library | ⌥⌘L | Right-click the tab |
| Default library location | `~/Folio` | `Folio` in your user folder |

The illustrated **[documentation](https://alonemo-nnqc.github.io/Folio/docs.html)** covers everything in detail. Open it from the Help menu on the Mac or Settings ▸ General ▸ Help on Windows.

## AI access

`folio-cli` is installed with the app (on the Mac at `/Applications/Folio.app/Contents/MacOS/folio-cli`, on Windows next to `Folio.exe`):

- `folio-cli mcp` is a stdio MCP server with 32 tools: search (by author, year, tag or full text), full text and annotations, pages as images, citations in 9 styles, import and export, adding by DOI, arXiv, PDF or URL, groups and tags, notes, and the reader's state, page navigation and highlighting.
- `folio-cli search | get | cite | export | add | open` serve agents that can only run commands; `folio-cli status` checks the library and permissions.
- The Folio skill (`SKILL.md`) explains how to find papers from a description, cite accurately, and which actions need your consent first.

**Settings ▸ MCP** (**Settings ▸ AI** on Windows) lists only the agents available on your computer, each with an MCP switch and a Skill switch. Folio writes each agent's configuration the way that agent documents it, backs it up first, and removes its entries when you switch off. Turn off “Allow AI to modify the library” and agents can only search and read. For VS Code, Zed, Windsurf and other apps, use “Copy MCP Configuration”.

## Browser extension

While running, Folio serves a local connector at `127.0.0.1:23120` that only accepts requests from the browser extension; it can be turned off in Settings ▸ Browser, which also has step-by-step setup:

- **Chrome, Edge, Brave, Arc and others**: click “Install…” in Settings, turn on Developer mode on the browser's extensions page, choose “Load unpacked” and select the folder Folio prepared. The extension updates with Folio.
- **Firefox**: use “Load Temporary Add-on” in `about:debugging`.
- **Safari (Mac)**: the extension ships inside Folio.app. In Safari Settings ▸ Advanced, turn on “Show features for web developers”; under Developer, check “Allow unsigned extensions” (again after each Safari restart); then enable “Folio” under Extensions.

## Privacy

Folio collects no usage data, and your library stays on your computer. API keys are encrypted by the system (Keychain on the Mac, DPAPI on Windows). Folio only goes online to:

- **Find metadata** from Zotero's recognizer, Crossref, arXiv, OpenAlex, DBLP and others; Zotero's recognizer can be turned off in Settings.
- **Translate** by sending the paper's text to the service you choose; local models and Apple Translation stay offline.
- **Chat**, where the agent you choose reaches its own service in its own way; Folio uploads nothing on its behalf.
- **Check for updates** from GitHub Releases; automatic checks can be turned off in Settings.

## Building from source

```bash
git clone https://github.com/Alonemo-Nnqc/Folio.git
```

**macOS** needs Xcode 27 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). No Apple developer account is required.

```bash
cd Folio/macos
script/build_and_run.sh
```

**Windows** needs the .NET 10 SDK, Node 22 and pnpm. The steps are in [windows/README.md](windows/README.md).

Project layout, tests and the release process are described in [CONTRIBUTING.md](CONTRIBUTING.md). The screenshots in this README and on the website are made by [`macos/script/screenshots`](macos/script/screenshots).

## Contributing

Issues and pull requests are welcome on [GitHub](https://github.com/Alonemo-Nnqc/Folio/issues). Please read the [contributing guide](CONTRIBUTING.md) and the [code of conduct](CODE_OF_CONDUCT.md) first, and report security issues privately as described in the [security policy](SECURITY.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Acknowledgements

Folio builds on many excellent open-source projects and services, including [GRDB.swift](https://github.com/groue/GRDB.swift), [Sparkle](https://github.com/sparkle-project/Sparkle), [pdf.js](https://github.com/mozilla/pdf.js), [PdfPig](https://github.com/UglyToad/PdfPig), [SkiaSharp](https://github.com/mono/SkiaSharp), [React](https://github.com/facebook/react), [citeproc-js](https://github.com/Juris-M/citeproc-js), [CSL styles](https://citationstyles.org) and [Zotero's recognizer](https://www.zotero.org). The full list with licenses is in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## License

Folio is released under the [MIT License](LICENSE). Bundled third-party components are under their own licenses.
