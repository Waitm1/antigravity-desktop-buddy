# 桌面伴侣（Antigravity Desktop Buddy）一键安装脚本
# 用法：在项目根目录右键「使用 PowerShell 运行」，或在终端执行 .\install.ps1

$ErrorActionPreference = "Stop"

$rootDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$hostPy     = Join-Path $rootDir "core\host.py"
$scannerPy  = Join-Path $rootDir "core\scanner.py"
$hookPy     = Join-Path $rootDir "hooks\buddy-hook.py"

$geminiCfgDir  = Join-Path $env:USERPROFILE ".gemini\config"
$mcpConfigPath = Join-Path $geminiCfgDir "mcp_config.json"
$hooksPath     = Join-Path $geminiCfgDir "hooks.json"

function Write-Utf8NoBom([string]$path, [string]$text) {
    $dir = Split-Path -Parent $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Resolve-PythonExe {
    $dshPy = Join-Path $env:USERPROFILE ".dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe"
    if (Test-Path $dshPy) { return $dshPy }
    foreach ($name in @("python.exe", "python", "python3")) {
        $c = Get-Command $name -ErrorAction SilentlyContinue
        if ($c -and $c.Source -and (Test-Path $c.Source) -and ($c.Source -notlike "*WindowsApps*")) {
            return $c.Source
        }
    }
    throw "未找到可用的 Python 3.8+，请先安装 Python 并勾选 Add to PATH。"
}

Write-Host "=== 桌面伴侣（Antigravity Desktop Buddy）安装程序 ===" -ForegroundColor Cyan
$pyExe = Resolve-PythonExe
Write-Host "[1/4] 检测到 Python: $pyExe" -ForegroundColor Green

if (-not (Test-Path $geminiCfgDir)) {
    New-Item -ItemType Directory -Path $geminiCfgDir -Force | Out-Null
}

# 1) 注册 desktop-buddy 生命周期宿主到 mcp_config.json（无损合并）
$mcpObj = [ordered]@{ mcpServers = [ordered]@{} }
if (Test-Path $mcpConfigPath) {
    Copy-Item $mcpConfigPath ($mcpConfigPath + ".bak") -Force
    $loaded = Get-Content $mcpConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $servers = [ordered]@{}
    if ($loaded.mcpServers) {
        foreach ($p in $loaded.mcpServers.PSObject.Properties) { $servers[$p.Name] = $p.Value }
    }
    $mcpObj.mcpServers = $servers
}
$mcpObj.mcpServers["desktop-buddy"] = [ordered]@{
    command = $pyExe
    args    = @($hostPy)
}
Write-Utf8NoBom $mcpConfigPath ($mcpObj | ConvertTo-Json -Depth 12)
Write-Host "[2/4] 已注册 desktop-buddy 宿主 MCP -> $mcpConfigPath" -ForegroundColor Green

# 2) 注册实时状态与纸飞机交互钩子到 hooks.json（无损合并）
$hookEvents = @(
    @{ ev = "SessionStart";  matcher = $null;            arg = "session_start" },
    @{ ev = "PreInvocation"; matcher = $null;            arg = "pre_invocation" },
    @{ ev = "PreToolUse";    matcher = "call_mcp_tool";  arg = "pre_tool" },
    @{ ev = "PostToolUse";   matcher = "call_mcp_tool";  arg = "post_tool" },
    @{ ev = "Stop";          matcher = $null;            arg = "stop" }
)

$hooksRoot = [ordered]@{ hooks = [ordered]@{} }
if (Test-Path $hooksPath) {
    Copy-Item $hooksPath ($hooksPath + ".bak") -Force
    $loadedH = Get-Content $hooksPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $hMap = [ordered]@{}
    if ($loadedH.hooks) {
        foreach ($p in $loadedH.hooks.PSObject.Properties) { $hMap[$p.Name] = @($p.Value) }
    }
    $hooksRoot.hooks = $hMap
}

foreach ($item in $hookEvents) {
    $evName = $item.ev
    $cmdStr = "`"$pyExe`" `"$hookPy`" $($item.arg)"
    $existing = if ($hooksRoot.hooks.Contains($evName)) { @($hooksRoot.hooks[$evName]) } else { @() }
    # 移除旧的同插件钩子，避免重复注册
    $filtered = @()
    foreach ($entry in $existing) {
        $j = ($entry | ConvertTo-Json -Depth 8 -Compress)
        if ($j -notlike "*buddy-hook.py*") { $filtered += $entry }
    }
    $newEntry = [ordered]@{}
    if ($item.matcher) { $newEntry["matcher"] = $item.matcher }
    $newEntry["hooks"] = @(
        [ordered]@{
            type    = "command"
            command = $cmdStr
        }
    )
    $filtered += $newEntry
    $hooksRoot.hooks[$evName] = $filtered
}
Write-Utf8NoBom $hooksPath ($hooksRoot | ConvertTo-Json -Depth 12)
Write-Host "[3/4] 已注册实时交互钩子 -> $hooksPath" -ForegroundColor Green

# 3) 执行首次模型自动扫描
& $pyExe $scannerPy
Write-Host "[4/4] 首次大模型自动扫描完成！" -ForegroundColor Green
Write-Host ""
Write-Host "安装成功！请重启 Antigravity 客户端，桌面伴侣将自动随软件星光出场。" -ForegroundColor Cyan
