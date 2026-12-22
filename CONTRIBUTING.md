# 参与贡献

感谢你愿意改进 Folio！提交 Issue 或 Pull Request 之前，请花几分钟读完本文。参与本项目即表示你同意遵守 [行为准则](CODE_OF_CONDUCT.md)。

## 报告问题与建议

- **Bug**：使用 [Bug 报告模板](https://github.com/Alonemo-Nnqc/Folio/issues/new?template=bug_report.yml)，写明 Folio 版本（设置 ▸ 通用 ▸ 软件更新）、macOS 版本和复现步骤。
- **新功能**：使用 [功能建议模板](https://github.com/Alonemo-Nnqc/Folio/issues/new?template=feature_request.yml)，先说明要解决的问题，再说明设想的方案。
- **安全漏洞**：请勿公开提交，见 [SECURITY.md](SECURITY.md)。

## 仓库结构

| 目录 | 内容 |
| --- | --- |
| `macos/` | macOS 版：App、Swift 包（`Packages/FolioCore`）、测试、Xcode 工程、脚本 |
| `windows/` | Windows 版：WebView2 外壳与 React 界面（`web/`）、核心库、`folio-cli`、安装程序、测试（见 [windows/README.md](windows/README.md)） |
| `BrowserExtension/`、`BrowserExtensionTests/` | 两个平台共用的浏览器扩展及其回归测试 |
| `website/` | 产品主页（GitHub Pages） |
| `assets/` | 图标与截图 |

以下“开发环境”到“测试”各节针对 macOS 版，命令都在 `macos/` 目录中运行。

## 开发环境（macOS 版）

- 开发环境：macOS 26 及以上，Xcode 27 及以上
- App 需要能在 macOS 14 上运行：使用 macOS 15 / 26 才有的 API（如 Liquid Glass）时请用 `if #available` 提供替代，`macos/Folio/Support/GlassCompatibility.swift` 中有现成的写法
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

`macos/Folio.xcodeproj` 由 `macos/project.yml` 生成，**修改工程设置请改 `project.yml`**，然后在 `macos/` 中运行 `xcodegen generate`。

### 签名

克隆下来即可构建：默认使用“本地运行签名”（ad-hoc），不需要 Apple 开发者账号。如果想用自己的证书签名（例如调试 Safari 扩展），复制一份本地配置并填入你的 Team ID：

```bash
cd macos
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

`macos/Config/Local.xcconfig` 已被 `.gitignore` 忽略，不会被提交。

用自己的开发证书签名的构建只能在你自己的 Mac 上运行，不要发给别人。要分发请用 `script/release.sh`，它打出的通用二进制（Apple 芯片和 Intel）是 ad-hoc 签名，可以在别的 Mac 上运行。

## 构建与运行

```bash
cd macos
script/build_and_run.sh               # 生成工程 → 构建 Debug → 启动
script/build_and_run.sh --build-only  # 只构建
script/build_and_run.sh --logs        # 启动并输出日志
```

开发时建议使用临时文献库，不影响你自己的数据：

```bash
FOLIO_LIBRARY=/tmp/folio-dev script/build_and_run.sh
swift run --package-path Packages/FolioCore folio-seed demo /tmp/folio-demo   # 生成演示文献库
```

## 工程结构（`macos/` 内）

| 路径 | 内容 |
| --- | --- |
| `Folio/App` | 入口、AppDelegate、菜单栏、AppModel（状态与操作）、设置项、软件更新 |
| `Folio/Library` | 文献库窗口：分栏、工具栏、侧栏、条目列表 |
| `Folio/Reader` | 内置阅读器：标签页、批注、阅读位置、对照阅读 |
| `Folio/Notes` | Markdown 笔记编辑器 |
| `Folio/Translation` | 整篇翻译的队列与设置页 |
| `Folio/Connector` | 浏览器连接服务（本地 HTTP）、浏览器检测与扩展安装 |
| `Folio/Views` | 检查器、弹窗、标签、设置等 SwiftUI / AppKit 视图 |
| `Packages/FolioCore/Sources/FolioCore` | 数据层：模型、SQLite（GRDB）、导入去重、分组、标签、全文索引 |
| `Packages/FolioCore/Sources/FolioMetadata` | 元数据检索引擎：PDF 信息提取、标识符识别、多数据源检索与打分 |
| `Packages/FolioCore/Sources/FolioCitation` | BibTeX 与 citeproc-js 引用生成 |
| `Packages/FolioCore/Sources/FolioZotero` | Zotero 数据库读取 |
| `Packages/FolioCore/Sources/FolioTranslate` | 自研翻译引擎：版面分析、翻译服务、排版与 PDF 写出 |
| `Packages/FolioCore/Sources/FolioAgent` | AI 接入：MCP 服务器、`folio-cli`、技能、智能体配置 |
| `SafariExtension/` | Safari Web Extension（扩展本身在仓库根目录的 `BrowserExtension/`） |
| `FolioTests/`、`FolioUITests/` | App 层单元测试与 XCUITest 界面测试 |
| `script/` | 构建、测试、截图、发布脚本 |

## 测试

提交 Pull Request 前请至少运行前两项（CI 也会运行）：

```bash
cd macos
cd Packages/FolioCore && xcodebuild test -scheme FolioCore-Package -destination 'platform=macOS' -testLanguage en && cd ../..
xcodebuild -project Folio.xcodeproj -scheme Folio -destination 'platform=macOS' -testLanguage en test -only-testing:FolioTests
```

测试按英文界面断言文字，所以要用 `-testLanguage en` 固定语言（Xcode 27 的 `swift test --package-path Packages/FolioCore` 也会得到英文）。

其他测试：

```bash
# 在线测试（需要网络，以及 PDF 样本或 Zotero 数据副本）
FOLIO_LIVE=1 FOLIO_EVAL_DIR=<PDF 目录> FOLIO_EVAL_TRUTH=<真值 JSON> swift test --package-path Packages/FolioCore --filter LiveEvaluation
FOLIO_LIVE=1 FOLIO_ZOTERO_DIR=<Zotero 数据目录副本> swift test --package-path Packages/FolioCore --filter Zotero

# 界面截图检查（后台启动，不操作鼠标键盘；参数见 Folio/App/PreviewHooks.swift）
script/preview.sh /tmp/shot.png /tmp/folio-demo -FolioPreviewSelect "Spectral"

# 性能
swift run --package-path Packages/FolioCore folio-seed bulk /tmp/folio-bulk 1000
script/build_and_run.sh --release && script/perf.sh /tmp/folio-bulk

# 会操作鼠标键盘的界面测试（运行期间不要动鼠标）
script/ui-test.sh
script/drag-tests.sh
```

浏览器插件页面识别测试：在仓库根目录运行 `python3 -m http.server 8767 --bind 127.0.0.1`，浏览器打开 <http://127.0.0.1:8767/BrowserExtensionTests/>，标题显示 PASSED / FAILED。

弹窗的各种状态：同一个服务下打开 <http://127.0.0.1:8767/BrowserExtensionTests/popup.html>（英文加 `?lang=en`）。

## 多语言

界面支持简体中文（源语言）和英文，文字放在 String Catalog（`Localizable.xcstrings`）中：App 在 `Folio/Resources/`，各 Swift 包模块在 `Packages/FolioCore/Sources/<模块>/Resources/`（FolioCitation 为 `Localization/`）。

- 新增界面文字：SwiftUI 的 `Text("…")`、`Button("…")` 等会自动提取；其他地方用 `String(localized: "…")`，Swift 包内用 `String(localized: "…", bundle: .module)`
- 在 Xcode 中构建后，新文字会出现在对应的 `.xcstrings` 中，打开文件补上英文翻译即可
- 浏览器扩展的文字在 `BrowserExtension/shared/_locales/<语言>/messages.json`
- 交给 AI 智能体的内容（MCP 工具说明、技能、`folio-cli` 输出）保持原样，不做翻译
- 用英文界面检查：`script/preview.sh /tmp/en.png /tmp/folio-demo -AppleLanguages "(en)"`

## README 与产品主页的截图

`assets/screenshots/`（README）和 `website/assets/img/shots/`（产品主页、使用文档）中的截图由 `macos/script/screenshots/` 生成，格式统一：macOS Sequoia 壁纸为背景，窗口（含圆角、阴影，以及打开着的面板或弹出框）居中，2400 × 1600，浅色外观（`library-dark` 除外）。

```bash
cd macos
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug -derivedDataPath build/DerivedData build
export FOLIO_IMPORT_LIBRARY=<不含待拖入论文的文献库> FOLIO_IMPORT_PDF=<那篇论文的 PDF>   # 只有 import-* 场景需要
script/screenshots/capture.sh <文献库> /tmp/shots                     # 全部 19 个场景
FOLIO_LANG=en script/screenshots/capture.sh <文献库> /tmp/shots-en    # 英文界面
script/screenshots/capture.sh <文献库> /tmp/shots reader parallel     # 只拍其中几个
```

- 场景：`library`、`library-dark`、`import-before/drop/progress/done/selected`（拖入论文的五个阶段）、`tag`、`search`、`reader`、`chat`、`canvas`、`parallel`、`glossary`、`translate-sheet`、`selection`、`edit`、`settings`、`ai`；每个场景用到的论文、分组和对话写在 `capture.sh` 中，换成自己文献库中的条目即可
- 检查器统一放在列表旁（不浮动）；阅读器的截图只在需要时显示左栏（批注列表），对照阅读和划词翻译收起两侧栏，对照阅读两边逐行对齐
- 每个场景都在文献库的 APFS 克隆上运行，原文献库不会被改动；运行前请退出其他 Folio。截图实例与日常使用的 Folio 共用偏好设置，脚本在开始前导出、结束后恢复
- Folio 用 `-FolioPreviewWindowShot` 自己截取最前面的窗口（不需要屏幕录制权限），窗口未就绪或不是活跃状态时自动重试
- `compose.py` 把窗口合成到壁纸上，默认壁纸是 `~/Library/Application Support/CleanShot/SequoiaLight.png`，可用 `--wallpaper` 指定（壁纸不随仓库提供）；`--frame <圆角>` 用于没有窗口外框的渲染图（Windows 版界面在无头浏览器中的渲染），先加上圆角、描边和阴影
- 生成后把 `.jpg` 复制到 `assets/screenshots/`（英文到 `en/`），把 `.webp` 复制到 `website/assets/img/shots/`（英文加 `_en` 后缀）

## 提交规范

- 从 `main` 新建分支：`feat/<简述>`、`fix/<简述>`、`docs/<简述>`
- 提交信息遵循 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/)：`feat(reader): 支持双页显示`、`fix(import): …`、`docs: …`、`refactor`、`test`、`chore`、`ci`
- 一个 Pull Request 只做一件事；涉及界面的改动请附截图
- 用户可感知的变更请在 [CHANGELOG.md](CHANGELOG.md) 的 `[Unreleased]` 下补一行

## 发布流程（维护者）

1. 把 `CHANGELOG.md` 中 `[Unreleased]` 的内容移到新版本小节，例如 `## [1.2.0] - 2026-11-01`，并更新底部链接
2. 提交后打标签并推送：

   ```bash
   git tag v1.2.0 && git push origin main v1.2.0
   ```

3. [Release 工作流](.github/workflows/release.yml) 会同时构建 macOS 和 Windows 版，生成一个只含安装包的 GitHub Release：`Folio-1.2.0-macOS.dmg`（用 Sparkle 密钥签名，也是 Mac 的更新包）、`Folio-1.2.0-Windows-x64-Setup.exe`、`Folio-1.2.0-Windows-ARM64-Setup.exe`，外加已安装的 Mac 检查更新用的 `appcast.xml`。发布说明取 `CHANGELOG.md`（macOS）和 `windows/CHANGELOG.md`（Windows）中同一版本的小节。已安装的 Folio 会在一天内自动发现新版本。

版本号中带 `-`（如 `v1.3.0-beta.1`）会发布为预发布版本，不会推送给普通用户。

首次配置仓库时需要把 Sparkle 私钥存入仓库 Secret（私钥保存在维护者的钥匙串中，切勿提交）：

```bash
script/setup-release-secret.sh
```

本地试打包：`script/release.sh 1.2.0`（产物在 `dist/`）。没有 Sparkle 私钥时（比如 fork 或自用）加上 `FOLIO_SKIP_UPDATE_SIGNING=1`，只生成 `.dmg`，不生成 `appcast.xml`。已安装的副本只接受用 `Folio/Info.plist` 中 `SUPublicEDKey` 对应私钥签名的更新，所以要发布自己更新的 fork 需要换成自己的密钥。
