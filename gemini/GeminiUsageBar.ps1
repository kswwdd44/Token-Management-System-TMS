$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;

public struct GeminiBarRect { public int Left, Top, Right, Bottom; }

public static class GeminiBarNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out GeminiBarRect rect);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int index, int value);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
"@

[GeminiBarNative]::SetProcessDPIAware() | Out-Null
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:mutex = [System.Threading.Mutex]::new($false, "Local\GeminiUsageBar")
$created = $false
try { $created = $script:mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $created = $true }
if (-not $created) { $script:mutex.Dispose(); exit 0 }

$script:refreshing = $false
$script:displayMode = "full"
$script:showReset = $true
$script:offsetX = 844
$script:refreshSeconds = 300
$script:lastTip = ""
$script:logPath = Join-Path $env:TEMP "GeminiUsageBar.log"
$script:configDir = Join-Path $env:USERPROFILE ".gemini-usage-bar"
$script:configPath = Join-Path $script:configDir "config.json"
$script:cacheFivePercent = $null
$script:cacheFiveReset = $null
$script:cacheSevenPercent = $null
$script:cacheSevenReset = $null

function Test-LightTheme {
    try {
        $key = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        return ((Get-ItemProperty -Path $key -Name "SystemUsesLightTheme" -ErrorAction Stop).SystemUsesLightTheme -eq 1)
    } catch { return $false }
}

if (Test-LightTheme) {
    $GemBase    = [System.Drawing.Color]::FromArgb(240, 238, 230)
    $GemSurface = [System.Drawing.Color]::FromArgb(214, 211, 199)
    $GemText    = [System.Drawing.Color]::FromArgb(20, 20, 19)
    $GemMuted   = [System.Drawing.Color]::FromArgb(107, 104, 98)
    $GemBlue    = [System.Drawing.Color]::FromArgb(66, 133, 244)
    $GemAmber   = [System.Drawing.Color]::FromArgb(184, 122, 46)
    $GemRed     = [System.Drawing.Color]::FromArgb(168, 50, 42)
} else {
    $GemBase    = [System.Drawing.Color]::FromArgb(20, 25, 34)
    $GemSurface = [System.Drawing.Color]::FromArgb(47, 52, 65)
    $GemText    = [System.Drawing.Color]::White
    $GemMuted   = [System.Drawing.Color]::FromArgb(145, 153, 172)
    $GemBlue    = [System.Drawing.Color]::FromArgb(100, 165, 255)
    $GemAmber   = [System.Drawing.Color]::FromArgb(255, 190, 74)
    $GemRed     = [System.Drawing.Color]::FromArgb(255, 82, 82)
}

function Get-UsageColor([double]$Percent) {
    if ($Percent -ge 90) { return $GemRed }
    if ($Percent -ge 70) { return $GemAmber }
    return $GemBlue
}

function Get-TaskbarRect {
    $hwnd = [GeminiBarNative]::FindWindow("Shell_TrayWnd", $null)
    $rect = New-Object GeminiBarRect
    if ($hwnd -ne [IntPtr]::Zero -and [GeminiBarNative]::GetWindowRect($hwnd, [ref]$rect)) { return $rect }
    return $null
}

function Get-DefaultOffset {
    $codexCfg = Join-Path $env:USERPROFILE ".codex-usage-bar\config.json"
    try {
        if (Test-Path -LiteralPath $codexCfg) {
            $saved = Get-Content -Raw -LiteralPath $codexCfg | ConvertFrom-Json
            if ($null -ne $saved.offsetX) { return ([int]$saved.offsetX + 410) }
        }
    } catch {}
    $claudeCfg = Join-Path $env:USERPROFILE ".claude-usage-bar\config.json"
    try {
        if (Test-Path -LiteralPath $claudeCfg) {
            $saved = Get-Content -Raw -LiteralPath $claudeCfg | ConvertFrom-Json
            if ($null -ne $saved.offsetX) { return ([int]$saved.offsetX + 820) }
        }
    } catch {}
    return 844
}

function Load-Config {
    try {
        if (Test-Path -LiteralPath $script:configPath) {
            $saved = Get-Content -Raw -LiteralPath $script:configPath | ConvertFrom-Json
            if ($null -ne $saved.offsetX) { $script:offsetX = [int]$saved.offsetX }
            if ($null -ne $saved.refreshSeconds) { $script:refreshSeconds = [Math]::Max(60, [int]$saved.refreshSeconds) }
            if ($saved.displayMode -in @("full", "compact", "percentOnly")) {
                $script:displayMode = $saved.displayMode
            } elseif ($saved.displayMode -eq "percentAndReset" -or $saved.percentOnly -eq $true) {
                $script:displayMode = "percentOnly"
            } elseif ($saved.compact -eq $true) {
                $script:displayMode = "compact"
            }
            # Configs before 1.3.2 had no toggle: keep the time exactly where they showed it.
            $script:showReset = if ($null -ne $saved.showReset) { [bool]$saved.showReset } else { $saved.displayMode -eq "percentAndReset" -or $script:displayMode -eq "full" }
            if ($null -ne $saved.cacheFivePercent) { $script:cacheFivePercent = [double]$saved.cacheFivePercent }
            if ($null -ne $saved.cacheFiveReset) { $script:cacheFiveReset = [string]$saved.cacheFiveReset }
            if ($null -ne $saved.cacheSevenPercent) { $script:cacheSevenPercent = [double]$saved.cacheSevenPercent }
            if ($null -ne $saved.cacheSevenReset) { $script:cacheSevenReset = [string]$saved.cacheSevenReset }
        } else {
            $script:offsetX = Get-DefaultOffset
        }
    } catch {
        $script:offsetX = Get-DefaultOffset
    }
}

function Save-Config {
    try {
        if (-not (Test-Path -LiteralPath $script:configDir)) {
            New-Item -ItemType Directory -Path $script:configDir -Force | Out-Null
        }
        [ordered]@{
            offsetX           = $script:offsetX
            refreshSeconds    = $script:refreshSeconds
            displayMode       = $script:displayMode
            showReset         = $script:showReset
            cacheFivePercent  = $script:cacheFivePercent
            cacheFiveReset    = $script:cacheFiveReset
            cacheSevenPercent = $script:cacheSevenPercent
            cacheSevenReset   = $script:cacheSevenReset
        } | ConvertTo-Json | Set-Content -LiteralPath $script:configPath -Encoding utf8
    } catch {}
}

function Find-AgyExecutable {
    $cmd = Get-Command agy.exe -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return $cmd.Source }
    $candidates = @(
        (Join-Path $env:USERPROFILE ".gemini\bin\agy.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Antigravity\agy.exe")
    )
    foreach ($p in $candidates) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    throw "agy.exe not found"
}

function Get-AntigravityUsage {
    $agy = Find-AgyExecutable
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $agy
    $psi.Arguments = "usage --json"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = [System.Diagnostics.Process]::Start($psi)
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(15000)) {
        try { $proc.Kill() } catch {}
        throw "agy usage timed out"
    }
    $outTask.Wait(); $errTask.Wait()
    if ($proc.ExitCode -ne 0) {
        $err = ($errTask.Result + " " + $outTask.Result).Trim()
        throw "agy usage failed (exit $($proc.ExitCode)): $err"
    }
    $raw = $outTask.Result.Trim()
    if ([string]::IsNullOrWhiteSpace($raw)) { throw "Empty output from agy usage" }
    return ($raw | ConvertFrom-Json)
}

function Format-ResetIso($IsoString) {
    if ([string]::IsNullOrWhiteSpace($IsoString)) { return "--/-- --:--" }
    if ($IsoString -match '^1970-01-01') { return "--/-- --:--" }
    try {
        $dt = [DateTimeOffset]::Parse([string]$IsoString).LocalDateTime
        return $dt.ToString("MM-dd HH:mm")
    } catch { return "--/-- --:--" }
}

Load-Config
$taskbarRect = Get-TaskbarRect
if ($null -eq $taskbarRect) { [System.Windows.Forms.MessageBox]::Show("Taskbar not found.", "Gemini Usage Bar") | Out-Null; exit 1 }
$barHeight = [Math]::Max(34, ($taskbarRect.Bottom - $taskbarRect.Top) - 8)
$barWidth = 405
$markX = 8; $markW = 45; $labelX = 58; $labelW = 26; $gaugeX = 90; $gaugeH = 7
$percentW = 40; $resetW = 84; $rightMargin = 10
$gaugeW = $barWidth - $gaugeX - 6 - $percentW - 8 - $resetW - $rightMargin
$percentX = $gaugeX + $gaugeW + 6; $resetX = $percentX + $percentW + 8

$form = New-Object System.Windows.Forms.Form
$form.Text = "Gemini Usage Bar"
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.ShowInTaskbar = $false; $form.TopMost = $true; $form.BackColor = $GemBase
$form.ClientSize = New-Object System.Drawing.Size($barWidth, $barHeight)
$form.Region = [System.Drawing.Region]::FromHrgn([GeminiBarNative]::CreateRoundRectRgn(0, 0, $form.Width, $form.Height, 12, 12))
$rowHeight = [int](($barHeight - 4) / 2); $row1Y = 2; $row2Y = 2 + $rowHeight

function New-GeminiRow([string]$Name, [int]$Y) {
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Name; $label.ForeColor = $GemText; $label.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9)
    $label.AutoSize = $false; $label.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $label.Location = New-Object System.Drawing.Point($labelX, $Y); $label.Size = New-Object System.Drawing.Size($labelW, $rowHeight); $form.Controls.Add($label)

    $track = New-Object System.Windows.Forms.Panel
    $track.BackColor = $GemSurface; $track.Location = New-Object System.Drawing.Point($gaugeX, ($Y + [int](($rowHeight - $gaugeH) / 2))); $track.Size = New-Object System.Drawing.Size($gaugeW, $gaugeH); $form.Controls.Add($track)

    $fill = New-Object System.Windows.Forms.Panel
    $fill.BackColor = $GemBlue; $fill.Location = New-Object System.Drawing.Point(0, 0); $fill.Size = New-Object System.Drawing.Size(0, $gaugeH); $track.Controls.Add($fill)

    $percent = New-Object System.Windows.Forms.Label
    $percent.Text = "--%"; $percent.ForeColor = $GemMuted; $percent.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9); $percent.AutoSize = $false; $percent.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $percent.Location = New-Object System.Drawing.Point($percentX, $Y); $percent.Size = New-Object System.Drawing.Size($percentW, $rowHeight); $form.Controls.Add($percent)

    $reset = New-Object System.Windows.Forms.Label
    $reset.Text = "--/-- --:--"; $reset.ForeColor = $GemMuted; $reset.Font = New-Object System.Drawing.Font("Segoe UI", 8); $reset.AutoSize = $false; $reset.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $reset.Location = New-Object System.Drawing.Point($resetX, $Y); $reset.Size = New-Object System.Drawing.Size($resetW, $rowHeight); $form.Controls.Add($reset)

    return @{ Label=$label; Track=$track; Fill=$fill; Percent=$percent; Reset=$reset }
}

$rowFive  = New-GeminiRow "5h" $row1Y
$rowSeven = New-GeminiRow "7d" $row2Y
$allRows = @($rowFive, $rowSeven)

function Show-MarkText($Graphics, $Bounds, [string]$Text, $Color) {
    # Shrink the font until the name fits the column at any display scale.
    $flags = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, SingleLine, NoPadding'
    for ($size = 9.0; $size -ge 5.0; $size -= 0.5) {
        $font = New-Object System.Drawing.Font("Segoe UI Semibold", $size)
        $fit = [System.Windows.Forms.TextRenderer]::MeasureText($Text, $font, $Bounds.Size, $flags).Width -le $Bounds.Width
        if ($fit -or $size -le 5.0) {
            [System.Windows.Forms.TextRenderer]::DrawText($Graphics, $Text, $font, $Bounds, $Color, $flags)
            $font.Dispose()
            return
        }
        $font.Dispose()
    }
}

# The mark is the product name in text: no logo artwork is shipped.
$mark = New-Object System.Windows.Forms.Panel
$mark.BackColor = $GemBase
$mark.Size = New-Object System.Drawing.Size($markW, $barHeight)
$mark.Location = New-Object System.Drawing.Point($markX, 0)
$form.Controls.Add($mark)
$mark.Add_Paint({
    param($sender, $e)
    Show-MarkText $e.Graphics $sender.ClientRectangle "Gemini" $GemBlue
})

$tooltip = New-Object System.Windows.Forms.ToolTip; $tooltip.AutoPopDelay = 12000; $tooltip.InitialDelay = 300
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$refreshItem = $menu.Items.Add("Refresh now")
$detailsItem = $menu.Items.Add("Details")
$compactItem = New-Object System.Windows.Forms.ToolStripMenuItem("크기 절반으로 줄이기")
$menu.Items.Add($compactItem) | Out-Null
$percentOnlyItem = New-Object System.Windows.Forms.ToolStripMenuItem("바 숨기고 %만 표시")
$menu.Items.Add($percentOnlyItem) | Out-Null
$resetTimeItem = New-Object System.Windows.Forms.ToolStripMenuItem("초기화 시간 표시")
$menu.Items.Add($resetTimeItem) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$exitItem = $menu.Items.Add("Exit")
$form.ContextMenuStrip = $menu

function Set-BarPosition {
    $rect = Get-TaskbarRect
    if ($null -eq $rect) { return }
    $h = $rect.Bottom - $rect.Top
    $top = $rect.Top + [Math]::Max(0, [int](($h - $form.ClientSize.Height) / 2))
    $form.Location = New-Object System.Drawing.Point($script:offsetX, $top)
}
function Assert-TopMost { [GeminiBarNative]::SetWindowPos($form.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13) | Out-Null }

function Set-BarRow($Row, $UsedPercent, $ResetIso) {
    if ($null -eq $UsedPercent) {
        $Row.Percent.Text = "--%"
        $Row.Percent.ForeColor = $GemMuted
        $Row.Fill.Width = 0
        $Row.Reset.Text = "--/-- --:--"
        $Row.Reset.ForeColor = $GemMuted
        return
    }
    $used = [Math]::Max(0, [Math]::Min(100, [double]$UsedPercent))
    $color = Get-UsageColor $used
    $Row.Percent.Text = ("{0}%" -f [int][Math]::Round($used))
    $Row.Percent.ForeColor = $color
    $Row.Fill.BackColor = $color
    $Row.Fill.Width = [int][Math]::Round($Row.Track.ClientSize.Width * $used / 100)
    $Row.Reset.Text = Format-ResetIso $ResetIso
    $Row.Reset.ForeColor = $color
}

function Apply-AllTooltips([string]$Text) {
    $script:lastTip = $Text
    foreach ($target in @($form, $mark, $rowFive.Label, $rowFive.Track, $rowFive.Percent, $rowFive.Reset, $rowSeven.Label, $rowSeven.Track, $rowSeven.Percent, $rowSeven.Reset)) {
        $tooltip.SetToolTip($target, $Text)
    }
}

function Show-Cached {
    if ($null -ne $script:cacheFivePercent -or $null -ne $script:cacheSevenPercent) {
        Set-BarRow $rowFive $script:cacheFivePercent $script:cacheFiveReset
        Set-BarRow $rowSeven $script:cacheSevenPercent $script:cacheSevenReset
    }
}

function Set-BarLayout {
    # Size mode sets the gauge; the reset column, when shown, follows the
    # percentage and the box grows by exactly its width.
    $gW = $gaugeW
    $pX = $percentX
    if ($script:displayMode -eq "percentOnly") {
        $pX = $gaugeX
    } elseif ($script:displayMode -eq "compact") {
        $gW = [int]($barWidth / 2) - $gaugeX - 6 - $percentW - $rightMargin
        $pX = $gaugeX + $gW + 6
    }
    $width = $pX + $percentW + $rightMargin
    if ($script:showReset) { $width += 8 + $resetW }
    foreach ($row in $allRows) {
        $row.Track.Width = $gW
        $row.Track.Visible = $script:displayMode -in @("full", "compact")
        $row.Percent.Left = $pX
        $row.Reset.Left = $pX + $percentW + 8
        $row.Reset.Visible = $script:showReset
    }
    $form.ClientSize = New-Object System.Drawing.Size($width, $barHeight)
    $form.Region = [System.Drawing.Region]::FromHrgn([GeminiBarNative]::CreateRoundRectRgn(0, 0, $form.Width, $form.Height, 12, 12))
    $compactItem.Checked = $script:displayMode -eq "compact"
    $percentOnlyItem.Checked = $script:displayMode -eq "percentOnly"
    $resetTimeItem.Checked = $script:showReset
    Show-Cached
}

Show-Cached

function Update-Usage {
    if ($script:refreshing) { return }
    $script:refreshing = $true
    try {
        $data = Get-AntigravityUsage
        $groups = @($data.command.data.groups)
        if ($groups.Count -eq 0) { throw "No usage groups returned" }

        $gemGroup = $groups | Where-Object { $_.name -match 'Gemini' } | Select-Object -First 1
        if ($null -eq $gemGroup) { $gemGroup = $groups[0] }

        $b5 = @($gemGroup.buckets) | Where-Object { $_.window -eq '5h' -or $_.id -eq 'gemini-5h' } | Select-Object -First 1
        $b7 = @($gemGroup.buckets) | Where-Object { $_.window -eq 'weekly' -or $_.id -eq 'gemini-weekly' } | Select-Object -First 1

        if ($null -ne $b5) {
            $used5 = [Math]::Round((1.0 - [double]$b5.remaining_fraction) * 100.0, 1)
            $script:cacheFivePercent = $used5
            $script:cacheFiveReset = [string]$b5.reset_time
            Set-BarRow $rowFive $used5 $b5.reset_time
        } else {
            Set-BarRow $rowFive $null $null
        }

        if ($null -ne $b7) {
            $used7 = [Math]::Round((1.0 - [double]$b7.remaining_fraction) * 100.0, 1)
            $script:cacheSevenPercent = $used7
            $script:cacheSevenReset = [string]$b7.reset_time
            Set-BarRow $rowSeven $used7 $b7.reset_time
        } else {
            Set-BarRow $rowSeven $null $null
        }

        Save-Config

        $lines = @()
        foreach ($g in $groups) {
            $lines += "[$($g.name)]"
            foreach ($b in @($g.buckets)) {
                $remPct = [int][Math]::Round([double]$b.remaining_fraction * 100.0)
                $usedPct = 100 - $remPct
                $rst = Format-ResetIso $b.reset_time
                $lines += ("  {0}: {1}% used ({2}% left) - resets {3}" -f $b.window, $usedPct, $remPct, $rst)
            }
        }
        Apply-AllTooltips ($lines -join "`n")
        Remove-Item -LiteralPath $script:logPath -ErrorAction SilentlyContinue
    } catch {
        ($_ | Out-String) | Set-Content -LiteralPath $script:logPath -Encoding utf8
        Apply-AllTooltips "Gemini Usage Bar: $($_.Exception.Message)"
    } finally {
        $script:refreshing = $false
    }
}

$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = ($script:refreshSeconds * 1000); $timer.Add_Tick({ Update-Usage })
$keeper = New-Object System.Windows.Forms.Timer; $keeper.Interval = 3000; $keeper.Add_Tick({ Set-BarPosition; Assert-TopMost })

$script:usageBarProduct = 'Gemini'
$script:usageBarResetUrl = 'https://antigravity.google'
. (Join-Path $PSScriptRoot 'UsageBarActions.ps1')

$refreshItem.Add_Click({ Update-Usage })
$detailsItem.Add_Click({
    $msg = if ($script:lastTip) { $script:lastTip } else { "No data yet." }
    [System.Windows.Forms.MessageBox]::Show($msg, "Gemini Usage Bar") | Out-Null
})
$exitItem.Add_Click({ $form.Close() })
function Switch-BarDisplayMode([string]$Mode) {
    $script:displayMode = if ($script:displayMode -eq $Mode) { "full" } else { $Mode }
    Set-BarLayout
    Set-BarPosition
    Save-Config
}

$compactItem.Add_Click({ Switch-BarDisplayMode "compact" })
$percentOnlyItem.Add_Click({ Switch-BarDisplayMode "percentOnly" })
$resetTimeItem.Add_Click({
    $script:showReset = -not $script:showReset
    Set-BarLayout
    Set-BarPosition
    Save-Config
})

$script:dragging = $false; $script:dragOrigin = 0
$dragDown = { param($s,$e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { $script:dragging = $true; $script:dragOrigin = [System.Windows.Forms.Cursor]::Position.X - $form.Location.X } }
$dragMove = { if ($script:dragging) { $x = [System.Windows.Forms.Cursor]::Position.X - $script:dragOrigin; if ($x -lt 0) { $x = 0 }; $script:offsetX = $x; $form.Location = New-Object System.Drawing.Point($x, $form.Location.Y) } }
$dragUp = { if ($script:dragging) { $script:dragging = $false; Save-Config } }
foreach ($c in @($form, $rowFive.Label, $rowFive.Percent, $rowFive.Reset, $rowSeven.Label, $rowSeven.Percent, $rowSeven.Reset)) {
    $c.Add_MouseDown($dragDown); $c.Add_MouseMove($dragMove); $c.Add_MouseUp($dragUp)
}

$form.Add_FormClosed({
    $timer.Stop(); $keeper.Stop(); Save-Config
    try { $script:mutex.ReleaseMutex() } catch {}
    $script:mutex.Dispose()
})

$handle = $form.Handle
$ex = [GeminiBarNative]::GetWindowLong($handle, -20)
[GeminiBarNative]::SetWindowLong($handle, -20, ($ex -bor 0x80 -bor 0x08000000)) | Out-Null
Set-BarLayout
Set-BarPosition
$form.Add_Shown({ Update-Usage; $timer.Start(); $keeper.Start(); Set-BarPosition; Assert-TopMost })
[System.Windows.Forms.Application]::Run($form)
