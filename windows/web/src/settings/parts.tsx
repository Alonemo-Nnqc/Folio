import type { ReactNode } from "react";

export const Header = ({ children, action }: { children: ReactNode; action?: ReactNode }) => <div className="set-header">{children}{action}</div>;
export const Card = ({ children }: { children: ReactNode }) => <div className="set-card">{children}</div>;
export const Note = ({ children }: { children: ReactNode }) => <div className="set-note">{children}</div>;
export function Row({ title, detail, children, stack }: { title: ReactNode; detail?: ReactNode; children?: ReactNode; stack?: boolean }) {
  return (
    <div className={`set-row${stack ? " stack" : ""}`}>
      <div className="main"><div>{title}</div>{detail && <div className="detail">{detail}</div>}</div>
      {children && <div className="ctl">{children}</div>}
    </div>
  );
}

/** A state: a dot and a word (Mac: StatusDot). Green on, orange wants attention, grey off, blue news. */
export const StatusDot = ({ tone, children }: { tone: "positive" | "attention" | "neutral" | "info"; children: ReactNode }) =>
  <span className={`status-dot ${tone}`}>{children}</span>;
