#Requires -Version 5.1
<#
.SYNOPSIS
    启动 Folio 的 Web 开发服务器（官方 Mock 数据，不需要 Windows 桌面外壳）。

.DESCRIPTION
    等价于官方命令：pnpm --dir web dev（在 windows 目录下执行）。
    服务器只监听本机，浏览器打开 http://localhost:5199/ 即可。
    预览主题：http://localhost:5199/?theme=minimal&mode=dark（theme: default / minimal / nord；mode: light / dark）。
    设置窗口：http://localhost:5199/?theme=minimal&mode=dark#settings。

.PARAMETER Host
    允许覆盖 vite 的监听地址（默认仅本机 localhost）。除非确有必要，不要传给公网地址。

.EXAMPLE
    .\scripts\start-web.ps1
#>
[CmdletBinding()]
param(
    [string]$HostAddress = ""
)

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
    Write-Host "首次运行：安装 Web 依赖（pnpm --dir web install）…"
    Push-Location $windows
    try {
        pnpm --dir web install
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    } finally {
        Pop-Location
    }
}

Write-Host "Folio Web 开发服务器：http://localhost:5199/ （仅本机可访问，Ctrl+C 停止）"
Push-Location $windows
try {
    if ($HostAddress) {
        pnpm --dir web dev -- --host $HostAddress
    } else {
        pnpm --dir web dev
    }
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
