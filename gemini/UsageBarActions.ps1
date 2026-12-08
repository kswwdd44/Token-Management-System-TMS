# Shared actions for the Gemini taskbar usage strip.
function Get-UsageBarStartupPath {
    Join-Path ([Environment]::GetFolderPath('Startup')) "$script:usageBarProduct Usage Bar.lnk"
}

function Set-UsageBarStartup([bool]$Enabled) {
    $path = Get-UsageBarStartupPath
    if ($Enabled) {
        $launcher = Join-Path $PSScriptRoot "Start $script:usageBarProduct Usage Bar.vbs"
        if (-not (Test-Path -LiteralPath $launcher)) { throw "Launcher not found: $launcher" }
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($path)
        $link.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
        $link.Arguments = '"' + $launcher + '"'
        $link.WorkingDirectory = $PSScriptRoot
        $link.Description = "$script:usageBarProduct Usage Bar - start at Windows sign-in"
        $link.Save()
    } elseif (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force -ErrorAction Stop
    }
}

function Open-UsageBarAccountPage {
    try {
        Start-Process -FilePath $script:usageBarResetUrl -ErrorAction Stop | Out-Null
    } catch {
        [System.Windows.Forms.MessageBox]::Show("페이지를 열지 못했습니다.`r`n$script:usageBarResetUrl`r`n$($_.Exception.Message)", 'Gemini Usage Bar') | Out-Null
    }
}

$openPageItem = $menu.Items.Insert(0, (New-Object System.Windows.Forms.ToolStripMenuItem('Antigravity 페이지 열기...')))
$openPageItem = $menu.Items[0]
$openPageItem.Add_Click({ Open-UsageBarAccountPage })

$startupItem = New-Object System.Windows.Forms.ToolStripMenuItem('Windows 로그인 시 자동 실행')
$menu.Items.Insert(1, $startupItem)
$menu.Add_Opening({ $startupItem.Checked = Test-Path -LiteralPath (Get-UsageBarStartupPath) })
$startupItem.Add_Click({
    try {
        Set-UsageBarStartup (-not (Test-Path -LiteralPath (Get-UsageBarStartupPath)))
        $startupItem.Checked = Test-Path -LiteralPath (Get-UsageBarStartupPath)
    } catch {
        [System.Windows.Forms.MessageBox]::Show("자동 실행 설정을 변경하지 못했습니다.`r`n$($_.Exception.Message)", 'Gemini Usage Bar') | Out-Null
    }
})

$mark.Cursor = [System.Windows.Forms.Cursors]::Hand
$mark.Add_MouseClick({ param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Open-UsageBarAccountPage }
})
