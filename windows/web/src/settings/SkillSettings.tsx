// 设置 ▸ 智能体 ▸ 技能 (CHAT-19), as on the Mac (SkillSettings.swift): one row and one switch for each pack — Folio's
// reading skills, and what the user added from a repository or a folder. The skills in a pack, each with its own switch,
// are in a sheet; skills are added from a repository's address or a folder.
import { useEffect, useRef, useState } from "react";
import { Info } from "lucide-react";
import { ACTION_HINTS } from "../chat/ChatPanel";
import { call, droppedPaths } from "../rpc";
import { t } from "../i18n";
import { getState, setSetting, useStore } from "../store";
import { Switch } from "../ui/controls";
import { confirm, openSheet, Sheet } from "../ui/sheet";
import { openMenu } from "../ui/menu";
import { Card, Header, Note, Row } from "./parts";

interface Skill { id: string; name: string; description: string }
interface Pack { id: string; title: string; link?: string | null; repository?: string | null; home?: string | null; skills: Skill[] }
interface State { builtIn: { id: string; name: string }[]; packs: Pack[] }
interface Found extends Skill { hasPrograms: boolean; isThere: boolean }

let state: State | null = null;
const listeners = new Set<(s: State) => void>();
function publish(next: State) { state = next; listeners.forEach((f) => f(next)); }
const load = () => call<State>("chat.skills").then(publish);

function useSkills() {
  const [now, setNow] = useState(state);
  useEffect(() => { listeners.add(setNow); load(); return () => { listeners.delete(setNow); }; }, []);
  return now;
}

/** On: the skills go to the agents (and their quick actions show). */
function setSkills(ids: string[], on: boolean) {
  const off = new Set(String(getState().settings.chatDisabledSkills ?? "").split(",").filter(Boolean));
  for (const id of ids) on ? off.delete(id) : off.add(id);
  setSetting("chatDisabledSkills", [...off].sort().join(","));
}

const useOff = () => new Set(String(useStore((x) => x.settings.chatDisabledSkills) ?? "").split(",").filter(Boolean));

async function removePack(pack: Pack) {
  if (!(await confirm(t("移除“%@”？", pack.title), t("其中的 %lld 个技能会从 Folio 中删除。原来的仓库或文件夹不受影响", pack.skills.length), t("移除")))) return false;
  publish(await call<State>("chat.removeSkillPack", { id: pack.id }));
  setSkills(pack.skills.map((k) => k.id), true);
  return true;
}

export function SkillSettings() {
  const skills = useSkills();
  const off = useOff();
  useEffect(() => {
    const preview = new URLSearchParams(location.hash.split("?")[1] ?? "").get("skills");
    if (preview === "add") openSheet((close) => <AddSkills close={close} />);
    if (preview === "folio") openSheet((close) => <PackSheet packId={null} close={close} />);
  }, []);
  const row = (key: string, title: string, detail: string, ids: string[], packId: string | null, pack?: Pack) => {
    const on = ids.filter((id) => !off.has(id)).length;
    return (
      <div key={key} onContextMenu={pack ? (e) => { e.preventDefault(); openMenu([{ label: t("移除…"), action: () => removePack(pack) }], e.clientX, e.clientY); } : undefined}>
        <Row title={title} detail={<span className="one-line" title={detail}>{detail}</span>}>
          {/* Nothing to count in a single skill. */}
          {ids.length > 1 && <span className="count">{on === ids.length || on === 0 ? t("%lld 个", ids.length) : t("%lld/%lld 个", on, ids.length)}</span>}
          <button className="btn plain icon-only" title={t("查看其中的技能")} aria-label={t("查看其中的技能")} onClick={() => openSheet((close) => <PackSheet packId={packId} close={close} />)}><Info size={15} strokeWidth={1.7} /></button>
          <Switch on={on > 0} title={title} onChange={(v) => setSkills(ids, v)} />
        </Row>
      </div>
    );
  };
  return (
    <>
      <Header>{t("技能")}</Header>
      <Card>
        {row("folio", t("Folio 阅读技能"), t("精读讲解、框架图导览、公式推导等"), skills?.builtIn.map((k) => k.id) ?? [], null)}
        {skills?.packs.map((p) => row(p.id, p.title, p.skills.length === 1 ? p.skills[0].description : p.skills.map((k) => k.name).join(t("、")), p.skills.map((k) => k.id), p.id, p))}
        <Row title={<span className="secondary">{t("添加自己的技能")}</span>}>
          <button className="btn" onClick={() => openSheet((close) => <AddSkills close={close} />)}>{t("添加…")}</button>
        </Row>
      </Card>
      <Note>{t("技能教智能体怎样完成一类任务，Folio 对话中的所有智能体都能用。智能体会在合适的时候自己使用，也可以在对话中输入 / 选择。改动从新对话起生效")}</Note>
    </>
  );
}

/** The skills of one pack (null: Folio's own). */
function PackSheet({ packId, close }: { packId: string | null; close: () => void }) {
  const skills = useSkills();
  const off = useOff();
  const [update, setUpdate] = useState<{ busy?: boolean; text?: string; error?: string }>({});
  const pack = packId ? skills?.packs.find((p) => p.id === packId) : undefined;
  const toggle = (id: string, name: string, detail: string) => (
    <Row key={id} title={name} detail={detail ? <span className="two-lines" title={detail}>{detail}</span> : undefined}>
      <Switch on={!off.has(id)} title={name} onChange={(v) => setSkills([id], v)} />
    </Row>
  );
  const refresh = async () => {
    if (!pack) return;
    setUpdate({ busy: true });
    type Result = { text?: string; error?: string; state?: State } | null;
    const r: Result = await call<Result>("chat.updateSkillPack", { id: pack.id }).catch((e) => ({ error: String(e?.message ?? e) }));
    if (r?.state) publish(r.state);
    setUpdate({ text: r?.text, error: r?.error });
  };
  return (
    <Sheet className="settings skill-pack" width={520} onEscape={close}>
      <div className="skill-pack-head">
        {pack ? <>
          <h2>{pack.title}</h2>
          {pack.home ? <button className="link-button" onClick={() => call("shell.open", { target: pack.home })}>{pack.repository}</button>
            : <div className="detail">{t("从这台电脑添加")}</div>}
        </> : <>
          <h2>{t("Folio 阅读技能")}</h2>
          <div className="detail">{t("关掉的技能不再交给智能体，也不出现在快捷动作里")}</div>
        </>}
      </div>
      <div className="body">
        <div className="set-card">
          {pack ? pack.skills.map((k) => toggle(k.id, k.name, k.description))
            : skills?.builtIn.map((k) => toggle(k.id, k.name, ACTION_HINTS[k.id] ? t(ACTION_HINTS[k.id]) : ""))}
        </div>
      </div>
      <div className="actions">
        {pack && <>
          <button className="btn" onClick={async () => { if (await removePack(pack)) close(); }}>{t("移除…")}</button>
          {pack.link ? <button className="btn" disabled={update.busy} title={t("从仓库重新获取这些技能")} onClick={refresh}>{t("更新")}</button>
            : pack.skills[0] && <button className="btn" onClick={() => call("chat.revealSkill", { id: pack.skills[0].id })}>{t("在资源管理器中显示")}</button>}
          {update.busy && <span className="spinner" />}
          {update.text && <span className="secondary ellipsis">{update.text}</span>}
          {update.error && <span className="status-bad ellipsis" title={update.error}>{update.error}</span>}
        </>}
        <span className="left" />
        <button className="btn primary" onClick={close}>{t("完成")}</button>
      </div>
    </Sheet>
  );
}

/** Adds skills: a repository's address (the skills in it are then shown to choose from), or folders on this computer. */
function AddSkills({ close }: { close: () => void }) {
  const [address, setAddress] = useState(() => new URLSearchParams(location.hash.split("?")[1] ?? "").get("skillLink") ?? "");
  const [found, setFound] = useState<{ token: string; title: string; skills: Found[] } | null>(null);
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [problem, setProblem] = useState("");
  const [searching, setSearching] = useState<string | null>(null);
  const [dropping, setDropping] = useState(false);
  const live = useRef({ token: null as string | null, found: null as string | null });
  // Closed or gone back: the download and what came of it go.
  useEffect(() => () => {
    if (live.current.token) call("chat.discardFetch", { token: live.current.token });
    if (live.current.found) call("chat.discardFetch", { token: live.current.found });
  }, []);
  useEffect(() => { if (address && new URLSearchParams(location.hash.split("?")[1] ?? "").get("skillLink")) find(); }, []);

  const find = async () => {
    if (searching || !address.trim()) return;
    const token = crypto.randomUUID();
    live.current.token = token;
    setProblem("");
    setSearching(token);
    const r = await call<{ title: string; skills: Found[]; error?: string } | null>("chat.fetchSkills", { token, address: address.trim() }).catch((e) => ({ error: String(e?.message ?? e) } as any));
    if (live.current.token !== token) return;
    live.current.token = null;
    setSearching(null);
    if (!r) return;
    if (r.error) { setProblem(r.error); return; }
    live.current.found = token;
    // A few are meant as a whole; from a large collection the user picks.
    setChosen(new Set(r.skills.length <= 5 ? r.skills.map((k: Found) => k.id) : []));
    setFound({ token, title: r.title, skills: r.skills });
  };
  const addFolders = async (paths: string[]) => {
    if (!paths.length) return;
    setProblem("");
    const r = await call<{ error?: string; added: string[]; state: State }>("chat.addSkillFolders", { paths });
    publish(r.state);
    setSkills(r.added, true);
    if (r.error) setProblem(r.error); else close();
  };
  const chooseFolder = async () => {
    const folder = await call<string | null>("pick.folder");
    if (folder) addFolders([folder]);
  };
  const addFound = async () => {
    if (!found) return;
    const r = await call<{ error?: string; added?: string[]; state?: State }>("chat.addFoundSkills", { token: found.token, ids: [...chosen] });
    if (r.error) { setProblem(r.error); return; }
    live.current.found = null;
    if (r.state) publish(r.state);
    setSkills(r.added ?? [], true);
    close();
  };
  const cancel = () => {
    if (live.current.token) call("chat.discardFetch", { token: live.current.token });
    live.current.token = null;
    close();
  };

  if (found) {
    const all = chosen.size === found.skills.length;
    const programs = found.skills.some((k) => chosen.has(k.id) && k.hasPrograms);
    return (
      <Sheet className="settings add-skills" width={520} onEscape={cancel}>
        <div className="add-skills-head">
          <div><h2>{found.title}</h2><div className="detail">{t("找到 %lld 个技能", found.skills.length)}</div></div>
          {found.skills.length > 1 && <button className="link-button" onClick={() => setChosen(all ? new Set() : new Set(found.skills.map((k) => k.id)))}>{all ? t("全不选") : t("全选")}</button>}
        </div>
        <div className="set-card found-skills body">
          {found.skills.map((k) => (
            <label key={k.id} className="found-skill">
              <input type="checkbox" checked={chosen.has(k.id)} onChange={() => setChosen((was) => { const next = new Set(was); next.has(k.id) ? next.delete(k.id) : next.add(k.id); return next; })} />
              <span className="main">
                <span className="name">{k.name}{k.isThere && <span className="remark">{t("已添加，将替换")}</span>}{k.hasPrograms && <span className="remark">{t("含程序")}</span>}</span>
                {k.description && <span className="detail two-lines" title={k.description}>{k.description}</span>}
              </span>
            </label>
          ))}
        </div>
        {problem ? <div className="add-skills-note status-bad">{problem}</div>
          : <div className="add-skills-note">{programs ? t("所选技能带有程序，智能体可能会运行它们。只添加你信任的来源") : t("智能体会按技能的说明行事。只添加你信任的来源")}</div>}
        <div className="actions">
          <button className="btn left" onClick={() => { call("chat.discardFetch", { token: found.token }); live.current.found = null; setFound(null); setProblem(""); }}>{t("返回")}</button>
          <button className="btn" onClick={cancel}>{t("取消")}</button>
          <button className="btn primary" disabled={chosen.size === 0} onClick={addFound}>{chosen.size ? t("添加 %lld 个", chosen.size) : t("添加")}</button>
        </div>
      </Sheet>
    );
  }
  return (
    <Sheet className="settings add-skills" width={520} title={t("添加技能")} onEscape={cancel}>
      <div className="add-skills-part">
        <div className="label">{t("从仓库")}</div>
        <div className="add-skills-line">
          <input className="field" autoFocus value={address} placeholder="github.com/owner/repo" aria-label={t("仓库链接")} spellCheck={false} disabled={!!searching}
            onChange={(e) => { setAddress(e.target.value); setProblem(""); }}
            onKeyDown={(e) => { if (e.key === "Enter") find(); e.stopPropagation(); if (e.key === "Escape") cancel(); }} />
          {searching && <span className="spinner" />}
        </div>
        {problem ? <div className="detail status-bad">{problem}</div>
          : <div className="detail">{searching ? t("正在下载仓库…") : t("粘贴 GitHub、GitLab 等仓库的链接，也可以是其中某个技能文件夹的链接")}</div>}
      </div>
      <div className="add-skills-part">
        <div className="label">{t("从这台电脑")}</div>
        <div className={`skill-drop${dropping ? " on" : ""}`}
          onDragOver={(e) => { e.preventDefault(); setDropping(true); }} onDragLeave={() => setDropping(false)}
          onDrop={async (e) => { e.preventDefault(); setDropping(false); addFolders(await droppedPaths(e.dataTransfer.files)); }}>
          <span className="detail">{t("把含有 SKILL.md 的文件夹拖到这里，或者放着几个这种文件夹的文件夹")}</span>
          <button className="btn" onClick={chooseFolder}>{t("选择文件夹…")}</button>
        </div>
      </div>
      <div className="actions">
        <button className="btn" onClick={cancel}>{t("取消")}</button>
        <button className="btn primary" disabled={!!searching || !address.trim()} onClick={find}>{t("查找技能")}</button>
      </div>
    </Sheet>
  );
}
