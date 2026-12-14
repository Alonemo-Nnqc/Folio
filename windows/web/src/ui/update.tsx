import { useEffect, useState } from "react";
import { ArrowDown, RotateCw, X } from "lucide-react";
import { call, inHost, on } from "../rpc";
import { t } from "../i18n";
import { useStore } from "../store";

interface UpdateState { available?: string | null; downloaded: boolean; downloading: boolean; progress?: number | null }

/** The update waiting for the user: a flat, quiet row at the foot of the sidebar, there only while an update is found —
 *  a tinted fill instead of a card and shadow, the version in plain words and one small capsule that says what a click
 *  does (as on the Mac since 1.5). It downloads the update (unless done already) and offers to restart. */
export function UpdateButton({ corner, hidden }: { corner?: boolean; hidden?: boolean } = {}) {
  const [state, setState] = useState<UpdateState | null>(null);
  useEffect(() => {
    if (inHost) call<UpdateState>("update.state").then(setState).catch(() => {});
    return on("update", setState);
  }, []);
  const [dismissed, setDismissed] = useState<string | null>(null);
  if (!state?.available || hidden || (corner && dismissed === state.available)) return null;
  const progress = state.downloading && state.progress != null ? Math.max(0, Math.min(1, state.progress)) : null;
  const detail = state.downloading ? (progress != null ? t("正在下载 %lld%%", Math.floor(progress * 100)) : t("正在下载…"))
    : state.downloaded ? t("已下载") : t("新版本可用");
  const tip = state.downloading ? t("正在下载 Folio %@…", state.available) : state.downloaded ? t("Folio %@ 已下载，点按重新启动并安装", state.available) : t("Folio %@ 可供更新", state.available);
  const button = (
    <button className="update-row" title={tip} disabled={state.downloading} onClick={() => call("update.install")}>
      {state.downloading ? (progress != null ? <ProgressRing value={progress} /> : <span className="spinner small" />) : state.downloaded ? <RefreshCwIcon /> : <ArrowDown size={12} strokeWidth={2.4} className="icon" />}
      <span className="text">
        <span className="title tabular">Folio {state.available}</span>
        <span className="detail">{detail}</span>
      </span>
      {!state.downloading && <span className="action">{state.downloaded ? t("重启") : t("更新")}</span>}
    </button>
  );
  if (!corner) return button;
  return (
    <div className="update-corner">
      {button}
      <button className="update-dismiss" title={t("关闭")} onClick={() => setDismissed(state.available!)}><X size={10} strokeWidth={3} /></button>
    </div>
  );
}

/** The same button at the window's lower left where no sidebar shows it: the library's is hidden, or a paper or document is
 *  in front (as on the Mac). Its × puts it away. */
export function UpdateCorner() {
  const inSidebar = useStore((s) => s.activeTab === "library" && !!s.settings.sidebarVisible);
  return <UpdateButton corner hidden={inSidebar} />;
}

/** The download so far, as a ring in the place of the arrow: the same grey circle, filled round in the secondary colour. */
function ProgressRing({ value }: { value: number }) {
  const r = 8, c = 2 * Math.PI * r;
  return (
    <svg className="icon ring" viewBox="0 0 22 22" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.floor(value * 100)}>
      <circle cx="11" cy="11" r={r} className="track" />
      <circle cx="11" cy="11" r={r} className="fill" strokeDasharray={c} strokeDashoffset={c * (1 - value)} />
    </svg>
  );
}

function RefreshCwIcon() { return <RotateCw size={12} strokeWidth={2.4} className="icon" />; }
