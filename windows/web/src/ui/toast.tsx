import { useEffect, useState } from "react";
import { X } from "lucide-react";
import { call } from "../rpc";
import { setState, useStore, type Toast } from "../store";
import { namedIcon } from "./icons";

/** How long the toast takes to sink away (styles.css `toast-out`), and a little more. */
const LEAVE_MS = 320;

export function ToastHost() {
  const toast = useStore((s) => s.toast);
  // The last toast shown: kept while it sinks below the window's edge after the store has let it go (taken out at once,
  // it simply vanished), as the Mac's does.
  const [last, setLast] = useState<Toast | null>(toast);
  useEffect(() => {
    if (toast) setLast(toast);
  }, [toast]);
  useEffect(() => {
    if (!toast) return;
    const timer = setTimeout(() => setState({ toast: null }), toast.actionTitle || toast.message.length > 30 ? 6000 : 3500);
    return () => clearTimeout(timer);
  }, [toast]);
  const shown = toast ?? last;
  const leaving = !toast && last !== null;
  useEffect(() => {
    // Gone after its animation; the timer too, should the animation never end (a hidden window, animations off).
    if (!leaving) return;
    const timer = setTimeout(() => setLast(null), LEAVE_MS + 200);
    return () => clearTimeout(timer);
  }, [leaving]);
  if (!shown) return null;
  return (
    <div className="toast-layer">
      <div className={`toast${leaving ? " leaving" : ""}`} key={shown.id}
        onAnimationEnd={(e) => { if (e.animationName === "toast-out") setLast(null); }}>
        {namedIcon(shown.icon, 15)}
        <span>{shown.message}</span>
        {shown.actionTitle && <button className="action" disabled={leaving} onClick={() => { call("toast.run", { id: shown.id }); setState({ toast: null }); }}>{shown.actionTitle}</button>}
        <button className="close" disabled={leaving} onClick={() => setState({ toast: null })}><X size={12} /></button>
      </div>
    </div>
  );
}
