// 设置 ▸ AI ▸ 阅读对话 (CHAT-14): the same choices as the macOS section.
import { useEffect, useState } from "react";
import { CheckCircle2 } from "lucide-react";
import { call } from "../rpc";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { Select, Switch } from "../ui/controls";
import { confirm } from "../ui/sheet";
import { Card, Header, Note, Row } from "./parts";

interface AgentInfo { id: string; name: string }
interface Adapter { installed: boolean; name: string; version: string; repository: string; license: string }

export function ChatSettings() {
  const s = useStore((x) => x.settings);
  const [agents, setAgents] = useState<AgentInfo[]>([]);
  const [adapter, setAdapter] = useState<Adapter | null>(null);
  const [adapterState, setAdapterState] = useState<"idle" | "installing" | { error: string }>("idle");

  useEffect(() => {
    call<{ agents: AgentInfo[] }>("chat.agents").then((r) => setAgents(r.agents)).catch(() => {});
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
  const chooseSkills = async () => {
    const folder = await call<string | null>("pick.folder");
    if (folder) setSetting("chatSkillsFolder", folder);
  };

  const access = s.chatAccess ?? "readOnly";
  const skills: string = s.chatSkillsFolder ?? "";
  const showAmp = agents.some((a) => a.id === "amp") || adapter?.installed;
  return (
    <>
      <Header>{t("阅读对话")}</Header>
      <Card>
        <Row title={t("新对话使用的智能体")}>
          <Select value={s.chatAgent ?? ""} options={[{ value: "", label: t("上次使用的") }, ...agents.map((a) => ({ value: a.id, label: a.name }))]}
            onChange={(v) => setSetting("chatAgent", v)} />
        </Row>
        <Row title={t("权限")} detail={access === "readOnly" ? t("智能体可以阅读和检索；写文件、运行命令、修改文献库前都会先询问") : t("按各智能体自己的权限设置运行，可能不经询问就修改文件")}>
          <Select value={access} options={[{ value: "readOnly", label: t("只读（推荐）") }, { value: "followAgent", label: t("跟随智能体自身的设置") }]}
            onChange={(v) => setSetting("chatAccess", v)} />
        </Row>
        <Row title={t("新对话自动带上当前论文")}><Switch on={s.chatAttachPaper !== false} onChange={(v) => setSetting("chatAttachPaper", v)} /></Row>
        <Row title={t("回答语言")}>
          <Select value={s.chatLanguage ?? ""} options={[{ value: "", label: t("跟随提问") }, { value: "zh-Hans", label: "中文" }, { value: "en", label: "English" }]}
            onChange={(v) => setSetting("chatLanguage", v)} />
        </Row>
        <Row title={t("自定义技能")} detail={<span title={t("一个包含若干技能文件夹（各有 SKILL.md）的文件夹，会复制到每个对话中")}>
            {skills ? <span className="mono selectable">{skills}</span> : t("未设置")}</span>}>
          {skills && <button className="btn" onClick={() => setSetting("chatSkillsFolder", "")}>{t("清除")}</button>}
          <button className="btn" onClick={chooseSkills}>{t("选择…")}</button>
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
    </>
  );
}
