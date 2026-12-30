// Folio popup: read the page, pick a group, save (WEB-02…04); batch save for pages listing several works.
const $ = (id) => document.getElementById(id);
const browserAPI = globalThis.browser ?? globalThis.chrome;
const preview = !browserAPI?.tabs; // opened as a plain page (design preview)
const params = new URLSearchParams(location.search);

// Text comes from _locales/<language>/messages.json; "{0}" … are filled in from the arguments.
// A design preview opened as a plain page has no i18n API and shows the message names.
function t(key, ...args) {
  const text = browserAPI?.i18n?.getMessage(key) || key;
  return text.replace(/\{(\d)\}/g, (_, i) => String(args[Number(i)] ?? ""));
}

function localizeDocument() {
  document.documentElement.lang = browserAPI?.i18n?.getUILanguage?.() || "en";
  for (const el of document.querySelectorAll("[data-i18n]")) el.textContent = t(el.dataset.i18n);
  for (const el of document.querySelectorAll("[data-i18n-placeholder]")) el.placeholder = t(el.dataset.i18nPlaceholder);
  for (const el of document.querySelectorAll("[data-i18n-aria-label]")) el.setAttribute("aria-label", t(el.dataset.i18nAriaLabel));
}
if (browserAPI?.i18n) localizeDocument();

const typeName = (type) => (type ? browserAPI?.i18n?.getMessage(`type_${type}`) : "") || "";

let page = null;
let tab = null;
let savedItemId = null;
let knownTags = [];
/** What the paper cites and what is related to it, from Folio, asked for once (null: not yet). */
let linked = null;
const LINKED = ["references", "related"];

function show(id) {
  for (const section of ["loading", "offline", "form", "done"]) $(section).hidden = section !== id;
  if (id === "offline" || id === "loading") $("connection").hidden = true;
}

/** Reads the page; pages the extension may not script (PDF viewers, browser pages) fall back to the tab's URL. */
async function readPage() {
  if (preview) return previewPage();
  [tab] = await browserAPI.tabs.query({ active: true, currentWindow: true });
  try {
    const [result] = await browserAPI.scripting.executeScript({ target: { tabId: tab.id }, files: ["extract.js"] });
    if (result?.result) return result.result;
  } catch { /* not scriptable */ }
  const url = tab?.url || "";
  if (/\.pdf($|[?#])/i.test(url) || /arxiv\.org\/pdf\//i.test(url)) {
    const arxiv = url.match(/arxiv\.org\/pdf\/([\w.\-/]+?)(v\d+)?(\.pdf)?$/i);
    return { url, isPDF: true, pdfUrl: url, title: tab.title || url.split("/").pop(), arxiv: arxiv ? arxiv[1] : "" };
  }
  return { title: tab?.title || "", url, unreadable: true };
}

async function loadFolio() {
  if (preview) return previewCollections();
  const [collections, ping] = await Promise.all([folioRequest("/collections"), folioRequest("/ping").catch(() => null)]);
  if (!collections.ok) throw new Error("folio-offline");
  return { ...collections.data, ping: ping?.data || {} };
}

function authorLine(authors) {
  const names = (authors || []).map((a) => (typeof a === "string" ? a.split(",")[0] : a.family)).filter(Boolean);
  if (names.length === 0) return "";
  if (names.length <= 2) return names.join(t("authorsSeparator"));
  return t("authorsEtAl", names[0]);
}

function versionNumber(text) {
  return String(text || "0").split(".").map((part) => parseInt(part, 10) || 0).reduce((sum, part) => sum * 1000 + part, 0);
}

function render(folio) {
  const multi = !page.isReference && !page.isPDF && Array.isArray(page.candidates) && page.candidates.length >= 2;
  $("work").hidden = multi;
  $("multi").hidden = !multi;
  if (multi) renderCandidates();
  else renderSingle();

  // Groups: Folio's current group first, else the last choice, else none.
  const select = $("group");
  select.replaceChildren(new Option(t("noGroup"), ""));
  for (const group of folio.groups || []) {
    select.add(new Option(`${" ".repeat(Math.max(0, group.depth || 0))}${group.name}`, group.id));
  }
  const remembered = localStorage.getItem("folio.lastGroup");
  const ids = new Set((folio.groups || []).map((g) => g.id));
  select.value = folio.currentGroupId && ids.has(folio.currentGroupId) ? folio.currentGroupId
    : remembered && ids.has(remembered) ? remembered : "";

  // Folio looks these up; one older than 2.4 cannot.
  $("linked").hidden = multi || !page.isReference || (folio.ping?.apiVersion || 0) < 3;
  linked = null;
  for (const kind of LINKED) {
    $(kind).checked = false;
    $(`${kind}-note`).textContent = "";
    $(`${kind}-list`).hidden = true;
    $(`${kind}-list`).replaceChildren();
  }

  knownTags = folio.tags || [];
  suggestTags();

  // A newer extension ships with Folio (Chrome / Edge / Firefox load it from a folder).
  const bundled = folio.ping?.extensionVersion;
  const installed = preview ? "1.0.0" : browserAPI.runtime.getManifest().version;
  if (bundled && versionNumber(bundled) > versionNumber(installed)) {
    $("update").textContent = t("extensionUpdate", bundled);
    $("update").hidden = false;
  }
  $("connection").textContent = folio.ping?.library ? t("connectedTo", folio.ping.library) : t("connected");
  $("connection").hidden = false;
  show("form");
  $("save").focus();
}

function renderSingle() {
  const year = (page.date || "").slice(0, 4);
  const kind = page.isPDF && !page.isReference ? t("type_pdf") : typeName(page.type) || (page.isReference ? t("type_reference") : t("type_webpage"));
  $("kind").textContent = kind;
  $("title").textContent = $("title").title = page.title || t("untitled");
  $("meta").textContent = [authorLine(page.authors), year, page.venue].filter(Boolean).join(" · ")
    || [page.doi && `DOI ${page.doi}`, page.arxiv && `arXiv ${page.arxiv}`].filter(Boolean).join(" · ") || page.url || "";
  const note = $("note");
  note.hidden = true;
  if (page.unreadable) {
    note.textContent = t("noteUnreadable");
    note.hidden = false;
  } else if (!page.isReference && !page.isPDF) {
    note.textContent = t("noteWebpage");
    note.hidden = false;
  } else if (page.isReference && (page.doi || page.arxiv) && !(page.authors || []).length) {
    note.textContent = t("noteIdentifier");
    note.hidden = false;
  }
  $("pdf-row").hidden = !page.pdfUrl || (page.isPDF && !page.isReference);
  $("pdf-label").textContent = t("savePDFToo");
  $("save").textContent = t("save");
}

function renderCandidates() {
  const list = $("candidates");
  list.replaceChildren(...page.candidates.map((candidate, index) => {
    const item = document.createElement("li");
    const label = document.createElement("label");
    const box = document.createElement("input");
    box.type = "checkbox";
    box.checked = true;
    box.dataset.index = String(index);
    box.addEventListener("change", updateCount);
    const text = document.createElement("span");
    const title = document.createElement("span");
    title.className = "candidate-title";
    title.textContent = title.title = candidate.title || candidate.identifier;
    const id = document.createElement("span");
    id.className = "candidate-id secondary";
    id.textContent = `${candidate.kind} ${candidate.identifier}`;
    text.append(title, id);
    label.append(box, text);
    item.append(label);
    return item;
  }));
  $("select-all").onchange = (event) => {
    for (const box of list.querySelectorAll("input")) box.checked = event.target.checked;
    updateCount();
  };
  const arxivOnly = page.candidates.some((c) => c.kind === "arXiv");
  $("pdf-row").hidden = false;
  $("pdf").checked = arxivOnly;
  $("pdf-label").textContent = t("saveOpenPDFs");
  updateCount();
}

// ---- The paper's references and related papers. Off at first, and nothing ticked: what is saved is what was chosen.
async function toggleLinked(kind) {
  const on = $(kind).checked;
  $("linked").classList.toggle("both", LINKED.every((each) => $(each).checked));
  $(`${kind}-list`).hidden = !on || !linked?.[kind]?.length;
  if (!on) $(`${kind}-note`).textContent = "";
  updateSaveCount();
  if (!on) return;
  if (linked) return showLinked(kind);
  $(`${kind}-note`).textContent = t("linkedLoading");
  const item = { ...page };
  delete item.candidates;
  // Both switches wait for the one answer.
  toggleLinked.pending ??= (preview ? previewLinked() : folioRequest("/related", { method: "POST", json: { item }, timeout: 60000 })).catch(() => null);
  const response = await toggleLinked.pending;
  toggleLinked.pending = null;
  if (response?.ok) linked ??= response.data;
  if (!$(kind).checked) return;
  if (linked) return showLinked(kind);
  // Switched on again, it asks again.
  $(kind).checked = false;
  $("linked").classList.remove("both");
  $(`${kind}-note`).textContent = t(response?.status === 404 ? "linkedNotFound" : "linkedFailed");
}

function showLinked(kind) {
  const works = linked[kind] || [], list = $(`${kind}-list`);
  if (!works.length) { $(`${kind}-note`).textContent = t("linkedNone"); return; }
  if (!list.childElementCount) {
    const picks = document.createElement("div");
    picks.className = "picks";
    const boxes = () => [...list.querySelectorAll("input")];
    const pick = (text, act) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = text;
      button.addEventListener("click", () => { act(); updateSaveCount(); });
      picks.append(button);
      return button;
    };
    if (works.some((work) => work.pdf)) pick(t("selectFree"), () => boxes().forEach((box) => { if (works[Number(box.dataset.index)].pdf) box.checked = true; }));
    // With all of them ticked it takes the ticks away again.
    pick(t("selectAll"), () => { const all = boxes().every((box) => box.checked); boxes().forEach((box) => { box.checked = !all; }); }).className = "pick-all";
    const items = document.createElement("ul");
    items.className = "candidates";
    items.append(...works.map((work, index) => {
      const item = document.createElement("li"), label = document.createElement("label"), box = document.createElement("input");
      item.classList.toggle("known", Boolean(work.inLibrary));
      box.type = "checkbox";
      box.dataset.index = String(index);
      box.addEventListener("change", updateSaveCount);
      const text = document.createElement("span"), title = document.createElement("span"), detail = document.createElement("span");
      title.className = "candidate-title";
      title.textContent = title.title = work.title;
      detail.className = "candidate-id secondary";
      const badge = work.inLibrary ? t("inLibrary") : work.pdf ? t("freePDF") : "";
      if (badge) {
        const mark = document.createElement("span");
        mark.className = work.inLibrary ? "candidate-mark known" : "candidate-mark";
        mark.textContent = badge;
        detail.append(mark);
      }
      detail.append([work.authors, work.year, work.venue].filter(Boolean).join(" \u00b7 "));
      text.append(title, detail);
      label.append(box, text);
      item.append(label);
      return item;
    }));
    list.replaceChildren(picks, items);
  }
  list.hidden = false;
  updateSaveCount();
}

function chosenLinked(kind) {
  if ($("linked").hidden || !$(kind).checked || !linked) return [];
  return [...$(`${kind}-list`).querySelectorAll("input:checked")].map((box) => linked[kind][Number(box.dataset.index)].id);
}

function updateSaveCount() {
  let total = 0;
  for (const kind of LINKED) {
    const chosen = chosenLinked(kind).length, all = $(`${kind}-list`).querySelector(".pick-all");
    total += chosen;
    if (all) all.textContent = t(chosen && chosen === linked[kind].length ? "selectNone" : "selectAll");
    if ($(kind).checked && linked?.[kind]?.length) $(`${kind}-note`).textContent = t("linkedChosen", chosen, linked[kind].length);
  }
  $("save").textContent = total ? t("saveCount", total + 1) : t("save");
}

function chosenCandidates() {
  return [...$("candidates").querySelectorAll("input:checked")].map((box) => page.candidates[Number(box.dataset.index)]);
}

function updateCount() {
  const total = page.candidates.length;
  const chosen = chosenCandidates().length;
  $("multi-count").textContent = t("multiCount", total, chosen);
  $("select-all").checked = chosen === total;
  $("select-all").indeterminate = chosen > 0 && chosen < total;
  $("save").textContent = chosen ? t("saveCount", chosen) : t("save");
  $("save").disabled = chosen === 0;
}

function selectedGroup() {
  return { id: $("group").value, name: $("group").value ? $("group").selectedOptions[0]?.textContent.trim() : "" };
}

const TAG_SEPARATOR = /[,，;；]/;
function tagsInput() {
  return $("tags").value.split(TAG_SEPARATOR).map((t) => t.trim()).filter(Boolean);
}

/** The library's tags under the field: those that match what is being typed, else those not chosen yet. A click adds one. */
function suggestTags() {
  const field = $("tags");
  const parts = field.value.split(TAG_SEPARATOR);
  const typed = parts.pop().trim().toLowerCase();
  const chosen = new Set(parts.map((part) => part.trim().toLowerCase()));
  const matches = knownTags.filter((tag) => !chosen.has(tag.toLowerCase()) && tag.toLowerCase() !== typed && tag.toLowerCase().includes(typed));
  $("tag-list").replaceChildren(...matches.slice(0, 12).map((tag) => {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = button.title = tag;
    // The field keeps the focus, and an input method what it was writing.
    button.addEventListener("mousedown", (event) => event.preventDefault());
    button.addEventListener("click", () => {
      field.value = [...parts.map((part) => part.trim()).filter(Boolean), tag, ""].join(t("tagSeparator"));
      field.focus();
      field.scrollLeft = field.scrollWidth;
      suggestTags();
    });
    return button;
  }));
  $("tag-list").hidden = matches.length === 0;
}

async function save() {
  const button = $("save");
  if (button.disabled) return;
  button.disabled = true;
  $("error").hidden = true;
  const group = selectedGroup();
  localStorage.setItem("folio.lastGroup", group.id);
  try {
    if (!$("multi").hidden) return await saveCandidates(group);
    button.textContent = t("saving");
    const chosen = { references: chosenLinked("references"), related: chosenLinked("related") };
    if (preview) { finish("created", page.title, group.name, previewPDF(), chosen.references.length + chosen.related.length); return; }
    // A bare PDF: Folio imports the file and looks up its metadata itself.
    if (page.isPDF && !page.isReference) {
      button.textContent = t("downloadingPDF");
      const reply = await sendMessage({ type: "sendPDF", pdfUrl: page.pdfUrl, target: { groupId: group.id }, tabId: tab?.id });
      if (!reply?.ok) throw new Error(reply?.error || t("pdfSaveFailed"));
      finish("pdf", page.title, group.name, null);
      return;
    }
    const item = { ...page, type: page.isReference ? page.type : "webpage" };
    delete item.candidates;
    const response = await folioRequest("/save", { method: "POST", json: { item, groupId: group.id || null, tags: tagsInput(), linked: chosen } });
    if (!response.ok) throw new Error(response.data?.error || t("saveFailedStatus", response.status));
    savedItemId = response.data.itemId;
    const withPDF = !$("pdf-row").hidden && $("pdf").checked;
    // The background worker keeps downloading even if this popup closes; Folio reports the result too.
    const pdf = withPDF ? sendMessage({ type: "sendPDF", pdfUrl: page.pdfUrl, target: { itemId: savedItemId }, tabId: tab?.id }) : null;
    finish(response.data.status, response.data.title, response.data.group, pdf, response.data.linked);
  } catch (error) {
    if (String(error.message) === "folio-offline") { show("offline"); return; }
    show("form");
    button.disabled = false;
    if ($("multi").hidden) updateSaveCount(); else updateCount();
    $("error").textContent = String(error.message || error);
    $("error").hidden = false;
  }
}

async function saveCandidates(group) {
  const chosen = chosenCandidates();
  $("loading-text").textContent = t("batchSaving", chosen.length);
  show("loading");
  const response = preview ? previewBatch(chosen)
    : await folioRequest("/saveItems", {
      method: "POST", timeout: 600000,
      json: { items: chosen.map(({ identifier, title, url }) => ({ identifier, title, url })), groupId: group.id || null,
              tags: tagsInput(), pdf: $("pdf").checked },
    });
  if (!response.ok) throw new Error(response.data?.error || t("saveFailedStatus", response.status));
  const results = response.data.results || [];
  const count = (status) => results.filter((r) => r.status === status).length;
  const failed = results.filter((r) => r.status === "failed");
  savedItemId = results.find((r) => r.itemId)?.itemId || null;
  $("done-symbol").dataset.kind = failed.length === results.length ? "failed" : "ok";
  $("done-title").textContent = failed.length === results.length ? t("nothingSaved") : t("savedTo", group.name ? t("groupQuoted", group.name) : t("theLibrary"));
  $("done-detail").textContent = [t("countCreated", count("created")), count("duplicate") && t("countDuplicate", count("duplicate")),
    failed.length && t("countFailed", failed.length)].filter(Boolean).join(t("listSeparator")) + t("sentenceEnd");
  $("pdf-status").hidden = true;
  const failures = $("failures");
  failures.replaceChildren(...failed.slice(0, 8).map((r) => {
    const li = document.createElement("li");
    li.textContent = li.title = t("itemError", r.title || r.identifier, r.error || t("notFound"));
    return li;
  }));
  failures.hidden = failed.length === 0;
  $("reveal").hidden = !savedItemId;
  show("done");
  $("close").focus();
}

function sendMessage(message) {
  return new Promise((resolve) => {
    try {
      const pending = browserAPI.runtime.sendMessage(message, resolve);
      if (pending?.then) pending.then(resolve, () => resolve(null));
    } catch { resolve(null); }
  });
}

function finish(status, title, group, pdf, linkedCount = 0) {
  const duplicate = status === "duplicate";
  $("done-symbol").dataset.kind = duplicate ? "info" : "ok";
  $("done-title").textContent = duplicate ? t("alreadyInLibrary") : status === "pdf" ? t("handedToFolio") : t("saved");
  const where = group ? t("groupQuoted", group) : t("theLibrary");
  const parts = [duplicate ? (group ? t("addedTo", where) : "") : t("titleSavedTo", title, where)];
  if (status === "pdf") parts.push(t("folioRetrievesMetadata"));
  if (linkedCount) parts.push(t("linkedAdding", linkedCount));
  $("done-detail").textContent = parts.filter(Boolean).join("");
  $("failures").hidden = true;
  const pdfStatus = $("pdf-status");
  pdfStatus.hidden = !pdf;
  if (pdf) {
    pdfStatus.className = "card pdf-status pending";
    pdfStatus.textContent = t("downloadingPDFBackground");
    Promise.resolve(pdf).then((reply) => {
      const ok = reply?.ok && reply?.data?.status !== "failed";
      pdfStatus.className = `card pdf-status ${ok ? "ok" : "failed"}`;
      pdfStatus.textContent = ok
        ? reply.data?.status === "duplicate" ? t("pdfAlreadyInLibrary") : t("pdfAttached")
        : t("pdfNotSaved", reply?.error || t("downloadFailed"));
    });
  }
  $("reveal").hidden = !savedItemId && !preview;
  show("done");
  $("close").focus();
}

/** Opens Folio through its URL scheme in the current tab, which stays where it is (no blank tab), and goes on as soon as it
 *  answers. */
async function launchFolio() {
  $("loading-text").textContent = t("waitingForFolio");
  show("loading");
  if (!preview) browserAPI.tabs.update(tab?.id, { url: "folio://open" })?.catch?.(() => {});
  for (let second = 0; second < 20; second += 1) {
    await new Promise((resolve) => setTimeout(resolve, 1000));
    if (!preview && (await folioRequest("/ping", { timeout: 2000 }).catch(() => null))?.ok) return start();
  }
  show("offline");
}

async function reveal() {
  if (!savedItemId || preview) return window.close();
  const response = await folioRequest(`/reveal?item=${encodeURIComponent(savedItemId)}`, { method: "POST" }).catch(() => null);
  if (!response?.ok) browserAPI.tabs.update(tab?.id, { url: `folio://select?item=${encodeURIComponent(savedItemId)}` })?.catch?.(() => {});
  window.close();
}

async function start() {
  show("loading");
  $("loading-text").textContent = t("loadingPage");
  try {
    page = await readPage();
    render(await loadFolio());
  } catch (error) {
    show("offline");
  }
}

$("save").addEventListener("click", save);
$("cancel").addEventListener("click", () => window.close());
$("close").addEventListener("click", () => window.close());
$("retry").addEventListener("click", start);
$("launch").addEventListener("click", launchFolio);
$("tags").addEventListener("input", suggestTags);
for (const kind of LINKED) $(kind).addEventListener("change", () => toggleLinked(kind));
$("reveal").addEventListener("click", reveal);
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") window.close();
  // Return saves, but not the one that ends an input method's composition, nor on a button (another's click) or a choice.
  if (event.key === "Enter" && !event.isComposing && event.keyCode !== 229 && !$("form").hidden
      && !document.activeElement?.closest("button, select, input[type=checkbox]")) save();
});

// ---- Design preview: popup.html?preview=single|multi|web|offline|done|update shows each state without a browser
// (all of them, with their texts: BrowserExtensionTests/popup.html).
function previewPage() {
  if (params.get("preview") === "multi") {
    return {
      title: "Computer Vision and Pattern Recognition", isReference: false, url: "https://arxiv.org/list/cs.CV/recent",
      candidates: [
        { identifier: "2610.13947", kind: "arXiv", title: "Towards Physically Grounded Articulated 3D Assets: A Multi-Agent Pipeline and Benchmark" },
        { identifier: "2610.13944", kind: "arXiv", title: "InstantFusion: A Shared Latent Interface for Heterogeneous Image Generators" },
        { identifier: "2610.13941", kind: "arXiv", title: "Images Talk Back: Guiding MMDiTs by Suppressing Image-to-Text Feedback" },
        { identifier: "10.1109/TIP.2021.3122004", kind: "DOI", title: "Night-Time Scene Parsing With a Large Real Dataset" },
      ],
    };
  }
  if (params.get("preview") === "web") return { title: "The Bitter Lesson", type: "webpage", isReference: false, url: "http://www.incompleteideas.net/IncIdeas/BitterLesson.html" };
  return {
    title: "Night-Time Scene Parsing With a Large Real Dataset", authors: ["Tan, Xin", "Xu, Ke", "Cao, Ying"],
    date: "2021", venue: "IEEE Transactions on Image Processing", doi: "10.1109/TIP.2021.3122004", type: "journalArticle",
    pdfUrl: "https://example.org/paper.pdf", isReference: true, url: "https://ieeexplore.ieee.org/document/9591338",
  };
}

function previewCollections() {
  return {
    groups: [{ id: "a", name: "2026美赛B题", depth: 0 }, { id: "b", name: "参考文献", depth: 1 }, { id: "c", name: "夜间场景", depth: 0 },
             { id: "d", name: "医学图像分割", depth: 0 }],
    currentGroupId: "c", tags: ["必读", "待复现", "Mamba"],
    ping: { library: "Folio", extensionVersion: params.get("preview") === "update" ? "9.9.9" : "1.0.0", apiVersion: 3 },
  };
}

async function previewLinked() {
  await new Promise((resolve) => setTimeout(resolve, 400));
  const work = (id, title, authors, year, venue, pdf, inLibrary = false) => ({ id, title, authors, year, venue, pdf, inLibrary });
  return { ok: true, status: 200, data: {
    references: [
      work("W1", "Deep Residual Learning for Image Recognition", "He et al.", 2016, "CVPR", true, true),
      work("W2", "Fully Convolutional Networks for Semantic Segmentation", "Long et al.", 2015, "CVPR", true),
      work("W3", "The Cityscapes Dataset for Semantic Urban Scene Understanding", "Cordts et al.", 2016, "CVPR", true),
      work("W4", "Image Quality Assessment: From Error Visibility to Structural Similarity", "Wang et al.", 2004, "IEEE Transactions on Image Processing", false),
    ],
    related: [
      work("W5", "Dark Model Adaptation: Semantic Image Segmentation from Daytime to Nighttime", "Dai and Van Gool", 2018, "ITSC", true),
      work("W6", "Guided Curriculum Model Adaptation for Semantic Nighttime Image Segmentation", "Sakaridis et al.", 2019, "ICCV", true),
    ],
  } };
}

function previewPDF() {
  return new Promise((resolve) => setTimeout(() => resolve({ ok: false, error: t("pdfNeedsSignIn") }), 1200));
}

function previewBatch(chosen) {
  return { ok: true, data: { results: chosen.map((c, i) => ({ identifier: c.identifier, title: c.title,
    status: i === 0 ? "duplicate" : i === 3 ? "failed" : "created", itemId: "x", error: i === 3 ? "未找到" : "" })) } };
}

const previewState = params.get("preview");
if (preview && previewState === "offline") show("offline");
else if (preview && previewState === "done") {
  page = {};
  savedItemId = "x";
  finish("created", "Night-Time Scene Parsing With a Large Real Dataset", "夜间场景", previewPDF());
} else {
  start();
  // ?preview=linked: both lists open.
  if (preview && previewState === "linked") setTimeout(() => LINKED.forEach((kind) => { $(kind).checked = true; toggleLinked(kind); }), 50);
}
