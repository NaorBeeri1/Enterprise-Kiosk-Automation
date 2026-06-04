# Browser Auto-Rotate — PS 5.1 stable build (DEBUG PERSISTENCE)
# -------------------------------------------------------------

# =========================
# Bootstrap (STA + WinForms)
# =========================
if ($Host.Runspace.ApartmentState -ne 'STA') {
    $args = @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-File',"`"$PSCommandPath`"")
    Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $args | Out-Null
    exit
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# =========================
# Win32 Interop
# =========================
if (-not ([System.Management.Automation.PSTypeName]'BrowserControl').Type) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public class BrowserControl {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, int dwFlags, int dwExtraInfo);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(int dwFlags, int dx, int dy, int dwData, int dwExtraInfo);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
}
"@
}

# =========================
# Virtual keys / constants
# =========================
$VK_CTRL = 0x11
$VK_R    = 0x52
$VK_TAB  = 0x09
$VK_PGDN = 0x22
$VK_F    = 0x46
$VK_ESC  = 0x1B

$KEYEVENTF_KEYUP      = 0x0002
$MOUSEEVENTF_LEFTDOWN = 0x02
$MOUSEEVENTF_LEFTUP   = 0x04

# =========================
# Helpers (click/keys/refresh)
# =========================
function Click-AtPosition {
    param([int]$x,[int]$y)
    # Guard against off-screen clicks (e.g., monitor/DPI changed)
    $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
    if ($x -lt $bounds.Left -or $y -lt $bounds.Top -or $x -gt ($bounds.Left+$bounds.Width) -or $y -gt ($bounds.Top+$bounds.Height)) {
        return
    }
    [BrowserControl]::SetCursorPos($x,$y) | Out-Null
    Start-Sleep -Milliseconds 70
    [BrowserControl]::mouse_event($MOUSEEVENTF_LEFTDOWN,0,0,0,0)
    [BrowserControl]::mouse_event($MOUSEEVENTF_LEFTUP,0,0,0,0)
}

function Send-CtrlKey {
    param([byte]$vk)
    # Press Ctrl+<vk> safely, always releasing both
    [BrowserControl]::keybd_event([byte]$VK_CTRL,0,0,0)
    [BrowserControl]::keybd_event($vk,0,0,0)
    [BrowserControl]::keybd_event($vk,0,$KEYEVENTF_KEYUP,0)
    [BrowserControl]::keybd_event([byte]$VK_CTRL,0,$KEYEVENTF_KEYUP,0)
}

function Refresh-Page { Send-CtrlKey -vk ([byte]$VK_R) }

function Wait-For-F-Or-Esc {
    # Ensure keys are released before starting
    while (([BrowserControl]::GetAsyncKeyState($VK_F)   -band 0x8000) -ne 0) { Start-Sleep -Milliseconds 20 }
    while (([BrowserControl]::GetAsyncKeyState($VK_ESC) -band 0x8000) -ne 0) { Start-Sleep -Milliseconds 20 }
    while ($true) {
        if (([BrowserControl]::GetAsyncKeyState($VK_F)   -band 0x8000) -ne 0) { Start-Sleep -Milliseconds 80; return 'F' }
        if (([BrowserControl]::GetAsyncKeyState($VK_ESC) -band 0x8000) -ne 0) { Start-Sleep -Milliseconds 80; return 'ESC' }
        Start-Sleep -Milliseconds 18
        [System.Windows.Forms.Application]::DoEvents()
    }
}

function Test-Url([string]$u) {
    try {
        if ([string]::IsNullOrWhiteSpace($u)) { return $false }
        
        # Validates that it's a properly formed absolute URL (e.g., http:// or https://)
        $uri = [Uri]$u
        return $uri.IsAbsoluteUri
    }
    catch {
        return $false
    }
}


# =========================
# DEBUG HARNESS (persistence trace)
# =========================
$global:CTC_DebugLog = Join-Path $env:TEMP ("ChromeTabCycle_debug_{0}.log" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
function Write-CTCTrace {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
    $line = "[{0}] {1}" -f $ts, $Message
    Write-Host $line
    try { Add-Content -LiteralPath $global:CTC_DebugLog -Value $line -Encoding UTF8 } catch {}
}
function Open-CTCLog { if (Test-Path $global:CTC_DebugLog) { Start-Process notepad.exe $global:CTC_DebugLog } }
Write-CTCTrace "=== CTC: script starting ==="

# =========================
# Persistence paths (pinned to AppData; guaranteed non-null)
# =========================
$AppDataDir = Join-Path $env:APPDATA "ChromeTabCycle"
$PrimarySettingsPath  = $null                     # disabled for clarity
$FallbackSettingsPath = Join-Path $AppDataDir  "state.json"
Write-CTCTrace "Persistence pinned to AppData."
Write-CTCTrace "AppDataDir: $AppDataDir"
Write-CTCTrace "State file: $FallbackSettingsPath"

# =========================
# Atomic replace with .bak (traced)
# =========================
function Replace-JsonAtomic {
    param([string]$path, [string]$json)
    if (-not $path) { Write-CTCTrace "Replace-JsonAtomic: path is NULL"; return $false }
    $tmp = $null
    try {
        $dir = Split-Path $path
        if ($dir -and -not (Test-Path $dir)) {
            Write-CTCTrace "Creating directory: $dir"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }
        $tmp = Join-Path $dir ([IO.Path]::GetRandomFileName())
        $bak = $path + ".bak"

        $bytes = [System.Text.UTF8Encoding]::new($true).GetBytes($json)
        [System.IO.File]::WriteAllBytes($tmp, $bytes)

        if (Test-Path $path) {
            Write-CTCTrace "Replacing existing state with backup: $bak"
            [System.IO.File]::Replace($tmp, $path, $bak, $false)
        } else {
            Write-CTCTrace "Creating new state file."
            Move-Item -Force -LiteralPath $tmp -Destination $path
            Copy-Item -Force -LiteralPath $path -Destination $bak
        }
        return $true
    } catch {
        Write-CTCTrace "Replace-JsonAtomic ERROR: $($_.Exception.Message)"
        try { if ($tmp -and (Test-Path $tmp)) { Remove-Item -Force -LiteralPath $tmp } } catch {}
        return $false
    }
}

# =========================
# State (defaults)
# =========================
$script:state = @{
    Version = 1
    TabInterval = 10
    TabUnit = 'seconds'    # seconds|minutes|hours
    Browser = 'chrome'     # chrome|edge
    PostRefreshDelayMs = 7000
    Sites = @()            # array of @{Url; Key; Name; Enabled; Attributes[]}
}

# =========================
# Save / Load (traced)
# =========================
function Save-State {
    try {
        if (-not $FallbackSettingsPath) {
            Write-CTCTrace "Save-State ABORT: FallbackSettingsPath is null."
            [System.Windows.Forms.MessageBox]::Show("State path is not set.","Save Error") | Out-Null
            return $false
        }
        $dir = Split-Path $FallbackSettingsPath
        if ($dir -and -not (Test-Path $dir)) {
            Write-CTCTrace "Save-State: creating dir $dir"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }

        $json = $script:state | ConvertTo-Json -Depth 32
        Write-CTCTrace ("Save-State: writing JSON length {0} to {1}" -f $json.Length, $FallbackSettingsPath)

        $ok = Replace-JsonAtomic -path $FallbackSettingsPath -json $json

        if ($ok -and (Test-Path $FallbackSettingsPath)) {
            $len = (Get-Item $FallbackSettingsPath).Length
            Write-CTCTrace "Save-State COMPLETE. Bytes on disk: $len"
            if ($len -gt 2) { return $true }
        }
        Write-CTCTrace "Save-State FAILED to verify write."
        [System.Windows.Forms.MessageBox]::Show("Failed to save state to:`n$FallbackSettingsPath","Save Error") | Out-Null
        return $false
    } catch {
        Write-CTCTrace "Save-State EXCEPTION: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("Save failed: $($_.Exception.Message)","Save Error") | Out-Null
        return $false
    }
}

function Load-State {
    try {
        if (-not $FallbackSettingsPath) { Write-CTCTrace "Load-State: no path set"; return }
        $candidates = @()
        if (Test-Path $FallbackSettingsPath)            { $candidates += Get-Item $FallbackSettingsPath }
        if (Test-Path ($FallbackSettingsPath + '.bak')) { $candidates += Get-Item ($FallbackSettingsPath + '.bak') }

        Write-CTCTrace ("Load-State: candidates found = {0}" -f $candidates.Count)
        if ($candidates.Count -eq 0) { Write-CTCTrace "Load-State: nothing to load"; return }

        $ordered = $candidates | Sort-Object LastWriteTime -Descending
        foreach ($fi in $ordered) {
            try {
                Write-CTCTrace "Load-State: trying file $($fi.FullName) (LastWrite=$($fi.LastWriteTime))"
                $raw = Get-Content -LiteralPath $fi.FullName -Raw -Encoding UTF8 -ErrorAction Stop
                if ([string]::IsNullOrWhiteSpace($raw)) { Write-CTCTrace "Load-State: file empty"; continue }
                $loaded = $raw | ConvertFrom-Json
                if ($null -eq $loaded) { Write-CTCTrace "Load-State: ConvertFrom-Json returned null"; continue }

                # Build normalized state (no GeneralKeys)
                $ns = @{
                    Version = 1
                    TabInterval = $script:state.TabInterval
                    TabUnit = $script:state.TabUnit
                    Browser = $script:state.Browser
                    PostRefreshDelayMs = $script:state.PostRefreshDelayMs
                    Sites = @()
                }

                if ($loaded.PSObject.Properties.Name -contains 'Version'            -and $loaded.Version            -ne $null) { $ns.Version            = [int]$loaded.Version }
                if ($loaded.PSObject.Properties.Name -contains 'TabInterval'        -and $loaded.TabInterval        -ne $null) { $ns.TabInterval        = [int]$loaded.TabInterval }
                if ($loaded.PSObject.Properties.Name -contains 'TabUnit'            -and $loaded.TabUnit)                    { $ns.TabUnit            = [string]$loaded.TabUnit }
                if ($loaded.PSObject.Properties.Name -contains 'Browser'            -and $loaded.Browser)                    { $ns.Browser            = [string]$loaded.Browser }
                if ($loaded.PSObject.Properties.Name -contains 'PostRefreshDelayMs' -and $loaded.PostRefreshDelayMs -ne $null) { $ns.PostRefreshDelayMs = [int]$loaded.PostRefreshDelayMs }

                if ($loaded.PSObject.Properties.Name -contains 'Sites' -and $loaded.Sites) {
                    foreach ($s in $loaded.Sites) {
                        $site = @{
                            Url = if ($s.Url) { [string]$s.Url } else { "" }
                            Key = if ($s.Key) { [string]$s.Key } else { "" }
                            Name = if ($s.Name) { [string]$s.Name } elseif ($s.Key) { [string]$s.Key } else { "" }
                            Enabled = if ($s.Enabled -ne $null) { [bool]$s.Enabled } else { $true }
                            Attributes = @()
                        }
                        if ($s.Attributes) {
                            foreach ($a in $s.Attributes) {
                                $pos = $null
                                if ($a.PSObject.Properties.Name -contains 'Pos' -and $a.Pos -ne $null -and $a.Pos.x -ne $null -and $a.Pos.y -ne $null) {
                                    $pos = @{ x=[int]$a.Pos.x; y=[int]$a.Pos.y }
                                }
                                $delay = $null
                                if ($a.PSObject.Properties.Name -contains 'DelayMs' -and $a.DelayMs -ne $null) { $delay = [int]$a.DelayMs }
                                $sel = $false
                                if ($a.PSObject.Properties.Name -contains 'Selected' -and $a.Selected -ne $null) { $sel = [bool]$a.Selected }
                                $site.Attributes += @{ Name=([string]$a.Name); Selected=$sel; Pos=$pos; DelayMs=$delay }
                            }
                        }
                        $ns.Sites += $site
                    }
                }

                $script:state = $ns
                Write-CTCTrace ("Load-State SUCCESS: Sites={0}" -f $script:state.Sites.Count)
                return
            } catch {
                Write-CTCTrace "Load-State inner EXCEPTION reading $($fi.FullName): $($_.Exception.Message)"
            }
        }
        Write-CTCTrace "Load-State: all candidates failed to parse."
    } catch {
        Write-CTCTrace "Load-State outer EXCEPTION: $($_.Exception.Message)"
    }
}

# Load on startup (after functions exist)
Load-State

# =========================
# State helpers
# =========================
function Get-SiteByUrl([string]$url) { foreach ($s in $script:state.Sites) { if ($s.Url -eq $url) { return $s } } return $null }
function Get-SiteByKey([string]$key) { foreach ($s in $script:state.Sites) { if ($s.Key -eq $key) { return $s } } return $null }
function Ensure-UniqueKey([string]$key,[string]$ignoreUrl=$null){
    foreach ($s in $script:state.Sites) { if ($s.Url -ne $ignoreUrl -and $s.Key -eq $key) { return $false } } return $true
}

# =========================
# Small UI helper
# =========================
function Show-TextPrompt {
    param([string]$Title="Input",[string]$Label="Enter value:",[string]$Default="",[System.Windows.Forms.IWin32Window]$Owner=$null)
    $dlg = New-Object System.Windows.Forms.Form -Property @{
        Text=$Title; StartPosition='CenterParent'; TopMost=$true; ShowInTaskbar=$false
        FormBorderStyle='FixedDialog'; MaximizeBox=$false; MinimizeBox=$false
        ClientSize=(New-Object System.Drawing.Size(420,126))
    }
    $lbl = New-Object System.Windows.Forms.Label -Property @{Text=$Label;AutoSize=$true;Location=(New-Object System.Drawing.Point(12,12))}
    $txt = New-Object System.Windows.Forms.TextBox -Property @{Text=$Default;Location=(New-Object System.Drawing.Point(15,38));Size=(New-Object System.Drawing.Size(390,24))}
    $ok  = New-Object System.Windows.Forms.Button -Property @{Text="OK";DialogResult='OK';Location=(New-Object System.Drawing.Point(234,78));Size=(New-Object System.Drawing.Size(80,28))}
    $cancel=New-Object System.Windows.Forms.Button -Property @{Text="Cancel";DialogResult='Cancel';Location=(New-Object System.Drawing.Point(326,78));Size=(New-Object System.Drawing.Size(80,28))}
    $dlg.AcceptButton=$ok; $dlg.CancelButton=$cancel
    $dlg.Controls.AddRange(@($lbl,$txt,$ok,$cancel))
    $dlg.Add_Shown({ $txt.SelectAll(); $txt.Focus() }) | Out-Null
    $result = if ($Owner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
    if ($result -eq 'OK') { return $txt.Text } else { return $null }
}

# =========================
# Site Editor (returns new URL+Key on save)
# =========================
function Show-SiteEditor {
    param([ValidateSet('Add','Edit')] [string]$Mode,[string]$ExistingUrl,[System.Windows.Forms.IWin32Window]$Owner)
    $dlg = New-Object System.Windows.Forms.Form -Property @{
        Text=($(if ($Mode -eq 'Add') {'Add New Site'} else {'Edit Site'}));
        Size=(New-Object System.Drawing.Size(540,520)); StartPosition="CenterParent"; TopMost=$true; ShowInTaskbar=$false
        MinimizeBox=$false; MaximizeBox=$false
    }
    $lblUrl  = New-Object System.Windows.Forms.Label -Property @{Text="Site URL:";Location=(New-Object System.Drawing.Point(12,15));AutoSize=$true}
    $txtUrl  = New-Object System.Windows.Forms.TextBox -Property @{Location=(New-Object System.Drawing.Point(12,40));Size=(New-Object System.Drawing.Size(500,22))}
    $lblKey  = New-Object System.Windows.Forms.Label -Property @{Text="Short key (unique):";Location=(New-Object System.Drawing.Point(12,75));AutoSize=$true}
    $txtKey  = New-Object System.Windows.Forms.TextBox -Property @{Location=(New-Object System.Drawing.Point(12,98));Size=(New-Object System.Drawing.Size(240,22))}
    $lblName = New-Object System.Windows.Forms.Label -Property @{Text="Display name (optional):";Location=(New-Object System.Drawing.Point(270,75));AutoSize=$true}
    $txtName = New-Object System.Windows.Forms.TextBox -Property @{Location=(New-Object System.Drawing.Point(270,98));Size=(New-Object System.Drawing.Size(242,22))}
    $grpAttr = New-Object System.Windows.Forms.GroupBox -Property @{Text="Buttons (elements in this site)";Location=(New-Object System.Drawing.Point(12,132));Size=(New-Object System.Drawing.Size(500,280))}
    $lstAttr = New-Object System.Windows.Forms.ListBox -Property @{Location=(New-Object System.Drawing.Point(12,22));Size=(New-Object System.Drawing.Size(330,240))}
    $txtAttr = New-Object System.Windows.Forms.TextBox -Property @{Location=(New-Object System.Drawing.Point(350,22));Size=(New-Object System.Drawing.Size(130,22))}
    $btnAdd  = New-Object System.Windows.Forms.Button -Property @{Text="Add";Location=(New-Object System.Drawing.Point(350,52));Size=(New-Object System.Drawing.Size(130,28))}
    $btnRem  = New-Object System.Windows.Forms.Button -Property @{Text="Remove";Location=(New-Object System.Drawing.Point(350,86));Size=(New-Object System.Drawing.Size(130,28))}
    $btnRen  = New-Object System.Windows.Forms.Button -Property @{Text="Rename";Location=(New-Object System.Drawing.Point(350,120));Size=(New-Object System.Drawing.Size(130,28))}
    $btnUp   = New-Object System.Windows.Forms.Button -Property @{Text="Up ▲";Location=(New-Object System.Drawing.Point(350,154));Size=(New-Object System.Drawing.Size(62,28))}
    $btnDn   = New-Object System.Windows.Forms.Button -Property @{Text="Down ▼";Location=(New-Object System.Drawing.Point(418,154));Size=(New-Object System.Drawing.Size(62,28))}
    $grpAttr.Controls.AddRange(@($lstAttr,$txtAttr,$btnAdd,$btnRem,$btnRen,$btnUp,$btnDn))
    $btnCancel = New-Object System.Windows.Forms.Button -Property @{ Text="Cancel";Location=(New-Object System.Drawing.Point(320,432));Size=(New-Object System.Drawing.Size(90,30))}
    $btnSave   = New-Object System.Windows.Forms.Button -Property @{ Text="Save";Location=(New-Object System.Drawing.Point(422,432));Size=(New-Object System.Drawing.Size(90,30))}
    $dlg.Controls.AddRange(@($lblUrl,$txtUrl,$lblKey,$txtKey,$lblName,$txtName,$grpAttr,$btnCancel,$btnSave))

    $site = $null
    if ($Mode -eq 'Edit' -and $ExistingUrl) { $site = Get-SiteByUrl $ExistingUrl }
    if ($site) {
        $txtUrl.Text = $site.Url
        $txtKey.Text = $site.Key
        $txtName.Text = $site.Name
        foreach ($a in $site.Attributes) { [void]$lstAttr.Items.Add([string]$a.Name) }
    }

    $btnAdd.Add_Click({ if ($txtAttr.Text.Trim()) { if (-not ($lstAttr.Items -contains $txtAttr.Text.Trim())) { [void]$lstAttr.Items.Add($txtAttr.Text.Trim()) }; $txtAttr.Text="" } })
    $btnRem.Add_Click({ if ($lstAttr.SelectedIndex -ge 0) { $lstAttr.Items.RemoveAt($lstAttr.SelectedIndex) } })
    $btnRen.Add_Click({
        if ($lstAttr.SelectedIndex -lt 0) { return }
        $old = [string]$lstAttr.SelectedItem
        $new = Show-TextPrompt -Title "Rename Element" -Label "New name:" -Default $old -Owner $dlg
        if ($null -eq $new) { return }
        $new = $new.Trim(); if (-not $new -or $new -eq $old) { return }
        if ($lstAttr.Items -contains $new) { [System.Windows.Forms.MessageBox]::Show("Name already exists."); return }
        $idx=$lstAttr.SelectedIndex; $lstAttr.Items.RemoveAt($idx); $lstAttr.Items.Insert($idx,$new); $lstAttr.SelectedIndex=$idx
    })
    $btnUp.Add_Click({ $i=$lstAttr.SelectedIndex; if ($i -gt 0){ $it=$lstAttr.Items[$i]; $lstAttr.Items.RemoveAt($i); $lstAttr.Items.Insert($i-1,$it); $lstAttr.SelectedIndex=$i-1 } })
    $btnDn.Add_Click({ $i=$lstAttr.SelectedIndex; if ($i -ge 0 -and $i -lt $lstAttr.Items.Count-1){ $it=$lstAttr.Items[$i]; $lstAttr.Items.RemoveAt($i); $lstAttr.Items.Insert($i+1,$it); $lstAttr.SelectedIndex=$i+1 } })
    $btnCancel.Add_Click({ $dlg.Tag=$null; $dlg.DialogResult='Cancel'; $dlg.Close() })

    $btnSave.Add_Click({
        $u=$txtUrl.Text.Trim(); $k=$txtKey.Text.Trim(); $h=$txtName.Text.Trim()
        if (-not (Test-Url $u)) { [System.Windows.Forms.MessageBox]::Show("Enter a valid URL (including http:// or https://)."); $txtUrl.Focus(); return }
        if (-not $k) { [System.Windows.Forms.MessageBox]::Show("Please enter a short key."); $txtKey.Focus(); return }
        if ($Mode -eq 'Add') { if (-not (Ensure-UniqueKey $k)) { [System.Windows.Forms.MessageBox]::Show("Short key must be unique."); $txtKey.Focus(); $txtKey.SelectAll(); return } }
        else { if (-not (Ensure-UniqueKey $k $ExistingUrl)) { [System.Windows.Forms.MessageBox]::Show("Short key must be unique."); $txtKey.Focus(); $txtKey.SelectAll(); return } }

        $newAttrs = @()
        if ($lstAttr.Items.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Please add at least one element."); return }
        foreach ($nm in $lstAttr.Items) {
            $nmS=[string]$nm
            $sel=$false; $pos=$null; $delay=$null
            if ($site) {
                foreach ($a in $site.Attributes) { if ($a.Name -eq $nmS) { $sel=$a.Selected; $pos=$a.Pos; $delay=$a.DelayMs; break } }
            }
            $newAttrs += @{ Name=$nmS; Selected=$sel; Pos=$pos; DelayMs=$delay }
        }

        if ($Mode -eq 'Add') {
            $script:state.Sites += @{ Url=$u; Key=$k; Name=($(if ($h){$h}else{$k})); Enabled=$true; Attributes=$newAttrs }
        } else {
            $idx = -1
            for ($i=0; $i -lt $script:state.Sites.Count; $i++){ if ($script:state.Sites[$i].Url -eq $ExistingUrl){ $idx=$i; break } }
            if ($idx -ge 0) {
                $enabled = $script:state.Sites[$idx].Enabled
                $script:state.Sites[$idx] = @{ Url=$u; Key=$k; Name=($(if ($h){$h}else{$k})); Enabled=$enabled; Attributes=$newAttrs }
            }
        }
        # Persist immediately
        if (Save-State) {
            Write-CTCTrace ("SiteEditor SAVE OK: Sites={0}" -f $script:state.Sites.Count)
        } else {
            Write-CTCTrace "SiteEditor SAVE FAILED"
        }
        # Return new identity so caller can reselect
        $dlg.Tag = @{ Url=$u; Key=$k }
        $dlg.DialogResult='OK'; $dlg.Close()
    })
    if ($Owner) { $null=$dlg.ShowDialog($Owner) } else { $null=$dlg.ShowDialog() }
    return $dlg.Tag
}

# =========================
# Delay dialog
# =========================
function Show-CustomDelayDialog {
    param([string]$Title,[int]$InitialMillis=10000,[int]$GlobalMillis=10000,[System.Windows.Forms.IWin32Window]$Owner=$null)
    $dlg = New-Object System.Windows.Forms.Form -Property @{
        Text=$Title
        Size=([System.Drawing.Size]::new(360,160))
        StartPosition="CenterParent"
        TopMost=$true
        ShowInTaskbar=$false
        FormBorderStyle='FixedDialog'
        MaximizeBox=$false
        MinimizeBox=$false
    }

    $lbl = New-Object System.Windows.Forms.Label -Property @{
        Text="Custom delay (ms). Leave 0 to use global."
        Location=([System.Drawing.Point]::new(12,12))
        AutoSize=$true
    }

    $num = New-Object System.Windows.Forms.TextBox -Property @{
        Location=([System.Drawing.Point]::new(16,40))
        Size=([System.Drawing.Size]::new(120,24))
        Text=[string]$InitialMillis
    }

    $ok = New-Object System.Windows.Forms.Button -Property @{
        Text="OK"
        Location=([System.Drawing.Point]::new(180,90))
        Size=([System.Drawing.Size]::new(70,28))
    }

    $cancel = New-Object System.Windows.Forms.Button -Property @{
        Text="Cancel"
        Location=([System.Drawing.Point]::new(260,90))
        Size=([System.Drawing.Size]::new(70,28))
    }

    $ok.Add_Click({
        if ($num.Text -notmatch '^[0-9]+$') { [System.Windows.Forms.MessageBox]::Show("Enter a non-negative whole number."); return }
        $dlg.Tag=[int]$num.Text
        $dlg.DialogResult='OK'
        $dlg.Close()
    })
    $cancel.Add_Click({
        $dlg.Tag=$null
        $dlg.DialogResult='Cancel'
        $dlg.Close()
    })

    $dlg.Controls.AddRange(@($lbl,$num,$ok,$cancel))

    if ($Owner) { $null=$dlg.ShowDialog($Owner) } else { $null=$dlg.ShowDialog() }
    return $dlg.Tag
}

# =========================
# CONFIGURE (immediate save) — General Keys removed, UI expanded
# =========================
function Show-Configure {
    $script:suspendElemCheck = $false
    $script:suspendSiteCheck = $false
    $activeSite = $null

    $usingFile = if ($PrimarySettingsPath -and (Test-Path $PrimarySettingsPath)) {
        Split-Path -Leaf $PrimarySettingsPath
    } elseif (Test-Path $FallbackSettingsPath) {
        Split-Path -Leaf $FallbackSettingsPath
    } else { "new state" }

    $cfg = New-Object System.Windows.Forms.Form -Property @{
        Text         = "Configure — using: $usingFile"
        StartPosition= "CenterScreen"
        TopMost      = $true
        ClientSize   = (New-Object System.Drawing.Size(1180,520))  # shorter now that bottom panel is gone
        MinimizeBox  = $false
        MaximizeBox  = $false
    }
    $cfg.AutoScaleMode = 'Dpi'
    $cfg.FormBorderStyle = 'Sizable'
    $cfg.MaximizeBox = $true
    $cfg.Min

    # Top bar
    $btnAddSite    = New-Object System.Windows.Forms.Button -Property @{ Text="Add Site";  Location=New-Object System.Drawing.Point(8,8);  Size=New-Object System.Drawing.Size(90,28) }
    $btnEditSite   = New-Object System.Windows.Forms.Button -Property @{ Text="Edit";      Location=New-Object System.Drawing.Point(104,8); Size=New-Object System.Drawing.Size(90,28) }
    $btnRemoveSite = New-Object System.Windows.Forms.Button -Property @{ Text="Remove";    Location=New-Object System.Drawing.Point(200,8); Size=New-Object System.Drawing.Size(90,28) }
    $btnOpenSite   = New-Object System.Windows.Forms.Button -Property @{ Text="Open Site"; Location=New-Object System.Drawing.Point(296,8); Size=New-Object System.Drawing.Size(90,28) }

    $lblInt  = New-Object System.Windows.Forms.Label -Property @{ Text="Per-element global interval:"; Location=New-Object System.Drawing.Point(392,14); AutoSize=$true }
    $txtInt  = New-Object System.Windows.Forms.TextBox -Property @{ Text=[string]$script:state.TabInterval; Location=New-Object System.Drawing.Point(570,10); Size=New-Object System.Drawing.Size(60,22) }
    $cmbUnit = New-Object System.Windows.Forms.ComboBox -Property @{ DropDownStyle='DropDownList'; Location=New-Object System.Drawing.Point(636,10); Size=New-Object System.Drawing.Size(120,23) }
    $cmbUnit.Items.AddRange(@('seconds','minutes','hours')); $cmbUnit.SelectedItem=$script:state.TabUnit

    $lblBr   = New-Object System.Windows.Forms.Label -Property @{ Text="Browser:"; Location=New-Object System.Drawing.Point(770,14); AutoSize=$true }
    $cmbBr   = New-Object System.Windows.Forms.ComboBox -Property @{ DropDownStyle='DropDownList'; Location=New-Object System.Drawing.Point(825,10); Size=New-Object System.Drawing.Size(140,23) }
    $cmbBr.Items.AddRange(@('chrome','edge')); $cmbBr.SelectedItem=$script:state.Browser

    $lblPR   = New-Object System.Windows.Forms.Label -Property @{ Text="Post-refresh wait (ms):"; Location=New-Object System.Drawing.Point(980,14); AutoSize=$true }
    $txtPR   = New-Object System.Windows.Forms.TextBox -Property @{ Text=[string]$script:state.PostRefreshDelayMs; Location=New-Object System.Drawing.Point(1110,10); Size=New-Object System.Drawing.Size(60,22) }

    $btnResetAll  = New-Object System.Windows.Forms.Button -Property @{ Text='Reset All…'; Location=New-Object System.Drawing.Point(870,40); Size=New-Object System.Drawing.Size(100,28) }
    $btnSaveClose = New-Object System.Windows.Forms.Button -Property @{ Text='Save & Close'; Location=New-Object System.Drawing.Point(980,40); Size=New-Object System.Drawing.Size(120,28) }

    $cfg.Controls.AddRange(@($btnAddSite,$btnEditSite,$btnRemoveSite,$btnOpenSite,$lblInt,$txtInt,$cmbUnit,$lblBr,$cmbBr,$lblPR,$txtPR,$btnResetAll,$btnSaveClose))
    # --- Sites filter (search bar) ---
    $lblFilter = New-Object System.Windows.Forms.Label -Property @{
        Text = 'Search:'
        Location = New-Object System.Drawing.Point(8,60)
        AutoSize = $true
    }
    $txtFilter = New-Object System.Windows.Forms.TextBox -Property @{
        Location = New-Object System.Drawing.Point(66,56)
        Size = New-Object System.Drawing.Size(290,24)
    }
    $btnClearFilter = New-Object System.Windows.Forms.Button -Property @{
        Text = '×'
        Location = New-Object System.Drawing.Point(362,56)
        Size = New-Object System.Drawing.Size(26,24)
        TabStop = $false
    }

    # Add search controls to the form
    $cfg.Controls.AddRange(@($lblFilter,$txtFilter,$btnClearFilter)) 

    # Sites
    $siteLV   = New-Object System.Windows.Forms.ListView -Property @{
        Location=New-Object System.Drawing.Point(8,92); Size=New-Object System.Drawing.Size(380,410)
        View='Details'; FullRowSelect=$true; HideSelection=$false; CheckBoxes=$true; MultiSelect=$false; Sorting='None'; Scrollable=$true
    }
    [void]$siteLV.Columns.Add('Enabled',70)
    [void]$siteLV.Columns.Add('Name',150)
    [void]$siteLV.Columns.Add('URL',160)

    # Elements
    $lblElems = New-Object System.Windows.Forms.Label -Property @{ Text='Elements'; Location=New-Object System.Drawing.Point(402,72); AutoSize=$true }
    $elemLV   = New-Object System.Windows.Forms.ListView -Property @{
        Location=New-Object System.Drawing.Point(402,92); Size=New-Object System.Drawing.Size(702,370)
        View='Details'; FullRowSelect=$true; HideSelection=$false; CheckBoxes=$true; MultiSelect=$false; Sorting='None'
    }
    [void]$elemLV.Columns.Add('Selected',80)
    [void]$elemLV.Columns.Add('Element',300)
    [void]$elemLV.Columns.Add('Position',150)
    [void]$elemLV.Columns.Add('Delay (ms)',150)

    $btnUp        = New-Object System.Windows.Forms.Button -Property @{ Text='Move Up ▲';   Location=New-Object System.Drawing.Point(402,470); Size=New-Object System.Drawing.Size(110,28); Enabled=$false }
    $btnDown      = New-Object System.Windows.Forms.Button -Property @{ Text='Move Down ▼'; Location=New-Object System.Drawing.Point(518,470); Size=New-Object System.Drawing.Size(110,28); Enabled=$false }
    $btnCapture   = New-Object System.Windows.Forms.Button -Property @{ Text='Capture (F)'; Location=New-Object System.Drawing.Point(634,470); Size=New-Object System.Drawing.Size(110,28); Enabled=$false }
    $btnTest      = New-Object System.Windows.Forms.Button -Property @{ Text='Test';        Location=New-Object System.Drawing.Point(750,470); Size=New-Object System.Drawing.Size(110,28); Enabled=$false }
    $btnCustomize = New-Object System.Windows.Forms.Button -Property @{ Text='Set Delay…';  Location=New-Object System.Drawing.Point(866,470); Size=New-Object System.Drawing.Size(110,28); Enabled=$false }

    $cfg.Controls.AddRange(@($lblSites,$siteLV,$lblElems,$elemLV,$btnUp,$btnDown,$btnCapture,$btnTest,$btnCustomize))

    # Populate list views
    function Refresh-SitesLV {
        param([string]$FilterText = "")
        if ($null -eq $FilterText) { $FilterText = "" }
        $FilterText = $FilterText.Trim()
        $script:suspendSiteCheck = $true
        try {
            $siteLV.BeginUpdate(); $siteLV.Items.Clear()

            $items = @($script:state.Sites)
            if ($FilterText) {
                $ft = $FilterText.ToLowerInvariant()
                $items = $items | Where-Object {
                    (($_.Name  -as [string]) -and $_.Name.ToLowerInvariant().Contains($ft)) -or
                    (($_.Url   -as [string]) -and $_.Url.ToLowerInvariant().Contains($ft)) -or
                    (($_.Key   -as [string]) -and $_.Key.ToLowerInvariant().Contains($ft))
                }
            }

            foreach ($s in $items) {
                $li = New-Object System.Windows.Forms.ListViewItem("")
                $li.Checked = [bool]$s.Enabled
                $li.SubItems.Add($s.Name) | Out-Null
                $li.SubItems.Add($s.Url)  | Out-Null
                $li.Tag = $s
                [void]$siteLV.Items.Add($li)
            }

            $siteLV.EndUpdate()
            if ($siteLV.Items.Count -gt 0 -and -not $siteLV.SelectedItems.Count) {
                $siteLV.Items[0].Selected=$true; $siteLV.FocusedItem=$siteLV.Items[0]
            }
        } finally {
            $script:suspendSiteCheck = $false
        }
    } 


    function Get-ActiveSite {
        if ($siteLV.SelectedItems.Count -gt 0) { return $siteLV.SelectedItems[0].Tag }
        return $null
    }

    function Update-ElemButtons {
        if (-not $elemLV.SelectedItems.Count) { $btnUp.Enabled=$false; $btnDown.Enabled=$false; $btnCapture.Enabled=$false; $btnTest.Enabled=$false; $btnCustomize.Enabled=$false; return }
        $idx=$elemLV.SelectedItems[0].Index
        $btnUp.Enabled   = ($idx -gt 0)
        $btnDown.Enabled = ($idx -lt $elemLV.Items.Count-1)
        $btnCapture.Enabled = $true
        $btnTest.Enabled = $true
        $btnCustomize.Enabled = $true
    }

    function Refresh-ElemsLV {
        $script:suspendElemCheck = $true
        try {
            $localActive = Get-ActiveSite
            $elemLV.BeginUpdate(); $elemLV.Items.Clear()

            if (-not $localActive) {
                Write-CTCTrace "ElemLV: no active site selected; leaving list empty"
                $elemLV.EndUpdate()
                Update-ElemButtons
                return
            }

            $prevIndex = if ($elemLV.SelectedItems.Count) { $elemLV.SelectedItems[0].Index } else { -1 }
            $prevName  = $null
            if ($prevIndex -ge 0 -and $prevIndex -lt $localActive.Attributes.Count) {
                $prevName = $localActive.Attributes[$prevIndex].Name
            }

            foreach ($a in $localActive.Attributes) {
                $li = New-Object System.Windows.Forms.ListViewItem("")
                $li.Checked = [bool]$a.Selected
                $li.SubItems.Add($a.Name) | Out-Null
                $li.SubItems.Add($(if ($a.Pos) { "({0},{1})" -f $a.Pos.x,$a.Pos.y } else { "NOT SET" })) | Out-Null
                $li.SubItems.Add($(if ($a.DelayMs -ne $null -and $a.DelayMs -gt 0) { [string]$a.DelayMs } else { "" })) | Out-Null
                $li.Tag = $a
                [void]$elemLV.Items.Add($li)
            }

            $toSelect = -1
            if ($prevName) {
                for ($i=0; $i -lt $elemLV.Items.Count; $i++) {
                    if ($elemLV.Items[$i].SubItems[1].Text -eq $prevName) { $toSelect = $i; break }
                }
            }
            if ($toSelect -lt 0 -and $prevIndex -ge 0 -and $prevIndex -lt $elemLV.Items.Count) { $toSelect = $prevIndex }
            if ($toSelect -lt 0 -and $elemLV.Items.Count -gt 0) { $toSelect = 0 }

            $elemLV.EndUpdate()

            if ($toSelect -ge 0) {
                $elemLV.Items[$toSelect].Selected = $true
                $elemLV.FocusedItem = $elemLV.Items[$toSelect]
                $elemLV.EnsureVisible($toSelect)
            }
        } finally {
            $script:suspendElemCheck = $false
            Update-ElemButtons
            $elemLV.Refresh()
        }
    }

    # Sites handlers
    $siteLV.Add_ItemChecked({
        param($s,$e)
        if ($script:suspendSiteCheck) { return }
        $site = $e.Item.Tag
        $site.Enabled = [bool]$e.Item.Checked
        Save-State | Out-Null
    })
    $siteLV.Add_SelectedIndexChanged({
        $script:activeSite = Get-ActiveSite
        Refresh-ElemsLV
    })
        # --- Search wiring ---
    $txtFilter.Add_TextChanged({
        Refresh-SitesLV -FilterText $txtFilter.Text
        if ($siteLV.SelectedItems.Count -gt 0) {
            $script:activeSite = $siteLV.SelectedItems[0].Tag
        } else {
            $script:activeSite = $null
        }
        Refresh-ElemsLV
    })

    $btnClearFilter.Add_Click({
        if ($txtFilter.Text.Length -gt 0) {
            $txtFilter.Text = ""
        } else {
            Refresh-SitesLV -FilterText $txtFilter.Text
            Refresh-ElemsLV
        }
        $txtFilter.Focus()
    }) 


    # Elements handlers
    $elemLV.Add_SelectedIndexChanged({ Update-ElemButtons })
    $elemLV.Add_ItemCheck({
        param($s,$e)
        if ($script:suspendElemCheck) { return }
        $attr = $elemLV.Items[$e.Index].Tag
        $attr.Selected = ($e.NewValue -eq [System.Windows.Forms.CheckState]::Checked)
        Save-State | Out-Null
    })

    function Reorder-Attribute([int]$oldIndex,[int]$newIndex) {
        Write-CTCTrace "Elem: Reorder request old=$oldIndex new=$newIndex"

        $localActive = Get-ActiveSite
        if (-not $localActive) { Write-CTCTrace "Elem: no activeSite (no site selected)"; return }

        $script:activeSite = $localActive

        $attrs = @($localActive.Attributes)
        $count = $attrs.Count
        Write-CTCTrace "Elem: count=$count"
        if ($newIndex -lt 0 -or $newIndex -ge $count) { Write-CTCTrace "Elem: newIndex out of range"; return }
        if ($oldIndex -lt 0 -or $oldIndex -ge $count) { Write-CTCTrace "Elem: oldIndex out of range"; return }

        $list = New-Object System.Collections.ArrayList
        [void]$list.AddRange($attrs)

        $item = $list[$oldIndex]
        $name = if ($item -and $item.Name) { $item.Name } else { "<null>" }
        Write-CTCTrace ("Elem: moving '{0}' from {1} -> {2}" -f $name, $oldIndex, $newIndex)

        $list.RemoveAt($oldIndex)
        $list.Insert($newIndex,$item)

        # Assign back a *new array*, not the ArrayList object
        $localActive.Attributes = @($list.ToArray())

        $ok = Save-State
        Write-CTCTrace ("Elem: Save-State ok={0}" -f $ok)

        Refresh-ElemsLV
        if ($elemLV.Items.Count -gt $newIndex) {
            $elemLV.Items[$newIndex].Selected = $true
            $elemLV.FocusedItem = $elemLV.Items[$newIndex]
            $elemLV.EnsureVisible($newIndex)
        }
        Update-ElemButtons
    }

    # Up/Down wiring (single, deduped)
    $btnUp.Add_Click({
        if (-not $elemLV.SelectedItems.Count) { Write-CTCTrace "ElemUp: no selection"; return }
        $i = $elemLV.SelectedItems[0].Index
        if ($i -le 0) { Write-CTCTrace "ElemUp: already at top"; return }
        Reorder-Attribute -oldIndex $i -newIndex ($i - 1)
    })
    $btnDown.Add_Click({
        if (-not $elemLV.SelectedItems.Count) { Write-CTCTrace "ElemDown: no selection"; return }
        $i = $elemLV.SelectedItems[0].Index
        Reorder-Attribute -oldIndex $i -newIndex ($i + 1)
    })

    $btnCapture.Add_Click({
        if (-not $elemLV.SelectedItems.Count) { return }
        $attr=$elemLV.SelectedItems[0].Tag
        $keepIndex = $elemLV.SelectedItems[0].Index
        $cfg.TopMost=$false
        try {
            $btnCapture.Text="Press F…"
            $k=Wait-For-F-Or-Esc
            if ($k -ne 'F') { return }
            $pt=[System.Windows.Forms.Cursor]::Position
            $attr.Pos=@{x=[int]$pt.X;y=[int]$pt.Y}
            Save-State | Out-Null
            if ($keepIndex -ge 0 -and $keepIndex -lt $elemLV.Items.Count) {
                $li = $elemLV.Items[$keepIndex]
                if ($li -and $li.SubItems.Count -ge 3) { $li.SubItems[2].Text = "({0},{1})" -f $attr.Pos.x, $attr.Pos.y }
                $li.Selected = $true; $elemLV.FocusedItem = $li
            }
            $null = $cfg.BeginInvoke([System.Action]{ $elemLV.Refresh() })
        } finally { $btnCapture.Text='Capture (F)'; $cfg.TopMost=$true }
    })
    $btnTest.Add_Click({
        if (-not $elemLV.SelectedItems.Count) { return }
        $attr=$elemLV.SelectedItems[0].Tag
        if ($attr.Pos) { Click-AtPosition $attr.Pos.x $attr.Pos.y }
    })
    $btnCustomize.Add_Click({
        if (-not $elemLV.SelectedItems.Count) { return }
        $attr=$elemLV.SelectedItems[0].Tag
        $globalMs = switch ($script:state.TabUnit) { 'minutes' {$script:state.TabInterval*60000}; 'hours' {$script:state.TabInterval*3600000}; default {$script:state.TabInterval*1000} }
        $init = if ($attr.DelayMs -ne $null) { [int]$attr.DelayMs } else { 0 }
        $ms = Show-CustomDelayDialog -Title ("Delay for " + $attr.Name) -InitialMillis $init -GlobalMillis $globalMs -Owner $cfg
        if ($ms -ne $null) {
            if ($ms -le 0) { $attr.DelayMs = $null } else { $attr.DelayMs = [int]$ms }
            Save-State | Out-Null
            if ($elemLV.SelectedItems.Count -gt 0) { $elemLV.SelectedItems[0].SubItems[3].Text = $(if ($attr.DelayMs -gt 0) { [string]$attr.DelayMs } else { "" }) }
            $elemLV.Refresh()
        }
    })

    # Top bar actions
    $btnAddSite.Add_Click({
        $ret = Show-SiteEditor -Mode 'Add' -ExistingUrl $null -Owner $cfg
        if ($ret) {
            Save-State | Out-Null
            Refresh-SitesLV -FilterText $txtFilter.Text
            for ($i=0;$i -lt $siteLV.Items.Count;$i++){ if ($siteLV.Items[$i].SubItems[2].Text -eq $ret.Url){ $siteLV.Items[$i].Selected=$true; $siteLV.FocusedItem=$siteLV.Items[$i]; break } }
            $activeSite = Get-SiteByUrl $ret.Url
            Refresh-ElemsLV
        }
    })

    $btnEditSite.Add_Click({
        if (-not $siteLV.SelectedItems.Count) { [System.Windows.Forms.MessageBox]::Show("Select a site."); return }
        $oldUrl=[string]$siteLV.SelectedItems[0].SubItems[2].Text
        $ret = Show-SiteEditor -Mode 'Edit' -ExistingUrl $oldUrl -Owner $cfg
        Save-State | Out-Null
        Refresh-SitesLV -FilterText $txtFilter.Text
        if ($ret) {
            for ($i=0;$i -lt $siteLV.Items.Count;$i++){ if ($siteLV.Items[$i].SubItems[2].Text -eq $ret.Url){ $siteLV.Items[$i].Selected=$true; $siteLV.FocusedItem=$siteLV.Items[$i]; break } }
            $activeSite = Get-SiteByUrl $ret.Url
        } else {
            $activeSite = Get-SiteByUrl $oldUrl
        }
        Refresh-ElemsLV
    })

    $btnRemoveSite.Add_Click({
        if (-not $siteLV.SelectedItems.Count) { [System.Windows.Forms.MessageBox]::Show("Select a site."); return }
        $u=[string]$siteLV.SelectedItems[0].SubItems[2].Text
        $res=[System.Windows.Forms.MessageBox]::Show("Remove site:`n$u","Confirm",'YesNo')
        if ($res -eq 'Yes') {
            $script:state.Sites = @($script:state.Sites | Where-Object { $_.Url -ne $u })
            Save-State | Out-Null
            Refresh-SitesLV -FilterText $txtFilter.Text
            $activeSite=$null; Refresh-ElemsLV
        }
    })

    $btnOpenSite.Add_Click({
        if (-not $siteLV.SelectedItems.Count) { [System.Windows.Forms.MessageBox]::Show("Select a site."); return }
        $u=[string]$siteLV.SelectedItems[0].SubItems[2].Text
        $exe = Resolve-BrowserExe -browser $script:state.Browser
        if (-not $exe) { [System.Windows.Forms.MessageBox]::Show("Could not locate browser executable."); return }
        Start-Process -FilePath $exe -ArgumentList @($u) | Out-Null
        Start-Sleep -Milliseconds 800
    })

    $btnResetAll.Add_Click({
        $res1=[System.Windows.Forms.MessageBox]::Show("This will delete ALL sites, elements, positions, delays, and settings, and restore defaults. Are you sure?","Confirm Reset",'YesNo')
        if ($res1 -ne 'Yes') { return }
        $res2=[System.Windows.Forms.MessageBox]::Show("Are you 100% sure? This cannot be undone.","Final Confirmation",'YesNo')
        if ($res2 -ne 'Yes') { return }
        $script:state = @{ Version=1; TabInterval=10; TabUnit='seconds'; Browser='chrome'; PostRefreshDelayMs=7000; Sites=@() }
        Save-State | Out-Null
        Refresh-SitesLV -FilterText $txtFilter.Text; $activeSite=$null; Refresh-ElemsLV
        [System.Windows.Forms.MessageBox]::Show("All data has been reset to defaults.") | Out-Null
    })

    $btnSaveClose.Add_Click({
        if ($txtInt.Text -notmatch '^[0-9]+$') { [System.Windows.Forms.MessageBox]::Show("Global interval must be a whole number."); return }
        if ($txtPR.Text -notmatch '^[0-9]+$') { [System.Windows.Forms.MessageBox]::Show("Post-refresh wait must be a whole number (ms)."); return }
        $script:state.TabInterval=[int]$txtInt.Text
        $script:state.TabUnit=[string]$cmbUnit.SelectedItem
        $script:state.Browser=[string]$cmbBr.SelectedItem
        $script:state.PostRefreshDelayMs=[int]$txtPR.Text
        Save-State | Out-Null
        $cfg.DialogResult='OK'; $cfg.Close()
    })

    # Initial fill
    Refresh-SitesLV -FilterText $txtFilter.Text
    if ($siteLV.SelectedItems.Count -gt 0) { $activeSite=$siteLV.SelectedItems[0].Tag }
    Refresh-ElemsLV
    $cfg.ShowDialog() | Out-Null
}

# =========================
# MAIN MENU
# =========================
function Show-MainMenu {
    $form = New-Object System.Windows.Forms.Form -Property @{ Text="Browser Auto-Rotate"; Size=(New-Object System.Drawing.Size(320,160)); StartPosition="CenterScreen" }
    $startButton  = New-Object System.Windows.Forms.Button -Property @{Text="Start";     Location=(New-Object System.Drawing.Point(20,20));  Size=(New-Object System.Drawing.Size(80,36))}
    $configButton = New-Object System.Windows.Forms.Button -Property @{Text="Configure"; Location=(New-Object System.Drawing.Point(115,20)); Size=(New-Object System.Drawing.Size(90,36))}
    $closeButton  = New-Object System.Windows.Forms.Button -Property @{Text="Close";     Location=(New-Object System.Drawing.Point(215,20)); Size=(New-Object System.Drawing.Size(80,36))}
    $form.Controls.AddRange(@($startButton,$configButton,$closeButton))
    $script:mainAction=$null
    $startButton.Add_Click({   $script:mainAction='start';     $form.Close() })
    $configButton.Add_Click({  $script:mainAction='configure'; $form.Close() })
    $closeButton.Add_Click({   $script:mainAction='exit';      $form.Close() })
    $form.Add_FormClosing({ if ($script:mainAction -eq $null) { $script:mainAction='exit' } })
    $form.ShowDialog() | Out-Null
}

# =========================
# Start helpers (timing / browser)
# =========================
function Get-GlobalElementMs() {
    switch ($script:state.TabUnit) {
        'minutes' { return [int]($script:state.TabInterval*60000) }
        'hours'   { return [int]($script:state.TabInterval*3600000) }
        default   { return [int]($script:state.TabInterval*1000) }
    }
}
function Get-ItemDelayMs([int]$globalMs,[int]$overrideMs){
    if ($overrideMs -ne $null -and $overrideMs -gt 0) { return [int]$overrideMs }
    return [int]$globalMs
}

function Ensure-Positions {
    param([string]$label,[array]$items)
    $missing = @()
    foreach ($a in $items) { if (-not $a.Pos) { $missing += $a.Name } }
    if ($missing.Count -gt 0) {
        $msg = "Missing position(s) for ${label}:`n - " + ($missing -join "`n - ") + "`nOpen Configure now?"
        $r = [System.Windows.Forms.MessageBox]::Show($msg,"Need Positions",'YesNo')
        if ($r -eq 'Yes') { Show-Configure } else { return $false }
        foreach ($a in $items) { if (-not $a.Pos) { return $false } }
    }
    return $true
}

function Resolve-BrowserExe {
    param([ValidateSet('chrome','edge')] [string]$browser)
    $exe = if ($browser -eq 'edge') { 'msedge.exe' } else { 'chrome.exe' }

    # Try PATH first
    try {
        $p = (Get-Command $exe -ErrorAction Stop).Source
        if ($p) { return $p }
    } catch {}

    # App Paths registry
    $regPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$exe",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths\$exe"
    )
    foreach ($rp in $regPaths) {
        try {
            $v = (Get-ItemProperty -Path $rp -ErrorAction Stop).'(default)'
            if ($v -and (Test-Path $v)) { return $v }
        } catch {}
    }

    # Common install fallbacks
    $common = @(
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "$env:ProgramFiles(x86)\Google\Chrome\Application\chrome.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles(x86)\Microsoft\Edge\Application\msedge.exe"
    )
    foreach ($c in $common) { if (Test-Path $c) { return $c } }

    return $null
}

function Get-BrowserWindowHandle {
    param([ValidateSet('chrome','edge')] [string]$browser)

    # 1) Try processes first
    $names = if ($browser -eq 'edge') { @('msedge') } else { @('chrome') }
    foreach ($n in $names) {
        $procs = Get-Process -Name $n -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            try {
                $h = [System.IntPtr]$p.MainWindowHandle
            } catch {
                $h = [System.IntPtr]::Zero
            }
            if ($h -and ($h -ne [System.IntPtr]::Zero)) {
                try { if ([BrowserControl]::IsWindow($h)) { return $h } } catch {}
            }
        }
    }

    # 2) Fallback: FindWindow by common Chrome/Edge classes
    $classes = @('Chrome_WidgetWin_1','Chrome_WidgetWin_0','Chrome_WidgetWin_2')
    foreach ($cls in $classes) {
        $h = [BrowserControl]::FindWindow($cls, $null)
        if ($h -and ($h -ne [System.IntPtr]::Zero)) { return $h }
    }

    return [System.IntPtr]::Zero
}

# =========================
# Menu loop
# =========================
$proceed=$false
do {
    Show-MainMenu
    switch ($script:mainAction) {
        'configure' { Show-Configure; $proceed=$false }
        'start'     { $proceed=$true }
        'exit'      { return }
        default     { return }
    }
} while (-not $proceed)

# =========================
# Build run list: enabled sites with any selected element
# =========================
$enabledSites = @()
foreach ($s in $script:state.Sites) {
    if ($s.Enabled) {
        $selElems = @($s.Attributes | Where-Object { $_.Selected })
        if ($selElems.Count -gt 0) { $enabledSites += $s }
    }
}
if ($enabledSites.Count -eq 0) {
    [System.Windows.Forms.MessageBox]::Show("Nothing to run: no enabled sites with selected elements.","Cannot Start") | Out-Null
    return
}

# Positions validation (single friendly prompt per group)
foreach ($s in $enabledSites) {
    $selElems = @($s.Attributes | Where-Object { $_.Selected })
    if (-not (Ensure-Positions -label $s.Key -items $selElems)) { return }
}

# =========================
# Open/locate browser window
# =========================
$urls = @($enabledSites | ForEach-Object { $_.Url })
$exePath = Resolve-BrowserExe -browser $script:state.Browser
if (-not $exePath) {
    [System.Windows.Forms.MessageBox]::Show("Could not locate the selected browser (`"$($script:state.Browser)`"). Please install or fix PATH.","Start Aborted") | Out-Null
    return
}
try {
    if ($urls.Count -gt 0) { Start-Process -FilePath $exePath -ArgumentList $urls | Out-Null } else { Start-Process -FilePath $exePath | Out-Null }
} catch {
    [System.Windows.Forms.MessageBox]::Show("Failed to start browser: $($_.Exception.Message)","Start Aborted") | Out-Null
    return
}
Start-Sleep -Milliseconds 800

# Try to grab handle right away
$hwnd = Get-BrowserWindowHandle -browser $script:state.Browser
if ($hwnd -ne [IntPtr]::Zero) {
    [BrowserControl]::SetForegroundWindow($hwnd) | Out-Null
}

# Poll for window handle (up to ~6s)
$hwnd=[IntPtr]::Zero
for ($i=0; $i -lt 20 -and ($hwnd -eq [IntPtr]::Zero); $i++) {
    Start-Sleep -Milliseconds 300
    $hwnd = Get-BrowserWindowHandle -browser $script:state.Browser
}
if ($hwnd -eq [IntPtr]::Zero) {
    [System.Windows.Forms.MessageBox]::Show("Couldn't find a Chrome/Edge window. Open the browser and try again.","Start Aborted") | Out-Null
    return
}

# =========================
# MAIN LOOP  (ESC to stop)
# =========================
$globalMs = Get-GlobalElementMs
$tabCount = $urls.Count
$tabIndex = 0
$firstIteration = $true

while ($true) {
    if (([BrowserControl]::GetAsyncKeyState($VK_ESC) -band 0x8000) -ne 0) { break }

    # Reacquire window if needed
    if (-not [BrowserControl]::IsWindow($hwnd)) {
        $retry = Get-BrowserWindowHandle -browser $script:state.Browser
        if ($retry -eq [IntPtr]::Zero) {
            [System.Windows.Forms.MessageBox]::Show("Lost the browser window — stopping.","Stopped") | Out-Null
            break
        }
        $hwnd = $retry
    }

    [BrowserControl]::SetForegroundWindow($hwnd) | Out-Null
    $site = if ($tabCount -gt 0) { $enabledSites[$tabIndex] } else { $null }

    # --- INITIAL REFRESH TIMING ---
    if ($firstIteration) {
        Refresh-Page
        Start-Sleep -Milliseconds $script:state.PostRefreshDelayMs
    }

    # --- SITE ELEMENTS ---
    if ($site) {
        foreach ($a in $site.Attributes) {
            if (-not $a.Selected) { continue }
            if ($a.Pos) { Click-AtPosition $a.Pos.x $a.Pos.y }
            $ms = Get-ItemDelayMs -globalMs $globalMs -overrideMs $(if ($a.DelayMs -ne $null) { [int]$a.DelayMs } else { $null })
            Start-Sleep -Milliseconds $ms
        }
    } else {
        Start-Sleep -Milliseconds 150
    }

    # --- END-OF-CYCLE BEHAVIOR ---
    if ($tabCount -le 1) {
        Refresh-Page
        Start-Sleep -Milliseconds $script:state.PostRefreshDelayMs
    } else {
        Send-CtrlKey -vk ([byte]$VK_PGDN)
        Start-Sleep -Milliseconds 300
        $tabIndex = ($tabIndex + 1) % $tabCount

        Refresh-Page
        Start-Sleep -Milliseconds $script:state.PostRefreshDelayMs
    }

    $firstIteration = $false
} 

