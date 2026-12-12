// 设置 ▸ AI ▸ 阅读对话 (CHAT-14): the same choices as the macOS section.
import { useEffect, useState } from "react";
import { CheckCircle2, ChevronDown, Trash2 } from "lucide-react";
import { ACTION_HINTS } from "../chat/ChatPanel";
import { call } from "../rpc";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { Select, Switch } from "../ui/controls";
import { confirm } from "../ui/sheet";
import { openMenuAt } from "../ui/menu";
import { ServiceLogo } from "../ui/serviceLogo";
import { Card, Header, Note, Row } from "./parts";

interface AgentInfo { id: string; serviceId: string; name: string }
interface Adapter { installed: boolean; name: string; version: string; repository: string; license: string }

export function ChatSettings() {
  const s = useStore((x) => x.settings);
  const [agents, setAgents] = useState<AgentInfo[]>([]);
  const [adapter, setAdapter] = useState<Adapter | null>(null);
  const [adapterState, setAdapterState] = useState<"idle" | "installing" | { error: string }>("idle");

  useEffect(() => {
    call<{ agents: AgentInfo[] }>("chat.agents", { all: true }).then((r) => setAgents(r.agents)).catch(() => {});
    call<Adapter>("chat.adapter", { action: "status" }).then(setAdapter).catch(() => {});
  }, []);

  const installAmp = async () => {
    if (!adapter) return;
    const ok = await confirm(t("下载 Amp 的 ACP 组件？"),
      t("从 %@ 下载 %@ %@（%@，约 20 MB），校验后放在 Folio 的支持文件夹中。没有它，Amp 只能一问一答。", adapter.repository, adapter.name, adapter.version, adapter.license),
      t("下载"));
    if (!ok) return;
    setAdapterState("installing");
    try { setAdapter(await call<Adapter>("chat.adapter", { action: "install" })); setAdapterState("idle"); }
    catch (e: any) { setAdapterState({ error: String(e?.message ?? e) }); }
  };
  const removeAmp = async () => setAdapter(await call<Adapter>("chat.adapter", { action: "remove" }));
  // 技能 (CHAT-19): Folio's skills with a switch each, and the user's own, imported into Folio.
  const [skillState, setSkillState] = useState<{ builtIn: { id: string; name: string }[]; own: { id: string; name: string; description: string }[] } | null>(null);
  const [skillError, setSkillError] = useState("");
  useEffect(() => { call<typeof skillState>("chat.skills").then(setSkillState); }, []);
  const off = new Set(String(s.chatDisabledSkills ?? "").split(",").filter(Boolean));
  const toggleSkill = (id: string, on: boolean) => {
    const next = new Set(off);
    if (on) next.delete(id); else next.add(id);
    setSetting("chatDisabledSkills", [...next].sort().join(","));
  };
  const importSkills = async () => {
    const folder = await call<string | null>("pick.folder");
    if (!folder) return;
    const result = await call<{ error?: string; state: typeof skillState }>("chat.importSkills", { path: folder });
    setSkillError(result.error ?? "");
    setSkillState(result.state);
  };

  const access = s.chatAccess ?? "full";
  const hidden = new Set(String(s.chatHiddenAgents ?? "").split(",").filter(Boolean));
  const chosen = agents.find((a) => a.id === (s.chatAgent ?? ""));
  const agentMenu = (el: Element) => openMenuAt(el, [
    { label: t("上次使用的"), checked: !chosen, action: () => setSetting("chatAgent", "") },
    { kind: "separator" },
    ...agents.map((a) => ({ label: a.name, icon: <ServiceLogo id={a.serviceId} size={16} />, checked: a.id === chosen?.id, action: () => setSetting("chatAgent", a.id) })),
  ]);
  const showAmp = agents.some((a) => a.id === "amp") || adapter?.installed;
  return (
    <>
      <Header>{t("阅读对话")}</Header>
      <Card>
        <Row title={t("新对话使用的智能体")}>
          {/* A menu, not a <select>: each agent shows its official logo. */}
          <button className="select icon-select" onClick={(e) => agentMenu(e.currentTarget)}>
            {chosen && <ServiceLogo id={chosen.serviceId} size={15} />}<span>{chosen?.name ?? t("上次使用的")}</span><ChevronDown size={12} />
          </button>
        </Row>
        <Row title={t("权限")} detail={access === "readOnly" ? t("智能体可以阅读和检索；写文件、运行命令、修改文献库前都会先询问")
          : access === "followAgent" ? t("按各智能体自己的权限设置运行，可能不经询问就修改文件") : t("智能体可以直接写文件、运行命令、修改文献库，不再逐项询问")}>
          <Select value={access} options={[{ value: "full", label: t("完全权限") }, { value: "readOnly", label: t("只读") }, { value: "followAgent", label: t("跟随智能体自身的设置") }]}
            onChange={(v) => setSetting("chatAccess", v)} />
        </Row>
        <Row title={t("回答语言")}>
          <Select value={s.chatLanguage ?? ""} options={[{ value: "", label: t("跟随提问") }, { value: "zh-Hans", label: "中文" }, { value: "en", label: "English" }]}
            onChange={(v) => setSetting("chatLanguage", v)} />
        </Row>
        {showAmp && adapter && (
          <Row title={t("Amp 对话组件")} detail={typeof adapterState === "object" ? <span className="status-bad">{adapterState.error}</span> : undefined}>
            {adapterState === "installing" ? <><span className="spinner" /><span className="secondary">{t("正在下载…")}</span></>
              : adapter.installed ? <><span className="status-ok"><CheckCircle2 size={12} /> {t("已安装")}</span><button className="btn" onClick={removeAmp}>{t("移除")}</button></>
              : <button className="btn" onClick={installAmp}>{typeof adapterState === "object" ? t("重试") : t("下载组件…")}</button>}
          </Row>
        )}
      </Card>
      <Note>{t("在阅读器右侧栏的\"对话\"中使用本机的智能体讨论论文。对话不会改动智能体的全局配置")}</Note>
      <Header>{t("技能")}</Header>
      <Card>
        {skillState?.builtIn.map((k) => (
          <Row key={k.id} title={k.name} detail={ACTION_HINTS[k.id] ? t(ACTION_HINTS[k.id]) : undefined}>
            <Switch on={!off.has(k.id)} onChange={(v) => toggleSkill(k.id, v)} />
          </Row>
        ))}
        {skillState?.own.map((k) => (
          <Row key={k.id} title={<>{k.name} <span className="skill-badge">{t("自己的")}</span></>} detail={k.description || undefined}>
            <button className="btn icon-only" title={t("移除这个技能")} onClick={async () => setSkillState(await call("chat.removeSkill", { id: k.id }))}><Trash2 size={13} /></button>
            <Switch on={!off.has(k.id)} onChange={(v) => toggleSkill(k.id, v)} />
          </Row>
        ))}
        {/* The buttons alone (as on the Mac): what skills are is said under the card. */}
        <div className="set-row">
          <div className="main">{skillError && <div className="detail"><span className="status-bad">{skillError}</span></div>}</div>
          <button className="btn" onClick={() => call("chat.revealSkills")}>{t("在资源管理器中显示")}</button>
          <button className="btn" onClick={importSkills}>{t("导入技能…")}</button>
        </div>
      </Card>
      <Note>{t("Folio 自带的技能教智能体怎样帮你读懂论文；关掉的技能不再交给智能体，也不出现在快捷动作里。也可以导入自己的技能：一个含有 SKILL.md 的文件夹（或一组这样的文件夹）")}</Note>
      {agents.length > 0 && <>
        <Header>{t("对话中提供的智能体")}</Header>
        <Card>
          {agents.map((a) => (
            <Row key={a.id} title={<span className="agent-title"><ServiceLogo id={a.serviceId} size={18} />{a.name}</span>}>
              <Switch on={!hidden.has(a.id)} onChange={(on) => {
                const next = new Set(hidden);
                if (on) next.delete(a.id); else next.add(a.id);
                setSetting("chatHiddenAgents", [...next].join(","));
              }} />
            </Row>
          ))}
        </Card>
        <Note>{t("关掉的智能体不出现在对话的选择框中；都关掉时提供全部")}</Note>
      </>}
    </>
  );
}
