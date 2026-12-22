import { Component, type ReactNode } from "react";
import { t } from "../i18n";

/** A mistake in what is shown inside does not take the rest of the window with it (React takes down everything otherwise):
 *  says so, and shows it anew when asked to. */
export class Guard extends Component<{ children: ReactNode; visible?: boolean }, { error: Error | null }> {
  state: { error: Error | null } = { error: null };
  static getDerivedStateFromError(error: Error) { return { error }; }
  componentDidCatch(error: Error) { console.error(error); }
  render() {
    const { error } = this.state;
    if (!error) return this.props.children;
    return (
      <div className="failed-view" role="alert" style={this.props.visible === false ? { display: "none" } : undefined}>
        <div className="big">{t("这里出错了")}</div>
        <div className="why">{String(error.message || error)}</div>
        <div className="buttons">
          <button className="btn" onClick={() => location.reload()}>{t("重新载入窗口")}</button>
          <button className="btn primary" onClick={() => this.setState({ error: null })}>{t("再试一次")}</button>
        </div>
      </div>
    );
  }
}
