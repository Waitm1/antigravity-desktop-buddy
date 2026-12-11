# 通用多模型桌面伴侣 —— 动态 N 角色 WPF 渲染引擎
# 自动根据 data/discovered-models.json 动态创建对应数量的独立透明形象（不限数量）

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Global\AntigravityMultiBuddyV2", [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class MultiBuddyWin32 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

    public static void MakeClickThrough(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return;
        int ex = GetWindowLong(hWnd, -20);
        SetWindowLong(hWnd, -20, ex | 0x00000020 | 0x00000080 | 0x08000000);
    }

    public static void RestoreAndFocus(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return;
        if (IsIconic(hWnd)) ShowWindow(hWnd, 9);
        IntPtr fg = GetForegroundWindow();
        uint curTid = GetCurrentThreadId();
        uint fgTid = 0, targetTid = 0, dummy = 0;
        if (fg != IntPtr.Zero) fgTid = GetWindowThreadProcessId(fg, out dummy);
        targetTid = GetWindowThreadProcessId(hWnd, out dummy);
        if (fgTid != 0 && fgTid != curTid) AttachThreadInput(curTid, fgTid, true);
        if (targetTid != 0 && targetTid != curTid) AttachThreadInput(curTid, targetTid, true);
        BringWindowToTop(hWnd);
        SetForegroundWindow(hWnd);
        if (targetTid != 0 && targetTid != curTid) AttachThreadInput(curTid, targetTid, false);
        if (fgTid != 0 && fgTid != curTid) AttachThreadInput(curTid, fgTid, false);
    }

    public class AgyWinInfo {
        public bool Found;
        public bool IsMinimized;
        public IntPtr Hwnd;
    }

    public static AgyWinInfo FindAntigravity() {
        var info = new AgyWinInfo();
        var pids = new HashSet<uint>();
        foreach (var p in Process.GetProcessesByName("Antigravity")) pids.Add((uint)p.Id);
        if (pids.Count == 0) return info;

        IntPtr best = IntPtr.Zero;
        long bestArea = 0;
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            uint pid = 0; GetWindowThreadProcessId(hWnd, out pid);
            if (!pids.Contains(pid)) return true;
            bool iconic = IsIconic(hWnd);
            RECT r; if (!GetWindowRect(hWnd, out r)) return true;
            long w = r.Right - r.Left, h = r.Bottom - r.Top;
            if (!iconic && (w < 300 || h < 200)) return true;
            if (iconic && GetWindowTextLength(hWnd) == 0) return true;
            long area = iconic ? 100000L : (w * h);
            if (area > bestArea) { bestArea = area; best = hWnd; }
            return true;
        }, IntPtr.Zero);

        if (best != IntPtr.Zero) {
            info.Found = true;
            info.Hwnd = best;
            info.IsMinimized = IsIconic(best);
        }
        return info;
    }
}
"@

$scriptDir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir        = Split-Path -Parent $scriptDir
$dataDir        = Join-Path $rootDir "data"
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }

$discoveredPath = Join-Path $dataDir "discovered-models.json"
$statusPath     = Join-Path $dataDir "status.json"
$summaryPath    = Join-Path $dataDir "last-file-summary.json"
$posPath        = Join-Path $dataDir "buddy-pos.json"
$pidPath        = Join-Path $dataDir "overlay.pid"
$scannerScript  = Join-Path $rootDir "core\scanner.py"
$analyzeScript  = Join-Path $rootDir "core\analyze-file.py"
function Resolve-PythonExe {
    $candidates = @(
        (Join-Path $env:USERPROFILE ".dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe")
    )
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    foreach ($cmdName in @("python.exe", "python", "python3")) {
        $cmd = Get-Command $cmdName -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -and (Test-Path $cmd.Source)) { return $cmd.Source }
    }
    return "python"
}
$pythonExe      = Resolve-PythonExe
$mcpConfigPath  = Join-Path $env:USERPROFILE ".gemini\config\mcp_config.json"

function Write-Utf8NoBom([string]$path, [string]$text) {
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

# 记录自身 PID，供 buddy-hook.py 快速判断是否已运行
try { Write-Utf8NoBom $pidPath ([string]$PID) } catch {}

# 触发一次后台/同步扫描，确保 discovered-models.json 与实时余额最新
function Invoke-Scanner([bool]$wait = $false) {
    if (-not ((Test-Path $pythonExe) -and (Test-Path $scannerScript))) { return }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $pythonExe
        $psi.Arguments = "`"$scannerScript`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        if ($wait -and $p) { [void]$p.WaitForExit(5000) }
    } catch {}
}

if (-not (Test-Path $discoveredPath)) { Invoke-Scanner $true } else { Invoke-Scanner $false }

$script:SavedPositions = @{}
if (Test-Path $posPath) {
    try {
        $po = Get-Content $posPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $po.PSObject.Properties) {
            if ($prop.Value -and $null -ne $prop.Value.left -and $null -ne $prop.Value.top) {
                $script:SavedPositions[$prop.Name] = @{ left = [double]$prop.Value.left; top = [double]$prop.Value.top }
            }
        }
        # 兼容旧版 agyLeft / dsLeft 格式
        if ($null -ne $po.agyLeft -and -not $script:SavedPositions.ContainsKey("antigravity")) {
            $script:SavedPositions["antigravity"] = @{ left = [double]$po.agyLeft; top = [double]$po.agyTop }
        }
        if ($null -ne $po.dsLeft -and -not $script:SavedPositions.ContainsKey("deepseek")) {
            $script:SavedPositions["deepseek"] = @{ left = [double]$po.dsLeft; top = [double]$po.dsTop }
        }
    } catch {}
}

$script:Buddies = [ordered]@{}   # id -> hashtable of window, controls, config, anim state
$script:StatusData = $null
$script:ActivePopup = $null
$script:HoverPopup = $null
$script:SummaryPopup = $null
$script:ToastPopup = $null
$script:IsClosing = $false
$script:IsFadingOut = $false
$script:FadeOutStart = -1.0
$script:Tick = 0
$script:MissAgyCount = 0
$script:LastMcpMtime = if (Test-Path $mcpConfigPath) { (Get-Item $mcpConfigPath).LastWriteTimeUtc.Ticks } else { 0L }
$script:LastDiscoveredMtime = 0L
$script:Rng = New-Object System.Random

$script:LastPlaneSeq = 0L
$script:LastReplaySeq = 0L
if (Test-Path $statusPath) {
    try {
        $initSt = Get-Content $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($initSt.plane -and $initSt.plane.seq) { $script:LastPlaneSeq = [long]$initSt.plane.seq }
        if ($initSt.replay_enter -and $initSt.replay_enter.seq) { $script:LastReplaySeq = [long]$initSt.replay_enter.seq }
    } catch {}
}

$script:LastSummarySeq = 0L
if (Test-Path $summaryPath) {
    try {
        $initSum = Get-Content $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($initSum.seq) { $script:LastSummarySeq = [long]$initSum.seq }
    } catch {}
}

function Save-AllPositions {
    try {
        $out = @{}
        foreach ($id in $script:Buddies.Keys) {
            $b = $script:Buddies[$id]
            $out[$id] = @{ left = [Math]::Round($b.win.Left, 1); top = [Math]::Round($b.win.Top, 1) }
            $script:SavedPositions[$id] = $out[$id]
        }
        Write-Utf8NoBom $posPath ($out | ConvertTo-Json -Depth 4)
    } catch {}
}

function Format-Tok([double]$n) {
    if ($n -ge 1000000) { return ("{0:0.1}M" -f ($n / 1000000.0)) }
    if ($n -ge 1000) {
        $k = $n / 1000.0
        if ([Math]::Abs($k - [Math]::Round($k)) -lt 0.05) { return ("{0:0}K" -f $k) }
        return ("{0:0.1}K" -f $k)
    }
    return ("{0:0}" -f $n)
}

function New-RingIndicator([double]$pct, [string]$colorHex) {
    $p = [Math]::Max(0.0, [Math]::Min(100.0, $pct))
    $bc = New-Object System.Windows.Media.BrushConverter
    $c = New-Object System.Windows.Controls.Canvas
    $c.Width = 16; $c.Height = 16; $c.VerticalAlignment = "Center"
    $c.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)

    $bg = New-Object System.Windows.Shapes.Ellipse
    $bg.Width = 14; $bg.Height = 14; $bg.Stroke = $bc.ConvertFromString("#383E4A"); $bg.StrokeThickness = 2
    [System.Windows.Controls.Canvas]::SetLeft($bg, 1); [System.Windows.Controls.Canvas]::SetTop($bg, 1)
    [void]$c.Children.Add($bg)

    if ($p -ge 99.5) {
        $fg = New-Object System.Windows.Shapes.Ellipse
        $fg.Width = 14; $fg.Height = 14; $fg.Stroke = $bc.ConvertFromString($colorHex); $fg.StrokeThickness = 2
        [System.Windows.Controls.Canvas]::SetLeft($fg, 1); [System.Windows.Controls.Canvas]::SetTop($fg, 1)
        [void]$c.Children.Add($fg)
    } elseif ($p -gt 0.5) {
        $r = 6.0; $cx = 8.0; $cy = 8.0
        $angle = ($p / 100.0) * 2.0 * [Math]::PI
        $endX = $cx + $r * [Math]::Sin($angle); $endY = $cy - $r * [Math]::Cos($angle)
        $largeArc = if ($p -gt 50.0) { 1 } else { 0 }
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $d = [string]::Format($inv, "M {0:0.##},{1:0.##} A {2:0.##},{2:0.##} 0 {3} 1 {4:0.##},{5:0.##}", $cx, ($cy - $r), $r, $largeArc, $endX, $endY)
        $arc = New-Object System.Windows.Shapes.Path
        $arc.Data = [System.Windows.Media.Geometry]::Parse($d)
        $arc.Stroke = $bc.ConvertFromString($colorHex); $arc.StrokeThickness = 2
        $arc.StrokeStartLineCap = "Round"; $arc.StrokeEndLineCap = "Round"
        [void]$c.Children.Add($arc)
    }
    return $c
}

function Hide-HoverStats {
    if ($null -ne $script:HoverPopup) {
        try { $script:HoverPopup.IsOpen = $false } catch {}
        $script:HoverPopup = $null
    }
}

$toastTimer = New-Object System.Windows.Threading.DispatcherTimer
$toastTimer.Interval = [TimeSpan]::FromMilliseconds(2600)
$toastTimer.Add_Tick({
    $toastTimer.Stop()
    if ($null -ne $script:ToastPopup) { try { $script:ToastPopup.IsOpen = $false } catch {}; $script:ToastPopup = $null }
})

function Show-ToastPill([System.Windows.Window]$ownerWin, [string]$msg, [string]$accentHex) {
    $toastTimer.Stop()
    if ($null -ne $script:ToastPopup) { try { $script:ToastPopup.IsOpen = $false } catch {} }
    $bc = New-Object System.Windows.Media.BrushConverter
    $p = New-Object System.Windows.Controls.Primitives.Popup
    $p.PlacementTarget = $ownerWin; $p.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
    $p.VerticalOffset = -4; $p.HorizontalOffset = -20; $p.AllowsTransparency = $true; $p.StaysOpen = $true; $p.IsHitTestVisible = $false
    $p.PopupAnimation = [System.Windows.Controls.Primitives.PopupAnimation]::Fade
    $b = New-Object System.Windows.Controls.Border
    $b.Background = $bc.ConvertFromString("#F516181F"); $b.BorderBrush = $bc.ConvertFromString($accentHex)
    $b.BorderThickness = New-Object System.Windows.Thickness(1); $b.CornerRadius = New-Object System.Windows.CornerRadius(10)
    $b.Padding = New-Object System.Windows.Thickness(11, 6, 11, 6); $b.Margin = New-Object System.Windows.Thickness(8)
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $msg; $tb.Foreground = $bc.ConvertFromString("#F1F5F9"); $tb.FontSize = 11.5; $tb.FontFamily = "Microsoft YaHei UI"
    $b.Child = $tb; $p.Child = $b; $script:ToastPopup = $p; $p.IsOpen = $true; $toastTimer.Start()
}

function Set-ExternalModel([hashtable]$buddy, [string]$newModel) {
    $srv = $buddy.cfg.mcp_server
    $envKey = $buddy.cfg.model_env_key
    if ($srv -and $envKey -and (Test-Path $mcpConfigPath)) {
        try {
            $cfg = Get-Content $mcpConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $srvObj = $cfg.mcpServers.$srv
            if ($srvObj -and $srvObj.env) {
                $srvObj.env.$envKey = $newModel
                Write-Utf8NoBom $mcpConfigPath ($cfg | ConvertTo-Json -Depth 10)
                $script:LastMcpMtime = (Get-Item $mcpConfigPath).LastWriteTimeUtc.Ticks
            }
        } catch {}
    }
    $buddy.activeModel = $newModel
    $buddy.pillText.Text = $newModel
    try {
        $st = @{}
        if (Test-Path $statusPath) {
            $loaded = Get-Content $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($pr in $loaded.PSObject.Properties) { $st[$pr.Name] = $pr.Value }
        }
        $ms = @{}
        if ($st["models"]) { foreach ($pr in $st["models"].PSObject.Properties) { $ms[$pr.Name] = $pr.Value } }
        $cur = @{}
        if ($ms[$buddy.id]) { foreach ($pr in $ms[$buddy.id].PSObject.Properties) { $cur[$pr.Name] = $pr.Value } }
        $cur["active_model"] = $newModel
        $cur["state"] = $buddy.state
        $ms[$buddy.id] = $cur
        $st["models"] = $ms
        Write-Utf8NoBom $statusPath ($st | ConvertTo-Json -Depth 8)
    } catch {}
}

function Show-ModelPicker([hashtable]$buddy) {
    Hide-HoverStats
    if ($null -ne $script:ActivePopup) { try { $script:ActivePopup.IsOpen = $false } catch {}; $script:ActivePopup = $null }

    $cfg = $buddy.cfg
    $isHost = [bool]$cfg.is_host
    $options = @()
    if ($isHost -or -not $cfg.can_switch_model) {
        $options += @{ id = $buddy.activeModel; label = $buddy.activeModel; desc = $(if ($isHost) { "当前运行模型 · 自动同步" } else { "$($cfg.brand) MCP · 当前配置模型" }) }
    } else {
        foreach ($m in $cfg.models) {
            $options += @{ id = [string]$m.id; label = [string]$m.id; desc = [string]$m.desc }
        }
    }

    $popup = New-Object System.Windows.Controls.Primitives.Popup
    $popup.PlacementTarget = $buddy.win; $popup.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
    $popup.VerticalOffset = -4; $popup.HorizontalOffset = -16; $popup.AllowsTransparency = $true; $popup.StaysOpen = $false
    $popup.PopupAnimation = [System.Windows.Controls.Primitives.PopupAnimation]::Fade

    $bc = New-Object System.Windows.Media.BrushConverter
    $accentBrush = $bc.ConvertFromString($cfg.accent)
    $card = New-Object System.Windows.Controls.Border
    $card.Width = 228; $card.Background = $bc.ConvertFromString("#F516181F")
    $card.BorderBrush = $bc.ConvertFromString("#2E3340"); $card.BorderThickness = New-Object System.Windows.Thickness(1)
    $card.CornerRadius = New-Object System.Windows.CornerRadius(12); $card.Padding = New-Object System.Windows.Thickness(8)
    $card.Margin = New-Object System.Windows.Thickness(12, 10, 12, 14)
    $sh = New-Object System.Windows.Media.Effects.DropShadowEffect; $sh.BlurRadius = 18; $sh.ShadowDepth = 6; $sh.Opacity = 0.5; $sh.Color = [System.Windows.Media.Colors]::Black
    $card.Effect = $sh

    $stack = New-Object System.Windows.Controls.StackPanel
    $hdr = New-Object System.Windows.Controls.TextBlock
    $hdr.Text = if ($isHost) { "Antigravity 当前模型" } elseif ($cfg.can_switch_model) { "切换 $($cfg.brand) 模型" } else { "$($cfg.brand) 当前模型" }
    $hdr.Foreground = $bc.ConvertFromString("#8B94A6"); $hdr.FontSize = 10.5; $hdr.FontWeight = "SemiBold"
    $hdr.FontFamily = "Microsoft YaHei UI"; $hdr.Margin = New-Object System.Windows.Thickness(8, 2, 8, 6)
    [void]$stack.Children.Add($hdr)

    $hoverBr = $bc.ConvertFromString("#232733"); $actBr = $bc.ConvertFromString("#242938")
    $txtBr = $bc.ConvertFromString("#EEF2F8"); $subBr = $bc.ConvertFromString("#7A8294")

    foreach ($opt in $options) {
        $isSel = ($opt.id -eq $buddy.activeModel)
        $ib = New-Object System.Windows.Controls.Border
        $ib.CornerRadius = New-Object System.Windows.CornerRadius(8); $ib.Padding = New-Object System.Windows.Thickness(9, 7, 9, 7)
        $ib.Margin = New-Object System.Windows.Thickness(0, 2, 0, 2); $ib.Cursor = [System.Windows.Input.Cursors]::Hand
        $ib.BorderThickness = New-Object System.Windows.Thickness(1)
        $ib.Background = if ($isSel) { $actBr } else { [System.Windows.Media.Brushes]::Transparent }
        $ib.BorderBrush = if ($isSel) { $accentBrush } else { [System.Windows.Media.Brushes]::Transparent }

        $row = New-Object System.Windows.Controls.DockPanel
        $chk = New-Object System.Windows.Controls.TextBlock
        $chk.Text = if ($isSel) { "✓" } else { "" }; $chk.Foreground = $accentBrush; $chk.FontSize = 12; $chk.FontWeight = "Bold"
        $chk.VerticalAlignment = "Center"; $chk.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)
        [System.Windows.Controls.DockPanel]::SetDock($chk, [System.Windows.Controls.Dock]::Right)
        [void]$row.Children.Add($chk)

        $ts = New-Object System.Windows.Controls.StackPanel
        $nt = New-Object System.Windows.Controls.TextBlock
        $nt.Text = $opt.label; $nt.Foreground = $txtBr; $nt.FontSize = 12; $nt.FontWeight = if ($isSel) { "SemiBold" } else { "Normal" }; $nt.FontFamily = "Microsoft YaHei UI"
        [void]$ts.Children.Add($nt)
        if ($opt.desc) {
            $dt = New-Object System.Windows.Controls.TextBlock
            $dt.Text = $opt.desc; $dt.Foreground = $subBr; $dt.FontSize = 10; $dt.FontFamily = "Microsoft YaHei UI"; $dt.Margin = New-Object System.Windows.Thickness(0, 1.5, 0, 0)
            [void]$ts.Children.Add($dt)
        }
        [void]$row.Children.Add($ts); $ib.Child = $row
        $ib.Tag = @{ id = $opt.id; isSel = $isSel; hover = $hoverBr; popup = $popup; buddy = $buddy; canSwitch = [bool]$cfg.can_switch_model }
        $ib.Add_MouseEnter({ param($s,$e) if (-not $s.Tag.isSel) { $s.Background = $s.Tag.hover } })
        $ib.Add_MouseLeave({ param($s,$e) if (-not $s.Tag.isSel) { $s.Background = [System.Windows.Media.Brushes]::Transparent } })
        $ib.Add_MouseLeftButtonUp({
            param($s,$e)
            $e.Handled = $true
            $s.Tag.popup.IsOpen = $false
            if ($s.Tag.canSwitch) { Set-ExternalModel $s.Tag.buddy $s.Tag.id }
        })
        [void]$stack.Children.Add($ib)
    }

    if ($isHost) {
        $sep = New-Object System.Windows.Controls.Border; $sep.Height = 1; $sep.Background = $bc.ConvertFromString("#2E3340"); $sep.Margin = New-Object System.Windows.Thickness(4, 6, 4, 5)
        [void]$stack.Children.Add($sep)
        $ntb = New-Object System.Windows.Controls.TextBlock; $ntb.Text = "请在 Antigravity 主界面选择器中切换"; $ntb.Foreground = $subBr; $ntb.FontSize = 9.8; $ntb.FontFamily = "Microsoft YaHei UI"; $ntb.Margin = New-Object System.Windows.Thickness(6, 0, 6, 2)
        [void]$stack.Children.Add($ntb)
    }

    $card.Child = $stack; $popup.Child = $card; $script:ActivePopup = $popup; $popup.IsOpen = $true
}

function Show-HoverStats([hashtable]$buddy) {
    if ($null -ne $script:ActivePopup -and $script:ActivePopup.IsOpen) { return }
    if ($script:IsDragging) { return }
    Hide-HoverStats

    if (Test-Path $statusPath) {
        try { $script:StatusData = Get-Content $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    }
    $mSt = $null
    if ($script:StatusData -and $script:StatusData.models -and $script:StatusData.models.($buddy.id)) {
        $mSt = $script:StatusData.models.($buddy.id)
    }
    $cfg = $buddy.cfg; $isHost = [bool]$cfg.is_host

    $bc = New-Object System.Windows.Media.BrushConverter
    $whiteBr = $bc.ConvertFromString("#F1F5F9"); $mutedBr = $bc.ConvertFromString("#8B93A3")
    $seg1Br = $bc.ConvertFromString("#D4D8E2"); $seg2Br = $bc.ConvertFromString("#7F8796"); $freeDot = $bc.ConvertFromString("#353B47")

    $popup = New-Object System.Windows.Controls.Primitives.Popup
    $popup.PlacementTarget = $buddy.win; $popup.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
    $popup.VerticalOffset = -4; $popup.HorizontalOffset = -44; $popup.AllowsTransparency = $true; $popup.StaysOpen = $true; $popup.IsHitTestVisible = $false
    $popup.PopupAnimation = [System.Windows.Controls.Primitives.PopupAnimation]::Fade

    $card = New-Object System.Windows.Controls.Border
    $card.Width = 272; $card.Background = $bc.ConvertFromString("#F714161C")
    $card.BorderBrush = $bc.ConvertFromString("#2B303C"); $card.BorderThickness = New-Object System.Windows.Thickness(1)
    $card.CornerRadius = New-Object System.Windows.CornerRadius(12); $card.Padding = New-Object System.Windows.Thickness(14, 12, 14, 12)
    $card.Margin = New-Object System.Windows.Thickness(12, 10, 12, 14)
    $sh = New-Object System.Windows.Media.Effects.DropShadowEffect; $sh.BlurRadius = 20; $sh.ShadowDepth = 6; $sh.Opacity = 0.52; $sh.Color = [System.Windows.Media.Colors]::Black
    $card.Effect = $sh

    $root = New-Object System.Windows.Controls.StackPanel

    $limit = [double]$cfg.context_limit
    if ($isHost) {
        $used = if ($mSt -and $mSt.input_tokens) { [double]$mSt.input_tokens } else { 0.0 }
        $seg1 = if ($mSt -and $mSt.cache_read_tokens) { [double]$mSt.cache_read_tokens } else { 0.0 }
        $outTok = if ($mSt -and $mSt.output_tokens) { [double]$mSt.output_tokens } else { 0.0 }
        $seg2Label = "新增上下文"
    } else {
        $used = if ($mSt -and $mSt.prompt_tokens) { [double]$mSt.prompt_tokens } else { 0.0 }
        $seg1 = if ($mSt -and $mSt.cache_hit_tokens) { [double]$mSt.cache_hit_tokens } else { 0.0 }
        $outTok = if ($mSt -and $mSt.completion_tokens) { [double]$mSt.completion_tokens } else { 0.0 }
        $seg2Label = "未命中输入"
    }
    $seg2 = [Math]::Max(0.0, $used - $seg1)
    $free = [Math]::Max(0.0, $limit - $used)
    $usedPct = if ($limit -gt 0) { [Math]::Min(100.0, [Math]::Round(($used / $limit) * 100.0, 1)) } else { 0.0 }
    $hitRate = if ($mSt -and $null -ne $mSt.cache_hit_rate) { [double]$mSt.cache_hit_rate } else { 0.0 }

    $sec1 = New-Object System.Windows.Controls.TextBlock; $sec1.Text = "上下文窗口"; $sec1.Foreground = $bc.ConvertFromString("#8C94A6"); $sec1.FontSize = 11; $sec1.FontFamily = "Microsoft YaHei UI"; $sec1.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
    [void]$root.Children.Add($sec1)

    $tr = New-Object System.Windows.Controls.DockPanel; $tr.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
    $rc = New-Object System.Windows.Controls.TextBlock; $rc.Text = "$(Format-Tok $used) / $(Format-Tok $limit) tokens"; $rc.Foreground = $mutedBr; $rc.FontSize = 11; $rc.FontFamily = "Microsoft YaHei UI"
    [System.Windows.Controls.DockPanel]::SetDock($rc, [System.Windows.Controls.Dock]::Right); [void]$tr.Children.Add($rc)
    $lp = New-Object System.Windows.Controls.TextBlock; $lp.Text = "已用 $usedPct%"; $lp.Foreground = $whiteBr; $lp.FontSize = 12.5; $lp.FontWeight = "SemiBold"; $lp.FontFamily = "Microsoft YaHei UI"
    [void]$tr.Children.Add($lp); [void]$root.Children.Add($tr)

    $barW = 242.0
    $w1 = if ($limit -gt 0) { [Math]::Min($barW, ($seg1 / $limit) * $barW) } else { 0.0 }
    $w2 = if ($limit -gt 0) { [Math]::Min($barW - $w1, ($seg2 / $limit) * $barW) } else { 0.0 }
    $bt = New-Object System.Windows.Controls.Border; $bt.Height = 5; $bt.Width = $barW; $bt.CornerRadius = New-Object System.Windows.CornerRadius(2.5); $bt.Background = $bc.ConvertFromString("#2B303B"); $bt.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    $bs = New-Object System.Windows.Controls.StackPanel; $bs.Orientation = "Horizontal"
    if ($w1 -gt 0.5) { $b1 = New-Object System.Windows.Controls.Border; $b1.Width = $w1; $b1.Height = 5; $b1.Background = $seg1Br; $b1.CornerRadius = New-Object System.Windows.CornerRadius(2.5,0,0,2.5); [void]$bs.Children.Add($b1) }
    if ($w2 -gt 0.5) { $b2 = New-Object System.Windows.Controls.Border; $b2.Width = $w2; $b2.Height = 5; $b2.Background = $seg2Br; [void]$bs.Children.Add($b2) }
    $bt.Child = $bs; [void]$root.Children.Add($bt)

    foreach ($item in @(@{d=$seg1Br;l="缓存命中";v=(Format-Tok $seg1)}, @{d=$seg2Br;l=$seg2Label;v=(Format-Tok $seg2)}, @{d=$freeDot;l="剩余空间";v=(Format-Tok $free)})) {
        $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = New-Object System.Windows.Thickness(0, 2.5, 0, 2.5)
        $vt = New-Object System.Windows.Controls.TextBlock; $vt.Text = $item.v; $vt.Foreground = $whiteBr; $vt.FontSize = 12; $vt.FontWeight = "SemiBold"; $vt.FontFamily = "Microsoft YaHei UI"
        [System.Windows.Controls.DockPanel]::SetDock($vt, [System.Windows.Controls.Dock]::Right); [void]$dp.Children.Add($vt)
        $ls = New-Object System.Windows.Controls.StackPanel; $ls.Orientation = "Horizontal"; $ls.VerticalAlignment = "Center"
        $dot = New-Object System.Windows.Shapes.Ellipse; $dot.Width = 7; $dot.Height = 7; $dot.Fill = $item.d; $dot.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
        $lt = New-Object System.Windows.Controls.TextBlock; $lt.Text = $item.l; $lt.Foreground = $whiteBr; $lt.FontSize = 11.5; $lt.FontFamily = "Microsoft YaHei UI"
        [void]$ls.Children.Add($dot); [void]$ls.Children.Add($lt); [void]$dp.Children.Add($ls); [void]$root.Children.Add($dp)
    }

    $sep = New-Object System.Windows.Controls.Border; $sep.Height = 1; $sep.Background = $bc.ConvertFromString("#252934"); $sep.Margin = New-Object System.Windows.Thickness(0, 10, 0, 9)
    [void]$root.Children.Add($sep)

    $addRow = {
        param([string]$label, [string]$subLabel, [string]$rightVal, [double]$ringPct, [string]$ringColor)
        $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = New-Object System.Windows.Thickness(0, 3.5, 0, 3.5)
        $rs = New-Object System.Windows.Controls.StackPanel; $rs.Orientation = "Horizontal"; $rs.VerticalAlignment = "Center"
        $rt = New-Object System.Windows.Controls.TextBlock; $rt.Text = $rightVal; $rt.Foreground = $mutedBr; $rt.FontSize = 11.5; $rt.FontWeight = "SemiBold"; $rt.FontFamily = "Microsoft YaHei UI"; $rt.VerticalAlignment = "Center"
        [void]$rs.Children.Add($rt)
        if ($ringPct -ge 0) { [void]$rs.Children.Add((New-RingIndicator $ringPct $ringColor)) }
        [System.Windows.Controls.DockPanel]::SetDock($rs, [System.Windows.Controls.Dock]::Right); [void]$dp.Children.Add($rs)
        $ls = New-Object System.Windows.Controls.StackPanel
        $lt = New-Object System.Windows.Controls.TextBlock; $lt.Text = $label; $lt.Foreground = $mutedBr; $lt.FontSize = 11.5; $lt.FontFamily = "Microsoft YaHei UI"
        [void]$ls.Children.Add($lt)
        if ($subLabel) {
            $st2 = New-Object System.Windows.Controls.TextBlock; $st2.Text = $subLabel; $st2.Foreground = $bc.ConvertFromString("#6A7284"); $st2.FontSize = 10; $st2.FontFamily = "Microsoft YaHei UI"; $st2.Margin = New-Object System.Windows.Thickness(0, 1, 0, 0)
            [void]$ls.Children.Add($st2)
        }
        [void]$dp.Children.Add($ls); [void]$root.Children.Add($dp)
    }

    if ($isHost) {
        $sec2 = New-Object System.Windows.Controls.TextBlock; $sec2.Text = "模型配额分布（本地估算）"; $sec2.Foreground = $bc.ConvertFromString("#8C94A6"); $sec2.FontSize = 11; $sec2.FontFamily = "Microsoft YaHei UI"; $sec2.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
        [void]$root.Children.Add($sec2)
        & $addRow "缓存命中率" "最近一轮输出 $(Format-Tok $outTok) tokens" ("{0:0.0}%" -f $hitRate) $hitRate "#38BDF8"

        $q = if ($mSt -and $mSt.quota) { $mSt.quota } else { $null }
        $g7 = if ($q -and $null -ne $q.gemini_7d_left) { [double]$q.gemini_7d_left } else { 100.0 }
        $g5 = if ($q -and $null -ne $q.gemini_5h_left) { [double]$q.gemini_5h_left } else { 100.0 }
        $o7 = if ($q -and $null -ne $q.other_7d_left)  { [double]$q.other_7d_left }  else { 100.0 }
        $o5 = if ($q -and $null -ne $q.other_5h_left)  { [double]$q.other_5h_left }  else { 100.0 }

        $gh = New-Object System.Windows.Controls.TextBlock; $gh.Text = "Gemini 模型"; $gh.Foreground = $whiteBr; $gh.FontSize = 12; $gh.FontWeight = "SemiBold"; $gh.FontFamily = "Microsoft YaHei UI"; $gh.Margin = New-Object System.Windows.Thickness(0, 7, 0, 3)
        [void]$root.Children.Add($gh)
        & $addRow "周配额（7天）" $(if ($q -and $q.gemini_7d_reset) { [string]$q.gemini_7d_reset } else { "" }) ("剩余 {0:0}%" -f $g7) $g7 "#4ADE80"
        & $addRow "5小时配额"    $(if ($q -and $q.gemini_5h_reset) { [string]$q.gemini_5h_reset } else { "" }) ("剩余 {0:0}%" -f $g5) $g5 "#4ADE80"

        $oh = New-Object System.Windows.Controls.TextBlock; $oh.Text = "Claude 与 GPT 模型"; $oh.Foreground = $whiteBr; $oh.FontSize = 12; $oh.FontWeight = "SemiBold"; $oh.FontFamily = "Microsoft YaHei UI"; $oh.Margin = New-Object System.Windows.Thickness(0, 7, 0, 3)
        [void]$root.Children.Add($oh)
        & $addRow "周配额（7天）" $(if ($q -and $q.other_7d_reset) { [string]$q.other_7d_reset } else { "" }) ("剩余 {0:0}%" -f $o7) $o7 "#4ADE80"
        & $addRow "5小时配额"    $(if ($q -and $q.other_5h_reset) { [string]$q.other_5h_reset } else { "" }) ("剩余 {0:0}%" -f $o5) $o5 "#4ADE80"
    } else {
        $sec2 = New-Object System.Windows.Controls.TextBlock; $sec2.Text = "余额与命中率"; $sec2.Foreground = $bc.ConvertFromString("#8C94A6"); $sec2.FontSize = 11; $sec2.FontFamily = "Microsoft YaHei UI"; $sec2.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
        [void]$root.Children.Add($sec2)
        $mt = New-Object System.Windows.Controls.TextBlock; $mt.Text = "$($cfg.brand) · $($buddy.activeModel)"; $mt.Foreground = $whiteBr; $mt.FontSize = 12; $mt.FontWeight = "SemiBold"; $mt.FontFamily = "Microsoft YaHei UI"; $mt.Margin = New-Object System.Windows.Thickness(0, 0, 0, 7)
        [void]$root.Children.Add($mt)

        if ($mSt -and $mSt.balance) {
            $sym = if ($mSt.currency -eq "USD") { "$" } else { "¥" }
            $balNum = 0.0; [void][double]::TryParse([string]$mSt.balance, [ref]$balNum)
            $balRing = if ($balNum -gt 0) { [Math]::Min(100.0, [Math]::Max(15.0, $balNum * 5.0)) } else { 0.0 }
            & $addRow "账户余额" "充值 $sym$($mSt.topped_up_balance) · 赠送 $sym$($mSt.granted_balance)" "$sym$($mSt.balance)" $balRing "#4ADE80"
        }
        & $addRow "缓存命中率" "提示缓存复用率" ("{0:0.0}%" -f $hitRate) $hitRate $cfg.accent
        & $addRow "最近一次输出" "MCP 实时统计" "$(Format-Tok $outTok) tokens" -1 ""
    }

    $card.Child = $root; $popup.Child = $card; $script:HoverPopup = $popup; $popup.IsOpen = $true
}

function Show-FileSummaryCard($sumObj) {
    Hide-HoverStats
    if ($null -ne $script:SummaryPopup) { try { $script:SummaryPopup.IsOpen = $false } catch {}; $script:SummaryPopup = $null }
    $targetBuddy = if ($sumObj.model_id -and $script:Buddies.Contains($sumObj.model_id)) { $script:Buddies[$sumObj.model_id] } else { $script:Buddies["antigravity"] }
    if (-not $targetBuddy) { return }

    $bc = New-Object System.Windows.Media.BrushConverter
    $accentBr = $bc.ConvertFromString($targetBuddy.cfg.accent)
    $whiteBr = $bc.ConvertFromString("#EEF2F8"); $mutedBr = $bc.ConvertFromString("#8B94A6")
    $btnBg = $bc.ConvertFromString("#222632"); $btnHv = $bc.ConvertFromString("#2E3445")

    $popup = New-Object System.Windows.Controls.Primitives.Popup
    $popup.PlacementTarget = $targetBuddy.win; $popup.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
    $popup.VerticalOffset = -6; $popup.HorizontalOffset = -65; $popup.AllowsTransparency = $true; $popup.StaysOpen = $true
    $popup.PopupAnimation = [System.Windows.Controls.Primitives.PopupAnimation]::Fade

    $card = New-Object System.Windows.Controls.Border
    $card.Width = 316; $card.Background = $bc.ConvertFromString("#F714161C")
    $card.BorderBrush = $bc.ConvertFromString("#2E3442"); $card.BorderThickness = New-Object System.Windows.Thickness(1)
    $card.CornerRadius = New-Object System.Windows.CornerRadius(12); $card.Padding = New-Object System.Windows.Thickness(14, 12, 14, 10)
    $card.Margin = New-Object System.Windows.Thickness(12, 10, 12, 14)
    $sh = New-Object System.Windows.Media.Effects.DropShadowEffect; $sh.BlurRadius = 22; $sh.ShadowDepth = 6; $sh.Opacity = 0.55; $sh.Color = [System.Windows.Media.Colors]::Black
    $card.Effect = $sh

    $root = New-Object System.Windows.Controls.StackPanel
    $hdr = New-Object System.Windows.Controls.DockPanel; $hdr.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $bs = New-Object System.Windows.Controls.StackPanel; $bs.Orientation = "Horizontal"
    [System.Windows.Controls.DockPanel]::SetDock($bs, [System.Windows.Controls.Dock]::Right)

    $bodyText = if ($sumObj.error) { [string]$sumObj.error } else { [string]$sumObj.summary }
    $copyBtn = New-Object System.Windows.Controls.Border; $copyBtn.Background = $btnBg; $copyBtn.CornerRadius = New-Object System.Windows.CornerRadius(6); $copyBtn.Padding = New-Object System.Windows.Thickness(7, 2.5, 7, 2.5); $copyBtn.Margin = New-Object System.Windows.Thickness(0, 0, 6, 0); $copyBtn.Cursor = [System.Windows.Input.Cursors]::Hand
    $copyTb = New-Object System.Windows.Controls.TextBlock; $copyTb.Text = "复制"; $copyTb.Foreground = $whiteBr; $copyTb.FontSize = 10.5; $copyTb.FontFamily = "Microsoft YaHei UI"
    $copyBtn.Child = $copyTb; $copyBtn.Tag = @{ text = $bodyText; tb = $copyTb; bg = $btnBg; hv = $btnHv }
    $copyBtn.Add_MouseEnter({ param($s,$e) $s.Background = $s.Tag.hv }); $copyBtn.Add_MouseLeave({ param($s,$e) $s.Background = $s.Tag.bg })
    $copyBtn.Add_MouseLeftButtonUp({ param($s,$e) $e.Handled = $true; try { [System.Windows.Clipboard]::SetText($s.Tag.text) } catch {}; $s.Tag.tb.Text = "已复制 ✓" })
    [void]$bs.Children.Add($copyBtn)

    $closeBtn = New-Object System.Windows.Controls.Border; $closeBtn.Background = $btnBg; $closeBtn.CornerRadius = New-Object System.Windows.CornerRadius(6); $closeBtn.Padding = New-Object System.Windows.Thickness(7, 2.5, 7, 2.5); $closeBtn.Cursor = [System.Windows.Input.Cursors]::Hand
    $closeTb = New-Object System.Windows.Controls.TextBlock; $closeTb.Text = "✕"; $closeTb.Foreground = $mutedBr; $closeTb.FontSize = 10.5
    $closeBtn.Child = $closeTb; $closeBtn.Tag = @{ popup = $popup; bg = $btnBg; hv = $btnHv }
    $closeBtn.Add_MouseEnter({ param($s,$e) $s.Background = $s.Tag.hv }); $closeBtn.Add_MouseLeave({ param($s,$e) $s.Background = $s.Tag.bg })
    $closeBtn.Add_MouseLeftButtonUp({ param($s,$e) $e.Handled = $true; $s.Tag.popup.IsOpen = $false })
    [void]$bs.Children.Add($closeBtn); [void]$hdr.Children.Add($bs)

    $ts = New-Object System.Windows.Controls.StackPanel
    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = "$(if ($sumObj.display_name) { $sumObj.display_name } else { $targetBuddy.cfg.display_name })文件总结"; $t1.Foreground = $accentBr; $t1.FontSize = 12; $t1.FontWeight = "SemiBold"; $t1.FontFamily = "Microsoft YaHei UI"
    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = [string]$sumObj.filename; $t2.Foreground = $mutedBr; $t2.FontSize = 10.5; $t2.FontFamily = "Microsoft YaHei UI"; $t2.TextTrimming = "CharacterEllipsis"
    [void]$ts.Children.Add($t1); [void]$ts.Children.Add($t2); [void]$hdr.Children.Add($ts); [void]$root.Children.Add($hdr)

    $sep = New-Object System.Windows.Controls.Border; $sep.Height = 1; $sep.Background = $bc.ConvertFromString("#252934"); $sep.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    [void]$root.Children.Add($sep)

    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.MaxHeight = 230; $sv.VerticalScrollBarVisibility = "Auto"
    $bt = New-Object System.Windows.Controls.TextBlock; $bt.Text = $bodyText; $bt.Foreground = if ($sumObj.error) { $bc.ConvertFromString("#FCA5A5") } else { $whiteBr }; $bt.FontSize = 11.5; $bt.LineHeight = 19; $bt.TextWrapping = "Wrap"; $bt.FontFamily = "Microsoft YaHei UI"
    $sv.Content = $bt; [void]$root.Children.Add($sv)

    $ft = New-Object System.Windows.Controls.TextBlock; $ft.Text = "模型：$(if ($sumObj.model) { $sumObj.model } else { $targetBuddy.activeModel })"; $ft.Foreground = $bc.ConvertFromString("#6A7284"); $ft.FontSize = 10; $ft.FontFamily = "Microsoft YaHei UI"; $ft.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
    [void]$root.Children.Add($ft)

    $card.Child = $root; $popup.Child = $card; $script:SummaryPopup = $popup; $popup.IsOpen = $true
}

# 动态生成各品牌形象 XAML（支持自定义 PNG 贴图 + 星核小猫 / OpenAI小机 / Claude小狐 / Kimi月兔 / Qwen小龙 / 通用小助手）
function Build-AvatarBodyXaml($cfg) {
    $acc = $cfg.accent; $sec = $cfg.secondary
    if ($cfg.custom_avatar -and (Test-Path $cfg.custom_avatar)) {
        return @"
        <Image x:Name="AvatarImg" Width="118" Height="122" Canvas.Left="23" Canvas.Top="4" Stretch="Uniform"/>
        <Ellipse x:Name="SnoreBubble" Width="12" Height="12" Canvas.Left="62" Canvas.Top="68" Fill="#D4BFDBFE" Stroke="$acc" StrokeThickness="1.5">
          <Ellipse.RenderTransform><ScaleTransform x:Name="SnoreScale" ScaleX="1" ScaleY="1" CenterX="6" CenterY="6"/></Ellipse.RenderTransform>
        </Ellipse>
"@
    }
    $style = [string]$cfg.avatar_style
    if ($style -eq "astro_cat") {
        return @"
        <Ellipse Width="88" Height="22" Canvas.Left="38" Canvas.Top="46" Stroke="#38BDF8" StrokeThickness="2" StrokeDashArray="4 3" Opacity="0.85">
          <Ellipse.RenderTransform><RotateTransform Angle="-14" CenterX="44" CenterY="11"/></Ellipse.RenderTransform>
        </Ellipse>
        <Polygon Points="53,38 59,16 73,30" Fill="#8B5CF6" Stroke="#4C1D95" StrokeThickness="2" StrokeLineJoin="Round"/>
        <Polygon Points="58,34 61,22 69,30" Fill="#F5D0FE"/>
        <Polygon Points="111,38 105,16 91,30" Fill="#8B5CF6" Stroke="#4C1D95" StrokeThickness="2" StrokeLineJoin="Round"/>
        <Polygon Points="106,34 103,22 95,30" Fill="#F5D0FE"/>
        <Ellipse Width="64" Height="54" Canvas.Left="50" Canvas.Top="26" Fill="#7C3AED" Stroke="#4C1D95" StrokeThickness="2.2"/>
        <Rectangle Width="48" Height="28" RadiusX="13" RadiusY="13" Canvas.Left="58" Canvas.Top="38" Fill="#0F172A" Stroke="#A78BFA" StrokeThickness="1.5"/>
        <Canvas x:Name="EyesIdle">
          <Path Data="M 65,52 Q 71,58 77,52" Stroke="#A7F3D0" StrokeThickness="2.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Path Data="M 87,52 Q 93,58 99,52" Stroke="#A7F3D0" StrokeThickness="2.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Ellipse Width="6" Height="3.5" Canvas.Left="61" Canvas.Top="56" Fill="#F472B6" Opacity="0.55"/>
          <Ellipse Width="6" Height="3.5" Canvas.Left="97" Canvas.Top="56" Fill="#F472B6" Opacity="0.55"/>
        </Canvas>
        <Canvas x:Name="EyesWork" Visibility="Collapsed">
          <Ellipse Width="10" Height="11" Canvas.Left="66" Canvas.Top="46" Fill="#34D399"/>
          <Ellipse Width="3.5" Height="3.5" Canvas.Left="68" Canvas.Top="48" Fill="#FFFFFF"/>
          <Ellipse Width="10" Height="11" Canvas.Left="88" Canvas.Top="46" Fill="#34D399"/>
          <Ellipse Width="3.5" Height="3.5" Canvas.Left="90" Canvas.Top="48" Fill="#FFFFFF"/>
          <Path Data="M 78,58 Q 82,61 86,58" Stroke="#38BDF8" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
        </Canvas>
        <Rectangle Width="50" Height="22" RadiusX="10" RadiusY="10" Canvas.Left="57" Canvas.Top="76" Fill="#6D28D9" Stroke="#4C1D95" StrokeThickness="2"/>
        <Polygon Points="82,80 85,86 91,87 86,91 87,96 82,93 77,96 78,91 73,87 79,86" Fill="#34D399"/>
"@
    }

    # 其他内置品牌矢量形象（OpenAI 小机 / Claude 琥珀小狐 / Kimi 月光小兔 / Qwen 星云小龙 / 通用小助手）
    $ears = switch ($style) {
        "openai_bot" {
            "<Line X1='82' Y1='14' X2='82' Y2='27' Stroke='$acc' StrokeThickness='2.6' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
             <Ellipse Width='10' Height='10' Canvas.Left='77' Canvas.Top='9' Fill='$sec' Stroke='#064E3B' StrokeThickness='1.5'/>"
        }
        "claude_fox" {
            "<Polygon Points='50,42 54,14 72,32' Fill='#F59E0B' Stroke='#78350F' StrokeThickness='2' StrokeLineJoin='Round'/>
             <Polygon Points='55,36 57,22 68,32' Fill='#FEF3C7'/>
             <Polygon Points='114,42 110,14 92,32' Fill='#F59E0B' Stroke='#78350F' StrokeThickness='2' StrokeLineJoin='Round'/>
             <Polygon Points='109,36 107,22 96,32' Fill='#FEF3C7'/>"
        }
        "kimi_rabbit" {
            "<Ellipse Width='14' Height='34' Canvas.Left='56' Canvas.Top='6' Fill='#E0E7FF' Stroke='#3730A3' StrokeThickness='1.8'/>
             <Ellipse Width='14' Height='34' Canvas.Left='94' Canvas.Top='6' Fill='#E0E7FF' Stroke='#3730A3' StrokeThickness='1.8'/>
             <Ellipse Width='6' Height='22' Canvas.Left='60' Canvas.Top='12' Fill='#93C5FD'/>
             <Ellipse Width='6' Height='22' Canvas.Left='98' Canvas.Top='12' Fill='#93C5FD'/>"
        }
        "qwen_dragon" {
            "<Polygon Points='58,30 50,12 68,24' Fill='#38BDF8' Stroke='#312E81' StrokeThickness='1.8' StrokeLineJoin='Round'/>
             <Polygon Points='106,30 114,12 96,24' Fill='#38BDF8' Stroke='#312E81' StrokeThickness='1.8' StrokeLineJoin='Round'/>"
        }
        default {
            "<Ellipse Width='14' Height='14' Canvas.Left='52' Canvas.Top='20' Fill='$sec' Stroke='#1E293B' StrokeThickness='1.6'/>
             <Ellipse Width='14' Height='14' Canvas.Left='98' Canvas.Top='20' Fill='$sec' Stroke='#1E293B' StrokeThickness='1.6'/>"
        }
    }
    return @"
        $ears
        <Ellipse Width="66" Height="54" Canvas.Left="49" Canvas.Top="28" Fill="$acc" Stroke="#1E293B" StrokeThickness="2"/>
        <Rectangle Width="50" Height="28" RadiusX="13" RadiusY="13" Canvas.Left="57" Canvas.Top="40" Fill="#0F172A" Stroke="$sec" StrokeThickness="1.5"/>
        <Canvas x:Name="EyesIdle">
          <Path Data="M 65,54 Q 71,60 77,54" Stroke="#E2E8F0" StrokeThickness="2.4" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Path Data="M 87,54 Q 93,60 99,54" Stroke="#E2E8F0" StrokeThickness="2.4" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
        </Canvas>
        <Canvas x:Name="EyesWork" Visibility="Collapsed">
          <Ellipse Width="10" Height="11" Canvas.Left="66" Canvas.Top="48" Fill="$sec"/>
          <Ellipse Width="3.5" Height="3.5" Canvas.Left="68" Canvas.Top="50" Fill="#FFFFFF"/>
          <Ellipse Width="10" Height="11" Canvas.Left="88" Canvas.Top="48" Fill="$sec"/>
          <Ellipse Width="3.5" Height="3.5" Canvas.Left="90" Canvas.Top="50" Fill="#FFFFFF"/>
        </Canvas>
        <Rectangle Width="50" Height="22" RadiusX="10" RadiusY="10" Canvas.Left="57" Canvas.Top="78" Fill="$acc" Stroke="#1E293B" StrokeThickness="1.8"/>
        <Ellipse Width="12" Height="12" Canvas.Left="76" Canvas.Top="83" Fill="$sec"/>
"@
}

function New-BuddyInstance($cfg, [int]$index, [int]$totalCount, [double]$enterDelay = 0.08) {
    $acc = $cfg.accent; $sec = $cfg.secondary
    $isHost = [bool]$cfg.is_host
    $usesImg = [bool]($cfg.custom_avatar -and (Test-Path $cfg.custom_avatar))
    $eatPaper = ($cfg.eat_prop -eq "paper")
    $bodyXaml = Build-AvatarBodyXaml $cfg

    $workPropsXaml = if ($isHost) {
        @"
        <Canvas x:Name="WorkProps" Visibility="Collapsed">
          <Rectangle Width="84" Height="20" RadiusX="4" RadiusY="4" Canvas.Left="40" Canvas.Top="90" Fill="#1E1B4B" Stroke="#38BDF8" StrokeThickness="1.8"/>
          <Rectangle x:Name="Key1" Width="10" Height="5" RadiusX="1" Canvas.Left="46" Canvas.Top="94" Fill="#34D399"/>
          <Rectangle x:Name="Key2" Width="10" Height="5" RadiusX="1" Canvas.Left="59" Canvas.Top="94" Fill="#4C1D95"/>
          <Rectangle x:Name="Key3" Width="10" Height="5" RadiusX="1" Canvas.Left="72" Canvas.Top="94" Fill="#38BDF8"/>
          <Rectangle x:Name="Key4" Width="10" Height="5" RadiusX="1" Canvas.Left="85" Canvas.Top="94" Fill="#4C1D95"/>
          <Rectangle x:Name="Key5" Width="16" Height="5" RadiusX="1" Canvas.Left="98" Canvas.Top="94" Fill="#34D399"/>
          <Rectangle Width="44" Height="5" RadiusX="1" Canvas.Left="60" Canvas.Top="101" Fill="#38BDF8" Opacity="0.85"/>
          <Ellipse x:Name="PawL" Width="18" Height="11" Canvas.Left="52" Canvas.Top="93" Fill="#DDD6FE" Stroke="#4C1D95" StrokeThickness="1.8">
            <Ellipse.RenderTransform><TranslateTransform x:Name="PawLTrans" X="0" Y="0"/></Ellipse.RenderTransform>
          </Ellipse>
          <Ellipse x:Name="PawR" Width="18" Height="11" Canvas.Left="94" Canvas.Top="93" Fill="#DDD6FE" Stroke="#4C1D95" StrokeThickness="1.8">
            <Ellipse.RenderTransform><TranslateTransform x:Name="PawRTrans" X="0" Y="0"/></Ellipse.RenderTransform>
          </Ellipse>
        </Canvas>
"@
    } else {
        @"
        <Path x:Name="IdlePillow" Data="M 32,124 C 28,113 40,108 52,111 C 60,104 82,104 90,111 C 102,108 114,113 110,124 Z" Fill="#EFF6FF" Stroke="#93C5FD" StrokeThickness="1.8"/>
        <Canvas x:Name="WorkProps" Visibility="Collapsed">
          <Polygon Points="10,122 26,98 84,104 70,126" Fill="#FFFFFF" Stroke="$acc" StrokeThickness="2" StrokeLineJoin="Round"/>
          <Line X1="28" Y1="106" X2="66" Y2="110" Stroke="#93C5FD" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Line X1="22" Y1="113" X2="60" Y2="117" Stroke="$acc" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          <Canvas x:Name="PenGroup" Width="40" Height="40" Canvas.Left="34" Canvas.Top="82">
            <Canvas.RenderTransform><TransformGroup><RotateTransform x:Name="PenRot" Angle="-12" CenterX="10" CenterY="28"/><TranslateTransform x:Name="PenTrans" X="0" Y="0"/></TransformGroup></Canvas.RenderTransform>
            <Polygon Points="4,30 26,2 32,6 10,33 1,35" Fill="$acc" Stroke="#FFFFFF" StrokeThickness="1.2"/>
            <Ellipse Width="13" Height="13" Canvas.Left="14" Canvas.Top="14" Fill="#FFF5ED" Stroke="#2E2842" StrokeThickness="1.6"/>
          </Canvas>
        </Canvas>
"@
    }

    $eatXaml = if ($eatPaper) {
        @"
        <Canvas x:Name="EatProp" Width="28" Height="32" Canvas.Left="68" Canvas.Top="10">
          <Canvas.RenderTransform><TransformGroup><ScaleTransform x:Name="EatScale" ScaleX="1" ScaleY="1" CenterX="14" CenterY="16"/><RotateTransform x:Name="EatRot" Angle="-12" CenterX="14" CenterY="16"/><TranslateTransform x:Name="EatTrans" X="0" Y="0"/></TransformGroup></Canvas.RenderTransform>
          <Polygon Points="2,2 19,2 26,9 26,30 2,30" Fill="#FFFFFF" Stroke="#6D28D9" StrokeThickness="1.6" StrokeLineJoin="Round"/>
          <Polygon Points="19,2 19,9 26,9" Fill="#DDD6FE" Stroke="#6D28D9" StrokeThickness="1.2" StrokeLineJoin="Round"/>
          <Line X1="6" Y1="13" X2="21" Y2="13" Stroke="#94A3B8" StrokeThickness="1.6"/>
          <Line X1="6" Y1="19" X2="19" Y2="19" Stroke="#94A3B8" StrokeThickness="1.6"/>
        </Canvas>
"@
    } else {
        @"
        <Canvas x:Name="EatProp" Width="44" Height="42" Canvas.Left="60" Canvas.Top="12">
          <Canvas.RenderTransform><TransformGroup><ScaleTransform x:Name="EatScale" ScaleX="1" ScaleY="1" CenterX="22" CenterY="22"/><RotateTransform x:Name="EatRot" Angle="8" CenterX="22" CenterY="22"/><TranslateTransform x:Name="EatTrans" X="0" Y="0"/></TransformGroup></Canvas.RenderTransform>
          <Path Data="M 15,8 Q 13,4 16,1" Stroke="#E0F2FE" StrokeThickness="1.4" Opacity="0.85"/>
          <Path Data="M 23,7 Q 21,3 24,0" Stroke="#E0F2FE" StrokeThickness="1.4" Opacity="0.85"/>
          <Line X1="26" Y1="6" X2="41" Y2="12" Stroke="#D97706" StrokeThickness="2"/>
          <Line X1="25" Y1="10" X2="40" Y2="15" Stroke="#F59E0B" StrokeThickness="2"/>
          <Path Data="M 6,21 C 7,10 35,10 36,21 Z" Fill="#FFFFFF" Stroke="#94A3B8" StrokeThickness="1.3"/>
          <Path Data="M 4,21 L 38,21 C 36,33 29,37 21,37 C 13,37 6,33 4,21 Z" Fill="$acc" Stroke="#1E3A8A" StrokeThickness="1.6"/>
          <Path Data="M 7,26 Q 21,29 35,26" Stroke="#BAE6FD" StrokeThickness="1.6"/>
        </Canvas>
"@
    }

    [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Buddy_$($cfg.id)" Width="192" Height="164"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" AllowDrop="True" ResizeMode="NoResize">
  <Grid x:Name="Panel" Cursor="Hand" Background="Transparent" AllowDrop="True" Opacity="0" RenderTransformOrigin="0.5,0.68">
    <Grid.RenderTransform>
      <TransformGroup>
        <ScaleTransform x:Name="PanelScale" ScaleX="0.01" ScaleY="0.01"/>
        <RotateTransform x:Name="PanelRot" Angle="0"/>
      </TransformGroup>
    </Grid.RenderTransform>
    <Border x:Name="DropRing" Margin="14,24,14,4" CornerRadius="22" BorderBrush="$acc" BorderThickness="2" Background="#2238BDF8" Visibility="Collapsed" IsHitTestVisible="False"/>
    <Border HorizontalAlignment="Center" VerticalAlignment="Top" Margin="0,2,0,0" CornerRadius="10" Padding="9,3" Background="#EB16181F" BorderBrush="#333947" BorderThickness="1">
      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
        <Ellipse x:Name="Dot" Width="6.5" Height="6.5" Fill="$acc" Margin="0,0,6,0"/>
        <TextBlock x:Name="PillText" Text="$($cfg.active_model)" Foreground="#E6EAF2" FontSize="11" FontWeight="SemiBold" FontFamily="Microsoft YaHei UI"/>
      </StackPanel>
    </Border>

    <Canvas Width="164" Height="130" HorizontalAlignment="Center" VerticalAlignment="Bottom">
      <Canvas x:Name="EnterFx" Width="164" Height="130" Visibility="Collapsed" IsHitTestVisible="False">
        <Ellipse x:Name="EnterRing1" Width="114" Height="114" Canvas.Left="25" Canvas.Top="15" Stroke="$acc" StrokeThickness="2.8" Fill="Transparent">
          <Ellipse.RenderTransform><ScaleTransform x:Name="EnterRing1Scale" ScaleX="0.2" ScaleY="0.2" CenterX="57" CenterY="57"/></Ellipse.RenderTransform>
        </Ellipse>
        <Ellipse x:Name="EnterRing2" Width="82" Height="82" Canvas.Left="41" Canvas.Top="31" Stroke="$sec" StrokeThickness="1.8" StrokeDashArray="4 3" Fill="Transparent">
          <Ellipse.RenderTransform><ScaleTransform x:Name="EnterRing2Scale" ScaleX="0.2" ScaleY="0.2" CenterX="41" CenterY="41"/></Ellipse.RenderTransform>
        </Ellipse>
        <TextBlock x:Name="EnterStar1" Text="✦" Foreground="#FACC15" FontSize="15" FontWeight="Bold" Canvas.Left="76" Canvas.Top="64"/>
        <TextBlock x:Name="EnterStar2" Text="✦" Foreground="$acc" FontSize="13" FontWeight="Bold" Canvas.Left="76" Canvas.Top="64"/>
        <TextBlock x:Name="EnterStar3" Text="✦" Foreground="$sec" FontSize="14" FontWeight="Bold" Canvas.Left="76" Canvas.Top="64"/>
        <TextBlock x:Name="EnterStar4" Text="✦" Foreground="#FFFFFF" FontSize="11" FontWeight="Bold" Canvas.Left="76" Canvas.Top="64"/>
      </Canvas>
      <TextBlock x:Name="Z1" Text="z" Foreground="$acc" FontSize="13" FontWeight="Bold" Canvas.Left="18" Canvas.Top="24"/>
      <TextBlock x:Name="Z2" Text="Z" Foreground="$sec" FontSize="16" FontWeight="Bold" Canvas.Left="8" Canvas.Top="8"/>
      <TextBlock x:Name="WorkSym" Text="✦" Foreground="#FACC15" FontSize="16" FontWeight="Bold" Canvas.Left="16" Canvas.Top="14" Visibility="Collapsed"/>

      <Canvas x:Name="Body" Width="164" Height="130">
        <Canvas.RenderTransform>
          <TransformGroup>
            <ScaleTransform x:Name="ScaleT" ScaleX="1" ScaleY="1" CenterX="82" CenterY="96"/>
            <RotateTransform x:Name="RotT" Angle="0" CenterX="82" CenterY="96"/>
            <TranslateTransform x:Name="TransT" X="0" Y="5"/>
          </TransformGroup>
        </Canvas.RenderTransform>
        $bodyXaml
      </Canvas>

      $workPropsXaml

      <Canvas x:Name="EatProps" Visibility="Collapsed" IsHitTestVisible="False">
        $eatXaml
        <Ellipse x:Name="Crumb1" Width="4.5" Height="3.5" Fill="#FFFFFF" Stroke="$acc" StrokeThickness="0.7" Canvas.Left="68" Canvas.Top="62" Visibility="Collapsed"/>
        <Ellipse x:Name="Crumb2" Width="4.5" Height="3.5" Fill="#FFFFFF" Stroke="$sec" StrokeThickness="0.7" Canvas.Left="96" Canvas.Top="60" Visibility="Collapsed"/>
        <TextBlock x:Name="EatStar" Text="✦" Foreground="#FACC15" FontSize="20" FontWeight="Bold" Canvas.Left="76" Canvas.Top="14" Visibility="Collapsed"/>
      </Canvas>

      <Border x:Name="Emote" Canvas.Left="114" Canvas.Top="6" CornerRadius="10" Padding="6,2"
              Background="#EB181B24" BorderBrush="$acc" BorderThickness="1" Visibility="Collapsed" IsHitTestVisible="False">
        <Border.RenderTransform><TranslateTransform x:Name="EmoteTrans" X="0" Y="0"/></Border.RenderTransform>
        <TextBlock x:Name="EmoteText" Text="♥" Foreground="#F472B6" FontSize="13" FontWeight="Bold" FontFamily="Segoe UI Emoji, Microsoft YaHei UI"/>
      </Border>
    </Canvas>
  </Grid>
</Window>
"@

    $win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    if ($usesImg) {
        $imgCtrl = $win.FindName("AvatarImg")
        if ($imgCtrl) {
            $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit(); $bmp.UriSource = New-Object System.Uri($cfg.custom_avatar, [System.UriKind]::Absolute)
            $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad; $bmp.EndInit(); $bmp.Freeze()
            $imgCtrl.Source = $bmp
        }
    }

    $nowEnterT = $script:Tick * 0.033
    $b = @{
        id = [string]$cfg.id; cfg = $cfg; win = $win; isHost = $isHost; usesImg = $usesImg
        state = "idle"; activeModel = [string]$cfg.active_model
        panel = $win.FindName("Panel"); panelScale = $win.FindName("PanelScale"); panelRot = $win.FindName("PanelRot")
        dropRing = $win.FindName("DropRing")
        enterFx = $win.FindName("EnterFx")
        enterRing1 = $win.FindName("EnterRing1"); enterRing1Scale = $win.FindName("EnterRing1Scale")
        enterRing2 = $win.FindName("EnterRing2"); enterRing2Scale = $win.FindName("EnterRing2Scale")
        enterStar1 = $win.FindName("EnterStar1"); enterStar2 = $win.FindName("EnterStar2")
        enterStar3 = $win.FindName("EnterStar3"); enterStar4 = $win.FindName("EnterStar4")
        enterStart = ($nowEnterT + $enterDelay); enterDur = 0.68; enterDone = $false
        dot = $win.FindName("Dot"); pillText = $win.FindName("PillText")
        z1 = $win.FindName("Z1"); z2 = $win.FindName("Z2"); workSym = $win.FindName("WorkSym")
        scaleT = $win.FindName("ScaleT"); rotT = $win.FindName("RotT"); transT = $win.FindName("TransT")
        eyesIdle = $win.FindName("EyesIdle"); eyesWork = $win.FindName("EyesWork")
        snoreBubble = $win.FindName("SnoreBubble"); snoreScale = $win.FindName("SnoreScale")
        idlePillow = $win.FindName("IdlePillow"); workProps = $win.FindName("WorkProps")
        pawLTrans = $win.FindName("PawLTrans"); pawRTrans = $win.FindName("PawRTrans")
        key1 = $win.FindName("Key1"); key2 = $win.FindName("Key2"); key3 = $win.FindName("Key3"); key4 = $win.FindName("Key4"); key5 = $win.FindName("Key5")
        penRot = $win.FindName("PenRot"); penTrans = $win.FindName("PenTrans")
        eatProps = $win.FindName("EatProps"); eatProp = $win.FindName("EatProp"); eatScale = $win.FindName("EatScale"); eatRot = $win.FindName("EatRot"); eatTrans = $win.FindName("EatTrans")
        crumb1 = $win.FindName("Crumb1"); crumb2 = $win.FindName("Crumb2"); eatStar = $win.FindName("EatStar")
        emote = $win.FindName("Emote"); emoteTrans = $win.FindName("EmoteTrans"); emoteText = $win.FindName("EmoteText")
        flickStart = -1.0; flickUntil = -1.0; bounceStart = -1.0; bounceUntil = -1.0
        eatStart = -1.0; eatUntil = -1.0; emoteStart = -1.0; emoteUntil = -1.0
        nearDir = 0.0; nuzzleStart = -1.0; nuzzleUntil = -1.0; pendingWork = $false
        phaseOffset = ($index * 0.85)
    }

    # 定位：优先使用保存的桌面绝对坐标，新模型则沿屏幕下方居中自动一字排开
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($script:SavedPositions.ContainsKey($b.id)) {
        $win.Left = $script:SavedPositions[$b.id].left
        $win.Top  = $script:SavedPositions[$b.id].top
    } else {
        $spacing = 172.0
        $startX = ($wa.Left + $wa.Width / 2.0) - (($totalCount - 1) * $spacing / 2.0) - ($win.Width / 2.0)
        $win.Left = $startX + ($index * $spacing)
        $win.Top  = $wa.Bottom - $win.Height - 140.0
    }

    # 绑定拖动 / 点击 / 悬停 / 拖放事件
    $b.panel.Tag = $b
    $b.panel.Add_MouseLeftButtonDown({
        param($s,$e)
        $bd = $s.Tag
        Hide-HoverStats
        $script:DragBuddy = $bd; $script:IsDragging = $false
        $script:DragStartScreen = $bd.win.PointToScreen($e.GetPosition($bd.win))
        $script:WinStartPos = New-Object System.Windows.Point($bd.win.Left, $bd.win.Top)
        $s.CaptureMouse() | Out-Null
    })
    $b.panel.Add_MouseMove({
        param($s,$e)
        $bd = $s.Tag
        if ($null -eq $script:DragStartScreen -or $script:DragBuddy.id -ne $bd.id) { return }
        $cur = $bd.win.PointToScreen($e.GetPosition($bd.win))
        $dx = $cur.X - $script:DragStartScreen.X; $dy = $cur.Y - $script:DragStartScreen.Y
        if ([Math]::Abs($dx) -gt 5 -or [Math]::Abs($dy) -gt 5) {
            $script:IsDragging = $true
            $src = [System.Windows.PresentationSource]::FromVisual($bd.win)
            $sx = if ($src) { $src.CompositionTarget.TransformFromDevice.M11 } else { 1.0 }
            $sy = if ($src) { $src.CompositionTarget.TransformFromDevice.M22 } else { 1.0 }
            $res = Resolve-NoOverlapAll $bd ($script:WinStartPos.X + $dx * $sx) ($script:WinStartPos.Y + $dy * $sy)
            $bd.win.Left = $res.left; $bd.win.Top = $res.top
        }
    })
    $b.panel.Add_MouseLeftButtonUp({
        param($s,$e)
        $bd = $s.Tag
        if ($null -eq $script:DragStartScreen -or $script:DragBuddy.id -ne $bd.id) { return }
        $s.ReleaseMouseCapture()
        if ($script:IsDragging) { Save-AllPositions } else { Show-ModelPicker $bd }
        $script:DragStartScreen = $null; $script:DragBuddy = $null; $script:IsDragging = $false
    })

    $b.panel.Add_MouseEnter({
        param($s,$e)
        $script:HoverBuddy = $s.Tag; $hoverTimer.Stop(); $hoverTimer.Start()
    })
    $b.panel.Add_MouseLeave({
        param($s,$e)
        $hoverTimer.Stop()
        if ($script:HoverBuddy -and $script:HoverBuddy.id -eq $s.Tag.id) { $script:HoverBuddy = $null }
        Hide-HoverStats
    })

    $b.panel.Add_DragEnter({
        param($s,$e)
        try {
            if ($e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { $e.Effects = [Windows.DragDropEffects]::Copy; $s.Tag.dropRing.Visibility = "Visible" }
            else { $e.Effects = [Windows.DragDropEffects]::None }
            $e.Handled = $true
        } catch {}
    })
    $b.panel.Add_DragOver({
        param($s,$e)
        try { $e.Effects = if ($e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { [Windows.DragDropEffects]::Copy } else { [Windows.DragDropEffects]::None }; $e.Handled = $true } catch {}
    })
    $b.panel.Add_DragLeave({ param($s,$e) try { $s.Tag.dropRing.Visibility = "Collapsed" } catch {} })
    $b.panel.Add_Drop({
        param($s,$e)
        try {
            $bd = $s.Tag; $bd.dropRing.Visibility = "Collapsed"
            if (-not $e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { return }
            $files = $e.Data.GetData([Windows.DataFormats]::FileDrop)
            if (-not $files -or $files.Length -eq 0) { return }
            $nowT = $script:Tick * 0.033
            $bd.eatStart = $nowT; $bd.eatUntil = $nowT + 1.25
            $firstName = [System.IO.Path]::GetFileName([string]$files[0])

            if ($bd.isHost) {
                try {
                    $col = New-Object System.Collections.Specialized.StringCollection
                    foreach ($f in $files) { [void]$col.Add([string]$f) }
                    [System.Windows.Clipboard]::SetFileDropList($col)
                } catch {}
                Show-ToastPill $bd.win "📄 已吃下 $firstName · 正在贴入对话框" $bd.cfg.accent
                $script:PasteTimer = New-Object System.Windows.Threading.DispatcherTimer
                $script:PasteTimer.Interval = [TimeSpan]::FromMilliseconds(100)
                $script:PasteTimer.Add_Tick({
                    param($t1,$e1)
                    try { $t1.Stop() } catch {}
                    try {
                        $info = [MultiBuddyWin32]::FindAntigravity()
                        if ($info.Found -and $info.Hwnd -ne [IntPtr]::Zero) {
                            $wasMin = $info.IsMinimized
                            [MultiBuddyWin32]::RestoreAndFocus($info.Hwnd)
                            $script:SendPasteTimer = New-Object System.Windows.Threading.DispatcherTimer
                            $script:SendPasteTimer.Interval = [TimeSpan]::FromMilliseconds($(if ($wasMin) { 360 } else { 140 }))
                            $script:SendPasteTimer.Add_Tick({ param($t2,$e2) try { $t2.Stop() } catch {}; try { [System.Windows.Forms.SendKeys]::SendWait("^v") } catch {} })
                            $script:SendPasteTimer.Start()
                        }
                    } catch {}
                })
                $script:PasteTimer.Start()
            } else {
                $targetFile = [string]$files[0]
                Show-ToastPill $bd.win "🍚 已吃下 $firstName · 正在总结中…" $bd.cfg.accent
                if ((Test-Path $pythonExe) -and (Test-Path $analyzeScript)) {
                    $psi = New-Object System.Diagnostics.ProcessStartInfo
                    $psi.FileName = $pythonExe
                    $psi.Arguments = "`"$analyzeScript`" `"$($bd.id)`" `"$targetFile`""
                    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
                    [void][System.Diagnostics.Process]::Start($psi)
                }
            }
            $e.Handled = $true
        } catch {}
    })

    Update-BuddyVisualState $b
    $win.Show()
    return $b
}

function Update-BuddyVisualState([hashtable]$b) {
    $bc = New-Object System.Windows.Media.BrushConverter
    $b.pillText.Text = $b.activeModel
    if ($b.state -eq "working") {
        $b.dot.Fill = [Windows.Media.Brushes]::Gold
        $b.z1.Visibility = "Collapsed"; $b.z2.Visibility = "Collapsed"
        $b.workSym.Visibility = "Visible"
        if ($b.eyesIdle) { $b.eyesIdle.Visibility = "Collapsed" }
        if ($b.eyesWork) { $b.eyesWork.Visibility = "Visible" }
        if ($b.snoreBubble) { $b.snoreBubble.Visibility = "Collapsed" }
        if ($b.idlePillow) { $b.idlePillow.Visibility = "Collapsed" }
        if ($b.workProps) { $b.workProps.Visibility = "Visible" }
    } else {
        $b.dot.Fill = $bc.ConvertFromString($b.cfg.accent)
        $b.z1.Visibility = "Visible"; $b.z2.Visibility = "Visible"
        $b.workSym.Visibility = "Collapsed"
        if ($b.eyesIdle) { $b.eyesIdle.Visibility = "Visible" }
        if ($b.eyesWork) { $b.eyesWork.Visibility = "Collapsed" }
        if ($b.snoreBubble) { $b.snoreBubble.Visibility = "Visible" }
        if ($b.idlePillow) { $b.idlePillow.Visibility = "Visible" }
        if ($b.workProps) { $b.workProps.Visibility = "Collapsed" }
    }
}

# 任意 N 个形象之间的防重叠碰撞边界（水平 94px / 垂直 104px，刚好肩并肩贴贴不堆叠）
function Resolve-NoOverlapAll([hashtable]$moving, [double]$propL, [double]$propT) {
    $rx = 94.0; $ry = 104.0
    $curL = $propL; $curT = $propT
    for ($pass = 0; $pass -lt 2; $pass++) {
        foreach ($oid in $script:Buddies.Keys) {
            if ($oid -eq $moving.id) { continue }
            $other = $script:Buddies[$oid]
            $mCx = $curL + $moving.win.Width / 2.0; $mCy = $curT + $moving.win.Height / 2.0
            $fCx = $other.win.Left + $other.win.Width / 2.0; $fCy = $other.win.Top + $other.win.Height / 2.0
            $vx = $mCx - $fCx; $vy = $mCy - $fCy
            $norm = [Math]::Sqrt(($vx * $vx) / ($rx * $rx) + ($vy * $vy) / ($ry * $ry))
            if ($norm -lt 1.0) {
                if ($norm -lt 0.001) { $vx = -$rx; $vy = 0.0; $norm = 1.0 }
                $curL = ($fCx + $vx / $norm) - $moving.win.Width / 2.0
                $curT = ($fCy + $vy / $norm) - $moving.win.Height / 2.0
            }
        }
    }
    return @{ left = $curL; top = $curT }
}

function Sync-DiscoveredModels {
    if (-not (Test-Path $discoveredPath)) { return }
    $mtime = (Get-Item $discoveredPath).LastWriteTimeUtc.Ticks
    if ($mtime -eq $script:LastDiscoveredMtime -and $script:Buddies.Count -gt 0) { return }
    $script:LastDiscoveredMtime = $mtime

    try { $disc = Get-Content $discoveredPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
    $list = @($disc.models)
    if ($list.Count -eq 0) { return }

    $validIds = @{}
    $newSpawnOrder = 0
    for ($i = 0; $i -lt $list.Count; $i++) {
        $m = $list[$i]; $id = [string]$m.id; $validIds[$id] = $true
        if (-not $script:Buddies.Contains($id)) {
            # 主形象先出场，其余按发现顺序间隔 0.15s 依次接力蹦出
            $delay = if ($m.is_host) { 0.08 } else { 0.08 + ($newSpawnOrder * 0.15) }
            $newSpawnOrder++
            $script:Buddies[$id] = New-BuddyInstance $m $i $list.Count $delay
        } else {
            $script:Buddies[$id].cfg = $m
        }
    }

    # 移除已被用户解绑的旧模型形象
    foreach ($oldId in @($script:Buddies.Keys)) {
        if (-not $validIds.ContainsKey($oldId)) {
            try { $script:Buddies[$oldId].win.Close() } catch {}
            $script:Buddies.Remove($oldId)
        }
    }

    # 防重叠校验
    foreach ($id in $script:Buddies.Keys) {
        $bd = $script:Buddies[$id]
        $res = Resolve-NoOverlapAll $bd $bd.win.Left $bd.win.Top
        $bd.win.Left = $res.left; $bd.win.Top = $res.top
    }
}

# 独立点击穿透纸飞机画布（支持任意两个模型之间互传！）
[xml]$planeXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="MultiBuddyPlane" Width="300" Height="200"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" IsHitTestVisible="False" ResizeMode="NoResize">
  <Canvas Background="Transparent" IsHitTestVisible="False">
    <Polyline x:Name="PlaneTrail" Stroke="#A78BFA" StrokeThickness="2" StrokeDashArray="4 4" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Opacity="0.72"/>
    <Canvas x:Name="PlaneShape" Width="34" Height="24" Visibility="Collapsed">
      <Canvas.RenderTransform><TransformGroup><ScaleTransform x:Name="PlaneScale" ScaleX="1" ScaleY="1" CenterX="17" CenterY="12"/><RotateTransform x:Name="PlaneRot" Angle="0" CenterX="17" CenterY="12"/></TransformGroup></Canvas.RenderTransform>
      <Polygon x:Name="PlaneWingTop" Points="2,2 33,12 9,13" Fill="#C4B5FD" Stroke="#4C1D95" StrokeThickness="1.3" StrokeLineJoin="Round"/>
      <Polygon x:Name="PlaneFold" Points="9,13 33,12 12,17" Fill="#34D399" Stroke="#4C1D95" StrokeThickness="1.1" StrokeLineJoin="Round"/>
      <Polygon x:Name="PlaneWingBot" Points="5,22 33,12 12,17" Fill="#A78BFA" Stroke="#4C1D95" StrokeThickness="1.3" StrokeLineJoin="Round"/>
    </Canvas>
    <Canvas x:Name="PlaneBurst" Width="46" Height="46" Visibility="Collapsed">
      <Canvas.RenderTransform><ScaleTransform x:Name="BurstScale" ScaleX="0.5" ScaleY="0.5" CenterX="23" CenterY="23"/></Canvas.RenderTransform>
      <Ellipse x:Name="BurstRing" Width="32" Height="32" Canvas.Left="7" Canvas.Top="7" Stroke="#34D399" StrokeThickness="2" Opacity="0.85"/>
      <TextBlock x:Name="BurstStar1" Text="✦" Foreground="#FACC15" FontSize="20" FontWeight="Bold" Canvas.Left="14" Canvas.Top="8"/>
      <TextBlock Text="✦" Foreground="#38BDF8" FontSize="11" FontWeight="Bold" Canvas.Left="3" Canvas.Top="2"/>
      <TextBlock Text="✦" Foreground="#C4B5FD" FontSize="11" FontWeight="Bold" Canvas.Left="30" Canvas.Top="26"/>
    </Canvas>
  </Canvas>
</Window>
"@
$planeWin     = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $planeXaml))
$planeTrail   = $planeWin.FindName("PlaneTrail")
$planeShape   = $planeWin.FindName("PlaneShape")
$planeScale   = $planeWin.FindName("PlaneScale")
$planeRot     = $planeWin.FindName("PlaneRot")
$planeWingTop = $planeWin.FindName("PlaneWingTop")
$planeFold    = $planeWin.FindName("PlaneFold")
$planeWingBot = $planeWin.FindName("PlaneWingBot")
$planeBurst   = $planeWin.FindName("PlaneBurst")
$burstScale   = $planeWin.FindName("BurstScale")
$burstRing    = $planeWin.FindName("BurstRing")
$planeWin.Add_SourceInitialized({
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($planeWin)).Handle
    [MultiBuddyWin32]::MakeClickThrough($h)
})

$script:PlanePhase = "none"; $script:PlaneFromId = ""; $script:PlaneToId = ""; $script:PlaneStartTick = 0
$script:PlaneP0X = 0.0; $script:PlaneP0Y = 0.0; $script:PlanePcX = 0.0; $script:PlanePcY = 0.0; $script:PlaneP1X = 0.0; $script:PlaneP1Y = 0.0

function Start-PaperPlane([string]$fromId, [string]$toId) {
    if (-not ($script:Buddies.Contains($fromId) -and $script:Buddies.Contains($toId))) { return }
    $fb = $script:Buddies[$fromId]; $tb = $script:Buddies[$toId]
    $sx = $fb.win.Left + $fb.win.Width * 0.5; $sy = $fb.win.Top + $fb.win.Height * 0.6
    $ex = $tb.win.Left + $tb.win.Width * 0.5; $ey = $tb.win.Top + $tb.win.Height * 0.6

    $dist = [Math]::Sqrt([Math]::Pow($ex - $sx, 2) + [Math]::Pow($ey - $sy, 2))
    $arcH = [Math]::Max(58.0, [Math]::Min(135.0, $dist * 0.30))
    $cx = ($sx + $ex) / 2.0; $cy = [Math]::Min($sy, $ey) - $arcH
    $pad = 60.0
    $minX = [Math]::Min($sx, [Math]::Min($ex, $cx)) - $pad; $maxX = [Math]::Max($sx, [Math]::Max($ex, $cx)) + $pad
    $minY = [Math]::Min($sy, [Math]::Min($ey, $cy)) - $pad; $maxY = [Math]::Max($sy, [Math]::Max($ey, $cy)) + $pad

    $planeWin.Left = $minX; $planeWin.Top = $minY
    $planeWin.Width = [Math]::Max(120.0, $maxX - $minX); $planeWin.Height = [Math]::Max(120.0, $maxY - $minY)
    $script:PlaneP0X = $sx - $minX; $script:PlaneP0Y = $sy - $minY
    $script:PlanePcX = $cx - $minX; $script:PlanePcY = $cy - $minY
    $script:PlaneP1X = $ex - $minX; $script:PlaneP1Y = $ey - $minY

    $bc = New-Object System.Windows.Media.BrushConverter
    $accBr = $bc.ConvertFromString($fb.cfg.accent); $secBr = $bc.ConvertFromString($fb.cfg.secondary)
    $planeWingTop.Fill = $accBr; $planeWingBot.Fill = $accBr; $planeFold.Fill = $secBr
    $planeTrail.Stroke = $accBr; $burstRing.Stroke = $secBr

    $planeTrail.Points = New-Object System.Windows.Media.PointCollection
    $planeTrail.Opacity = 0.78; $planeShape.Visibility = "Visible"; $planeBurst.Visibility = "Collapsed"
    $script:PlaneFromId = $fromId; $script:PlaneToId = $toId; $script:PlanePhase = "flying"; $script:PlaneStartTick = $script:Tick

    $nowT = $script:Tick * 0.033
    $fb.flickStart = $nowT; $fb.flickUntil = $nowT + 0.24
    if (-not $planeWin.IsVisible) { $planeWin.Show() }
    $planeWin.Visibility = "Visible"
}

function Show-BuddyEmote([hashtable]$b, [string]$sym, [string]$colorHex, [double]$nowT, [double]$dur = 1.75) {
    $bc = New-Object System.Windows.Media.BrushConverter
    $b.emoteText.Text = $sym; $b.emoteText.Foreground = $bc.ConvertFromString($colorHex)
    [System.Windows.Controls.Canvas]::SetLeft($b.emote, $(if ($b.nearDir -ge 0) { 112.0 } else { 10.0 }))
    $b.emoteStart = $nowT; $b.emoteUntil = $nowT + $dur
}

$script:DragBuddy = $null; $script:DragStartScreen = $null; $script:WinStartPos = $null; $script:IsDragging = $false
$script:HoverBuddy = $null
$hoverTimer = New-Object System.Windows.Threading.DispatcherTimer
$hoverTimer.Interval = [TimeSpan]::FromMilliseconds(160)
$hoverTimer.Add_Tick({ $hoverTimer.Stop(); if ($script:HoverBuddy) { Show-HoverStats $script:HoverBuddy } })

$script:NearPairs = @{}
$script:NextProxAt = 0.0
$script:PendingReplyAt = -1.0; $script:PendingReplyBuddy = $null; $script:PendingReplySym = ""; $script:PendingReplyColor = "#38BDF8"

function Start-FadeOutAndClose {
    if ($script:IsClosing -or $script:IsFadingOut) { return }
    $script:IsFadingOut = $true
    $script:FadeOutStart = $script:Tick * 0.033
    Hide-HoverStats
    if ($null -ne $script:ActivePopup)  { try { $script:ActivePopup.IsOpen = $false } catch {} }
    if ($null -ne $script:SummaryPopup) { try { $script:SummaryPopup.IsOpen = $false } catch {} }
    if ($null -ne $script:ToastPopup)   { try { $script:ToastPopup.IsOpen = $false } catch {} }
    try { $planeWin.Visibility = "Hidden" } catch {}
}

function Close-All {
    if ($script:IsClosing) { return }
    $script:IsClosing = $true
    $animTimer.Stop()
    foreach ($id in @($script:Buddies.Keys)) { try { $script:Buddies[$id].win.Close() } catch {} }
    try { $planeWin.Close() } catch {}
    try { if (Test-Path $pidPath) { Remove-Item $pidPath -Force } } catch {}
    try { [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown() } catch {}
}

$animTimer = New-Object System.Windows.Threading.DispatcherTimer
$animTimer.Interval = [TimeSpan]::FromMilliseconds(33)
$animTimer.Add_Tick({
    $script:Tick++
    $t = $script:Tick * 0.033

    # 0) 关闭软件时的柔和淡出退场动画（0.36s）
    if ($script:IsFadingOut) {
        $fu = ($t - $script:FadeOutStart) / 0.36
        if ($fu -ge 1.0) {
            Close-All
            return
        }
        $ease = $fu * $fu
        $op = [Math]::Max(0.0, 1.0 - $ease)
        $sc = 1.0 - 0.18 * $ease
        foreach ($id in $script:Buddies.Keys) {
            $b = $script:Buddies[$id]
            $b.panel.Opacity = $op
            $b.panelScale.ScaleX = $sc
            $b.panelScale.ScaleY = $sc
        }
        return
    }

    # 1) 驱动所有 N 个形象的独立动画（星光蹦出/呼吸/工作/轻甩/弹跳/贴贴/吃纸吃米饭/表情气泡）
    foreach ($id in $script:Buddies.Keys) {
        $b = $script:Buddies[$id]

        # 0.68s 星光蹦出动画（原地展开品牌光环 + 弹性蹦出 + 轻晃打招呼）
        if (-not $b.enterDone) {
            if ($t -lt $b.enterStart) {
                $b.panel.Opacity = 0.0
                $b.panelScale.ScaleX = 0.01; $b.panelScale.ScaleY = 0.01
                $b.enterFx.Visibility = "Collapsed"
                continue
            }
            $eu = ($t - $b.enterStart) / $b.enterDur
            if ($eu -ge 1.0) {
                $b.enterDone = $true
                $b.panel.Opacity = 1.0
                $b.panelScale.ScaleX = 1.0; $b.panelScale.ScaleY = 1.0
                $b.panelRot.Angle = 0.0
                $b.enterFx.Visibility = "Collapsed"
            } else {
                # 透明度快速柔和渐显
                $b.panel.Opacity = [Math]::Min(1.0, $eu / 0.24)

                # Q弹缩放（带轻微压扁回弹）
                if ($eu -lt 0.44) {
                    $p = $eu / 0.44
                    $eOut = 1.0 - [Math]::Pow(1.0 - $p, 3.0)
                    $sx = 0.12 + 1.02 * $eOut
                    $sy = 0.12 + 0.96 * $eOut
                } elseif ($eu -lt 0.72) {
                    $p = ($eu - 0.44) / 0.28
                    $sx = 1.14 - 0.20 * [Math]::Sin($p * [Math]::PI * 0.5)
                    $sy = 1.08 - 0.11 * [Math]::Sin($p * [Math]::PI * 0.5)
                } else {
                    $p = ($eu - 0.72) / 0.28
                    $sx = 0.94 + 0.06 * $p
                    $sy = 0.97 + 0.03 * $p
                }
                $b.panelScale.ScaleX = $sx; $b.panelScale.ScaleY = $sy

                # 蹦出后轻晃打招呼
                if ($eu -gt 0.30) {
                    $wp = ($eu - 0.30) / 0.70
                    $b.panelRot.Angle = 8.5 * [Math]::Sin($wp * [Math]::PI * 2.0) * (1.0 - $wp)
                } else {
                    $b.panelRot.Angle = -4.0 * (1.0 - $eu / 0.30)
                }

                # 原地展开品牌主题色双光环 + 4 颗放射星光
                $b.enterFx.Visibility = "Visible"
                $r1p = [Math]::Min(1.0, $eu / 0.76)
                $r1e = 1.0 - [Math]::Pow(1.0 - $r1p, 3.0)
                $r1s = 0.22 + 1.08 * $r1e
                $b.enterRing1Scale.ScaleX = $r1s; $b.enterRing1Scale.ScaleY = $r1s
                $b.enterRing1.Opacity = [Math]::Max(0.0, 0.95 * (1.0 - $r1p))

                $r2p = [Math]::Max(0.0, [Math]::Min(1.0, ($eu - 0.08) / 0.74))
                $r2e = 1.0 - [Math]::Pow(1.0 - $r2p, 2.5)
                $r2s = 0.18 + 0.98 * $r2e
                $b.enterRing2Scale.ScaleX = $r2s; $b.enterRing2Scale.ScaleY = $r2s
                $b.enterRing2.Opacity = if ($eu -lt 0.08) { 0.0 } else { [Math]::Max(0.0, 0.85 * (1.0 - $r2p)) }

                $sp = [Math]::Min(1.0, $eu / 0.82)
                $se = 1.0 - [Math]::Pow(1.0 - $sp, 2.2)
                $sop = if ($sp -lt 0.2) { $sp / 0.2 } else { [Math]::Max(0.0, 1.0 - ($sp - 0.2) / 0.8) }
                [System.Windows.Controls.Canvas]::SetLeft($b.enterStar1, 76.0 - 46.0 * $se); [System.Windows.Controls.Canvas]::SetTop($b.enterStar1, 64.0 - 44.0 * $se); $b.enterStar1.Opacity = $sop
                [System.Windows.Controls.Canvas]::SetLeft($b.enterStar2, 76.0 + 48.0 * $se); [System.Windows.Controls.Canvas]::SetTop($b.enterStar2, 64.0 - 38.0 * $se); $b.enterStar2.Opacity = $sop
                [System.Windows.Controls.Canvas]::SetLeft($b.enterStar3, 76.0 - 42.0 * $se); [System.Windows.Controls.Canvas]::SetTop($b.enterStar3, 64.0 + 36.0 * $se); $b.enterStar3.Opacity = $sop
                [System.Windows.Controls.Canvas]::SetLeft($b.enterStar4, 76.0 + 44.0 * $se); [System.Windows.Controls.Canvas]::SetTop($b.enterStar4, 64.0 + 34.0 * $se); $b.enterStar4.Opacity = $sop
            }
        }
        $exX = 0.0; $exY = 0.0; $exRot = 0.0
        if ($t -lt $b.flickUntil) {
            $fp = ($t - $b.flickStart) / 0.24
            $exRot += -10.0 * [Math]::Sin($fp * [Math]::PI) + 6.0 * [Math]::Sin($fp * [Math]::PI * 2.0)
            $exY   += -3.5 * [Math]::Sin($fp * [Math]::PI)
        }
        if ($t -lt $b.bounceUntil) {
            $bp = ($t - $b.bounceStart) / 0.28
            $exY += -9.5 * [Math]::Sin($bp * [Math]::PI)
        }
        if ($b.nearDir -ne 0.0 -and $b.state -ne "working") {
            $exRot += 4.5 * $b.nearDir; $exX += 3.0 * $b.nearDir
            if ($t -lt $b.nuzzleUntil) {
                $np = ($t - $b.nuzzleStart) / [Math]::Max(0.1, ($b.nuzzleUntil - $b.nuzzleStart))
                $nw = [Math]::Sin($np * [Math]::PI)
                $exRot += 11.0 * $b.nearDir * $nw; $exX += 10.5 * $b.nearDir * $nw
            }
        }

        # 1.25s 吃纸 / 吃米饭动画
        if ($t -lt $b.eatUntil) {
            $ep = ($t - $b.eatStart) / 1.25
            $b.eatProps.Visibility = "Visible"
            if ($ep -lt 0.32) {
                $u = $ep / 0.32; $b.eatProp.Visibility = "Visible"
                $b.eatTrans.Y = $u * 38.0; $b.eatRot.Angle = -10.0 + $u * 22.0
                $b.eatScale.ScaleX = 1.0 - 0.1 * $u; $b.eatScale.ScaleY = 1.0 - 0.1 * $u
                $b.crumb1.Visibility = "Collapsed"; $b.crumb2.Visibility = "Collapsed"; $b.eatStar.Visibility = "Collapsed"
            } elseif ($ep -lt 0.78) {
                $u = ($ep - 0.32) / 0.46; $ch = [Math]::Abs([Math]::Sin($u * [Math]::PI * 4.0))
                $b.eatProp.Visibility = "Visible"; $b.eatTrans.Y = 38.0 + 4.0 * $ch
                $b.eatScale.ScaleX = [Math]::Max(0.15, 0.9 * (1.0 - 0.78 * $u)); $b.eatScale.ScaleY = $b.eatScale.ScaleX
                $exY += -4.5 * $ch; $exRot += 5.5 * [Math]::Sin($u * 22.0)
                $b.crumb1.Visibility = "Visible"; $b.crumb2.Visibility = "Visible"
                [System.Windows.Controls.Canvas]::SetLeft($b.crumb1, 68.0 - 16.0 * $u); [System.Windows.Controls.Canvas]::SetTop($b.crumb1, 62.0 - 12.0 * [Math]::Sin($u * [Math]::PI) + 8.0 * $u)
                [System.Windows.Controls.Canvas]::SetLeft($b.crumb2, 96.0 + 16.0 * $u); [System.Windows.Controls.Canvas]::SetTop($b.crumb2, 60.0 - 12.0 * [Math]::Sin($u * [Math]::PI) + 8.0 * $u)
                $b.crumb1.Opacity = 1.0 - $u; $b.crumb2.Opacity = 1.0 - $u; $b.eatStar.Visibility = "Collapsed"
            } else {
                $u = ($ep - 0.78) / 0.22
                $b.eatProp.Visibility = "Collapsed"; $b.crumb1.Visibility = "Collapsed"; $b.crumb2.Visibility = "Collapsed"
                $b.eatStar.Visibility = "Visible"; [System.Windows.Controls.Canvas]::SetTop($b.eatStar, 18.0 - 12.0 * $u); $b.eatStar.Opacity = 1.0 - $u
                $exY += -5.0 * [Math]::Sin($u * [Math]::PI)
            }
        } elseif ($b.eatProps.Visibility -eq "Visible") {
            $b.eatProps.Visibility = "Collapsed"
        }

        $b.transT.X = $exX
        if ($b.state -eq "working") {
            $b.transT.Y = 2.5 + 2.4 * [Math]::Sin($t * 17.0 + $b.phaseOffset) + $exY
            $b.rotT.Angle = $(if ($b.isHost) { 2.0 + 1.8 * [Math]::Sin($t * 17.0) } else { -6.5 - 3.2 * [Math]::Sin($t * 16.0) }) + $exRot
            $b.scaleT.ScaleX = 1.0; $b.scaleT.ScaleY = 1.0
            $b.workSym.Opacity = 0.4 + 0.6 * [Math]::Abs([Math]::Sin($t * 5.0))
            if ($b.pawLTrans) {
                $b.pawLTrans.Y = -3.5 + 4.5 * [Math]::Sin($t * 38.0); $b.pawRTrans.Y = -3.5 - 4.5 * [Math]::Sin($t * 38.0)
                $kp = [int]($script:Tick / 4) % 3
                $b.key1.Fill = if ($kp -eq 0) { [Windows.Media.Brushes]::MediumSpringGreen } else { [Windows.Media.Brushes]::Indigo }
                $b.key2.Fill = if ($kp -eq 1) { [Windows.Media.Brushes]::DeepSkyBlue } else { [Windows.Media.Brushes]::Indigo }
                $b.key3.Fill = if ($kp -eq 2) { [Windows.Media.Brushes]::MediumSpringGreen } else { [Windows.Media.Brushes]::Indigo }
                $b.key4.Fill = if ($kp -eq 0) { [Windows.Media.Brushes]::DeepSkyBlue } else { [Windows.Media.Brushes]::Indigo }
                $b.key5.Fill = if ($kp -eq 1) { [Windows.Media.Brushes]::MediumSpringGreen } else { [Windows.Media.Brushes]::Indigo }
            }
            if ($b.penTrans) {
                $b.penTrans.X = 5.5 + 5.5 * [Math]::Sin($t * 28.0); $b.penTrans.Y = 1.8 * [Math]::Cos($t * 28.0)
                $b.penRot.Angle = -10.0 + 9.0 * [Math]::Sin($t * 28.0)
            }
        } else {
            $br = [Math]::Sin($t * 1.95 + $b.phaseOffset)
            $b.transT.Y = 6.5 - 1.7 * $br + $exY
            $b.rotT.Angle = $(if ($b.isHost) { 0.0 } else { 2.4 - 0.9 * $br }) + $exRot
            $b.scaleT.ScaleX = 1.0 + 0.015 * $br; $b.scaleT.ScaleY = 0.95 + 0.022 * $br
            if ($b.pawLTrans) { $b.pawLTrans.Y = 0.0; $b.pawRTrans.Y = 0.0 }
            if ($b.snoreScale) { $sn = 0.95 + 0.25 * $br; $b.snoreScale.ScaleX = $sn; $b.snoreScale.ScaleY = $sn }
            $z1u = ($t * 0.43 + $b.phaseOffset) % 1.0; [System.Windows.Controls.Canvas]::SetTop($b.z1, 28.0 - $z1u * 17.0); $b.z1.Opacity = [Math]::Sin($z1u * [Math]::PI)
            $z2u = ($t * 0.43 + 0.48 + $b.phaseOffset) % 1.0; [System.Windows.Controls.Canvas]::SetTop($b.z2, 16.0 - $z2u * 17.0); $b.z2.Opacity = [Math]::Sin($z2u * [Math]::PI)
        }

        if ($t -lt $b.emoteUntil) {
            $eu = ($t - $b.emoteStart) / [Math]::Max(0.1, ($b.emoteUntil - $b.emoteStart))
            $b.emote.Visibility = "Visible"; $b.emoteTrans.Y = -14.0 * $eu
            $b.emote.Opacity = if ($eu -lt 0.18) { $eu / 0.18 } elseif ($eu -gt 0.72) { (1.0 - $eu) / 0.28 } else { 1.0 }
        } elseif ($b.emote.Visibility -eq "Visible") {
            $b.emote.Visibility = "Collapsed"
        }
    }

    # 2) 延迟回应表情 + N 角色两两近距离贴贴感应
    if ($script:PendingReplyAt -gt 0 -and $t -ge $script:PendingReplyAt -and $script:PendingReplyBuddy) {
        $script:PendingReplyAt = -1.0
        Show-BuddyEmote $script:PendingReplyBuddy $script:PendingReplySym $script:PendingReplyColor $t 1.65
        $script:PendingReplyBuddy.bounceStart = $t; $script:PendingReplyBuddy.bounceUntil = $t + 0.24
    }

    if (($script:Tick % 6) -eq 0 -and (-not $script:IsDragging)) {
        $keys = @($script:Buddies.Keys)
        foreach ($k in $keys) { $script:Buddies[$k].nearDir = 0.0 }
        $newNear = @{}
        for ($i = 0; $i -lt $keys.Count; $i++) {
            for ($j = $i + 1; $j -lt $keys.Count; $j++) {
                $a = $script:Buddies[$keys[$i]]; $b = $script:Buddies[$keys[$j]]
                $ax = $a.win.Left + $a.win.Width / 2.0; $ay = $a.win.Top + $a.win.Height / 2.0
                $bx = $b.win.Left + $b.win.Width / 2.0; $by = $b.win.Top + $b.win.Height / 2.0
                $dist = [Math]::Sqrt([Math]::Pow($bx - $ax, 2) + [Math]::Pow($by - $ay, 2))
                if ($dist -lt 175.0) {
                    $dir = if ($bx -ge $ax) { 1.0 } else { -1.0 }
                    $a.nearDir = $dir; $b.nearDir = -$dir
                    $pk = "$($a.id)|$($b.id)"
                    $newNear[$pk] = @($a, $b)
                    if (-not $script:NearPairs.ContainsKey($pk)) {
                        # 刚拖到一起：立刻贴贴打招呼 + 冒爱心！
                        $a.nuzzleStart = $t; $a.nuzzleUntil = $t + 0.85; $b.nuzzleStart = $t; $b.nuzzleUntil = $t + 0.85
                        $a.bounceStart = $t; $a.bounceUntil = $t + 0.28; $b.bounceStart = $t; $b.bounceUntil = $t + 0.28
                        Show-BuddyEmote $a "♥" "#F472B6" $t 1.9; Show-BuddyEmote $b "♥" "#FB7185" $t 1.9
                        $script:NextProxAt = $t + $script:Rng.Next(11, 17)
                    }
                }
            }
        }
        $script:NearPairs = $newNear
        if ($newNear.Count -gt 0 -and $t -ge $script:NextProxAt) {
            $pairKeys = @($newNear.Keys)
            $pair = $newNear[$pairKeys[$script:Rng.Next($pairKeys.Count)]]
            $a = $pair[0]; $b = $pair[1]
            if ($a.state -eq "working" -or $b.state -eq "working") {
                $ch = @("💪", "✨", "⚡", "🌟")[$script:Rng.Next(4)]
                if ($a.state -eq "working" -and $b.state -ne "working") { Show-BuddyEmote $b $ch "#FACC15" $t 1.8 }
                elseif ($b.state -eq "working" -and $a.state -ne "working") { Show-BuddyEmote $a $ch "#34D399" $t 1.8 }
                else { Show-BuddyEmote $a "🔥" "#F59E0B" $t 1.7; Show-BuddyEmote $b "✨" "#38BDF8" $t 1.7 }
                $script:NextProxAt = $t + $script:Rng.Next(9, 15)
            } else {
                $m = $script:Rng.Next(4)
                if ($m -eq 0) {
                    $a.nuzzleStart = $t; $a.nuzzleUntil = $t + 0.9; $b.nuzzleStart = $t; $b.nuzzleUntil = $t + 0.9
                    Show-BuddyEmote $a "♡" "#F472B6" $t 1.8; Show-BuddyEmote $b "♡" "#F472B6" $t 1.8
                } elseif ($m -eq 1) {
                    $a.nuzzleStart = $t; $a.nuzzleUntil = $t + 0.65; $b.nuzzleStart = $t; $b.nuzzleUntil = $t + 0.65
                    $a.bounceStart = $t + 0.15; $a.bounceUntil = $t + 0.43; $b.bounceStart = $t + 0.15; $b.bounceUntil = $t + 0.43
                    Show-BuddyEmote $a "✦" "#FACC15" $t 1.6; Show-BuddyEmote $b "✦" "#38BDF8" $t 1.6
                } elseif ($m -eq 2) {
                    Show-BuddyEmote $a "♪" $a.cfg.accent $t 1.7
                    $script:PendingReplyAt = $t + 0.45; $script:PendingReplyBuddy = $b; $script:PendingReplySym = "♫"; $script:PendingReplyColor = $b.cfg.accent
                } else {
                    $a.nuzzleStart = $t; $a.nuzzleUntil = $t + 1.1; $b.nuzzleStart = $t; $b.nuzzleUntil = $t + 1.1
                    Show-BuddyEmote $a "💤" $a.cfg.accent $t 1.8; Show-BuddyEmote $b "♥" "#93C5FD" $t 1.8
                }
                $script:NextProxAt = $t + $script:Rng.Next(12, 19)
            }
        }
    }

    # 3) 纸飞机 0.9 秒抛物线飞行 + 落点星光
    if ($script:PlanePhase -eq "flying") {
        $rawU = (($script:Tick - $script:PlaneStartTick) * 0.033) / 0.90
        if ($rawU -ge 1.0) {
            $planeShape.Visibility = "Collapsed"; $planeBurst.Visibility = "Visible"
            [System.Windows.Controls.Canvas]::SetLeft($planeBurst, $script:PlaneP1X - 23.0); [System.Windows.Controls.Canvas]::SetTop($planeBurst, $script:PlaneP1Y - 23.0)
            $burstScale.ScaleX = 0.55; $burstScale.ScaleY = 0.55; $planeBurst.Opacity = 1.0
            $script:PlanePhase = "burst"; $script:PlaneStartTick = $script:Tick
            if ($script:Buddies.Contains($script:PlaneToId)) {
                $tb = $script:Buddies[$script:PlaneToId]
                $tb.bounceStart = $t; $tb.bounceUntil = $t + 0.28
                if ($tb.pendingWork) { $tb.pendingWork = $false; $tb.state = "working"; Update-BuddyVisualState $tb }
            }
        } else {
            $u = if ($rawU -lt 0.5) { 2.0 * $rawU * $rawU } else { 1.0 - ([Math]::Pow(-2.0 * $rawU + 2.0, 2) / 2.0) }
            $omu = 1.0 - $u
            $px = ($omu * $omu * $script:PlaneP0X) + (2.0 * $omu * $u * $script:PlanePcX) + ($u * $u * $script:PlaneP1X)
            $py = ($omu * $omu * $script:PlaneP0Y) + (2.0 * $omu * $u * $script:PlanePcY) + ($u * $u * $script:PlaneP1Y)
            $dx = 2.0 * $omu * ($script:PlanePcX - $script:PlaneP0X) + 2.0 * $u * ($script:PlaneP1X - $script:PlanePcX)
            $dy = 2.0 * $omu * ($script:PlanePcY - $script:PlaneP0Y) + 2.0 * $u * ($script:PlaneP1Y - $script:PlanePcY)
            [System.Windows.Controls.Canvas]::SetLeft($planeShape, $px - 17.0); [System.Windows.Controls.Canvas]::SetTop($planeShape, $py - 12.0)
            $planeRot.Angle = [Math]::Atan2($dy, $dx) * (180.0 / [Math]::PI)
            $sc = 0.88 + 0.24 * [Math]::Sin($u * [Math]::PI); $planeScale.ScaleX = $sc; $planeScale.ScaleY = $sc
            $planeTrail.Points.Add((New-Object System.Windows.Point($px, $py))); $planeTrail.Opacity = 0.78 * (1.0 - 0.25 * $rawU)
        }
    } elseif ($script:PlanePhase -eq "burst") {
        $bu = (($script:Tick - $script:PlaneStartTick) * 0.033) / 0.42
        if ($bu -ge 1.0) { $script:PlanePhase = "none"; $planeBurst.Visibility = "Collapsed"; $planeWin.Visibility = "Hidden" }
        else { $sc = 0.55 + 0.75 * $bu; $burstScale.ScaleX = $sc; $burstScale.ScaleY = $sc; $planeBurst.Opacity = 1.0 - $bu; $planeTrail.Opacity = [Math]::Max(0.0, 0.55 * (1.0 - $bu * 1.4)) }
    }

    # 4) 每 ~165ms 同步状态、纸飞机与文件总结
    if (($script:Tick % 5) -eq 0) {
        if (Test-Path $statusPath) {
            try {
                $st = Get-Content $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $script:StatusData = $st

                $planeTriggeredTo = ""
                if ($st.replay_enter -and $st.replay_enter.seq) {
                    $rSeq = [long]$st.replay_enter.seq
                    if ($rSeq -gt $script:LastReplaySeq) {
                        $script:LastReplaySeq = $rSeq
                        $rIdx = 0
                        foreach ($rid in $script:Buddies.Keys) {
                            $rb = $script:Buddies[$rid]
                            $rDelay = if ($rb.isHost) { 0.08 } else { 0.08 + ($rIdx * 0.15) }
                            $rIdx++
                            $rb.enterStart = $t + $rDelay
                            $rb.enterDone = $false
                            $rb.panel.Opacity = 0.0
                            $rb.panelScale.ScaleX = 0.01; $rb.panelScale.ScaleY = 0.01
                        }
                    }
                }
                if ($st.plane -and $st.plane.seq) {
                    $pSeq = [long]$st.plane.seq
                    if ($pSeq -gt $script:LastPlaneSeq) {
                        $script:LastPlaneSeq = $pSeq
                        $pf = [string]$st.plane.from; $pt = [string]$st.plane.to
                        if ($script:Buddies.Contains($pt) -and $st.models.$pt -and $st.models.$pt.state -eq "working") {
                            $script:Buddies[$pt].pendingWork = $true
                            $planeTriggeredTo = $pt
                        }
                        Start-PaperPlane $pf $pt
                    }
                }

                if ($st.models) {
                    foreach ($id in $script:Buddies.Keys) {
                        $b = $script:Buddies[$id]
                        $ms = $st.models.$id
                        if (-not $ms) { continue }
                        $changed = $false
                        if ($ms.active_model -and $ms.active_model -ne $b.activeModel) { $b.activeModel = [string]$ms.active_model; $changed = $true }
                        if ($id -ne $planeTriggeredTo -and (-not $b.pendingWork)) {
                            if ($ms.state -and $ms.state -ne $b.state) { $b.state = [string]$ms.state; $changed = $true }
                        } elseif ($ms.state -eq "idle" -and $b.pendingWork) {
                            $b.pendingWork = $false; if ($b.state -ne "idle") { $b.state = "idle"; $changed = $true }
                        }
                        if ($changed) { Update-BuddyVisualState $b }
                    }
                }
            } catch {}
        }

        if (Test-Path $summaryPath) {
            try {
                $sumObj = Get-Content $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $sSeq = if ($sumObj.seq) { [long]$sumObj.seq } else { 0L }
                if ($sSeq -gt $script:LastSummarySeq) { $script:LastSummarySeq = $sSeq; Show-FileSummaryCard $sumObj }
            } catch {}
        }
    }

    # 5) 每 ~360ms 检查 Antigravity 进程（关闭即退出）
    if (($script:Tick % 11) -eq 0) {
        $agyProcs = Get-Process -Name "Antigravity" -ErrorAction SilentlyContinue
        if (-not $agyProcs) {
            $script:MissAgyCount++
            if ($script:MissAgyCount -ge 2) { Start-FadeOutAndClose; return }
        } else { $script:MissAgyCount = 0 }
    }

    # 6) 每 ~4.5s 检测 mcp_config.json / discovered-models.json 变化，自动热增减新接入的大模型形象！
    if (($script:Tick % 135) -eq 0) {
        if (Test-Path $mcpConfigPath) {
            $curM = (Get-Item $mcpConfigPath).LastWriteTimeUtc.Ticks
            if ($curM -ne $script:LastMcpMtime) {
                $script:LastMcpMtime = $curM
                Invoke-Scanner $false
            }
        }
        Sync-DiscoveredModels
    }
})

[System.Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({ param($s,$e) $e.Handled = $true })

Sync-DiscoveredModels
$animTimer.Start()

try {
    [System.Windows.Threading.Dispatcher]::Run()
} finally {
    $animTimer.Stop()
    try { if (Test-Path $pidPath) { Remove-Item $pidPath -Force } } catch {}
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
}
