# Folio for Windows

与 macOS 版功能、界面一一对应的 Windows 版，和 macOS 版使用同一套文献库格式：同一个文献库文件夹（例如放在同步盘中）在两个平台上都能直接打开。

## 安装

系统要求：Windows 10 2004（19041）及以上，x64 或 ARM64。

1. 在 [Releases](https://github.com/Alonemo-Nnqc/Folio/releases/latest) 下载与电脑架构相符的 `Folio-x.y.z-Windows-x64-Setup.exe`（Intel / AMD）或 `Folio-x.y.z-Windows-ARM64-Setup.exe`（ARM）
2. 运行安装程序，按向导选择安装位置（默认 `%LocalAppData%\Programs\Folio`）和是否创建桌面快捷方式。Folio 目前没有代码签名，SmartScreen 可能提示“已保护你的电脑”，点 **更多信息 ▸ 仍要运行**
3. 不需要管理员权限，也不需要另外安装 .NET。阅读器依赖 Microsoft Edge WebView2 运行时：Windows 11 已自带，个别 Windows 10 上如果缺少，安装程序会自动安装
4. 关闭窗口后 Folio 留在通知区域继续运行；在托盘图标或左上角菜单中选择“退出 Folio”才会彻底退出。卸载在“设置 ▸ 应用”中进行，文献库和设置不会被删除

之后的版本会通过应用内更新自动安装：Folio 下载新的安装程序，校验后在重新启动或退出时静默安装。

## 结构

| 目录 | 内容 |
| --- | --- |
| `src/Folio.Core` | 与界面无关的全部逻辑：文献库数据库、元数据检索、引用、PDF 批注、自研翻译引擎（`Translate/`）、AI 接口（`Agent/`）、Zotero 导入（`Zotero/`）。在 macOS 上也能编译和测试 |
| `web` | 界面（React + TypeScript）：文献库、阅读器（pdf.js）、设置、翻译、AI、Zotero 导入、欢迎向导，构建到 `src/Folio.Desktop/wwwroot` |
| `src/Folio.Desktop` | 薄壳（WinForms + WebView2，.NET 10，自包含发布）：窗口与标题栏、系统对话框、单实例、自动更新，把 `Folio.Core` 通过 JSON 消息提供给界面 |
| `src/Folio.Cli` | `folio-cli`：MCP 服务器和命令行，随应用一起发布在 `Folio.exe` 旁边 |
| `src/Folio.WordAddin` | Word COM 加载项（.NET Framework 4.8，AnyCPU）：功能区、Word 域与文档属性的读写、连接 Folio 的本地桥接；发布在 `Folio.exe` 旁边的 `WordAddin\Folio.WordAddin.dll` |
| `tests/Folio.Core.Tests` | 核心库测试（xUnit v3） |

界面文字直接读取 macOS 版的 `.xcstrings`（简体中文为源语言，附英文翻译），在 `web` 中写作 `t("中文")`；Windows 独有的文字在 `src/Folio.Core/Resources/Windows.xcstrings`。

## 构建与测试

需要 .NET 10 SDK、Node 22 和 pnpm。

```powershell
dotnet test --project tests/Folio.Core.Tests          # 核心库测试（Windows / macOS 均可）
pnpm --dir web install; pnpm --dir web build           # 界面（Windows / macOS 均可）
dotnet build src/Folio.WordAddin -c Release            # Word 加载项（要先于外壳构建，发布时会被复制到 WordAddin\）
dotnet build src/Folio.Desktop -p:Platform=x64         # 外壳（仅 Windows）
dotnet publish src/Folio.Desktop -c Release -r win-x64 -p:Platform=x64 -o publish
dotnet publish src/Folio.Cli -c Release -r win-x64 --self-contained -o publish
```

一些测试在设置环境变量后才会运行，用于和 macOS 版对比：`FOLIO_MAC_LIBRARY`（读取 macOS 版写的文献库）、`FOLIO_SAMPLE_PDF` 加 `FOLIO_LAYOUT_DUMP` / `FOLIO_FAKE_OUT`（版面分析与排版结果对比）、`FOLIO_TRANSLATE_OUT`（用真实翻译服务翻译前两页）。

界面可以脱离外壳开发：`pnpm --dir web dev` 用模拟数据在浏览器中运行（http://localhost:5199），方便和 macOS 版截图对比。

## Word 插件

Windows 版带一个 Word COM 加载项，在 Word 的功能区加入 **Folio** 选项卡：插入/编辑引用、刷新引用、插入参考文献、切换引用样式（与桌面端相同的 8 种 CSL 样式）和显示 Folio。安装后在“设置 ▸ Word”中点击“注册加载项”（注册到当前用户，无需管理员权限；注册后重启 Word）。

排版在 Folio 中完成：加载项把文档里的引用域交给 Folio 的本地桥接（`127.0.0.1:23121`，令牌在 `%APPDATA%\Folio\word-bridge.token`），Folio 用 citeproc 计算后返回每个域的文本和格式，加载项再写回 Word 域。引用数据（CSL JSON）随引用保存在域代码里，文献库条目删除后仍能显示和刷新。

Folio 中还提供：

- **引用弹窗**：在 Word 中点击“插入/编辑引用”时打开，搜索文献库、调整引用簇顺序、为每篇文献填写页码/位置、前缀、后缀、仅作者/隐藏作者。
- **Word 文档**：侧栏列出当前打开的 Word 文档及其中引用的文献（仅存在于内存中，关闭文档后消失）。
- **快捷引用**：在文献库选中文献或在阅读器中打开论文时按 `'` 键，或右键选择“插入到 Word 当前引用位置”，或把条目直接拖到 Word 文档上，即可插入到 Word 光标处。
- **设置 ▸ Word**：查看桥接与加载项状态，注册、修复或卸载加载项。

Word 加载项在引用插入、域代码与参考文献刷新上的思路借鉴了 [Zotero 的 Word 引用插件](https://www.zotero.org/support/word_processor_plugin_usage)。

## 发布

Windows 版与 macOS 版同一个版本号、同一个 Release。在仓库根目录的 `CHANGELOG.md` 和本目录的 `CHANGELOG.md` 中写好 `## [x.y.z]` 小节后推送 `vx.y.z` 标签，`.github/workflows/release.yml` 会为 x64 和 ARM64 发布 `dotnet publish` 的结果，再用 Inno Setup（`installer/Folio.iss`）做成带向导的安装程序，和 macOS 版一起发布。应用内更新从最新的 Release 中找到本机架构的安装程序（`Model/Updater.cs`）。

可选：在仓库 Secrets 中配置 `WINDOWS_PFX_BASE64` 和 `WINDOWS_PFX_PASSWORD` 为代码签名证书，可去掉 SmartScreen 的“未知发布者”提示。
