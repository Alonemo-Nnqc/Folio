/* Folio — product site interactions. No dependencies. */
(() => {
  "use strict";

  const REPO = "Alonemo-Nnqc/Folio";
  const root = document.documentElement;
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => Array.from(el.querySelectorAll(s));
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
  const lerp = (a, b, t) => a + (b - a) * t;
  const easeOut = (t) => 1 - Math.pow(1 - t, 3);
  const easeInOut = (t) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);

  /* ---------------- Language ---------------- */

  const EN = {
    skip: "Skip to content",
    "nav.chat": "Chat",
    "nav.translate": "Translation",
    "nav.features": "Features",
    "nav.ai": "AI",
    "nav.docs": "Guide",
    "nav.download": "Download",
    "nav.cta": "Download",
    "hero.eyebrow": "For Mac and Windows",
    "hero.headline": "Every paper, in its place.",
    "hero.sub": "An open-source reference manager built for reading research. Drop in a PDF and its metadata is found; annotations are saved in the file itself, and whole papers translate with the layout intact. While you read, the AI agents on your computer discuss the paper and walk you through its figures. One library for Mac and Windows.",
    "cta.download": "Download free",
    "cta.github": "View on GitHub",
    "hero.meta": "macOS 14 or later · Windows 10 / 11 · Free and open source",
    "plat.eyebrow": "Mac and Windows",
    "plat.title": "One library.<br>Open it on either system.",
    "plat.lede": "The two apps match feature for feature and share one library format. Put the library folder in a synced drive, and the Windows PC in the lab and the Mac at home open the same papers, annotations and notes. No account, no server.",
    "plat.c1d": "macOS 14 or later, on Apple silicon and Intel.",
    "plat.c2d": "Windows 10 / 11, x64 and ARM64. No administrator rights needed to install.",
    "import.eyebrow": "Automatic metadata",
    "import.title": "Drop it in. It’s done.",
    "import.lede": "Drag a PDF into the window and within seconds you have its title, authors, venue and DOI. Folio asks the Zotero translation server, Crossref, arXiv, OpenAlex, DBLP and CVF in turn, and you can match it by hand when nothing turns up.",
    "import.s1t": "Drag in a PDF",
    "import.s1d": "From a folder, your Downloads, anywhere.",
    "import.s2t": "Let go",
    "import.s2d": "Folio takes it from there.",
    "import.s3t": "Looking up metadata",
    "import.s3d": "The new item shows up right away while Folio searches in the background.",
    "import.s4t": "Recognized",
    "import.s4d": "Under four seconds from drop to done.",
    "import.s5t": "Ready to cite",
    "import.s5d": "DOI, links and citation key — all filled in.",
    "org.eyebrow": "Organize",
    "org.title": "Tidy by design. Found in a keystroke.",
    "org.lede":
      "Collections up to four levels deep, tags in your own colours, a trash, reading status and star ratings. Search reaches into the full text of your PDFs, one item can hold several files, and papers with a translation carry a “Translated” badge.",
    "org.c1t": "Colour tags",
    "org.c1d": "Click “Must read” and those papers gather in one place.",
    "org.c2t": "Full-text search",
    "org.c2d": "Titles, authors, tags — even the text inside the PDF.",
    "reader.eyebrow": "Read & annotate",
    "reader.title": "Annotations in the PDF.<br>Still there in any reader.",
    "reader.lede": "Papers open in tabs, and each tab shows the group the paper belongs to: one click takes you back to it in the library. Highlights, underlines, strikethroughs, notes, text boxes and ink are written into the PDF itself, not locked in one app’s database. Folio remembers where you stopped in every paper, with its Markdown note right alongside.",
    "chat.eyebrow": "Chat with papers",
    "chat.title": "Ask as you read.<br>Check every answer.",
    "chat.lede": "The reader’s sidebar works with the 20 AI agents already installed on your computer, including Claude Code, Codex and Gemini CLI, with no model or key to set up. Each chat includes the paper’s full text, annotations and notes. Page references in answers jump to the source and select the quoted sentence, and a good answer goes into your notes with its equations and page links intact.",
    "chat.p1t": "Reading skills built in",
    "chat.p1d": "Close reading, figures, equations, a reviewer’s view and code walkthroughs, one click away. Add skills of your own.",
    "chat.p2t": "Clear answers, quiet process",
    "chat.p2d": "Thinking and tool calls fold into one summary line, long answers get a table of contents, and answers finish in the background when you leave.",
    "chat.p3t": "Across papers",
    "chat.p3d": "Review and compare several papers or organize groups by topic from the library. Switch agents mid-chat and the new one picks up the thread.",
    "fig.eyebrow": "Figure tours",
    "fig.title": "One module<br>at a time.",
    "fig.lede": "The agent places the paper’s framework figure in its answer, outlines every module along the borders drawn in the figure, and explains each one: its role, inputs, processing, outputs and design rationale. On the full canvas the camera follows the explanation from module to module, and any box that is off can be dragged into place.",
    "reader.p1": "Annotation toolbar",
    "reader.p2": "Highlights saved to the PDF",
    "reader.p3": "Sticky note",
    "reader.p4": "Annotation list",
    "tr.eyebrow": "Full-paper translation",
    "tr.title": "Translate the whole paper.<br>Keep every layout.",
    "tr.lede": "The engine is built in, with nothing to download. Formulas are kept glyph by glyph, tables are translated cell by cell, and the words inside figures are replaced too, with their centring, alignment and symmetry intact. Citations stay clickable, you can read side by side while it works, and many papers translate at once. Use free services, local models, 17 LLM and translation APIs, or the 20 agents already signed in on your computer, such as Claude Code and Codex, with no extra key.",
    "trm.eyebrow": "Translation, done well",
    "trm.title": "Terms stay consistent.<br>Costs are known up front.",
    "trm.lede": "The model first reads the title, abstract and captions and settles how each term is translated, then translates the paper. The terms go into a glossary that the next paper uses too, and a translation you corrected is never changed back. Before a paid service starts, Folio estimates the tokens and the cost.",
    "trm.c1t": "A glossary across papers",
    "trm.c1d": "Review, edit or switch off the terms it found, add your own, or move them as CSV.",
    "trm.c2t": "The cost, before you start",
    "trm.c2d": "Tokens and cost from the model’s public price; paragraphs translated before come from the cache, free.",
    "trm.p1t": "Real progress",
    "trm.p1d": "Replies stream in as the model writes them, so the progress bar follows what has arrived and long paragraphs never time out.",
    "trm.p2t": "Gaps filled in",
    "trm.p2d": "Paragraphs a model skipped, left in English or stripped of a formula are asked for again, alone; repeated headers and captions are translated once.",
    "trm.p3t": "Works with every model",
    "trm.p3d": "Parameters a model or gateway refuses are dropped and remembered; reasoning models think less by default and translate faster.",
    "sel.eyebrow": "Translate a selection",
    "sel.title": "Stuck on a sentence?<br>Select it.",
    "sel.lede": "Select text in the reader and click the button beside it, or press ⌥D / Alt D: the translation appears under it. Switch services on the spot, copy it, or add it with the original to the paper’s note. Selections can use a different service from full papers.",
    "edit.eyebrow": "Edit PDF text",
    "edit.title": "A word translated wrong?<br>Fix it on the page.",
    "edit.lede": "Turn on editing and click into the text to get a caret, then change it in place. Your edit uses the page’s own font, size and word spacing, only the lines it touches are set again, with dictionary hyphenation for English and line-breaking rules for Chinese, and formulas and citations move with the text. Click away and it’s saved in the PDF, with undo any time.",
    "edit.p1": "Term added; the paragraph reflows",
    "ql.eyebrow": "Quick Look",
    "ql.title": "Press Space.<br>Take a look.",
    "ql.lede": "Select a paper in the list and press Space to page through it without opening the reader; the arrow keys move to the next paper and the preview follows. On the Mac it’s the system’s Quick Look; on Windows, a frosted panel with thumbnails (shown here), also opened with a middle click.",
    "cite.eyebrow": "Citations",
    "cite.title": "Copy a citation in one click.",
    "cite.lede":
      "Right-click ▸ Copy Citation. Built-in citeproc-js and CSL styles cover nine formats, and you can export BibTeX, RIS and CSL JSON.",
    "cite.more": "Plus MLA, Chicago, Harvard, Vancouver and Nature. Every citation above was generated by Folio.",
    "ai.eyebrow": "AI agents",
    "ai.title": "Let your agents<br>read your library.",
    "ai.lede": "A built-in MCP server and the folio-cli command-line tool. Folio finds the agents on your computer, from Claude Code, Codex and Gemini CLI to Pi and Hermes, and one switch lets each find papers from a description, read full text and annotations, and cite accurately. Turn off “Allow AI to modify the library” to keep them read-only.",
    "ai.f1": "MCP tools",
    "ai.f2": "agents, one switch each",
    "ai.f3": "things AI can permanently delete",
    "theme.eyebrow": "Dark mode",
    "theme.title": "Beautiful, day and night.",
    "theme.lede": "Full dark mode, and at home on each system: Liquid Glass on macOS 26, acrylic on Windows 11.",
    "stats.eyebrow": "At a glance",
    "stats.title": "A small app with nothing missing.",
    "stats.s1": "metadata sources",
    "stats.s2": "translation services",
    "stats.s3": "citation styles",
    "stats.s4": "accounts, subscriptions or usage tracking",
    "more.title": "And so much more.",
    "more.c1t": "Browser extensions",
    "more.c1d": "Chrome, Edge, Brave, Arc and Firefox, plus Safari on Mac. Save a paper, PDF included, in one click, or many at once from search results.",
    "more.c2t": "Move from Zotero",
    "more.c2d": "Import items, PDFs, collections and tags in one go. Folio reads a copy of the database and never touches Zotero.",
    "more.c3t": "Markdown notes",
    "more.c3d": "One note per item. Select text while reading and add it to your note in one click.",
    "more.c4t": "English and Chinese",
    "more.c4d": "The interface speaks English and Simplified Chinese, follows your system by default, and can be switched in Settings.",
    "more.c5t": "Automatic updates",
    "more.c5d": "Downloads in the background and installs on relaunch, after checking the update first.",
    "more.c6t": "Private by default",
    "more.c6d": "No usage data, ever. Your library stays on your own computer, and API keys are encrypted by the system.",
    "more.c7t": "Text in scans",
    "more.c7d": "Scanned PDFs are read with the system’s own OCR as you import them, then they can be selected, searched, translated and edited like any other.",
    "more.c8t": "Journal ranks",
    "more.c8d": "With an easyScholar key, the list and inspector show CAS and JCR quartiles, impact factors and CCF ranks, and the list sorts by them.",
    "more.c9t": "Free and open source",
    "more.c9d": "MIT licensed, with all the code in the open. No subscription, and your papers aren’t tied to anyone’s cloud.",
    "dl.title": "Get Folio.",
    "dl.lede": "Free and open source, for macOS and Windows, with one library format for both and no account.",
    "dl.req": "macOS 14 or later · Apple silicon &amp; Intel<br>Windows 10 / 11 · x64 &amp; ARM64",
    "dl.button": "Download Folio",
    "dl.github": "GitHub repository",
    "dl.firstTitle": "Opening it the first time",
    "dl.firstBody":
      "Folio isn’t notarized by Apple yet. The first time you open it, go to System Settings ▸ Privacy &amp; Security and click “Open Anyway” near the bottom. Or run this in Terminal:",
    "dl.copy": "Copy",
    "dl.winFirstTitle": "Installing",
    "dl.winFirstBody":
      "Run the downloaded Folio-…-Windows-…-Setup.exe; no administrator rights are needed. If Windows says “Windows protected your PC”, click “More info”, then “Run anyway”.",
    "dl.firstNote": "Later versions install themselves through in-app updates, so you only do this once.",
    "dl.l1": "All releases &amp; changelog",
    "dl.l3": "Build from source",
    "dl.l4": "Report an issue",
    "footer.text":
      "Folio is open source under the MIT License. Mac and macOS are trademarks of Apple Inc. Windows is a trademark of Microsoft Corporation. Folio is an independent project, not affiliated with either company.",
    "footer.license": "License",
    "footer.security": "Security",
    "footer.contrib": "Contributing",
  };

  const TEXT = {
    zh: {
      title: "Folio — 开源文献管理软件，支持 Mac 与 Windows",
      toggle: "EN",
      copied: "已拷贝",
      version: (v, size, date) => `版本 ${v} · ${size} · 发布于 ${date}`,
      windowsButton: "下载 Windows 版",
      macButton: "下载 macOS 版",
      windowsSoon: "Windows 版即将发布，可以先在 GitHub 上查看所有版本。",
      macLink: (v) => `下载 macOS 版 ${v}`,
      windowsLink: (v) => `下载 Windows 版 ${v}`,
      locale: "zh-CN",
    },
    en: {
      title: "Folio — Open-source reference manager for Mac and Windows",
      toggle: "中文",
      copied: "Copied",
      version: (v, size, date) => `Version ${v} · ${size} · Released ${date}`,
      windowsButton: "Download for Windows",
      macButton: "Download for macOS",
      windowsSoon: "Folio for Windows is coming soon. See all releases on GitHub.",
      macLink: (v) => `Download for macOS ${v}`,
      windowsLink: (v) => `Download for Windows ${v}`,
      locale: "en-US",
    },
  };

  const nodes = $$("[data-i18n]");
  const zhSource = new Map(nodes.map((el) => [el, el.innerHTML]));
  const hrefNodes = $$("[data-href-en]");
  const zhHref = new Map(hrefNodes.map((el) => [el, el.getAttribute("href")]));
  // Screenshots of the English interface, for English readers.
  const srcNodes = $$("[data-src-en]");
  const zhSrc = new Map(srcNodes.map((el) => [el, el.getAttribute("src")]));
  let lang = root.getAttribute("data-lang") === "en" ? "en" : "zh";
  const t = (key) => TEXT[lang][key];
  const onLang = [];

  function applyLang(next) {
    lang = next;
    root.setAttribute("data-lang", lang);
    root.lang = lang === "zh" ? "zh-CN" : "en";
    nodes.forEach((el) => {
      const key = el.getAttribute("data-i18n");
      el.innerHTML = lang === "en" && EN[key] ? EN[key] : zhSource.get(el);
    });
    hrefNodes.forEach((el) => {
      el.setAttribute("href", lang === "en" ? el.getAttribute("data-href-en") : zhHref.get(el));
    });
    srcNodes.forEach((el) => {
      const src = lang === "en" ? el.getAttribute("data-src-en") : zhSrc.get(el);
      if (el.getAttribute("src") !== src) el.setAttribute("src", src);
    });
    document.title = t("title");
    $("#langToggle").textContent = t("toggle");
    onLang.forEach((fn) => fn());
  }

  $("#langToggle").addEventListener("click", () => {
    const next = lang === "zh" ? "en" : "zh";
    try {
      localStorage.setItem("folio-lang", next);
    } catch (e) {
      /* private mode: the choice just isn't remembered */
    }
    document.body.style.opacity = "0";
    setTimeout(() => {
      applyLang(next);
      document.body.style.opacity = "";
    }, 220);
  });

  applyLang(lang);

  /* ---------------- Intro ---------------- */

  const heroImg = $("#heroWindow img");
  const start = () => {
    root.classList.remove("preload");
    requestAnimationFrame(() => requestAnimationFrame(() => root.classList.add("is-ready")));
  };
  Promise.race([
    heroImg && heroImg.decode ? heroImg.decode().catch(() => {}) : Promise.resolve(),
    new Promise((r) => setTimeout(r, 1200)),
  ]).then(start);

  /* ---------------- Reveal on scroll ---------------- */

  const revealObserver = new IntersectionObserver(
    (entries) => {
      entries.forEach((e) => {
        if (!e.isIntersecting) return;
        e.target.classList.add("is-in");
        e.target.dispatchEvent(new CustomEvent("reveal"));
        revealObserver.unobserve(e.target);
      });
    },
    { rootMargin: "0px 0px -10% 0px", threshold: 0.12 }
  );
  $$(".reveal, .reveal-scale").forEach((el) => revealObserver.observe(el));

  /* ---------------- Scroll scenes (smoothed) ---------------- */

  const scenes = [];
  const navH = () => $("#nav").offsetHeight;
  let vh = window.innerHeight;

  function scene(el, progress, render) {
    if (!el) return;
    const s = { el, progress, render, cur: null };
    scenes.push(s);
  }

  let ticking = false;
  let last = 0;
  function frame(now) {
    // Time-based easing, so the glide feels the same at 60 Hz, 120 Hz or a throttled frame rate.
    const dt = last ? Math.min(100, now - last) : 16.7;
    last = now;
    const k = 1 - Math.pow(1 - 0.16, dt / 16.7);
    let moving = false;
    for (const s of scenes) {
      const rect = s.el.getBoundingClientRect();
      if (rect.bottom < -vh * 0.5 || rect.top > vh * 1.5) {
        if (s.cur !== null) continue;
      }
      const target = s.progress(rect);
      if (s.cur === null || reduceMotion) s.cur = target;
      else {
        const d = target - s.cur;
        if (Math.abs(d) < 0.0004) s.cur = target;
        else {
          s.cur += d * k;
          moving = true;
        }
      }
      s.render(s.cur, rect);
    }
    updateNav();
    if (moving) requestAnimationFrame(frame);
    else {
      ticking = false;
      last = 0;
    }
  }
  function kick() {
    if (!ticking) {
      ticking = true;
      requestAnimationFrame(frame);
    }
  }
  window.addEventListener("scroll", kick, { passive: true });
  window.addEventListener("resize", () => {
    vh = window.innerHeight;
    measure();
    kick();
  });

  // Hero window: tilted back, it flattens and grows as you start scrolling.
  const heroWindow = $("#heroWindow");
  scene(
    heroWindow,
    () => clamp(window.scrollY / (vh * 0.65)),
    (p) => {
      const e = easeOut(p);
      heroWindow.style.setProperty("--tilt", `${lerp(16, 0, e).toFixed(3)}deg`);
      heroWindow.style.setProperty("--scale", lerp(0.92, 1, e).toFixed(4));
    }
  );

  // Import: a pinned walkthrough through five real screenshots.
  const importTrack = $("#importTrack");
  const importImgs = $$("#importStack > img");
  const importSteps = $$("#importSteps li");
  const importBar = $("#importBar");
  const dragFile = $("#dragFile");
  const importStack = $("#importStack");
  let stackW = 0;
  let stackH = 0;
  let step = -1;
  const STEPS = importImgs.length;

  function measure() {
    stackW = importStack.offsetWidth;
    stackH = importStack.offsetHeight;
  }
  measure();

  scene(
    importTrack,
    (r) => {
      const stageH = vh - navH();
      return clamp((navH() - r.top) / Math.max(1, r.height - stageH));
    },
    (p) => {
      importBar.style.transform = `scaleX(${p.toFixed(4)})`;
      const next = Math.min(STEPS - 1, Math.floor(p * STEPS));
      if (next !== step) {
        step = next;
        importImgs.forEach((img, i) => img.classList.toggle("is-on", i === step));
        importSteps.forEach((li, i) => li.classList.toggle("is-active", i === step));
      }
      // The PDF glides in along a gentle arc during step one, then drops in during step two.
      const seg = 1 / STEPS;
      const a = easeInOut(clamp(p / (seg * 0.85)));
      const drop = easeInOut(clamp((p - seg * 1.55) / (seg * 0.4)));
      const fx = lerp(-0.05 * stackW, 0.46 * stackW, a);
      const fy = lerp(0.66 * stackH, 0.37 * stackH, a) - Math.sin(a * Math.PI) * 0.07 * stackH;
      const appear = clamp(p / (seg * 0.12));
      dragFile.style.setProperty("--fx", `${fx.toFixed(1)}px`);
      dragFile.style.setProperty("--fy", `${(fy + drop * 0.03 * stackH).toFixed(1)}px`);
      dragFile.style.setProperty("--fs", (lerp(1, 0.55, drop) * lerp(0.9, 1, a)).toFixed(3));
      dragFile.style.setProperty("--fo", (appear * (1 - drop)).toFixed(3));
    }
  );

  // Dark mode: a scroll-driven wipe from the light window to the dark one; the stage dims with it.
  const themeTrack = $("#themeTrack");
  const themeStage = $("#themeStage");
  const themeDark = $("#themeDark");
  const themeLine = $("#themeLine");
  const mix = (a, b, k) => `rgb(${a.map((v, i) => Math.round(lerp(v, b[i], k))).join(",")})`;
  let themeK = 0;
  const BG = [[243, 240, 233], [0, 0, 0]];
  const INK = [[29, 29, 31], [245, 245, 247]];
  const SUB = [[110, 110, 115], [134, 134, 139]];
  scene(
    themeTrack,
    (r) => clamp(-r.top / Math.max(1, r.height - vh)),
    (p) => {
      const w = easeInOut(clamp((p - 0.18) / 0.56));
      const width = themeDark.parentElement.offsetWidth;
      themeDark.style.setProperty("--wipe", `${(w * 100).toFixed(2)}%`);
      themeLine.style.setProperty("--line-x", `${(w * width - 1).toFixed(1)}px`);
      themeLine.style.setProperty("--line-o", clamp(Math.sin(w * Math.PI) * 2).toFixed(3));
      const k = easeInOut(clamp((p - 0.22) / 0.6));
      // Text flips over a short span around the midpoint so it never sinks into the background.
      const ki = easeInOut(clamp((k - 0.38) / 0.24));
      themeK = k;
      themeStage.style.setProperty("--stage-bg", mix(BG[0], BG[1], k));
      themeStage.style.setProperty("--stage-ink", mix(INK[0], INK[1], ki));
      themeStage.style.setProperty("--stage-sub", mix(SUB[0], SUB[1], ki));
    }
  );

  /* ---------------- Navigation ---------------- */

  const nav = $("#nav");
  const heroCta = $("#heroCta");
  const aiSection = $("#ai");
  function updateNav() {
    const h = navH();
    nav.classList.toggle("is-scrolled", window.scrollY > 8);
    nav.classList.toggle("show-cta", heroCta.getBoundingClientRect().bottom < h);
    const ai = aiSection.getBoundingClientRect();
    const th = themeTrack.getBoundingClientRect();
    const overAi = ai.top <= h && ai.bottom > h;
    const overTheme = th.top <= 0 && th.bottom > h && themeK > 0.5;
    nav.classList.toggle("is-dark", overAi || overTheme);
  }

  kick();

  /* ---------------- Citations ---------------- */

  // Output of `folio-cli cite zhang2026 --style …` on the demo library.
  const CITES = [
    {
      tab: "GB/T 7714",
      style: "GB/T 7714-2015",
      text: "ZHANG T, GAO F, QI L, et al. Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution[A/OL]//arXiv. (2026). DOI:10.48550/arxiv.2604.27326.",
    },
    {
      tab: "APA",
      style: "APA 7th",
      text: "Zhang, T., Gao, F., Qi, L., Dong, J., & Du, Q. (2026). Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution. In arXiv. https://doi.org/10.48550/arxiv.2604.27326",
    },
    {
      tab: "IEEE",
      style: "IEEE",
      text: "[1] T. Zhang, F. Gao, L. Qi, J. Dong, and Q. Du, “Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution,” 2026. doi: 10.48550/arxiv.2604.27326.",
    },
    {
      tab: "BibTeX",
      style: "BibTeX",
      mono: true,
      text: "@misc{zhang2026,\n  author = {Zhang, Tengya and Gao, Feng and Qi, Lin and Dong, Junyu and Du, Qian},\n  title = {Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution},\n  year = {2026},\n  doi = {10.48550/arxiv.2604.27326}\n}",
    },
  ];
  const tabs = $("#citeTabs");
  const card = $("#citeCard");
  const pill = document.createElement("span");
  pill.className = "cite-tab-pill";
  tabs.appendChild(pill);
  const tabEls = CITES.map((c, i) => {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "cite-tab";
    b.setAttribute("role", "tab");
    b.textContent = c.tab;
    b.addEventListener("click", () => {
      auto = false;
      showCite(i);
    });
    tabs.appendChild(b);
    return b;
  });
  const entryEls = CITES.map((c) => {
    const d = document.createElement("div");
    d.className = "cite-entry";
    const s = document.createElement("span");
    s.className = "style";
    s.textContent = c.style;
    const p = document.createElement("p");
    p.className = c.mono ? "text mono" : "text";
    p.textContent = c.text;
    d.append(s, p);
    card.appendChild(d);
    return d;
  });
  let citeIndex = -1;
  let auto = true;
  let citeVisible = false;
  let citeHover = false;

  function movePill() {
    const el = tabEls[citeIndex];
    if (!el) return;
    pill.style.width = `${el.offsetWidth}px`;
    pill.style.transform = `translateX(${el.offsetLeft}px)`;
  }
  function showCite(i) {
    if (i === citeIndex) return;
    entryEls.forEach((el, k) => {
      el.classList.toggle("is-on", k === i);
      el.classList.toggle("is-out", k === citeIndex);
    });
    tabEls.forEach((el, k) => el.setAttribute("aria-selected", String(k === i)));
    citeIndex = i;
    movePill();
  }
  showCite(0);
  window.addEventListener("resize", movePill);
  onLang.push(() => requestAnimationFrame(movePill));
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(movePill);
  const citeBox = $("#citeBox");
  citeBox.addEventListener("mouseenter", () => (citeHover = true));
  citeBox.addEventListener("mouseleave", () => (citeHover = false));
  new IntersectionObserver(([e]) => (citeVisible = e.isIntersecting), { threshold: 0.4 }).observe(citeBox);
  setInterval(() => {
    if (auto && citeVisible && !citeHover && !document.hidden && !reduceMotion) {
      showCite((citeIndex + 1) % CITES.length);
    }
  }, 3600);

  /* ---------------- Terminal ---------------- */

  // Real folio-cli output on the demo library; "…" marks elided lines.
  const TERM = [
    { cmd: "folio-cli search hyperspectral" },
    { out: "{" },
    { out: '  "query" : "hyperspectral",' },
    { out: '  "results" : [' },
    { out: "    {" },
    { dim: "      …" },
    { out: '      "citation_key" : "zhang2026",' },
    { out: '      "doi" : "10.48550/arxiv.2604.27326",' },
    { dim: "      …" },
    { out: '      "read_status" : "reading",' },
    { dim: "      …" },
    { out: '      "title" : "Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution",' },
    { out: '      "venue" : "arXiv",' },
    { out: '      "year" : 2026' },
    { dim: "      …" },
    { gap: true },
    { cmd: "folio-cli cite zhang2026 --style gbt7714" },
    {
      out: "ZHANG T, GAO F, QI L, et al. Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution[A/OL]//arXiv. (2026). DOI:10.48550/arxiv.2604.27326.",
    },
    { gap: true },
    { cmd: "" },
  ];
  const termBody = $("#terminalBody");
  const termEl = $("#terminal");
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const prompt = () => {
    const line = document.createElement("div");
    line.innerHTML = '<span class="p">➜ </span><span class="d">~ </span>';
    const c = document.createElement("span");
    c.className = "c";
    line.appendChild(c);
    termBody.appendChild(line);
    return { line, c };
  };
  const caret = () => {
    const k = document.createElement("span");
    k.className = "caret";
    return k;
  };
  async function runTerminal() {
    for (const l of TERM) {
      if ("cmd" in l) {
        const { line, c } = prompt();
        const k = caret();
        line.appendChild(k);
        if (!l.cmd) break;
        if (!reduceMotion) await wait(500);
        for (let i = 1; i <= l.cmd.length; i++) {
          c.textContent = l.cmd.slice(0, i);
          if (!reduceMotion) await wait(26 + Math.random() * 40);
        }
        if (!reduceMotion) await wait(380);
        k.remove();
      } else {
        const d = document.createElement("div");
        if (l.gap) d.innerHTML = "&nbsp;";
        else {
          d.textContent = l.out || l.dim;
          if (l.dim) d.className = "dim";
        }
        termBody.appendChild(d);
        if (!reduceMotion) await wait(55);
      }
      termBody.scrollTop = termBody.scrollHeight;
    }
    termBody.scrollTop = termBody.scrollHeight;
  }
  termEl.addEventListener("reveal", () => setTimeout(runTerminal, reduceMotion ? 0 : 700), { once: true });

  /* ---------------- Counters ---------------- */

  $$(".stat").forEach((stat) => {
    const counts = $$(".count", stat);
    if (!reduceMotion) counts.forEach((c) => (c.textContent = (0).toFixed(+c.dataset.dec)));
    stat.addEventListener(
      "reveal",
      () => {
        counts.forEach((c) => {
          const to = parseFloat(c.dataset.to);
          const dec = +c.dataset.dec;
          if (reduceMotion) {
            c.textContent = to.toFixed(dec);
            return;
          }
          const t0 = performance.now() + 250;
          const dur = 1700;
          const tick = (now) => {
            const k = clamp((now - t0) / dur);
            const e = 1 - Math.pow(2, -10 * k);
            c.textContent = (to * (k === 1 ? 1 : e)).toFixed(dec);
            if (k < 1) requestAnimationFrame(tick);
          };
          requestAnimationFrame(tick);
        });
      },
      { once: true }
    );
  });

  /* ---------------- Latest release (per platform) ---------------- */

  // One release (tag v1.2.0) carries both apps: Folio-1.2.0-macOS.dmg and Folio-1.2.0-Windows-x64-Setup.exe /
  // -ARM64-Setup.exe. The page lists the releases, picks the newest with a file for each platform and offers the one
  // for this computer. Without JavaScript or the API the links still lead to the releases page.
  const platform = (() => {
    const ua = navigator.userAgent || "";
    const hinted = navigator.userAgentData && navigator.userAgentData.platform;
    if (hinted === "Windows" || /Windows NT/.test(ua)) return "windows";
    return "mac";
  })();
  document.documentElement.dataset.platform = platform;

  async function windowsArch() {
    try {
      if (navigator.userAgentData && navigator.userAgentData.getHighEntropyValues) {
        const v = await navigator.userAgentData.getHighEntropyValues(["architecture"]);
        if (v.architecture === "arm") return "arm64";
      }
    } catch (e) {
      /* hints not available */
    }
    // x64 also runs on Windows on ARM (emulated), so it is the safe default.
    return "x64";
  }

  let releases = null;
  function describe(info) {
    const date = new Date(info.date).toLocaleDateString(t("locale"), { year: "numeric", month: "long", day: "numeric" });
    return t("version")(info.version, info.size, date);
  }

  function renderRelease() {
    if (!releases) return;
    const own = platform === "windows" ? releases.windows : releases.mac;
    const other = platform === "windows" ? releases.mac : releases.windows;
    const label = own ? t(platform === "windows" ? "windowsButton" : "macButton") : null;
    $$(".js-dl-label").forEach((el) => {
      const base = label || (lang === "en" ? EN["dl.button"] : zhSource.get(el));
      el.textContent = own ? `${base} ${own.version}` : base;
    });
    const meta = $("#dlMeta");
    if (own) meta.textContent = describe(own);
    else if (platform === "windows") meta.textContent = t("windowsSoon");
    const alt = $("#altPlatform");
    if (alt && other) {
      alt.hidden = false;
      const link = alt.querySelector("a");
      link.setAttribute("href", other.url);
      link.textContent = platform === "windows" ? t("macLink")(other.version) : t("windowsLink")(other.version);
    }
    $$(".js-platform-mac").forEach((el) => (el.hidden = platform === "windows"));
    $$(".js-platform-windows").forEach((el) => (el.hidden = platform !== "windows"));
  }
  onLang.push(renderRelease);

  function pick(list, tagPattern, assetPattern) {
    for (const r of list) {
      if (r.draft || r.prerelease || !tagPattern.test(r.tag_name || "")) continue;
      const asset = (r.assets || []).find((a) => assetPattern.test(a.name));
      if (!asset) continue;
      return {
        version: String(r.tag_name).replace(/^v/, ""),
        url: asset.browser_download_url,
        size: `${(asset.size / 1048576).toFixed(1)} MB`,
        date: r.published_at,
      };
    }
    return null;
  }

  async function loadReleases() {
    const KEY = "folio-releases-v2";
    const arch = await windowsArch();
    let list = null;
    try {
      list = JSON.parse(sessionStorage.getItem(KEY) || "null");
    } catch (e) {
      /* no cache available */
    }
    if (!list) {
      const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=40`, {
        headers: { Accept: "application/vnd.github+json" },
      });
      if (!res.ok) throw new Error(res.status);
      list = (await res.json()).map((r) => ({
        tag_name: r.tag_name, draft: r.draft, prerelease: r.prerelease, published_at: r.published_at,
        assets: (r.assets || []).map((a) => ({ name: a.name, size: a.size, browser_download_url: a.browser_download_url })),
      }));
      try {
        sessionStorage.setItem(KEY, JSON.stringify(list));
      } catch (e) {
        /* fine without a cache */
      }
    }
    const archAsset = new RegExp(`-Windows-${arch}-Setup\\.exe$`, "i");
    return {
      mac: pick(list, /^v\d/, /\.dmg$/i),
      windows: pick(list, /^v\d/, archAsset) || pick(list, /^v\d/, /-Windows-x64-Setup\.exe$/i),
    };
  }
  loadReleases()
    .then((info) => {
      releases = info;
      const own = platform === "windows" ? info.windows : info.mac;
      if (own) $$(".js-download").forEach((a) => a.setAttribute("href", own.url));
      else if (platform === "windows") $$(".js-download").forEach((a) => a.setAttribute("href", `https://github.com/${REPO}/releases`));
      renderRelease();
    })
    .catch(() => {
      /* Links keep pointing at the releases page. */
      if (platform === "windows") $$(".js-download").forEach((a) => a.setAttribute("href", `https://github.com/${REPO}/releases`));
    });

  /* ---------------- Copy ---------------- */

  const copyBtn = $("#copyBtn");
  copyBtn.addEventListener("click", async () => {
    const text = $("#xattrCmd").textContent;
    try {
      await navigator.clipboard.writeText(text);
    } catch (e) {
      const r = document.createRange();
      r.selectNodeContents($("#xattrCmd"));
      const sel = getSelection();
      sel.removeAllRanges();
      sel.addRange(r);
      return;
    }
    copyBtn.classList.add("is-done");
    copyBtn.textContent = t("copied");
    setTimeout(() => {
      copyBtn.classList.remove("is-done");
      copyBtn.innerHTML = lang === "en" ? EN["dl.copy"] : zhSource.get(copyBtn);
    }, 1600);
  });
})();
