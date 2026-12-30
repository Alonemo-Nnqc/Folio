// Development in a plain browser: the look of the library with made-up data. Never part of what the app runs through its host.
import { mockChat } from "./chat/mockChat";
import { emitLocal } from "./rpc";
const items = [
  ["SDSFusion: A Semantic-Aware Fusion Network", "IEEE Transactions on Multimedia", "Chen, Jun & Yan, Tao", 2025, []],
  ["Mamba as a Bridge: Where Vision Meets Language", "CVPR", "Zhang, Xin & Tang, Yu", 2025, ["t3"]],
  ["SCSA: Exploring the Synergistic Effects of Attention", "arXiv", "Si, Yunzhong & Xu, Huiying", 2024, []],
  ["Stronger, Fewer, & Superior: Harnessing Vision Foundation Models", "arXiv", "Wei, Zhixiang et al.", 2024, ["t5"]],
  ["RVS-FDSC: A retinal vessel segmentation method", "Biomedical Signal Processing", "Kong, Linfeng & Wu, Yun", 2024, ["t1", "t2"]],
  ["Multimodal self-supervised retinal vessel segmentation", "Neural Networks", "Yin, Pengshuai & Cai, Hongmin", 2026, ["t4"]],
  ["Semantic Nighttime Image Segmentation", "2021 IEEE International Conference", "Peng, Junhan et al.", 2021, []],
  ["Serp-Mamba: Advancing High-Resolution Retinal Vessel Segmentation", "IEEE Transactions on Medical Imaging", "Wang, Hongqiu et al.", 2025, ["t2", "t3"]],
  ["Night-Time Scene Parsing With a Large Real Dataset", "IEEE Transactions on Image Processing", "Tan, Xin et al.", 2021, ["t1"]],
  ["UNet++: A Nested U-Net Architecture", "arXiv", "Zhou, Zongwei et al.", 2018, []],
  ["Spectral Dynamic Attention Network for Hyperspectral Image Super-Resolution", "arXiv", "Zhang, Tengya; Gao, Feng; Qi, Lin", 2026, ["t1", "t2", "t3", "t4"]],
] as const;

const MOCK_STATUS = [1, 1, 2, 0, 1, 2, 0, 0, 0, 0, 1];

const MOCK_METRICS = [
  { rank: "1 区 Top", impactFactor: "9.7", summary: "中科院 1 区 Top · JCR Q1 · IF 9.7", badges: [
    { kind: "cas1", text: "中科院 1 区 Top", detail: "中科院分区（升级版）：计算机科学 1 区，Top 期刊", emphasized: true },
    { kind: "q1", text: "JCR Q1", detail: "JCR 分区（Clarivate）：Q1", emphasized: false },
    { kind: "if", text: "IF 9.7", detail: "影响因子（JCR）：9.7", emphasized: false }, { kind: "if5", text: "5 年 IF 10.2", detail: "5 年影响因子（JCR）：10.2", emphasized: false },
    { kind: "ccf", text: "CCF A", detail: "中国计算机学会推荐：A 类", emphasized: false }] },
  { rank: "2 区", impactFactor: "4.9", summary: "中科院 2 区 · JCR Q2 · IF 4.9", badges: [
    { kind: "cas2", text: "中科院 2 区", detail: "中科院分区（升级版）：医学 2 区", emphasized: false },
    { kind: "q2", text: "JCR Q2", detail: "JCR 分区（Clarivate）：Q2", emphasized: false },
    { kind: "if", text: "IF 4.9", detail: "影响因子（JCR）：4.9", emphasized: false }, { kind: "index", text: "EI", detail: "EI 检索", emphasized: false }] },
  { badges: [], summary: "" },
  null,
];

function now(i: number) { return Date.UTC(2026, 9, 15) + i * 1000; }

/** References and related papers, by paper: [cited papers, related papers]. */
const linked: Record<"reference" | "related", Record<string, string[]>> = {
  reference: { i10: ["i9", "i4", "i7", "i2", "i5", "i1"], i7: ["i9", "i4", "i1"], i5: ["i9"], i1: ["i2"], i3: ["i2"] }, related: { i10: ["i0"], i6: ["i8"] },
};
function mockLinks() {
  const referencedBy: Record<string, string[]> = {}, related: Record<string, string[]> = {};
  for (const [id, list] of Object.entries(linked.reference)) for (const other of list) (referencedBy[other] ??= []).push(id);
  for (const [id, list] of Object.entries(linked.related)) for (const other of list) { (related[id] ??= []).push(other); (related[other] ??= []).push(id); }
  return { references: structuredClone(linked.reference), referencedBy, related };
}
const mockWork = (id: string, title: string, authors: string, year: number, source: string, pdf: boolean, known?: string) => ({ id, title, authors, year, source, pdf, known });
/** The library again, as the app sends it after a change. */
const changed = () => emitLocal("library", { ...library(), full: false });

const library = () => ({
  full: true, root: "/Users/demo/Folio",
  items: [
    { id: "sm", kind: "standalone", type: "other", typeName: "其他", title: "阅读笔记 U-Net", authors: [], authorsList: "", rating: 0, tracksReading: false, readStatus: 0, readStatusName: "未读", defaultFileId: "fm", metadataState: "None", dateAdded: now(0), dateModified: now(0), trashed: false, retrieving: false, hasJournal: false, journalMetrics: null, fields: [], moreFields: [] },
    { id: "s0", kind: "standalone", type: "other", typeName: "其他", title: "扫描版讲义 第三章.pdf", authors: [], authorsList: "", rating: 0, tracksReading: true, readStatus: 0, readStatusName: "未读", defaultFileId: "fs0", metadataState: "Failed", dateAdded: now(0), dateModified: now(0), trashed: false, retrieving: false, fields: [], moreFields: [] },
    ...items.map(([title, source, authors, year], i) => ({
      id: `i${i}`, kind: "regular", type: "journalArticle", typeName: "期刊论文", title, source, authorsList: authors, authors: authors.split(/; | & /).map((a) => ({ family: a.split(",")[0], full: a })), year,
      citationKey: `${authors.split(",")[0].toLowerCase()}${year}`, doi: i === 10 ? "10.48550/arxiv.2604.27326" : undefined, rating: i === 10 ? 4 : 0, tracksReading: true, readStatus: MOCK_STATUS[i] ?? 0, readStatusName: ["未读", "在读", "已读"][MOCK_STATUS[i] ?? 0],
      abstract: i === 10 ? "Hyperspectral image super-resolution is essential for enhancing the spatial fidelity of HSI data, yet existing deep learning methods often struggle." : undefined,
      defaultFileId: `f${i}`, metadataState: "Resolved", dateAdded: now(i + 1), dateModified: now(i + 1), trashed: false, retrieving: false,
      hasJournal: source !== "arXiv", journalMetrics: source === "arXiv" ? null : MOCK_METRICS[i % MOCK_METRICS.length],
      fields: [
        { key: "source", label: "期刊", value: source }, { key: "volume", label: "卷" }, { key: "issue", label: "期" }, { key: "pages", label: "页码" },
        { key: "doi", label: "DOI", value: i === 10 ? "10.48550/arxiv.2604.27326" : undefined }, { key: "url", label: "URL" },
      ],
      moreFields: [{ key: "publisher", label: "出版社" }, { key: "place", label: "出版地" }, { key: "edition", label: "版次" }, { key: "editors", label: "编者" }],
    })),
  ],
  files: [
    { id: "fm", itemId: "sm", fileName: "阅读笔记 U-Net.md", isPdf: false, isMarkdown: true, sha: "x", dateAdded: now(0), title: "阅读笔记 U-Net.md", tabTitle: "阅读笔记 U-Net", tabTip: "" },
    { id: "fs0", itemId: "s0", fileName: "扫描版讲义 第三章.pdf", isPdf: true, sha: "x", dateAdded: now(0), title: "原文", tabTitle: "扫描版讲义 第三章", tabTip: "" },
    ...items.map(([title], i) => ({ id: `f${i}`, itemId: `i${i}`, fileName: `${title}.pdf`, isPdf: true, sha: "x", dateAdded: now(i), title: "原文", tabTitle: title.split(":")[0], tabTip: title })),
  ],
  filesByItem: Object.fromEntries([["sm", ["fm"]], ["s0", ["fs0"]], ...items.map((_, i) => [`i${i}`, [`f${i}`]])]),
  groups: [{ id: "g1", name: "2026美赛B题" }, { id: "g1a", parentId: "g1", name: "参考文献" }, { id: "g1b", parentId: "g1", name: "数据集" }, { id: "g1a1", parentId: "g1a", name: "综述" }, { id: "g1a1a", parentId: "g1a1", name: "医学图像" }, { id: "g2", name: "夜间场景" }, { id: "g3", name: "医学图像分割" }, { id: "g4", name: "论文辅导" }],
  topGroups: ["g1", "g2", "g3", "g4"], childGroups: { g1: ["g1a", "g1b"], g1a: ["g1a1"], g1a1: ["g1a1a"] },
  tags: [{ id: "t1", name: "必读", color: "#FF3B30" }, { id: "t2", name: "待复现", color: "#FF9500" }, { id: "t3", name: "Mamba", color: "#AF52DE" }, { id: "t4", name: "视网膜血管分割方法", color: "#34C759" }, { id: "t5", name: "综述", color: "#007AFF" }],
  itemTags: Object.fromEntries(items.map(([, , , , tags], i) => [`i${i}`, [...tags]])),
  itemGroups: { i10: ["g1a"], i9: ["g3"], i4: ["g3"], i5: ["g3"], i7: ["g3"] }, noted: [], ...mockLinks(), removedItems: [], removedFiles: [],
  counts: { all: 12, "status:0": 6, "status:1": 4, "status:2": 2, unfiled: 2, trash: 2, "group:g1": 4, "group:g1a": 3, "group:g1b": 1, "group:g1a1": 1, "group:g1a1a": 1, "group:g2": 3, "group:g3": 4, "tag:t1": 3, "tag:t2": 2, "tag:t3": 3, "tag:t4": 3, "tag:t5": 1 },
});

const mockMemory = { rules: "- 先用一句话说结论，再展开\n- 专业术语保留英文\n", memory: "" };
(globalThis as any).mockMemory = mockMemory;
/** Notes and documents as saved from the page. */
const written = new Map<string, string>();
(globalThis as any).mockWritten = written;

const settings: Record<string, unknown> = {
  libraryPath: "/Users/demo/Folio", openWithMode: "folio", includeSubgroupItems: true, showTranslatedBadge: true, autoRenameFiles: true, autoPurgeTrash: true, readerZoom: "fitWidth", readerLayout: "single", reopenReaderTabs: true,
  highlightColor: "yellow", useZoteroRecognizer: true, markReadingOnOpen: true, readerPageShadows: true, annotationAuthor: "demo", autoRetrieveOnImport: true, aiAllowWrites: true, browserConnectorEnabled: true,
  appearance: "system", language: "", citationStyle: "gbt7714", autoCheckUpdates: true, updatePrereleases: false, onboardingDone: true, openReaderTabs: [], columnWidths: {}, visibleColumns: ["title", "source", "authors", "year", "journalRank", "impactFactor", "tags", "dateAdded"],
  sidebarWidth: 210, inspectorWidth: 270, inspectorVisible: true, sidebarVisible: true, settingsPane: "general", readerSidebarWidth: 220, readerSidebarVisible: true,
};

export async function mockCall(method: string, params: any): Promise<any> {
  switch (method) {
    case "app.boot": return {
      isEnglish: false, settings, version: "1.0.0", channel: "win-x64", captionWidth: 138, windowState: "normal", library: library(), jobs: {},
      reading: { i0: { fraction: 0.62, page: 16, pages: 25 }, i1: { fraction: 0.2, page: 5, pages: 25 }, i4: { fraction: 0.9, page: 23, pages: 25 }, i10: { fraction: 0.04, page: 1, pages: 25 } },
      rows: { rows: ["sm", "s0", ...items.map((_, i) => `i${i}`)], scope: "all", searchText: "", sortAscending: true },
      annotationColors: [{ key: "yellow", title: "黄色", hex: "#FFD933" }, { key: "green", title: "绿色", hex: "#73D966" }, { key: "blue", title: "蓝色", hex: "#66B3FF" }, { key: "pink", title: "粉色", hex: "#FF8CBF" }, { key: "purple", title: "紫色", hex: "#BF8CFF" }, { key: "red", title: "红色", hex: "#FF5959" }, { key: "orange", title: "橙色", hex: "#FF9E33" }, { key: "black", title: "黑色", hex: "#1C1C1F" }],
      tagPresets: [["红", "#FF3B30"], ["橙", "#FF9500"], ["黄", "#FFCC00"], ["绿", "#34C759"], ["薄荷", "#00C7BE"], ["青", "#32ADE6"], ["蓝", "#007AFF"], ["靛", "#5856D6"], ["紫", "#AF52DE"], ["粉", "#FF2D55"]].map(([name, hex]) => ({ name, hex })),
      citationStyles: [{ raw: "gbt7714", name: "GB/T 7714-2015" }, { raw: "apa", name: "APA" }, { raw: "ieee", name: "IEEE" }],
      referenceFormats: [{ raw: "bibtex", name: "BibTeX" }, { raw: "ris", name: "RIS" }],
      itemTypes: [{ raw: "journalArticle", name: "期刊论文" }, { raw: "preprint", name: "预印本" }],
      statuses: [{ raw: 0, name: "未读" }, { raw: 1, name: "在读" }, { raw: 2, name: "已读" }], homeFolder: "/Users/demo", userName: "demo",
    };
    case "glossary.list": case "glossary.import": return { language: params?.language, terms: mockTerms };
    case "glossary.save": {
      const hit = mockTerms.find((x) => x.id === params.id);
      if (hit) Object.assign(hit, params.source !== undefined && { source: params.source, extracted: false }, params.target !== undefined && { target: params.target, extracted: false }, params.enabled !== undefined && { enabled: params.enabled });
      else mockTerms.push({ id: String(Date.now()), source: params.source, target: params.target, enabled: true, extracted: false });
      return { language: params.language, terms: [...mockTerms] };
    }
    case "glossary.remove": mockTerms = mockTerms.filter((x) => !params.ids.includes(x.id)); return { language: params.language, terms: mockTerms };
    case "glossary.export": return true;
    case "translation.services": return { groups: [{ title: "免费", services: [{ id: "google", label: "Google 翻译" }] }], current: "google", languages: [{ code: "en", name: "英语" }, { code: "zh", name: "简体中文" }], options: { langIn: "en", langOut: "zh", outputs: "both", dualLayout: "sideBySide", translateTables: true, translateReferences: false, translateImageText: false, duplicates: "keepBoth", ignoreCache: false }, detail: { id: "google", name: "Google 翻译", category: "free", isAgent: false, supportsProfiles: false, profiles: [], fields: [], advanced: [] } };
    case "ai.detect": return [{ id: "claude", name: "Claude Code", location: "~/.local/bin/claude", version: "2.1", mcp: false, skill: false, mcpAvailable: true, skillAvailable: true, skillNote: "" }];
    case "ai.info": return { cliPath: "C:\\Program Files\\Folio\\folio-cli.exe", cliExists: true, catalog: "Claude Code" };
    case "browser.state": return { connector: { state: "running", message: "正在运行（127.0.0.1:23120）" }, browsers: [
      { id: "edge", name: "Microsoft Edge", installed: true, status: "已安装 2.1.0", state: "已启用", tone: "positive", detail: "版本 2.1.0" },
      { id: "chrome", name: "Google Chrome", installed: true, status: "已安装，但已停用", state: "已停用", tone: "attention" },
      { id: "firefox", name: "Firefox", installed: false, status: "未安装", state: "未安装", tone: "neutral" }] };
    case "note.get": return written.get(params.item) ?? "";
    case "note.set": written.set(params.item, params.text); return null;
    case "file.open": emitLocal("reader.open", { fileId: params.id, page: params.page }); return null;
    case "item.open": emitLocal("reader.open", { fileId: params.id.replace(/^i/, "f"), page: params.page }); return null;
    case "links.add": linked[params.kind as "reference"][params.item] = [...(linked[params.kind as "reference"][params.item] ?? []), ...params.ids]; changed(); emitLocal("links.expand", params); return null;
    case "links.remove": linked[params.kind as "reference"][params.item] = (linked[params.kind as "reference"][params.item] ?? []).filter((x) => !params.ids.includes(x)); changed(); return null;
    case "links.find":
      await new Promise((r) => setTimeout(r, 700));
      if (params.item === "i0") return { state: "notFound" };
      if (params.item === "i1") return { state: "offline" };
      return { state: "found", references: [
        mockWork("W1", "Deep Residual Learning for Image Recognition", "He et al.", 2016, "CVPR", true), mockWork("W2", "UNet++: A Nested U-Net Architecture", "Zhou, Zongwei et al.", 2018, "arXiv", true, "i9"),
        mockWork("W3", "Attention Is All You Need", "Vaswani et al.", 2017, "NeurIPS", true), mockWork("W4", "Hyperspectral Image Super-Resolution via Dual-Domain Network Based on Hybrid Convolution and a Very Long Title that Wraps over Two Lines", "Liu, Tingting et al.", 2023, "IEEE Transactions on Geoscience and Remote Sensing", false),
        mockWork("W5", "SDSFusion: A Semantic-Aware Fusion Network", "Chen, Jun & Yan, Tao", 2025, "IEEE Transactions on Multimedia", true, "i0"), mockWork("W6", "Image Quality Assessment: From Error Visibility to Structural Similarity", "Wang, Zhou et al.", 2004, "IEEE Transactions on Image Processing", false),
        ...Array.from({ length: 24 }, (_, i) => mockWork(`X${i}`, `Spectral Reconstruction Study ${i + 1}`, "Gao, Feng & Qi, Lin", 2000 + i, "Remote Sensing", i % 3 === 0))],
        related: [mockWork("R1", "Swin Transformer for Hyperspectral Imaging", "Li, Miaoyu et al.", 2022, "ICCV", true), mockWork("R2", "A Survey of Spectral Super-Resolution", "Zhang, Jian", 2022, "Information Fusion", false)] };
    case "links.save": await new Promise((r) => setTimeout(r, 500)); emitLocal("toast", { id: 1, message: "已添加 3 篇论文，正在下载 2 篇 PDF…", icon: "references" }); return null;
    case "graph.data": {
      const l = library(), ids = l.items.filter((i) => i.tracksReading);
      return {
        nodes: ids.map((i: any) => ({ id: i.id, title: i.title, authors: i.authorsList, year: i.year, venue: i.source ?? "", groups: (l.itemGroups as Record<string, string[]>)[i.id] ?? [], status: i.readStatus, hasFile: true })),
        edges: [...Object.entries(linked.reference).flatMap(([from, list]) => list.map((to) => ({ from, to, kind: "reference", auto: false }))), { from: "i8", to: "i6", kind: "reference", auto: true }, { from: "i10", to: "i3", kind: "reference", auto: true },
          ...Object.entries(linked.related).flatMap(([from, list]) => list.map((to) => ({ from, to, kind: "related", auto: false })))],
        groups: [{ id: "g1", name: "2026美赛B题", depth: 0 }, { id: "g1a", parentId: "g1", name: "参考文献", depth: 1 }, { id: "g3", name: "医学图像分割", depth: 0 }], status: params.opened ? "正在补全 8 篇论文的引用关系…" : null,
      };
    }
    case "library.revealItem": emitLocal("reveal", params.id); return null;
    case "annotations.read": return [];
    case "zotero.locate": return null;
    case "package.counts": return { items: 12, files: 14, bytes: 48_300_000 };
    case "package.pick": return "/Users/demo/Folio 2026-11-25.foliolib";
    case "package.read": return { path: params.path, fileName: "Folio 2026-11-25.foliolib", app: "1.6.0", exported: Date.UTC(2026, 10, 25, 8), hasLibrary: true, items: 120, files: 168, groups: 12, tags: 8, hasSettings: true, hasKeys: true };
    case "package.export": return { path: "/Users/demo/Folio.foliolib", fileName: "Folio 2026-11-25.foliolib", missing: 1 };
    case "package.import": return params.password === "wrong" ? { wrongPassword: true } : { library: params.library ? { itemsAdded: 118, itemsUpdated: 1, itemsUnchanged: 1, filesAdded: 160, filesUpdated: 1, groupsCreated: 10, tagsCreated: 7, missingFiles: 0 } : null, settings: params.settings };
    case "markdown.get": return written.get(params.file) ?? mockMarkdown;
    case "markdown.set": written.set(params.file, params.text); return null;
    case "pick.file": return [];
    case "markdown.pickPictures": return [mockPicture];
    case "markdown.savePicture": return `data:image/${params.type === "jpg" ? "jpeg" : params.type};base64,${params.data}`;
    case "chat.skills": return mockSkills();
    case "chat.fetchSkills": {
      await new Promise((r) => setTimeout(r, 900));
      if (!/\//.test(params.address)) return { error: "这不是仓库链接" };
      return { title: "anthropics/skills", skills: [
        { id: "pdf", name: "pdf", description: "Extract text and tables from PDFs, fill forms, merge documents.", hasPrograms: true, isThere: false },
        { id: "paper-quiz", name: "paper-quiz", description: "Asks the reader three questions about the paper.", hasPrograms: false, isThere: true },
        { id: "docx", name: "docx", description: "Create and edit Word documents.", hasPrograms: true, isThere: false } ] };
    }
    case "chat.addFoundSkills": mockPacks.push({ id: "p" + mockPacks.length, title: "anthropics/skills", link: "https://github.com/anthropics/skills", repository: "github.com/anthropics/skills", home: "https://github.com/anthropics/skills",
      skills: params.ids.map((id: string) => ({ id, name: id, description: "From the repository" })) }); return { added: params.ids, state: mockSkills() };
    case "chat.addSkillFolders": return { added: [], error: "这里没有技能：技能是一个含有 SKILL.md 的文件夹", state: mockSkills() };
    case "chat.updateSkillPack": await new Promise((r) => setTimeout(r, 700)); return { text: "已是最新", state: mockSkills() };
    case "chat.removeSkillPack": mockPacks = mockPacks.filter((p) => p.id !== params.id); return mockSkills();
    case "chat.discardFetch": case "chat.revealSkill": case "memory.reveal": return null;
    case "memory.get": return { ...mockMemory };
    case "memory.save": mockMemory[params.document as "rules" | "memory"] = params.text; return params.text;
    case "settings.set": settings[params.key] = params.value; return null;
    case "journalMetrics.state": case "journalMetrics.setKey": case "journalMetrics.setAutoFetch":
      return { key: "demo-key", hasKey: true, autoFetch: true, pending: 2, status: "正在获取 2 个期刊的指标…", attention: false, keyPage: "https://www.easyscholar.cc/console/user/open" };
    case "journalMetrics.test": return { ok: true, text: "连接成功：Nature 中科院 1 区 Top · JCR Q1 · IF 48.5" };
    case "journalMetrics.refresh": return { needsKey: false };
    case "edit.command": document.execCommand(params.command); return null;
    default: return method.startsWith("chat.") ? mockChat(method, params) : null;
  }
}

let mockPacks: any[] = [
  { id: "p1", title: "论文写作", link: null, skills: [{ id: "paper-quiz", name: "paper-quiz", description: "Asks the reader three questions about the paper." }] },
  { id: "p2", title: "anthropics/skills", link: "https://github.com/anthropics/skills", repository: "github.com/anthropics/skills", home: "https://github.com/anthropics/skills",
    skills: [{ id: "pdf", name: "pdf", description: "Extract text and tables from PDFs." }, { id: "docx", name: "docx", description: "Create and edit Word documents." }, { id: "xlsx", name: "xlsx", description: "Spreadsheets." }] },
];
const mockSkills = () => ({ builtIn: ["explain-paper", "figure-tour", "code-walkthrough", "figure-table", "math-derivation", "critical-review", "compare-papers", "glossary", "reading-notes"].map((id) => ({ id, name: id })), packs: mockPacks });

let mockTerms: any[] = [
  { id: "1", source: "domain generalization", target: "域泛化", enabled: true, extracted: false },
  { id: "2", source: "semantic segmentation", target: "语义分割", enabled: true, extracted: true, paper: "A Simple Recipe for Language-guided Domain Generalized Segmentation" },
  { id: "3", source: "style augmentation", target: "风格增强", enabled: true, extracted: true, paper: "A Simple Recipe for Language-guided Domain Generalized Segmentation" },
  { id: "4", source: "fine-tuning", target: "微调", enabled: false, extracted: true, paper: "A Simple Recipe for Language-guided Domain Generalized Segmentation" },
  { id: "5", source: "curvilinear structure", target: "曲线结构", enabled: true, extracted: true, paper: "Dual-level Adapter Boosting Prompt-free Curvilinear Structure Segmentation" },
];

const mockPicture = "data:image/svg+xml," + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="360" height="150"><rect width="360" height="150" rx="10" fill="#4a7fd6"/><circle cx="90" cy="75" r="42" fill="#fff" opacity=".85"/><path d="M170 110l50-64 36 44 22-26 42 46z" fill="#fff" opacity=".6"/></svg>');
const mockMarkdown = "# 阅读笔记 U-Net\n\n这是**粗体**、*斜体*、==高亮==、`code`、[链接](https://example.com)。\n\n> 引用第一行\n> 引用第二行\n退出引用后紧接的一行\n\n- 列表\n  - 二级\n- [ ] 待办\n- [x] 完成\n1. 第一\n2. 第二\n\n```python\ndef f(x):\n    return str(42)\n```\n\n| 模型 | Dice |\n| --- | ---: |\n| U-Net | 0.91 |\n\n---\n## 小结\n结束\n";
