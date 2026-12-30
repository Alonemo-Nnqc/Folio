<div align="center">

<img src="assets/icon.png" width="128" alt="Folio 图标">

# Folio

**面向科研阅读的开源文献管理软件 · macOS 与 Windows 共用一个文献库**

自动识别元数据 · 批注写入 PDF · 保留排版的整篇翻译 · 与论文对话 · 框架图导览 · AI 智能体接入

[![最新版本](https://img.shields.io/github/v/release/Alonemo-Nnqc/Folio?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC)](https://github.com/Alonemo-Nnqc/Folio/releases/latest)
[![CI](https://github.com/Alonemo-Nnqc/Folio/actions/workflows/ci.yml/badge.svg)](https://github.com/Alonemo-Nnqc/Folio/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple)](#安装)
[![Windows](https://img.shields.io/badge/Windows-10%20%2F%2011-blue)](#安装)
[![许可证](https://img.shields.io/github/license/Alonemo-Nnqc/Folio)](LICENSE)

[产品主页](https://alonemo-nnqc.github.io/Folio/) · [使用文档](https://alonemo-nnqc.github.io/Folio/docs.html) · [下载](https://github.com/Alonemo-Nnqc/Folio/releases/latest) · 简体中文 | [English](README.en.md)

<img src="assets/screenshots/library.jpg" alt="Folio 文献库：分组、期刊分区标识与右侧的元数据检查器" width="100%">

</div>

Folio 把文献管理、PDF 阅读、全文翻译和 AI 辅助阅读放在同一个原生应用里。它为每天读论文的人设计：导入只需拖入 PDF，批注直接写进文件，译文保留原文排版，阅读时可以随时调用电脑上已安装的 AI 智能体讨论论文。文献库是一个普通文件夹，Mac 版与 Windows 版格式完全相同，不需要账号，也不依赖任何服务器。

## 核心特性

- **与论文对话**：阅读器侧栏直接调用本机已安装的 20 种 AI 智能体（Claude Code、Codex、Gemini CLI 等），回答中的页码可点击定位到原句，回答可一键存入笔记。
- **框架图导览**：智能体把论文中的框架图放进回答，逐个模块标出并讲解，可在独立画布中展开、缩放和手动调整。
- **保留排版的整篇翻译**：公式、表格、插图文字与版式原样保留，支持 41 种翻译服务，可直接使用已登录的智能体，无需另配密钥。
- **批注属于 PDF**：高亮、便签、文本框、手绘、方框全部写入 PDF 文件，任何阅读器都能看到；笔记为标准 Markdown。
- **为 AI 开放的文献库**：内置 MCP 服务器（32 个工具）与命令行工具 `folio-cli`，一键接入 19 种智能体，可设为只读。
- **跨平台、本地优先**：Mac 与 Windows 功能对齐，文献库放进同步盘即可两端共用；不收集任何使用数据，MIT 开源。

## 与论文对话

<img src="assets/screenshots/chat.jpg" alt="阅读器右侧的对话：框架图固定在顶部，下方是逐个模块的讲解" width="100%">

阅读器右侧栏分为“笔记 | 对话”两个标签（⌘L / Ctrl+L）。对话直接使用这台电脑上已经安装并登录的智能体，支持 Codex、Claude Code、Gemini CLI、Antigravity、Pi、Grok CLI、Qwen Code、Kimi Code、DeepSeek、Amp 等 20 种，无需在 Folio 中另行配置模型或密钥。

- **完整的上下文**：正在读的论文以虚线标签出现在输入框上方，点一下就加入对话，论文原文件直接交给智能体（图、表、公式都在），连同批注和笔记；也可以用“@”或“+”从文献库中再加入几篇，或把条目、分组直接拖进对话。
- **可核对的回答**：回答中的页码（如 `p.5`）可点击，跳转到原文并选中引用的句子；多页引用的每一页都可点击。
- **结构清晰**：智能体的思考与工具调用折叠为一行摘要（如“读取 8 处 · 运行 3 条命令”），长回答顶部提供目录；公式、表格、代码高亮均正确显示。
- **内置阅读技能**：精读讲解、解读图表、推导公式、审稿视角、对照代码讲解、术语表、生成笔记；也可以从仓库链接或本机文件夹添加自己的技能。
- **不打断阅读**：离开正在回答的对话时，回答在后台继续完成并保存；中途可以换智能体，新的智能体会接过之前的问答。
- **沉淀为笔记**：回答一键插入笔记，保留 LaTeX 公式与可跳转的页码链接。
- **文献库级对话**：在主界面检查器的“对话”中综述、对比多篇论文，或按主题整理分组；与阅读器共用同一份历史。

## 框架图导览

<img src="assets/screenshots/canvas.jpg" alt="框架图导览画布：镜头移到当前模块，讲解卡片位于图旁" width="100%">

请智能体“导览框架图”，它会把论文里的整张框架图放进回答，并沿图中画好的边框把每个模块用虚线框标出。框图下方是当前模块的讲解，按“作用 → 输入 → 处理过程 → 输出 → 设计理由（附消融证据）→ 代码对应”展开。

点 ⤢ 可在独立的大画布中展开：镜头依次移到各个模块，其余部分变暗，讲解在图旁单独成栏；←/→ 切换模块，滚轮缩放，拖动平移。识别不准的虚线框可以直接拖动或缩放，修改随对话保存，点 ↺ 恢复自动识别的范围。

## 保留排版的整篇翻译

<img src="assets/screenshots/parallel.jpg" alt="对照阅读：左侧原文，右侧保留排版的译文" width="100%">

翻译引擎内置于 Folio，无需额外安装。译文沿用原文的版式：公式逐字形保留，表格逐格翻译，插图中的文字原位替换，居中、对齐与对称关系不变；译文中的引用和章节链接仍可点击。翻译过程中即可开始对照阅读，多篇论文可以批量翻译。

- **术语一致**：大模型先通读标题、摘要与图注，确定术语译法后再翻译全文；术语表跨论文复用，你修改过的译法不会被覆盖。
- **费用可控**：使用付费服务前先估算 tokens 与费用；已翻译的段落会缓存，不重复计费。
- **结果可靠**：回复以流式接收，进度条反映真实进度；漏译、原样返回或丢失公式的段落会自动补译。
- **划词翻译**：选中句子按 ⌥D / Alt+D，译文显示在原文下方，可连同原文加入笔记。
- **编辑 PDF 文字**：在编辑模式下直接修改译文中的词句，沿用原字体、字号与词距，只重排受影响的几行。

## 阅读与批注

<img src="assets/screenshots/reader.jpg" alt="阅读器：左侧批注列表，正文中的高亮与便签" width="100%">

论文在标签页中打开，右键标签页选“在文献库中显示”，即可回到论文在文献库中的位置。高亮、下划线、删除线、便签、文本框、手绘、方框与橡皮擦都直接写入 PDF 文件本身，不锁定在任何软件的数据库里。Folio 记住每篇论文的阅读位置；扫描版 PDF 会自动识别文字，之后可像普通论文一样选择、搜索和翻译。

## 服务自由选择

<img src="assets/screenshots/settings.jpg" alt="设置窗口：翻译服务、语言与输出版式" width="100%">

翻译服务涵盖免费接口、Ollama 等本地模型、17 种大模型与机器翻译 API，以及本机已登录的 20 种智能体，共 41 种；Mac 上还可使用离线的 Apple 系统翻译。全文翻译与划词翻译可以分别选择服务。设置窗口按“Folio 本身”和“服务与集成”分组，支持搜索，每一项都附有说明。

## 功能一览

| | |
| --- | --- |
| **添加文献** | 拖入 PDF，几秒内识别标题、作者、期刊、DOI（Zotero 识别服务、Crossref、arXiv、OpenAlex、DBLP、CVF）；也可按 DOI、arXiv 编号、ISBN 添加，找不到时手动匹配 |
| **整理** | 最多四级分组、彩色标签、阅读状态、星级评分、回收站；全文搜索覆盖 PDF 正文；一个条目可挂多个文件 |
| **参考文献与关联图** | 为论文添加参考文献和相关论文，或在线查找后一次加入并下载免费 PDF；关联图显示文献库中论文之间的引用关系 |
| **期刊指标** | 填写 easyScholar 密钥后显示中科院分区、JCR 分区、影响因子与 CCF 等级，并可排序 |
| **阅读** | 标签页阅读、阅读位置记忆、快速预览（空格键）、扫描件 OCR、从标签页回到文献库中的位置 |
| **批注** | 高亮、下划线、删除线、便签、文本框、手绘、方框，全部写入 PDF |
| **翻译** | 保留排版的整篇翻译、批量翻译、对照阅读、划词翻译、术语表、费用估算、段落缓存 |
| **编辑 PDF** | 原位修改 PDF 文字，沿用原字体与排版，可撤销 |
| **笔记** | 每个条目一篇 Markdown 笔记，支持公式排版、斜杠菜单与块拖动 |
| **阅读对话** | 20 种本机智能体、可点击的页码引用、框架图导览、对照代码讲解、内置与自定义技能、后台完成、插入笔记 |
| **引用与导出** | GB/T 7714-2015、APA、IEEE、MLA、Chicago、Harvard、Vancouver、Nature、BibTeX；导出 BibTeX、RIS、CSL JSON |
| **浏览器插件** | Chrome、Edge、Brave、Arc、Firefox，Mac 上另有 Safari；单篇保存（可同时保存 PDF、参考文献与相关论文）与搜索结果页批量保存 |
| **AI 接入** | MCP 服务器（32 个工具）、`folio-cli`、Folio 技能，一键接入 19 种智能体，可设为只读 |
| **迁移** | 从 Zotero 导入条目、PDF、分组、标签、批注与笔记，不修改 Zotero 数据 |
| **外观与语言** | 深色模式；macOS 26 上为 Liquid Glass，Windows 11 上为亚克力；简体中文与英文界面 |
| **更新** | 应用内检查更新，后台下载并校验，重启即完成安装 |

## 安装

在 [Releases](https://github.com/Alonemo-Nnqc/Folio/releases/latest) 下载对应系统的安装包。此后的版本通过应用内更新自动安装。

| 系统 | 要求 | 安装包 |
| --- | --- | --- |
| macOS | macOS 14 Sonoma 及以上，Apple 芯片或 Intel | `Folio-x.y.z-macOS.dmg` |
| Windows（Intel / AMD） | Windows 10 2004 及以上 | `Folio-x.y.z-Windows-x64-Setup.exe` |
| Windows（ARM） | Windows 10 2004 及以上 | `Folio-x.y.z-Windows-ARM64-Setup.exe` |

**macOS**：打开 DMG，把 Folio 拖入“应用程序”文件夹。Folio 尚未经过 Apple 公证，首次打开时请前往 **系统设置 ▸ 隐私与安全性**，在页面底部点 **仍要打开**；也可以在终端中运行：

```bash
xattr -dr com.apple.quarantine /Applications/Folio.app
```

**Windows**：运行安装程序即可，无需管理员权限，也无需另装 .NET。Folio 尚无代码签名，如出现“Windows 已保护你的电脑”，点 **更多信息** ▸ **仍要运行**。详见 [windows/README.md](windows/README.md#安装)。

## 快速上手

首次启动时，欢迎向导会引导你完成几项可选设置：导入 Zotero 文献库、安装浏览器插件、为本机智能体添加 MCP 与技能、选择翻译服务。

1. **添加论文**：把 PDF 拖进窗口，或按 ⌘O / Ctrl+O；按 ⇧⌘O / Ctrl+Shift+O 可通过 DOI、arXiv 编号或 ISBN 添加。
2. **阅读与批注**：双击条目在标签页中打开，用顶部工具栏添加高亮和便签。
3. **翻译**：在条目上右键 ▸ 翻译全文…，翻译开始后即可对照阅读。想在手动翻译完成时收到系统提醒，可在「设置 ▸ 翻译」开启「PDF 翻译完成通知」。
4. **对话**：在阅读器中按 ⌘L / Ctrl+L，选择智能体后直接提问。

| | macOS | Windows |
| --- | --- | --- |
| 添加文件 | ⌘O | Ctrl+O |
| 按 DOI / arXiv / ISBN 添加 | ⇧⌘O | Ctrl+Shift+O |
| 打开对话 | ⌘L | Ctrl+L |
| 划词翻译（默认） | ⌥D | Alt+D |
| 在文献库中显示 | ⌥⌘L | 右键标签页 |
| 默认文献库位置 | `~/Folio` | 用户文件夹下的 `Folio` |

完整的图文说明见 **[使用文档](https://alonemo-nnqc.github.io/Folio/docs.html)**，也可在 Mac 的“帮助”菜单或 Windows 的 设置 ▸ 通用 ▸ 帮助 中打开。

## AI 接入

`folio-cli` 随应用一起安装（Mac 位于 `/Applications/Folio.app/Contents/MacOS/folio-cli`，Windows 位于 `Folio.exe` 旁）：

- `folio-cli mcp`：stdio 方式的 MCP 服务器，提供 32 个工具，涵盖检索（作者、年份、标签、全文）、读取全文与批注、以图片查看页面、9 种格式的引用、导入导出、按 DOI / arXiv / PDF / 网址添加、分组与标签管理、笔记，以及读取阅读器状态、翻页、添加高亮。
- `folio-cli search | get | cite | export | add | open`：供只能运行命令的智能体使用；`folio-cli status` 检查文献库与权限。
- Folio 技能（`SKILL.md`）说明如何按描述找到论文、准确引用，以及哪些操作需要先征得同意。

在 **设置 ▸ MCP**（Windows 版为 **设置 ▸ AI**）中，Folio 只列出本机可用的智能体，每个智能体有“MCP”“技能”两个开关，按各智能体官方的方式写入配置，修改前自动备份，关闭即移除。关闭“允许 AI 修改文献库”后，智能体只能检索和读取。VS Code、Zed、Windsurf 等应用可通过“拷贝 MCP 配置”手动添加。

## 浏览器插件

Folio 运行时在 `127.0.0.1:23120` 提供本地连接服务，只接受浏览器扩展的请求，可在 设置 ▸ 浏览器 中关闭。设置中提供分步安装引导：

- **Chrome、Edge、Brave、Arc 等**：在设置中点“安装…”，然后在浏览器扩展页打开“开发者模式”，选择“加载已解压的扩展程序”并指向 Folio 准备好的文件夹。Folio 更新后扩展文件随之更新。
- **Firefox**：在 `about:debugging` 中“临时载入附加组件”。
- **Safari（Mac）**：扩展随 Folio.app 提供。在 Safari 设置 ▸ 高级 中打开“显示网页开发者功能”，在 开发者 中勾选“允许未签名的扩展”（每次重新打开 Safari 后需再次勾选），然后在 扩展 中启用“Folio 文献保存”。

## 隐私

Folio 不收集任何使用数据，文献库完全保存在本地。API 密钥由系统加密保存（Mac 使用钥匙串，Windows 使用 DPAPI）。Folio 只在以下情况访问网络：

- **识别元数据**：向 Zotero 识别服务、Crossref、arXiv、OpenAlex、DBLP 等查询，Zotero 识别服务可在设置中关闭。
- **翻译**：把论文文本发送给你选择的翻译服务；本地模型与 Apple 系统翻译不经过网络。
- **阅读对话**：由你选择的智能体按其自身的方式访问它的服务；Folio 不代为上传任何内容。
- **检查更新**：从 GitHub Releases 读取版本信息，可在设置中关闭自动检查。

## 从源码构建

```bash
git clone https://github.com/Alonemo-Nnqc/Folio.git
```

**macOS**：需要 Xcode 27 及以上与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`），不需要 Apple 开发者账号。

```bash
cd Folio/macos
script/build_and_run.sh
```

**Windows**：需要 .NET 10 SDK、Node 22 与 pnpm，步骤见 [windows/README.md](windows/README.md#构建与测试)。

工程结构、测试与发布流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。README 与产品主页的截图由 [`macos/script/screenshots`](macos/script/screenshots) 生成。

## 参与贡献

欢迎提交 [Issue](https://github.com/Alonemo-Nnqc/Folio/issues) 与 Pull Request。开始之前请阅读 [贡献指南](CONTRIBUTING.md) 与 [行为准则](CODE_OF_CONDUCT.md)；安全问题请按 [安全策略](SECURITY.md) 私下报告。版本变更见 [CHANGELOG.md](CHANGELOG.md)。

## 致谢

Folio 建立在许多优秀的开源项目与服务之上，包括 [GRDB.swift](https://github.com/groue/GRDB.swift)、[Sparkle](https://github.com/sparkle-project/Sparkle)、[pdf.js](https://github.com/mozilla/pdf.js)、[PdfPig](https://github.com/UglyToad/PdfPig)、[SkiaSharp](https://github.com/mono/SkiaSharp)、[React](https://github.com/facebook/react)、[citeproc-js](https://github.com/Juris-M/citeproc-js)、[CSL 样式](https://citationstyles.org)与 [Zotero 识别服务](https://www.zotero.org)。完整列表与许可证见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

## 许可证

Folio 以 [MIT 许可证](LICENSE) 开源，随附的第三方组件遵循各自的许可证。
