import { createRoot } from "react-dom/client";
import { call, inHost, setMock } from "./rpc";
import { boot, useStore } from "./store";
import { DetachedApp, MainApp } from "./App";
import { SettingsApp } from "./settings/SettingsApp";
import { Onboarding } from "./onboarding/Onboarding";
import { installEditMenu } from "./ui/editMenu";
import { Guard } from "./ui/guard";
import { MenuHost } from "./ui/menu";
import { SheetHost } from "./ui/sheet";
import { ToastHost } from "./ui/toast";

function Root({ route }: { route: string }) {
  const state = useStore((s) => s.windowState);
  return (
    <>
      <Guard>
        {route === "main" && <MainApp />}
        {route === "tab" && <DetachedApp />}
        {route === "settings" && <SettingsApp />}
        {route === "onboarding" && <Onboarding />}
      </Guard>
      {state === "normal" && route !== "onboarding" && <div className="top-resize" onPointerDown={(e) => { if (e.button === 0) { e.preventDefault(); call("window.resize", { edge: "top" }); } }} />}
      <Guard><MenuHost /></Guard>
      <Guard><SheetHost /></Guard>
      <ToastHost />
    </>
  );
}

async function start() {
  const route = location.hash.replace("#", "").split("?")[0] || "main";
  if (!inHost) setMock((await import("./mock")).mockCall);
  await boot(route);
  installEditMenu();
  createRoot(document.getElementById("root")!).render(<Root route={route} />);
  requestAnimationFrame(() => call("app.ready"));
}

start();
