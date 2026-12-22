# Folio 前端主题系统与 Web 开发环境

本文档记录 Folio for Windows 前端主题系统（Default / Minimal / Nord × 浅色 / 深色 / 跟随系统）的实际架构、开发与构建方法、测试结果和已知限制。内容以本仓库源码为准。

- 开发分支：`feature/frontend-themes`
- 官方基线：`upstream/main` = `bc01500`（Merge pull request #48，release/2.2.1）
- 远端：`upstream` → https://github.com/Alonemo-Nnqc/Folio.git

---

## 1. 实际前端架构

### 1.1 技术栈

| 部分 | 位置 | 技术 |
| --- | --- | --- |
| 主界面 | `windows/web/src` | React 18.3 + TypeScript 5.7，自研极简 store（`store.ts` + `useSyncExternalStore`），图标 `lucide-react` |
| 构建 | `windows/web/vite.config.ts` | Vite 6.0，`base: "./"`，产物输出到 `windows/src/Folio.Desktop/wwwroot` |
| 编辑器 / Markdown | `windows/web/src/notes` | CodeMirror 6、KaTeX、highlight.js |
| PDF 阅读器 | `windows/web/public/reader` | 官方 `pdfjs-dist`（`public/pdfjs`）+ 原生 `viewer.html / viewer.js / viewer.css`，在主界面里以 iframe 加载 |
| 共享聊天渲染 | `shared/agent-chat` | 工作区包 `@folio/agent-chat`（macOS / Windows 共用），带自己的 `--chat-*` 变量与样式 |
| 桌面外壳 | `windows/src/Folio.Desktop` | WinForms + WebView2，.NET 10，`net10.0-windows10.0.19041.0`，自包含（x64 / ARM64） |
| 核心逻辑 | `windows/src/Folio.Core` | 文献库、检索、引用、PDF 批注、翻译、AI、Zotero、设置（`AppSettings`） |
| CLI / MCP | `windows/src/Folio.Cli` | `folio-cli.exe`，随桌面应用一起发布 |
| 测试 | `windows/tests/Folio.Core.Tests`、`windows/web/scripts/*.test.mjs` | xUnit v3 / `node --test` |

前端只有**一套**页面和组件。主题是纯样式层：每套主题一个 CSS 文件，重新定义 `styles.css` 的语义化 Token；Default 没有独立样式文件，即官方原始 `styles.css`。

### 1.2 页面与路由（hash）

`main.tsx` 按 `location.hash` 渲染不同入口，全部共用同一套构建产物和样式：

| hash | 入口 |
| --- | --- |
| `#main`（或空） | `MainApp`：文献库主页、侧栏、列表、检查器、阅读器标签页 |
| `#tab` | `DetachedApp`：拖出标签页开的独立窗口 |
| `#settings` | `SettingsApp`：设置窗口 |
| `#onboarding` | `Onboarding`：欢迎向导 |

### 1.3 前端与桌面后端通信

- 传输：WebView2 消息通道 `window.chrome.webview`（`windows/web/src/rpc.ts`，C# 端 `Bridge.cs`）。外壳把前端产物挂到虚拟主机 `https://folio.ui/`，所以页面里没有 `http://` 后端，也不需要独立 Web 服务器。
- 页面 → 宿主：`{ id, method, params }`，宿主回 `{ id, result | error }`；宿主 → 页面：`{ event, data }`。
- 宿主 → 页面的事件例：`settings`（所有设置项）、`library`、`rows`、`reading`、`system.changed` 等。
- 设置相关：`settings.all` → `Api.AllSettings()`；`settings.set` → `AppSettings.SetRaw(key, value)` → 写 `settings.json` → `Changed` → `App.Broadcast("settings", AllSettings())` 广播到所有窗口（`Api.cs`）。
- 与主题相关的宿主方法：`window.theme`（`ApplyTheme(dark)`）、`window.caption`（标题栏按钮下方及半透明时的底色）、`window.translucency`（背景透明度 / Acrylic）。
- 桌面应用**单实例**：互斥量按 Windows 用户名命名（`Folio-{UserName}`），与设置文件路径无关；官方 Folio 正在运行时，任何同用户实例都会把参数转交给它并退出（`Program.cs`）。

### 1.4 原有浅色 / 深色实现

- 设置在 `%APPDATA%\Folio\settings.json`（可用 `FOLIO_SETTINGS` 环境变量覆盖，用于测试），键 `appearance`：`system`（默认） / `light` / `dark`。
- `store.ts` 的 `resolveDark()` 解析 `appearance`；`system` 时读 `matchMedia("(prefers-color-scheme: dark)")`。`applyTheme()` 把结果写到 `<html data-theme="light|dark">`，并调用 `window.theme` 通知外壳。
- 系统明暗变化通过 `matchMedia(...).addEventListener("change", …)` 与宿主事件 `system.changed` 触发 `applyTheme()`，界面自动跟随。
- CSS：`windows/web/src/styles.css` 在 `:root` 定义浅色 Token、在 `:root[data-theme="dark"]` 覆盖为深色 Token；`color-scheme` 同步设置。
- 设置窗口有一套**自己的 Token 前缀**（`.settings` 下的 `--settings-bg`、`--settings-sheet`、`--settings-page`、`--settings-sidebar`、`--panel`、`--row-line`、`--well`、`--ctl`、`--nav-on` 等），因此主题里对 `.settings` 单独覆盖了一次。
- 阅读器 iframe 是独立文档：`public/reader/viewer.css` 自带 `--bg / --sidebar / --text / --secondary / --accent / --separator / --hover / --selected / --segment / --tip` 等，`viewer.js` 收到 `{ cmd: "theme", dark }` 后设置它自己的 `data-theme`。
- 聊天记录（`@folio/agent-chat`）与图片画布（`figureCanvas.ts`）是脚本创建的独立 DOM，不继承 iframe 外的样式，主题属性由 `ChatPanel.tsx` / `figureCanvas.ts` 手动写到它们的宿主元素上。

### 1.5 样式组织

- `src/styles.css`：整个主界面与设置窗口的基础样式和全部默认 Token（`--accent`、`--text`、`--secondary`、`--tertiary`、`--window`、`--sidebar`、`--inspector`、`--content`、`--control`、`--separator`、`--hover`、`--pressed`、`--selected`、`--selected-sidebar`、`--glass*`、`--popup*`、`--sheet`、`--scrim`、`--card`、`--field*`、`--green / --orange / --red / --star / --ring-read`、`--r-control / --r-card / --r-panel`、`--font / --font-serif / --font-mono`、`--toolbar-h / --titlebar-h` 等）。
- `src/themes/`：主题系统（见第 6 节）。
- `public/reader/viewer.css`、`public/reader/skins.css`：阅读器页面样式与主题覆盖。
- `shared/agent-chat/src/*.css`（`--chat-*` 变量）及 `styles.css` 中 `.folio-figure-canvas`（`--fc-*` 变量）：聊天与图片画布的主题由 `themes/*.css` 覆写这些变量完成。
- 没有 CSS-in-JS、Tailwind、预处理器或全局 CSS 框架；没有并行样式系统。

### 1.6 WebView2 与普通浏览器的区别

| 项目 | WebView2（桌面应用） | 普通浏览器（Web 开发） |
| --- | --- | --- |
| 后端 | 真实 C# 宿主（`window.chrome.webview` 存在） | `mock.ts`（官方）+ `dev/mockExtension.ts`（本次新增，仅开发）动态加载 |
| 页面地址 | `https://folio.ui/index.html#main`（虚拟主机） | `http://localhost:5199/…`（Vite dev server） |
| 窗口标题栏 / 按钮 | C# 自绘，颜色由页面经 `window.caption` / `window.theme` 提供 | 无（浏览器自带外框） |
| 背景透明度 / Acrylic | 由 `window.translucency` 驱动 Win32 效果 | 不可用（`statics.translucency` 为 false） |
| 设置持久化 | `%APPDATA%\Folio\settings.json` | 内存 mock；仅主题 / 明暗可用 `localStorage["folio-dev-look"]` 跨刷新保留 |
| 设置窗口 / 阅读器 | 独立 WebView2 窗口 / 同页 iframe | 同页 `#settings` / 同页 iframe（示例 PDF） |
| 原生功能（文件对话框、外部程序、MCP、真实 AI / 翻译） | 可用 | 不可用或仅模拟 |

### 1.7 Mock 与真实功能的边界

- `src/mock.ts` 是官方原有的假数据（文献库、标签、设置、聊天记录等），本次**未修改业务数据**，只补了默认 `theme: "default"`。
- `src/dev/mockExtension.ts` 包在 `mock.ts` 外面，仅当**没有宿主**（`!inHost`）时才会被 `main.tsx` 动态导入（独立 chunk，生产包中不会被桌面应用加载）。它补上了：示例 PDF 阅读（`/__dev__/sample.pdf` → `dev/sample.pdf`）、文献列表的范围 / 搜索 / 排序、`/ ?theme=&mode=` 初始外观、`localStorage` 记住外观。
- 桌面应用里不会加载这两个模块，也不会请求示例 PDF（已核对生产产物）。Web 开发模式下 AI 对话、翻译、Zotero 导入、MCP、真实 PDF 解析等属于**模拟或仅界面**，不能替代桌面应用的验证。

### 1.8 Windows 桌面应用的构建、打包与更新

- 官方构建 / 测试命令见 `windows/README.md`；脚本见第 5 节。
- 打包：Inno Setup（`windows/installer/Folio.iss`），由 `.github/workflows/release.yml` 在推送 `vx.y.z` 标签后生成 `Folio-x.y.z-Windows-x64-Setup.exe` / `ARM64`。
- 更新：`windows/src/Folio.Desktop/Model/Updater.cs` 从 GitHub Releases 读取最新版本，下载本机架构的安装程序、校验 SHA-256，在「重启」或退出时静默安装。详见第 11 节。

---

## 2. Web 开发环境配置

### 2.1 要求

- Node.js 22+（本机实测 v25.2.1）
- pnpm（本机实测 12.11.2；可用 `corepack enable pnpm`）
- .NET 10 SDK（**仅编译桌面应用需要**；Web 前端不需要）
- 浏览器：Chromium / Edge 即可；系统 WebView2 Runtime 由 Windows 11 自带

### 2.2 依赖安装

```powershell
pnpm --dir windows/web install
```

说明：

- `windows/web/pnpm-workspace.yaml` 原先保留着占位符 `esbuild: set this to true or false`，pnpm 11+ 会因此报错中止；已改为 `esbuild: true`（官方注释本就要求如此）。
- 依赖版本全部沿用 `pnpm-lock.yaml`，未新增任何 npm 依赖。

### 2.3 本机环境记录

- Node `v25.2.1`、pnpm `12.11.2`（复用系统已有版本）
- `C:\Program Files\dotnet` 中只有运行时、没有 SDK；本次用微软官方 `dotnet-install` 脚本做了**用户级**安装（无需管理员），SDK 10.0.405 位于 `%LOCALAPPDATA%\Microsoft\dotnet`。`scripts/build-desktop.ps1` 会自动发现它；不需要时删除该目录即可还原，也可直接安装系统级 .NET 10 SDK。

### 2.4 便捷脚本（仓库根目录 `scripts/`）

| 脚本 | 作用 | 等价官方命令（在 `windows/` 下） |
| --- | --- | --- |
| `scripts/start-web.ps1` | 启动 Web 开发服务器（仅本机 `localhost:5199`）；缺 `node_modules` 时自动安装 | `pnpm --dir web dev` |
| `scripts/build-web.ps1` | 类型检查 + 复制 pdf.js + 生产构建到 `windows/src/Folio.Desktop/wwwroot` | `pnpm --dir web build` |
| `scripts/build-desktop.ps1` | 先构建 Web，再编译（或 `-Publish` 发布）桌面外壳；自动寻找带 SDK 的 dotnet | `dotnet build src/Folio.Desktop -p:Platform=x64` 等 |

脚本带 UTF-8 BOM，兼容 Windows PowerShell 5.1 与 PowerShell 7；不修改任何官方命令的行为。

### 2.5 Web 开发模式预览范围

启动后可预览（见第 12 节测试）：

- 文献库主页、左侧导航栏、文献列表（范围 / 搜索 / 排序 / 右键菜单）
- 文献详情检查器（信息、标注、笔记、对话）
- 设置窗口（通用 / 阅读 / Markdown / 文献库 / 翻译 / 智能体 / MCP；`#settings`）
- 搜索界面（命中与空结果）
- PDF 阅读器（打开 `dev/sample.pdf`，缩略图、高亮、文字层）
- AI 对话面板（`mock.ts` 的模拟对话）
- 弹窗 / 面板（打包导出、Zotero 导入）、笔记页、欢迎向导（`#onboarding`）

模拟范围以 `mock.ts` + `dev/mockExtension.ts` 实际返回为准；真实 AI 调用、翻译服务、MCP 服务、文件导入等依赖桌面宿主，Web 模式下不执行。

---

## 3. Web 前端启动命令及访问地址

```powershell
.\scripts\start-web.ps1
# 或
pnpm --dir windows/web dev
```

- 地址：<http://localhost:5199/>（Vite `server.port: 5199`、`strictPort: true`；未设置 `host`，默认只监听本机回环地址，不开放局域网 / 公网）
- 指定主题与明暗：`http://localhost:5199/?theme=minimal&mode=dark`
  - `theme`：`default` / `minimal` / `nord`
  - `mode`：`light` / `dark` / `system`
- 设置窗口：`http://localhost:5199/?theme=nord&mode=light#settings`
- 阅读器：在列表里**双击**一条文献（示例论文），或点击「阅读笔记 U-Net」打开 Markdown 笔记。
- 未带参数时：优先使用上次在设置里选过的外观（`localStorage["folio-dev-look"]`），否则 `default` + 系统明暗。
- 若显式传了 `scripts/start-web.ps1 -HostAddress 0.0.0.0` 才会对外监听（一般不需要）。

---

## 4. 前端生产构建命令

```powershell
.\scripts\build-web.ps1
# 或
pnpm --dir windows/web build
```

依次执行：

1. `tsc --noEmit` 类型检查
2. `node scripts/copy-pdfjs.mjs public` 复制 pdf.js 资源
3. `vite build` 打包到 `windows/src/Folio.Desktop/wwwroot/`（`emptyOutDir: true`）

产物要点：`base: "./"`（WebView2 虚拟主机用相对路径）；`assets/index-*.css` 包含 `styles.css` 与 `src/themes/*.css`；`reader/skins.css` 随 `public/` 原样复制；`mock.ts` / `mockExtension.ts` 只作为动态导入的独立 chunk 存在，桌面宿主下不会加载；示例 PDF `dev/sample.pdf` 不在产物中。构建时的大 chunk 警告是官方既有现象。

---

## 5. Windows 桌面应用构建方法

```powershell
# 开发构建：Web 前端 + 外壳（Debug）
.\scripts\build-desktop.ps1

# 只改了 C# 时跳过前端
.\scripts\build-desktop.ps1 -SkipWeb

# Release 发布（自包含目录 windows\publish，含 folio-cli.exe）
.\scripts\build-desktop.ps1 -Publish

# 指定版本号（与官方 -p:Version 一致）
.\scripts\build-desktop.ps1 -Publish -Version 2.2.1
```

脚本对应的官方命令（`windows/` 目录下）：

```powershell
dotnet test --project tests/Folio.Core.Tests          # 核心库测试
pnpm --dir web build                                   # 前端
dotnet build src/Folio.Desktop -p:Platform=x64         # 外壳（输出 bin\x64\Debug\net10.0-windows10.0.19041.0\win-x64\Folio.exe）
dotnet publish src/Folio.Desktop -c Release -r win-x64 -p:Platform=x64 -o publish
dotnet publish src/Folio.Cli -c Release -r win-x64 --self-contained -o publish
```

运行与注意：

- 直接运行 `windows\src\Folio.Desktop\bin\x64\Debug\net10.0-windows10.0.19041.0\win-x64\Folio.exe`（或 `windows\publish\Folio.exe`）。
- 所需 .NET 运行时已自包含；WebView2 Runtime 用系统的。
- 如果官方安装版 Folio 正在运行，同用户的构建实例会被单实例互斥转交给它（见 1.3）。测试构建前先退出官方 Folio（托盘图标 →「退出 Folio」），或用独立的 Windows 用户运行。
- 隔离测试可用环境变量：`FOLIO_SETTINGS=<设置文件路径>`、`FOLIO_LIBRARY=<文献库路径>`、`WEBVIEW2_USER_DATA_FOLDER=<配置目录>`（WebView2 官方支持的覆盖变量，优先于代码里指定的 `%APPDATA%\Folio\WebView2`）。
- 发布目录中的版本号默认取 `windows/Directory.Build.props` 的 `1.0.0`，正式发布流程会由标签传入 `-p:Version=x.y.z`（见第 11 节）。

---

## 6. 主题系统实际目录结构

```text
windows/web/src/
├── themes/
│   ├── index.ts          # 主题注册表：THEMES（id / 名称 / 预览卡颜色）、themeOf() 回退
│   ├── chooser.css       # 设置页主题卡片与标签样式
│   ├── minimal.css       # Minimal：浅色 + 深色 Token 与少量形状覆盖
│   └── nord.css          # Nord：浅色 + 深色 Token 与组件覆盖
├── settings/
│   └── AppearanceThemes.tsx  # ThemeChoice：外观卡片（真实控件，点击即 setSetting("theme", id)）
├── store.ts              # applyTheme()：data-skin / data-theme；setSetting 立即应用
├── ui/caption.ts         # ground()：读取 --cap-* 或回退到 Default 颜色
├── App.tsx / settings/SettingsApp.tsx / onboarding/Onboarding.tsx  # 标题栏颜色随主题
├── reader/ReaderTab.tsx / library/QuickLook.tsx                   # 向阅读器发送 { cmd:"theme", dark, skin }
├── chat/ChatPanel.tsx / chat/figureCanvas.ts                      # 给聊天记录、图片画布写 data-skin
└── styles.css            # 默认 Token（新增滚动条与 --accent-text），其余保持官方原样

windows/web/public/reader/
├── viewer.html           # 新增 <link rel="stylesheet" href="skins.css">
├── viewer.js             # case "theme" 同时设置 data-skin
├── viewer.css            # 滚动条改用 --scrollbar* Token（值不变）
└── skins.css             # 阅读器外围的 Minimal / Nord Token；PDF 纸面保持原色

windows/src/Folio.Core/Resources/Windows.xcstrings   # 新增 "主题"→Theme、"颜色模式"→Color Mode
windows/src/Folio.Desktop/Api/Api.cs                 # AllSettings() 增加 theme
windows/src/Folio.Desktop/HostWindow.cs              # Ground(dark)：按主题给出启动窗口底色

windows/web/src/dev/mockExtension.ts   # 仅开发的 Mock 扩展
windows/web/dev/                       # 示例 PDF 与其生成脚本（不进生产包）
windows/web/vite.config.ts             # 仅 serve 时提供 /__dev__/sample.pdf
scripts/                               # start-web.ps1 / build-web.ps1 / build-desktop.ps1
docs/theme-preview/                    # 主题截图（baseline 为改动前基准）
```

### 6.1 主题与显示模式两个独立维度

- 主题：`default` / `minimal` / `nord` → `<html data-skin="…">`
- 显示模式：`light` / `dark` / `system` → `<html data-theme="light|dark">`
- 六个实际组合：Default/Minimal/Nord × Light/Dark。`data-skin` 与 `data-theme` 互相独立；CSS 选择器形式为 `:root[data-skin="minimal"]`（浅色）与 `:root[data-skin="minimal"][data-theme="dark"]`（深色）。
- 阅读器文档、聊天记录宿主、图片画布宿主同样携带 `data-skin` + `data-theme`。

### 6.2 Token 分类对照

| 类别 | 项目中的变量（示例） |
| --- | --- |
| Background | `--window`、`--sidebar`、`--inspector`、`--content`、`--tabbar`、`--tab-active`；设置窗口 `--settings-*` |
| Surface | `--card`、`--popup`、`--sheet`、`--glass`、`--glass-border`、`--scrim`；设置窗口 `--panel` |
| Text | `--text`、`--secondary`、`--tertiary` |
| Border | `--separator`、`--separator-strong`、`--hairline`、`--field-border`、`--panel-edge`、`--row-line` |
| Accent | `--accent`、`--accent-text`（强调色上的文字）、`--accent-soft` |
| Interactive | `--hover`、`--pressed`、`--selected`、`--selected-sidebar`、`--ctl-hover`、`--nav-hover`、`--nav-on`；Focus 环由 `--accent` 派生（`color-mix`）；Disabled 用透明度 |
| Status | `--green`、`--orange`、`--red`、`--star`、`--ring-read` |
| Typography | `--font`、`--font-serif`、`--font-mono`（字号 / 行高 / 字重沿用官方固定刻度，未 Token 化，三套主题一致） |
| Spacing | 沿用官方固定间距（三套主题不改布局） |
| Radius | `--r-control`、`--r-card`、`--r-panel` |
| Shadow | `--popup-shadow`、`--glass-shadow`；个别组件在主题里有自己的覆盖 |
| Scrollbar | `--scrollbar`、`--scrollbar-radius`、`--scrollbar-inset`、`--scrollbar-thumb`、`--scrollbar-thumb-hover`、`--scrollbar-thumb-settings`（阅读器同名子集） |
| Window | `--window`、`--cap-window`、`--cap-inspector`、`--cap-panel-library`、`--cap-panel-reader`、`--cap-settings`、`--cap-fg`、`--frost-*` |

### 6.3 Default 原生主题保护

- Default 主题**没有**自己的 CSS 文件，直接使用官方 `styles.css`。
- 对 `styles.css` 只做了两类不改变可见值的改动：
  1. 滚动条宽 / 圆角 / 内缩 / 滑块颜色改为 `--scrollbar*` Token，默认值与原字面量完全相同（设置窗口滑块颜色改为 `--scrollbar-thumb-settings`，默认仍是 `rgba(128,128,128,.3)`）。
  2. 新增 `--accent-text`（默认 `#ffffff`），替换原强调色填充上写死的 `#fff` / `rgba(255,255,255,.8)`。
- 改动前截图保存在 `docs/theme-preview/baseline/`；生产包在开发后重新截图，与基准**逐像素一致**（见第 12 节）。Token 化本身也在同一渲染状态下与旧包对照验证为中性的。

### 6.4 各主题作用范围（组件逻辑保持统一）

- 页内主题切换走 `setSetting("theme", id)` → 立即 `applyTheme()`，不刷新页面、不重建组件、不重新加载 PDF。
- 阅读器内主题切换走 `ReaderTab` 的 effect（依赖 `[dark, skin]`）向 iframe 发 `{ cmd:"theme", dark, skin }`，`viewer.js` 只更新 `data-theme` / `data-skin`；PDF 页面本身不反色、不重载。
- 聊天记录与图片画布通过 `look = dark|skin` 的 effect 重写宿主属性。
- 窗口标题栏颜色由 `ground("--cap-*", 默认浅色, 默认深色)` 从当前主题 Token 读取；Default 下没有这些 Token，回退到官方原有颜色值（`#fcfcfd` / `#1d1d1f` / `#f7f7f9` / `#212123` 等）。

---

## 7. 主题配置及持久化机制

- **存储**：沿用 `AppSettings`（`%APPDATA%\Folio\settings.json`，测试可用 `FOLIO_SETTINGS` 覆盖；未引入数据库结构变更）。
- **键**：
  - `theme`：`"default"`（缺省）/ `"minimal"` / `"nord"`
  - `appearance`：`"system"`（缺省）/ `"light"` / `"dark"`
  两者分别写入、分别恢复。
- **写入流程**：设置页点击 → `setSetting(key, value)`（`store.ts`）→ 乐观更新 store 并立即 `applyTheme()` → `call("settings.set", …)` → C# `AppSettings.SetRaw` 写文件 → `Broadcast("settings", AllSettings())` 到所有窗口（设置窗、主窗、独立标签窗、欢迎页），每个页面 `on("settings")` → `applyTheme()`，跨窗口即时同步。
- **读取流程**：`AllSettings()` 中 `theme` 取 `s.Raw("theme")?.ToString() ?? "default"`；`app.json` 的 `app.boot` 下发后，`boot()` 调用 `applyTheme()`，`themeOf(settings.theme).id` 规范化主题名。
- **无效值回退**：页面端 `themeOf()` 找不到即返回 `default`；C# 端 `HostWindow.Ground()` 的 `switch` 默认分支也是 Default 的底色。已实测 `theme: "retired-theme"` 启动回退为 Default 浅色。
- **Web 开发模式**：没有桌面设置服务，`dev/mockExtension.ts` 用 `localStorage["folio-dev-look"]` 记住最近一次 `theme` / `appearance`（仅开发代码，不进生产路径，也没有其他副作用）。
- **重启恢复**：桌面应用启动时 `HostWindow` 先用 `Ground(dark)` 设窗口底色（Default `#FCFCFD/#1D1D1F`、Minimal `#FFFFFF/#1B1D21`、Nord `#ECEFF4/#2E3440`），页面就绪后由 `window.theme` / `window.caption` 接管精确颜色；实测重启后恢复上次主题与明暗。
- **国际化**：新增两个字符串在 `windows/src/Folio.Core/Resources/Windows.xcstrings`（`"主题" → "Theme"`、`"颜色模式" → "Color Mode"`），经 C# 字符串目录随 `app.boot` 下发；主题名 `默认` 用官方既有词条，`Minimal` / `Nord` 为品牌名（`t()` 找不到翻译时原样显示）。英文界面实测正确。

---

## 8. Minimal 和 Nord 的设计规范

### 8.1 Minimal（极简学术主题）

定位：面向科研人员长时间阅读与高频文献管理；信息优先、低饱和、无装饰性渐变与过强阴影；保留全部功能入口与官方布局。

实际 Token（`src/themes/minimal.css`）：

| 元素 | Light | Dark |
| --- | --- | --- |
| 主背景 / 内容区 `--window/--content` | `#FFFFFF` | `#1B1D21` |
| 侧边栏 / 检查器 `--sidebar/--inspector` | `#F6F7F8` | `#17191C` |
| 次级背景 / 控件 `--control-2` | `#F0F1F3` | `#24272C` |
| 主文本 `--text` | `#24272B` | `#E3E5E8` |
| 次级文本 `--secondary` | `#656B73` | `#A0A5AD` |
| 弱化文本 `--tertiary` | `#8B9199` | `#777D86` |
| 边框 `--separator` | `#E2E5E9` | `#34383F` |
| 强调色 `--accent` | `#52749A` | `#8DAFD0` |
| 强调色上的文字 `--accent-text` | `#FFFFFF` | `#17191C` |
| 强调浅底 `--accent-soft` | `rgba(82,116,154,.11)` | `rgba(141,175,208,.13)` |
| Hover `--hover` | `#EDF0F3` | `#292D33` |
| 选中 `--selected` | `#E5EDF5` | `#303D4C` |
| 弹窗 / 浮层 `--popup` / `--sheet` | `#FFFFFF` | `#24272C` |
| 卡片 / 输入框 `--card` / `--field` | `#F6F7F8` / `#FFFFFF` | `#202327` / `#202327` |
| 状态 `--green/--orange/--red` | `#2F8F57` / `#C97A26` / `#CC4444` | `#5FBF8A` / `#E0A05A` / `#E07070` |

- 圆角：`--r-control: 5px`、`--r-card: 6px`、`--r-panel: 8px`；工具栏按钮 / 搜索框 / 标签栏 / 菜单 / 弹窗用 4–8px 小圆角，去掉玻璃模糊。
- 侧边栏与检查器仅靠底色区分，去掉边框线（`border-color: transparent`）。
- 弹窗 `--popup-shadow`：`0 6px 20px rgba(20,24,30,.12), 0 1px 3px rgba(20,24,30,.08), 0 0 0 1px var(--separator)`；`--sheet` 用 8px 圆角与轻阴影；`--glass-shadow: none`、`--glass-border: transparent`。
- 滚动条：`--scrollbar: 9px`、`--scrollbar-radius: 5px`、`--scrollbar-inset: 2px`，滑块为低对比灰（浅 `rgba(36,39,43,.26)` / 深 `rgba(227,229,232,.22)`），主界面、设置窗、阅读器一致；设置窗口通过 `background-clip: padding-box` 恢复内缩细滑块。
- 浮动面板 `--frost-filter: none`（无毛玻璃，纯色 + 细边与轻阴影）；快速预览保留清晰玻璃；设置窗口一套对应灰阶 Token。
- 代码 / 笔记高亮改用低饱和配色（浅色关键字 `#8A4A78`、字符串 `#3B7A4C`、注释 `#8B9199` 等；深色对应更柔和值）；聊天卡片圆角 `--chat-radius: 6px`。
- 不隐藏任何按钮或入口；字体沿用官方系统字体栈（中英文混排一致），不引入网络字体。

### 8.2 Nord（Nord 色彩体系主题）

定位：完整采用 [Nord](https://www.nordtheme.com/docs/colors-and-palettes) 官方 16 色（Polar Night `nord0–3`、Snow Storm `nord4–6`、Frost `nord7–10`、Aurora `nord11–15`），形成冷色调界面；保留官方布局、圆角与玻璃效果。

实际映射（`src/themes/nord.css`）：

| 元素 | Nord Light | Nord Dark |
| --- | --- | --- |
| 主背景 / 内容区 `--window/--content` | `#ECEFF4` (nord6) | `#2E3440` (nord0) |
| 侧边栏 / 检查器 `--sidebar/--inspector` | `#E5E9F0` (nord5) | `#3B4252` (nord1) |
| 次级背景 / 悬浮面板 | `--hover: #DFE5EE`、`--pressed: #D3DAE6` | `--hover: #3B4252`、`--pressed: #434C5E` (nord2) |
| 主文本 `--text` | `#2E3440` (nord0) | `#ECEFF4` (nord6) |
| 次级文本 `--secondary` | `#434C5E` (nord2) | `#D8DEE9` (nord4) |
| 弱化文本 `--tertiary` | `#7B88A1` | `#8391A8` |
| 边框 `--separator` | `#D8DEE9` (nord4) | `#3B4252` (nord1) |
| 强调色 `--accent` | `#5E81AC` (nord10) | `#88C0D0` (nord8) |
| 强调色上的文字 `--accent-text` | `#FFFFFF` | `#2E3440` |
| 链接 / 强调文字 | `#5E81AC` (nord10) | `#88C0D0` (nord8) |
| Hover / 选中 | `#DFE5EE` / `#D8DEE9` | `#3B4252` / `#4C566A` (nord3) |
| 成功 `--green` | `#5A8045`（由 nord14 加深） | `#A3BE8C` (nord14) |
| 警告 / 星标 `--orange/--star` | `#A9762F`（由 nord12 加深） | `#EBCB8B` (nord13) |
| 错误 `--red` | `#AD4A55`（由 nord11 加深） | `#BF616A` (nord11) |
| 选中高亮 `::selection` | `rgba(94,129,172,.3)` | `rgba(136,192,208,.3)` |
| 滚动条滑块 | `rgba(46,52,64,.35)` / hover `.55` | `rgba(216,222,233,.32)` / hover `.5` |

- 浅色下的状态色比官方 Aurora 原值更深（官方 `#A3BE8C/#EBCB8B/#BF616A` 在 Snow Storm 上小字号对比度不足，规范允许为可读性扩展）；星标 `--star` 从初稿 `#C99A4B` 调为 `#A9762F`（初稿在浅色下对比度 2.10，低于检查阈值 2.2）。
- 玻璃、圆角（6 / 10 / 14）与尺寸保持 Default 原样；浮动面板 `--frost-*` 用 Snow Storm / Polar Night 霜化（浅色 `blur(16px) saturate(1.4) contrast(.85) brightness(1.06)`，深色 `blur(16px) saturate(1.4) brightness(.4)`）。
- 设置窗口单独映射（浅：`--settings-bg #E5E9F0`、`--settings-page #ECEFF4`、`--settings-sidebar #D8DEE9`；深：`--settings-bg/--settings-page/--settings-sheet #2E3440`、`--settings-sidebar #292F39`、`--panel #3B4252`），滚动条同样恢复细滑块并走主题色。
- 覆盖范围不止背景色：标签 / 徽标（`.translated-badge`、`.default-badge`）、按钮与输入框、右键菜单、弹窗 / 表单、搜索结果、快速预览、阅读器外围（`public/reader/skins.css`：`--bg/--sidebar/--text/--secondary/--accent/--separator/--hover/--selected/--segment/--tip` 与滚动条）、聊天记录（`--chat-selection/--chat-danger/--chat-success/--chat-warning-bg` 与 `hljs-*` 代码高亮；深色关键字用 nord9 `#81A1C1`，字符串用 nord14 `#A3BE8C`，数字用 nord15 `#B48EAD`，标题 / 类型用 nord7 `#8FBCBB`）、图片画布（`--fc-*` 一组）、笔记代码块（`.cm-code-*`）、进度 / 状态提示、`::selection`、滚动条。
- **PDF 文档本身颜色不随主题变化**：`skins.css` 只改阅读器外围界面 Token，页面纸面在深色下仍是白底；官方原有的「页面阴影」等阅读设置不受影响，未新增强制反色。
- 已知取舍：Nord 的 `--ring-read` 浅色 `#5A8045`、深色 `#A3BE8C`；`translate-badge` 深色 `--glyph-knockout: #2E3440`（避免 Frost 徽标镂空处刺眼）。

---

## 9. 如何增加新主题

原则上只需 3–5 步，无需改任何页面组件：

1. **写样式**：在 `windows/web/src/themes/` 新增 `<id>.css`，用 `:root[data-skin="<id>"] { … }` 和 `:root[data-skin="<id>"][data-theme="dark"] { … }` 重定义 `styles.css` 的 Token；设置窗口需要时补 `:root[data-skin="<id>"] .settings { … }`；若改了 `--r-*`、需覆盖官方固定像素的组件形状，按 `minimal.css` 的写法补 `:root[data-skin="<id>"] .xxx`。滚动条只需设 `--scrollbar*` Token；若设置窗口滚动条滑块要恢复细内缩，加一条 `:root[data-skin="<id>"] .settings ::-webkit-scrollbar-thumb { background-clip: padding-box; }`。
2. **注册**：在 `themes/index.ts` `import "./<id>.css";`，并在 `THEMES` 加 `{ id, name, card: { light: {ground, sidebar, text, accent}, dark: {…} } }`。`name` 若是新中文词，补到 `windows/src/Folio.Core/Resources/Windows.xcstrings` 的英文翻译（否则英文界面显示中文原文）。
3. **阅读器外围（可选）**：在 `public/reader/skins.css` 加 `:root[data-skin="<id>"]` / `[data-theme="dark"]` 的 `--bg/--sidebar/--text/--secondary/--accent/--separator/--hover/--selected/--segment/--tip` 与 `--scrollbar*`；不写则阅读器沿用 Default。
4. **聊天 / 图片画布（可选）**：若主题有独立配色需求，在 `<id>.css` 里覆盖 `.chat-panel .chat-transcript.folio-chat { --chat-* }`、`.folio-chat .hljs-*`、`.folio-figure-canvas { --fc-* }`（参照 `nord.css`）。无需改 `ChatPanel.tsx` / `figureCanvas.ts`。
5. **桌面启动底色（可选）**：在 `windows/src/Folio.Desktop/HostWindow.cs` 的 `Ground(bool dark)` 的 `switch` 加一个 `"<id>" => …` 分支，避免启动瞬间用 Default 底色；不加则回退 Default 底色，页面就绪后会立即变为主题色。
6. **验证**：在 Web 开发模式用 `/?theme=<id>&mode=light|dark` 逐页检查，再跑 `scripts/build-web.ps1` 与 `scripts/build-desktop.ps1`；把截图放入 `docs/theme-preview/`。预览卡颜色与真实 CSS 新 Token 保持一致即可。

无需改动：`store.ts`（除非要改解析规则）、设置页组件（`ThemeChoice` 自动列出 `THEMES`）、`App.tsx`（`--cap-*` 自动生效）。

---

## 10. 如何同步官方仓库更新

当前结构：`main` 跟踪 `upstream/main`（基线 `bc01500`）；`feature/frontend-themes` 上是 4 个独立提交，便于审阅与重放：

| 提交 | 内容 |
| --- | --- |
| `e95dc2a` | 开发环境：`pnpm-workspace.yaml`、`dev/sample.pdf` + 生成脚本、`dev/mockExtension.ts`、Vite 仅开发中间件、`docs/theme-preview/baseline` |
| `e9be3dd` | 开发预览记住上次主题与明暗（`mockExtension.ts`），空 URL 参数视为未指定 |
| `500b623` | Web 主题系统：`themes/`、`store.ts`、`App.tsx`、设置页、阅读器 `skins.css`、聊天 / 图片画布、`styles.css` Token、C# `Api.cs` / `HostWindow.cs`、`Windows.xcstrings` |
| `546e3d7` | 桌面窗口启动底色跟随主题（`HostWindow.Ground`） |

同步步骤建议：

```powershell
git fetch upstream
git switch main
git merge --ff-only upstream/main          # main 只做快进，不覆盖官方分支
git switch feature/frontend-themes
git rebase upstream/main                   # 或 merge upstream/main；rebase 保持提交线性
```

- 冲突最可能出现的位置：`windows/web/src/styles.css`（Token / 滚动条 4 行）、`App.tsx`（`setCaption`）、`SettingsApp.tsx`（外观卡片区域）、`Api.cs`（`AllSettings` 字典）、`HostWindow.cs`（`ApplyTheme` 附近）、`viewer.html/js`。
- 若官方重命名了 Token 或新增组件样式，只需同步调整 `themes/*.css` 对默认 Token 的重定义；组件判断逻辑仍只在 `store.ts` / `App.tsx` / `settings/AppearanceThemes.tsx`。
- 每次同步后：重跑 `pnpm --dir windows/web build`（含 `tsc --noEmit`）、`node --test "scripts/*.test.mjs"`、`dotnet test --project tests/Folio.Core.Tests`、`scripts/build-desktop.ps1`；用当前 Default 与 `docs/theme-preview/baseline/` 对比，确认无回归；再确认 Minimal / Nord 六种组合无漏色。
- 不要删除 `docs/theme-preview/` 或把本分支提交推送到 `upstream`；远端 `origin` 未配置时将开发分支推送到自己的 fork（例如 `git remote add origin <your-fork>` 后 `git push -u origin feature/frontend-themes`）。

---

## 11. 自动更新与自定义构建

检查了官方 `Model/Updater.cs`，结论如下（未修改或禁用官方自动更新功能）：

- 自动更新**只对安装程序安装的副本生效**：`IsInstalled` 判断程序目录里是否有 `unins000.exe`。从构建目录（`bin\…`）或 `publish` 目录直接运行的副本永远不会自动更新，手动检查也会提示开发环境无法更新。
- 对**用安装程序安装的自定义构建**：更新器用程序集版本（默认取 `windows/Directory.Build.props` 的 `1.0.0`）与 GitHub Releases 的最新 `vX.Y.Z` 比较；低于官方版本即视为有更新。`autoCheckUpdates` 默认开启；`autoDownloadUpdates` 默认关闭，开启后会下载并在退出 / 重启时静默安装官方版本，**覆盖自定义构建**。
- 处理方案（任选其一）：
  1. 以 `scripts/build-desktop.ps1 -Publish` 的发布目录运行（不含 `unins000.exe`，不触发更新）；
  2. 自行打包安装时用 `-Version` 指定**不低于**官方最新发布的版本号（例如 `.\scripts\build-desktop.ps1 -Publish -Version 2.2.1`），使更新器不认为有更新；
  3. 在自定义安装的设置里关闭「自动检查更新」与「自动下载更新」，并不要手动点击更新。
- 本仓库当前未修改 `Updater.cs`，也未把任何更新配置写入用户的 `settings.json`。

---

## 12. 已完成的测试与已知限制

### 12.1 已完成的测试

**Web 开发模式（`http://localhost:5199`，官方 Mock 数据，1440×900）**

- 六种组合（Default/Minimal/Nord × 浅/深）逐页检查了 9 类视图：文献库与详情、搜索（命中 / 空结果）、右键菜单、检查器三页（标注 / 笔记 / 对话）、PDF 阅读器（含笔记面板与滚动页）、Markdown 笔记、设置各分页、打包导出 / Zotero 导入弹层、欢迎向导。
- 检查项：文字对比度（WCAG 相对亮度 < 2.2 的可见文本 / 图标自动告警）、控制台 `error` / `unhandledrejection`、布局溢出。Minimal / Nord 最终结果：控制台错误为空，低对比度告警为空（Nord Light 星标 2.10 的告警在把 `--star` 调深为 `#A9762F` 后消除）。
- 交互验收（在浏览器内用真实控件操作）：设置页点击主题立即生效且无需刷新；重启（重新打开页面）后恢复上次选择；无效主题值 `retired-theme` 启动回退 Default；阅读器打开状态下切换主题 / 明暗即时生效，PDF 不重载、页码与标注保留；聊天面板随主题联动；英文界面下新增的 Theme / Color Mode 词条正确显示且排版无溢出。

**Default 视觉回归**

- 开发前基准：`docs/theme-preview/baseline/`（6 张：library / reader / settings × light / dark）。
- 生产构建产物（`wwwroot`，即桌面应用实际加载的版本）下，Default 浅 / 深与改动前基准**逐像素一致**。
- Token 化（滚动条 + `--accent-text`）后在**同一时刻**对比旧包与新包：Default 浅 / 深逐像素一致；Minimal 深 / Nord 主要视图一致，唯一初始差异（Minimal 浅色设置窗滚动条由细变粗）已定位为 `.settings ::-webkit-scrollbar-thumb` 的 `background-clip` 被简写重置，并在主题中补规则修复。之后六种外观的设置窗滚动条均符合设计（Default 保持官方原样）。
- 生产包与开发服务器同视图对比：Minimal / Nord 逐像素一致（其余差异全部来自 PDF 适配宽度时序、缩略图渲染进度或入场动画时机，与层叠顺序无关）；生产包中主题规则位于基础样式之后，逐条核对同类名同属性的冲突全部按特异性正确裁决。

**Windows 桌面应用（真实外壳）**

- 构建：`dotnet build` / `scripts/build-desktop.ps1 -SkipWeb` 通过（0 错误，警告均来自未改动的 `Folio.Core` 与官方 WebView2 包版本冲突）；`scripts/build-desktop.ps1 -Publish -SkipWeb` 通过（0 错误，生成 `windows\publish`，约 215 MB，含 `Folio.exe`、`folio-cli.exe`、最新 `wwwroot`，无 `unins000.exe`；验证后已删除该生成目录）。
- 集成验证方式：因官方 Folio 正由用户运行，且外壳单实例互斥量按 Windows 用户名命名，本次编写了**仓库外测试宿主**直接加载构建出的真实 `Folio.dll`，在进程内创建真实的 `HostWindow`、`AppModel` 与 `Api`（即全部 C# 改动），通过真实 WebView2 运行生产包；使用隔离的 `FOLIO_SETTINGS` / `FOLIO_LIBRARY` / `WEBVIEW2_USER_DATA_FOLDER`，测试前后备份并核对了协议注册表项、扩展副本、`crash.log`、`reader-channel.json`，未改动用户系统与官方安装。
- 结果：
  - WebView2 从 `https://folio.ui/index.html`（虚拟主机）加载生产包，`window.chrome.webview` 存在，未加载 Mock 模块，未请求示例 PDF；
  - 六种外观下，主窗口与设置窗口的**标题栏按钮下方实际屏幕像素**与页面 `--cap-*` 给出的颜色逐一相等：Nord 深 `#3b4252`/`#2e3440`、Minimal 深 `#17191c`/`#1b1d21`、Minimal 浅 `#f6f7f8`/`#ffffff`、Default 浅 `#f7f7f9`/`#f5f5f7`（官方原值）、Default 深 `#212123`/`#353535`（官方原值）、Nord 浅 `#e5e9f0`/`#eceff4`；切换时主窗口页面**不重载**，`settings.json` 同步写入，设置窗口点击实时驱动主窗口；
  - 阅读器：按路径导入示例论文并打开，`data-skin` / `data-theme` 正确、深色下纸面保持白色、高亮正常；阅读中切主题即时联动、主页面与阅读器均未重载、标题栏同步；
  - 重启恢复：`theme: minimal` / `appearance: dark` 重启后页面恢复 `minimal` 深色；逐帧采样窗口出现后的第一帧为 Windows 白色框架（约 100 ms，WinForms 固有），紧接着整窗即为 Minimal 深色底色 `#1B1D21`（`Ground()` 生效，使用旧外壳时此处会是 Default 的 `#1D1D1F`）；
  - 无效主题 `retired-theme` 启动回退 Default 浅色（页面与启动底色均为 Default）；
  - 引导页标题栏 Nord 浅色采样 `#eceff4` 正确；英文界面经 C# 字符串目录下发正确；背景透明度 0.45 时标题栏与桌面混合颜色正常，恢复 0 后回到主题色；
  - 控制台无异常；唯一资源加载失败为 `https://folio.ui/favicon.ico`（官方构建产物本来就没有该文件，与主题无关）。

**构建与自动化测试**

| 项目 | 命令 | 结果 |
| --- | --- | --- |
| 前端类型检查 | 内置于 `pnpm --dir windows/web build`（`tsc --noEmit`） | 通过 |
| 前端生产构建 | `.\scripts\build-web.ps1` | 通过（大 chunk 警告为官方既有） |
| 前端单元测试 | `cd windows\web; node --test "scripts/*.test.mjs"`（CI 同命令） | 24 通过 / 0 失败 |
| 核心库测试 | `dotnet test --project tests/Folio.Core.Tests`（CI 同命令，使用用户级 SDK 10.0.405） | 304 项：301 通过、0 失败、3 跳过（3 项需 POSIX shell 桩，Windows 上按设计跳过）；其中包含英文翻译完整性测试 |
| 桌面外壳构建 | `.\scripts\build-desktop.ps1`（Debug，x64） | 通过（0 错误，仅有官方既有警告） |
| 桌面发布 | `.\scripts\build-desktop.ps1 -Publish -SkipWeb` | 通过（`windows\publish` 约 215 MB，含 `Folio.exe`、`folio-cli.exe`、`wwwroot`，无 `unins000.exe`；验证后已删除生成目录） |
| Lint | — | 官方 `package.json` 未提供 lint 脚本或 ESLint 配置，无等效检查可跑 |

### 12.2 未实际验证与已知限制

- **真实外部服务未实测**：AI 对话 / 翻译 / Zotero 导入 / MCP 需要真实 API Key、服务或外部程序，本次只验证了它们的主题样式、布局和代码路径未被改动，不伪造端到端结果。
- **官方安装包未重新打包**：没有在本次环境运行 Inno Setup 生成安装程序，也未在已安装的官方 Folio 上覆盖安装（避免影响用户正在运行的官方实例与配置）。桌面验证使用真实外壳程序集 + 真实 WebView2 的测试宿主完成；正式发布仍走官方 `release.yml`。
- **原生窗口效果**：标题栏与按钮由 C# 绘制，页面通过 `window.caption` / `window.theme` 驱动颜色；Windows 窗口出现的第一帧白色外框（约 100 ms）是 WinForms 框架固有行为，无法由前端主题消除，之后立即显示主题底色。亚克力 / 背景透明度沿用官方实现，与主题共存（半透明时标题栏颜色为与桌面混合后的实际颜色）。
- **Token 覆盖边界**：Typography 的字号 / 行高 / 字重刻度与 Spacing 没有 Token 化（三套主题共享官方刻度与布局，不改变信息密度等级）；主题通过 `--font*`、`--r-*`、`--scrollbar*` 及少量组件规则调整。个别旧浏览器不支持的 CSS（`color-mix()`）依赖 WebView2 / Chromium 112+（官方构建目标 `chrome112`）。
- **开发 Mock 限制**：Web 模式下 AI、翻译、真实导入导出、真实数据库操作是模拟的；`localStorage` 仅保存主题与明暗；设置项不会写回 `settings.json`。
- **favicon**：`https://folio.ui/favicon.ico` 在 WebView2 里会有一条 404 记录，官方构建同样如此，不影响功能。
- **非目标项**：未实现自定义 CSS 编辑器、主题商店 / 下载、插件系统、自定义 Token 编辑、前端框架迁移、macOS 主题改造、独立生产 Web 后端；未改动文献库 / 数据库 / PDF 解析 / AI / MCP 的业务逻辑。

### 12.3 主题截图

实际运行截图保存在 `docs/theme-preview/`：

```text
docs/theme-preview/
├── baseline/                 # 开发前 Default 原生基准（6 张）
├── default-light.png  default-dark.png
├── minimal-light.png  minimal-dark.png
├── nord-light.png     nord-dark.png          # 文献库主页 + 文献详情（主界面）
├── reader/<theme>-<mode>.png                  # PDF 阅读器（6 张）
└── settings/<theme>-<mode>.png                # 设置 ▸ 通用 ▸ 外观（6 张）
```

截图均来自实际运行的 Web 界面（开发服务器 + 官方 Mock 数据，`/?theme=…&mode=…`，1440×900，简体中文界面，无头 Chromium 由 Playwright 驱动；截图脚本为一次性验证工具，未纳入仓库），不是设计效果图。Default 主界面截图沿用开发前保存的 1440×900 基准图（与当前 Default 实现逐像素一致）。
