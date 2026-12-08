# Shared actions for the taskbar usage strip. No reset is redeemed by this script.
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

function Open-UsageBarReset {
    if ($script:resetDialogOpen) { return }
    $script:resetDialogOpen = $true
    try {
        $steps = if ($script:usageBarProduct -eq 'Claude') {
            "Limit resets에서 Reset for free를 누른 뒤 최종 확인하세요."
        } else {
            "사용 가능한 초기화권(Available / Use reset)을 선택한 뒤 최종 확인하세요.`r`n메뉴가 보이지 않으면 Codex 앱의 Settings > Usage & billing에서 확인하세요."
        }
        $message = "$script:usageBarProduct 초기화권 사용 화면으로 이동할까요?`r`n`r`n$steps`r`n`r`n보유한 초기화권과 적용 범위를 공식 화면에서 확인하세요. 이 창에서는 초기화권을 소모하지 않습니다."
        $answer = [System.Windows.Forms.MessageBox]::Show($message, "$script:usageBarProduct 초기화권", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question, [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
            Start-Process -FilePath $script:usageBarResetUrl -ErrorAction Stop | Out-Null
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show("공식 사용량 화면을 열지 못했습니다.`r`n$script:usageBarResetUrl`r`n$($_.Exception.Message)", 'Usage Bar') | Out-Null
    } finally { $script:resetDialogOpen = $false }
}

$resetItem = $menu.Items.Insert(0, (New-Object System.Windows.Forms.ToolStripMenuItem('초기화권 사용 화면 열기...')))
# Insert returns void; retrieve the inserted item explicitly.
$resetItem = $menu.Items[0]
$resetItem.Add_Click({ Open-UsageBarReset })
$startupItem = New-Object System.Windows.Forms.ToolStripMenuItem('Windows 로그인 시 자동 실행')
$menu.Items.Insert(1, $startupItem)
$menu.Add_Opening({ $startupItem.Checked = Test-Path -LiteralPath (Get-UsageBarStartupPath) })
$startupItem.Add_Click({
    try {
        Set-UsageBarStartup (-not (Test-Path -LiteralPath (Get-UsageBarStartupPath)))
        $startupItem.Checked = Test-Path -LiteralPath (Get-UsageBarStartupPath)
    } catch {
        [System.Windows.Forms.MessageBox]::Show("자동 실행 설정을 변경하지 못했습니다.`r`n$($_.Exception.Message)", 'Usage Bar') | Out-Null
    }
})
$mark.Cursor = [System.Windows.Forms.Cursors]::Hand
$mark.Add_MouseClick({ param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Open-UsageBarReset }
})
