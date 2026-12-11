# 桌面伴侣（Antigravity Desktop Buddy）一键卸载脚本
# 自动从 ~/.gemini/config/mcp_config.json 与 hooks.json 移除插件配置（不会删除你的其他 MCP）

$ErrorActionPreference = "Stop"

$geminiCfgDir  = Join-Path $env:USERPROFILE ".gemini\config"
$mcpConfigPath = Join-Path $geminiCfgDir "mcp_config.json"
$hooksPath     = Join-Path $geminiCfgDir "hooks.json"

function Write-Utf8NoBom([string]$path, [string]$text) {
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

# 1) 结束正在运行的桌面伴侣挂件
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*buddy-overlay.ps1*" -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

# 2) 从 mcp_config.json 移除 desktop-buddy
if (Test-Path $mcpConfigPath) {
    $loaded = Get-Content $mcpConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($loaded.mcpServers -and ($loaded.mcpServers.PSObject.Properties.Name -contains "desktop-buddy")) {
        $servers = [ordered]@{}
        foreach ($p in $loaded.mcpServers.PSObject.Properties) {
            if ($p.Name -ne "desktop-buddy") { $servers[$p.Name] = $p.Value }
        }
        Write-Utf8NoBom $mcpConfigPath ([ordered]@{ mcpServers = $servers } | ConvertTo-Json -Depth 12)
        Write-Host "[1/2] 已从 mcp_config.json 移除 desktop-buddy" -ForegroundColor Green
    }
}

# 3) 从 hooks.json 移除 buddy-hook.py 条目
if (Test-Path $hooksPath) {
    $loadedH = Get-Content $hooksPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($loadedH.hooks) {
        $hMap = [ordered]@{}
        foreach ($p in $loadedH.hooks.PSObject.Properties) {
            $kept = @()
            foreach ($entry in @($p.Value)) {
                if (($entry | ConvertTo-Json -Depth 8 -Compress) -notlike "*buddy-hook.py*") {
                    $kept += $entry
                }
            }
            if ($kept.Count -gt 0) { $hMap[$p.Name] = $kept }
        }
        Write-Utf8NoBom $hooksPath ([ordered]@{ hooks = $hMap } | ConvertTo-Json -Depth 12)
        Write-Host "[2/2] 已从 hooks.json 移除桌面伴侣钩子" -ForegroundColor Green
    }
}

Write-Host "卸载完成！重开 Antigravity 后桌面伴侣将不再启动。" -ForegroundColor Cyan
