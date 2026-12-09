# agy auto-approve watcher (canonical script, v6 core)
# - targeted UIA lookups (Submit / Skip / RadioButton) instead of whole-tree scans
# - RuntimeId identity guard so a freshly appeared same-text card is not mistaken
#   for the previous one that is still open
# - cached VS Code window element (RootElement child enumeration can stall 3 s+)
# - adaptive idle backoff, small card-area screenshots, latency logged per card
# Keep this file pure ASCII: PowerShell 5.1 reads .ps1 as ANSI (GBK/936 here) and
# a literal U+21B5 would break parsing. Submit is built as 'Submit ' + [char]0x21B5.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -Namespace W -Name U -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint d,System.IntPtr e);' -ErrorAction SilentlyContinue
Add-Type -Namespace W -Name P -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct PT { public int X; public int Y; }
[DllImport("user32.dll")] public static extern System.IntPtr WindowFromPoint(PT p);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
public static uint PidAtPoint(int x, int y) {
    PT p; p.X = x; p.Y = y;
    System.IntPtr h = WindowFromPoint(p);
    if (h == System.IntPtr.Zero) return 0;
    uint pid; GetWindowThreadProcessId(h, out pid);
    return pid;
}
'@ -ErrorAction SilentlyContinue

$logDir  = Join-Path $env:USERPROFILE '_dsh_shots'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$logPath = Join-Path $logDir 'watcher.log'

function Log([string]$m) {
    "$((Get-Date).ToString('HH:mm:ss.fff'))  $m" | Add-Content -Path $logPath -Encoding UTF8
}

function Save-Shot([string]$tag, [int]$rx, [int]$ry, [int]$rw, [int]$rh) {
    try {
        # capture only the card area: full 4160x1440 grabs cost ~200-300 ms each
        $x = $rx; $y = $ry; $w = $rw; $h = $rh
        if ($w -lt 200 -or $h -lt 100) {
            $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
            $x = $b.X; $y = $b.Y; $w = $b.Width; $h = $b.Height
        }
        $x = [Math]::Max(0, $x - 40); $y = [Math]::Max(0, $y - 80)
        $w = [Math]::Min($w + 80, 1600); $h = [Math]::Min($h + 120, 1200)
        $bmp = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
        $f = Join-Path $logDir ("hit_" + (Get-Date).ToString('HHmmss') + "_$tag.png")
        $bmp.Save($f, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
        return $f
    } catch { return $null }
}

function Get-Win {
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    foreach ($w in $root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
        try { if ($w.Current.Name -match 'Visual Studio Code$') { return $w } } catch {}
    }
    return $null
}

function Click-Point([int]$x, [int]$y) {
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($x, $y)
    Start-Sleep -Milliseconds 60
    [W.U]::mouse_event(0x0002,0,0,0,[IntPtr]::Zero); Start-Sleep -Milliseconds 40
    [W.U]::mouse_event(0x0004,0,0,0,[IntPtr]::Zero)
    return "click($x,$y)"
}

# ---- targeted lookups instead of full-tree scans -----------------------------
# A whole-window FindAll(TrueCondition) plus per-element Name/Rect/ControlType
# reads costs ~2.5-3.5 s here (2200+ elements, 3 cross-process UIA calls each).
# The old loop did that 4-6 times per card, so every approval could lag 8-20 s.
# Below we ask UIA server-side for just the three controls the card consists of.
$SubmitName = 'Submit ' + [char]0x21B5
$cSubmit = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $SubmitName)
$cSkip   = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Skip')
$cRadio  = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::RadioButton)

function Get-Submit($win) {
    $e = $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cSubmit)
    if ($null -eq $e) { return $null }
    try { if ($e.Current.ControlType -ne [System.Windows.Automation.ControlType]::Button) { return $null } } catch { return $null }
    return $e
}
function Get-Skip($win) {
    $e = $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cSkip)
    if ($null -eq $e) { return $null }
    try { if ($e.Current.ControlType -ne [System.Windows.Automation.ControlType]::Button) { return $null } } catch { return $null }
    return $e
}
# "2 Yes, and always allow ..." / "3 Yes, and always allow ..." ; never option 4.
function Get-AllowRadio($win) {
    $rs = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cRadio)
    $best = $null; $second = $null
    foreach ($r in $rs) {
        try { $n = $r.Current.Name } catch { continue }
        if ([string]::IsNullOrWhiteSpace($n)) { continue }
        if ($n -match '^\s*2\s+Yes,\s*and\s+always\s+allow') { $best = $r; break }
        if ($null -eq $second -and $n -match '^\s*(3\s+)?Yes,\s*and\s+always\s+allow') { $second = $r }
    }
    if ($null -ne $best) { return $best }
    return $second
}

function Activate-Elem($radio) {
    if ($null -ne $radio) {
        try {
            $p = $radio.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
            if ($p) { $p.Select(); return 'radio-select' }
        } catch {}
    }
    return 'none'
}

function Activate-Submit($e, [int]$winPid) {
    if ($null -ne $e) {
        try {
            $p = $e.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
            if ($p) { $p.Invoke(); return 'invoke' }
        } catch {}
        $r = $e.Current.BoundingRectangle
        $x = [int]($r.X + $r.Width/2); $y = [int]($r.Y + $r.Height/2)
        $ptPid = [W.P]::PidAtPoint($x, $y)
        if ($ptPid -ne $winPid) { return "blocked($ptPid)" }
        return (Click-Point $x $y)
    }
    return 'none'
}

Log "=== watcher v6 started (targeted UIA lookups, latency-logged) ==="
$lastKey   = ''
$lastAct   = [datetime]::MinValue
$lastBeat  = Get-Date
$curKey    = ''
$seenAt    = Get-Date
$seenCount = 0
$winCache  = $null

while ($true) {
    $t0 = Get-Date
    $tWin = 0; $tRad = 0
    try {
        $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
        # RootElement child enumeration can take seconds when some other app's UIA
        # provider is slow; cache the VS Code window and only re-find when stale.
        $win = $null
        if ($null -ne $winCache) {
            try { if ($winCache.Current.Name -match 'Visual Studio Code$') { $win = $winCache } } catch { $win = $null }
        }
        if ($null -eq $win) { $win = Get-Win; $winCache = $win }
        $tWin = [int]$sw2.ElapsedMilliseconds
        if ($null -ne $win) {
            $sw2.Restart()
            $radio = Get-AllowRadio $win
            $tRad = [int]$sw2.ElapsedMilliseconds
            if ($null -ne $radio) {
                $sub  = Get-Submit $win
                $skip = $null
                if ($null -ne $sub) { $skip = Get-Skip $win }
                if ($null -ne $sub) {
                    $subR = $sub.Current.BoundingRectangle
                    $rR   = $radio.Current.BoundingRectangle
                    $key  = ''
                    try { $key = "$($radio.Current.Name)|$([int]$subR.Y)" } catch {}
                    if ($key -ne $curKey) { $curKey = $key; $seenAt = Get-Date; $seenCount++ }
                    $skipOk = $true
                    if ($null -ne $skip) { $skipOk = [Math]::Abs($subR.Y - $skip.Current.BoundingRectangle.Y) -lt 14 }
                    $belowOk = ($subR.Y -gt ($rR.Y + 15))
                    $short = $key
                    if ($short.Length -gt 90) { $short = $short.Substring(0, 90) + "..." }
                    if ($skipOk -and $belowOk) {
                        $cool = ((Get-Date) - $lastAct).TotalSeconds -gt 5
                        if ($key -ne $lastKey -or $cool) {
                            # guard: geometry must be stable across two quick probes
                            Start-Sleep -Milliseconds 150
                            $sub2 = Get-Submit $win
                            $stable = $false
                            if ($null -ne $sub2) { $stable = ($sub2.Current.BoundingRectangle.Y -eq $subR.Y) }
                            if (-not $stable) {
                                if ("$key|flap" -ne $lastKey) { Log ("HOLD geometry unstable card=" + $short + "; waiting"); $lastKey = "$key|flap" }
                                Start-Sleep -Milliseconds 250
                                continue
                            }
                            $winPid = $win.Current.ProcessId
                            $cardX = [int][Math]::Min($rR.X, $subR.X)
                            $cardY = [int]$rR.Y
                            $cardW = [int][Math]::Max($rR.Width, ($subR.X + $subR.Width) - $cardX)
                            $cardH = [int](($subR.Y + $subR.Height) - $rR.Y)
                            $shot = Save-Shot 'before' $cardX $cardY $cardW $cardH
                            # identity of THIS card: UIA RuntimeId changes when a new card replaces it
                            $rid = ''
                            try { $rid = ($sub.GetRuntimeId() -join '.') } catch {}
                            $c1 = Activate-Elem $radio
                            Start-Sleep -Milliseconds 120
                            $s2 = Get-Submit $win
                            $c2 = 'none'
                            if ($null -ne $s2) { $c2 = Activate-Submit $s2 $winPid }
                            Start-Sleep -Milliseconds 300
                            $s3 = Get-Submit $win
                            $sameCard = $false
                            if ($null -ne $s3 -and $rid -ne '') {
                                try { $sameCard = ((($s3.GetRuntimeId()) -join '.') -eq $rid) } catch { $sameCard = $false }
                            }
                            if ($sameCard -and $c1 -notmatch '^mouse') {
                                Log ("PATTERN-NOOP ($c1/$c2) card=" + $short + "; falling back to mouse")
                                # re-read geometry from live elements; never click stale coords
                                $radio2 = Get-AllowRadio $win
                                $s5 = Get-Submit $win
                                if ($null -ne $radio2 -and $null -ne $s5) {
                                    $rR2 = $radio2.Current.BoundingRectangle
                                    $c1 = Click-Point ([int]($rR2.X + 120)) ([int]($rR2.Y + 10))
                                    Start-Sleep -Milliseconds 250
                                    $s4 = Get-Submit $win
                                    $c2 = 'none'
                                    if ($null -ne $s4) { $c2 = Activate-Submit $s4 $winPid }
                                    Start-Sleep -Milliseconds 400
                                    $s3 = Get-Submit $win
                                    $sameCard = $false
                                    if ($null -ne $s3 -and $rid -ne '') { try { $sameCard = ((($s3.GetRuntimeId()) -join '.') -eq $rid) } catch {} }
                                }
                            }
                            $lat = [int]((Get-Date) - $seenAt).TotalMilliseconds
                            if ($sameCard) {
                                Log ("ALERT still present after $c1 / $c2  card=" + $short + " shot=$shot")
                            } else {
                                Log ("AUTO-ALLOW ok  row=$c1 submit=$c2  seen2done=${lat}ms  card=" + $short + "  shot=$shot")
                            }
                            $lastKey = $key; $lastAct = Get-Date
                            continue
                        }
                    } elseif ("$key|skip" -ne $lastKey) {
                        Log ("MANUAL NEEDED: skipOk=$skipOk belowOk=$belowOk submitY=$([int]$subR.Y) rowY=$([int]$rR.Y) card=" + $short + " (not clicking)")
                        $lastKey = "$key|skip"
                        Start-Sleep -Milliseconds 350
                    }
                }
            } elseif ($curKey -ne '') {
                $curKey = ''
            }
        }
    } catch {
        Log ("ERR " + $_.Exception.Message)
    }
    $idle = [int]((Get-Date) - $t0).TotalMilliseconds
    # adaptive backoff: when UIA itself is slow (VS Code busy / display mode flip),
    # hammering it at ~200 ms turns into a scan-storm that keeps the provider saturated.
    $sleepMs = [Math]::Max(200, [Math]::Min(900, $idle))
    Start-Sleep -Milliseconds $sleepMs
    if (((Get-Date) - $lastBeat).TotalSeconds -ge 60) {
        $lastBeat = Get-Date
        $sw = [System.Windows.Forms.SystemInformation]::VirtualScreen
        Log ("heartbeat: alive  screen=$($sw.Width)x$($sw.Height)  poll=${idle}ms  win=${tWin}ms rad=${tRad}ms  cards=$seenCount")
    }
}
