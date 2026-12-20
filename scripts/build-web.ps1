#Requires -Version 5.1
<#
.SYNOPSIS
    构建 Folio 的 Web 前端生产包，输出到 windows\src\Folio.Desktop\wwwroot。

.DESCRIPTION
    等价于官方命令：pnpm --dir web build（在 windows 目录下执行）。
    该命令依次执行 TypeScript 类型检查（tsc --noEmit）、复制 pdf.js 资源、vite 打包，
    产物由桌面外壳（Folio.Desktop）通过虚拟主机加载，因此不需要单独部署。

.EXAMPLE
    .\scripts\build-web.ps1
#>
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$windows = Join-Path $root "windows"
$web = Join-Path $windows "web"

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    throw "未找到 Node.js。请先安装 Node 22 或更新版本。"
}
if (-not (Get-Command pnpm -ErrorAction SilentlyContinue)) {
    throw "未找到 pnpm。请先安装 pnpm（例如 corepack enable pnpm 或 npm install -g pnpm）。"
}

if (-not (Test-Path (Join-Path $web "node_modules"))) {
    Write-Host "未找到 node_modules，先安装 Web 依赖（pnpm --dir web install）…"
    Push-Location $windows
    try {
        pnpm --dir web install
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    } finally {
        Pop-Location
    }
}

Write-Host "构建 Web 前端（类型检查 + 复制 pdf.js + vite build）…"
Push-Location $windows
try {
    pnpm --dir web build
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Pop-Location
}

Write-Host "完成：$web -> $(Join-Path $windows 'src\Folio.Desktop\wwwroot')"
