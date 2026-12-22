import { useEffect, useState } from "react";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { Switch } from "../ui/controls";
import { Card, Header, Note, Row, StatusDot } from "./parts";

interface WordAddinStatus { registered: boolean; installed: boolean; path: string; version: string; problem?: string | null }
interface WordBridgeStatus { enabled: boolean; state: string; port: number; failureReason?: string | null; connected: boolean }
interface WordStatus { enabled: boolean; bridge: WordBridgeStatus; addin: WordAddinStatus }

/** 设置 ▸ Word: the add-in's registration, the local bridge Word's add-in connects to, and how to cite from Folio. */
export function WordPane() {
  const enabled = useStore((s) => s.settings.wordIntegrationEnabled !== false);
  const [status, setStatus] = useState<WordStatus | null>(null);
  const [busy, setBusy] = useState("");
  const [message, setMessage] = useState("");
  const load = () => call<WordStatus>("word.status").then(setStatus).catch(() => {});
  useEffect(() => {
    load();
    const offs = [
      on("word.status", (next: WordStatus) => setStatus(next)),
      on("word.bridge", () => { load(); }),
      on("settings", () => { load(); }),
    ];
    return () => offs.forEach((off) => off());
  }, []);

  const register = async () => {
    setBusy("install"); setMessage("");
    try {
      const addin = await call<WordAddinStatus>("word.addin.install");
      setStatus((current) => current ? { ...current, addin } : current);
      setMessage(addin?.registered ? t("Word 加载项已注册。重新启动 Word 后生效。") : (addin?.problem ?? t("注册 Word 加载项失败")));
      load();
    } catch (e: any) { setMessage(e?.message ?? t("注册 Word 加载项失败")); }
    setBusy("");
  };
  const unregister = async () => {
    setBusy("uninstall"); setMessage("");
    try {
      const addin = await call<WordAddinStatus>("word.addin.uninstall");
      setStatus((current) => current ? { ...current, addin } : current);
      setMessage(t("已卸载 Word 加载项。重新启动 Word 后生效。"));
      load();
    } catch (e: any) { setMessage(e?.message ?? t("卸载 Word 加载项失败")); }
    setBusy("");
  };

  const bridge = status?.bridge;
  const addin = status?.addin;
  const bridgeTone = !enabled || !bridge || bridge.state === "stopped" ? "neutral" : bridge.state === "failed" ? "attention" : bridge.connected ? "positive" : "info";
  const bridgeText = !enabled || !bridge || bridge.state === "stopped" ? t("已关闭")
    : bridge.state === "failed" ? t("无法启动")
    : bridge.connected ? t("Word 已连接") : t("正在运行，等待 Word");
  const addinTone = !addin || !addin.installed ? "attention" : addin.registered ? "positive" : "attention";
  const addinText = !addin || !addin.installed ? t("未安装") : addin.registered ? t("已注册") : t("未注册");

  return (
    <>
      <Header>{t("Microsoft Word")}</Header>
      <Card>
        <Row title={t("启用 Word 集成")} detail={t("允许 Word 中的 Folio 加载项连接到 Folio，插入、编辑和刷新引用与参考文献")}>
          <Switch on={enabled} onChange={(v) => setSetting("wordIntegrationEnabled", v)} />
        </Row>
        <Row title={t("连接状态")} detail={bridge && enabled && bridge.state === "running" ? t("本机地址 127.0.0.1:%lld", bridge.port) : undefined}>
          <StatusDot tone={bridgeTone as any}>{bridgeText}</StatusDot>
        </Row>
        {enabled && bridge?.state === "failed" && bridge.failureReason && <Note>{bridge.failureReason}</Note>}
      </Card>

      <Header>{t("Word 加载项")}</Header>
      <Card>
        <Row title="Folio" detail={addin?.installed && addin.version ? t("版本 %@", addin.version) : (addin?.problem ?? undefined)}>
          <StatusDot tone={addinTone as any}>{addinText}</StatusDot>
        </Row>
        {addin?.installed && <Row title={t("位置")} detail={<span className="mono selectable">{addin.path}</span>} />}
        <Row title={t("注册到当前用户")} detail={t("无需管理员权限。注册或卸载后请重新启动 Word。")}>
          {addin?.registered
            ? <><button className="btn" disabled={!!busy} onClick={register}>{busy === "install" ? <span className="spinner" /> : null}{t("修复注册")}</button><button className="btn" disabled={!!busy} onClick={unregister}>{busy === "uninstall" ? <span className="spinner" /> : null}{t("卸载")}</button></>
            : <button className="btn primary" disabled={!!busy || !addin?.installed} onClick={register}>{busy === "install" ? <span className="spinner" /> : null}{t("注册加载项")}</button>}
        </Row>
      </Card>
      {addin && !addin.installed && <Note>{addin.problem ?? t("缺少 Word 加载项文件，请重新安装 Folio。")}</Note>}
      {message && <Note>{message}</Note>}

      <Header>{t("在 Word 中引用")}</Header>
      <Card>
        <Row title={t("插入或编辑引用")} detail={t("在 Word 的 Folio 选项卡中点击“插入/编辑引用”，在打开的选择器里搜索并选择文献")} />
        <Row title={t("快捷引用")} detail={t("在文献库选中文献，或在阅读器中打开论文时，按 ' 键即可插入到 Word 光标处")} />
        <Row title={t("拖拽到 Word")} detail={t("把文献列表中的条目拖到 Word 文档上，松开即可引用")} />
        <Row title={t("Word 文档")} detail={t("打开的 Word 文档会出现在侧栏的“Word 文档”分组中，点击可查看当前文档引用的文献")} />
        <Row title={t("刷新与参考文献")} detail={t("功能区可以切换引用样式、刷新全部引用，并在光标处插入参考文献列表")} />
      </Card>
      <Note>{t("引用样式可在设置 ▸ 通用 ▸ 默认引用样式中选择；每篇 Word 文档可以在 Folio 选项卡中单独切换样式。")}</Note>
      <Note>{t("本集成在引用插入、域代码与参考文献刷新思路上借鉴了 Zotero 的 Word 引用插件（Zotero Citation）。")}</Note>
    </>
  );
}
