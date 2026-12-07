# Folio 产品主页

<https://alonemo-nnqc.github.io/Folio/> 的源文件：纯静态页面，没有构建步骤和依赖。推送到 `main` 后由 `.github/workflows/pages.yml` 发布到 GitHub Pages。

```bash
python3 -m http.server 8000 --directory website   # 本地预览：http://localhost:8000
```

- `index.html`：页面结构与简体中文文案；英文文案在 `assets/js/main.js` 的 `EN` 中，按浏览器语言自动切换，导航栏可手动切换
- `docs.html`：使用指南（简体中文，主要章节配有 `assets/img/shots/` 中的截图），覆盖全部功能、每个设置项和每个翻译服务需要填写的内容；样式在 `assets/css/docs.css`，目录高亮、搜索与小屏目录菜单在 `assets/js/docs.js`
- `assets/css/style.css`：样式与动画（`prefers-reduced-motion` 时关闭动画）
- `assets/js/main.js`：滚动驱动的动画、引用格式轮播、终端打字效果、语言切换；下载按钮通过 GitHub API 按访客的系统指向最新的 macOS 或 Windows 安装包，请求失败时指向 Releases 页面
- `assets/img/`：全部是 Folio 的真实界面，已转为 WebP。
  - `shots/`：主页各节的主截图（`library`、`reader`、`chat`、`canvas`、`parallel`、`settings`，英文版带 `_en` 后缀），以及 `settings_ai`（`_en`），由 `macos/script/screenshots/capture.sh` 生成（见 CONTRIBUTING.md）；`<img>` 的 `data-src-en` 指定英文界面使用的图片
  - 其他 Mac 截图（`library_*`、`selection`、`edit`、`glossary`、`translate_sheet`）由应用的 `-FolioPreviewSnapshot` 钩子在文献库副本上绘制（见 `macos/Folio/App/PreviewHooks.swift`）；`import_*`、`reader`、`translating`、`search`、`tag_mustread` 来自早先的宣传片素材
  - Windows 截图（`library_windows`、`quicklook_windows*`）由 `windows/web` 的界面和模拟数据在无头 Chrome 中渲染，快速预览载入的是真实论文 PDF
