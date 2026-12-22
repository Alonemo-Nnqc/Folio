#Requires -Version 5.1
<#
.SYNOPSIS
    构建 Folio for Windows 桌面应用：先生成 Web 前端，再编译（或发布）C# 外壳。

.DESCRIPTION
    默认执行官方开发构建（等价于官方 README 的两条命令）：
        pnpm --dir web build
        dotnet build src/Folio.Desktop -p:Platform=x64
    可执行文件位于
        windows\src\Folio.Desktop\bin\x64\Debug\net10.0-windows10.0.19041.0\win-x64\Folio.exe

    指定 -Publish 时按官方发布流程生成自包含的发布目录 windows\publish：
        dotnet publish src/Folio.Desktop -c Release -r win-x64 -p:Platform=x64 -o publish
        dotnet publish src/Folio.Cli -c Release -r win-x64 --self-contained -o publish
    该目录不含 unins000.exe，因此不会触发应用内自动更新（详见 THEMES.md「自动更新与自定义构建」）。

    需要 .NET 10 SDK（global.json 要求 10.0.100+）。若 PATH 中的 dotnet 没有 SDK，
    脚本会尝试用户级安装目录（%LOCALAPPDATA%\Microsoft\dotnet、%USERPROFILE%\.dotnet）。

.PARAMETER Configuration
    开发构建使用的配置，Debug（默认）或 Release。

.PARAMETER Publish
    按官方发布流程输出自包含目录 windows\publish（固定使用 Release，win-x64）。

.PARAMETER SkipWeb
    跳过 Web 前端构建，直接编译外壳（适用于只改了 C# 代码时）。

.PARAMETER Version
    覆盖程序集版本号（对应官方的 -p:Version=x.y.z）。未指定时为 Directory.Build.props 的 1.0.0。

.EXAMPLE
    .\scripts\build-desktop.ps1
    .\scripts\build-desktop.ps1 -Publish
    .\scripts\build-desktop.ps1 -SkipWeb -Configuration Release
#>
[CmdletBinding()]
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",
    [switch]$Publish,
    [switch]$SkipWeb,
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$windows = Join-Path $root "windows"

function Find-Dotnet {
    # A dotnet that actually has an SDK installed: a runtime-only install cannot build.
    $candidates = @()
    $onPath = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($onPath) { $candidates += $onPath.Source }
    $candidates += (Join-Path $env:LOCALAPPDATA "Microsoft\dotnet\dotnet.exe")
    $candidates += (Join-Path $env:USERPROFILE ".dotnet\dotnet.exe")
    foreach ($candidate in $candidates) {
        if (-not (Test-Path $candidate)) { continue }
        $sdks = & $candidate --list-sdks 2>$null
        if ($LASTEXITCODE -eq 0 -and $sdks) { return $candidate }
    }
    throw "未找到带 SDK 的 .NET 10。请安装 .NET 10 SDK：https://dotnet.microsoft.com/download"
}

$dotnet = Find-Dotnet
Write-Host "使用 .NET SDK：$dotnet"

if (-not $SkipWeb) {
    & (Join-Path $PSScriptRoot "build-web.ps1")
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$versionArgs = @()
if ($Version) { $versionArgs += "-p:Version=$Version" }

Push-Location $windows
try {
    if ($Publish) {
        Write-Host "发布桌面外壳（Release，win-x64，自包含）到 windows\publish …"
        & $dotnet publish src/Folio.Desktop -c Release -r win-x64 -p:Platform=x64 @versionArgs -o publish
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        Write-Host "发布 folio-cli（MCP 服务器与命令行）…"
        & $dotnet publish src/Folio.Cli -c Release -r win-x64 --self-contained @versionArgs -o publish
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        Write-Host "完成：运行 $(Join-Path $windows 'publish\Folio.exe')"
    } else {
        Write-Host "编译桌面外壳（$Configuration，x64）…"
        & $dotnet build src/Folio.Desktop -c $Configuration -p:Platform=x64 @versionArgs
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        $exe = Join-Path $windows "src\Folio.Desktop\bin\x64\$Configuration\net10.0-windows10.0.19041.0\win-x64\Folio.exe"
        Write-Host "完成：运行 $exe"
    }
} finally {
    Pop-Location
}
