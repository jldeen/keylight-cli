<#
.SYNOPSIS
  Diagnostic / functional test for onair.ps1 (webcam -> Elgato Keylight) on Windows.

.DESCRIPTION
  Does NOT touch a real light: it uses a stub "keylight" that only logs its arguments.
  Needs ONE manual action: open the Windows "Camera" app when asked, wait a few seconds, close it.

  Stages (each prints PASS / FAIL / INFO so the failing link in the chain is obvious):
    0  Environment   (OS build, PS version, language mode, policies that can block scripts)
    1  Registry      (does ConsentStore\webcam still have LastUsedTimeStart/Stop per app?)
    2  Live monitor (camera on/off: does the registry change? does the WMI event fire? both timelines)
    3  End-to-end    (runs the real onair.ps1 with the stub and checks the stub got "on" then "off")
    4  Task launch   (-TestTask, needs admin: same conhost --headless action as -Install, with the stub)

  Run from a normal (non-admin) Windows PowerShell 5.1 prompt:
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\windows\Test-OnAir.ps1
  Optional: add -TestTask in an ADMIN prompt for stage 4. Add -Skip3 to skip the end-to-end stage.

  A full report is written to tests\windows\out\report.txt - paste it back.
#>
param(
    [int]$WindowSeconds = 45,
    [switch]$TestTask,
    [switch]$Skip3
)

$ErrorActionPreference = 'Continue'
$repoRoot  = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$onairPath = Join-Path $repoRoot 'onair.ps1'
$work      = Join-Path $PSScriptRoot 'out'   # inside the project (gitignored)
New-Item -ItemType Directory -Force -Path $work | Out-Null
$report    = Join-Path $work 'report.txt'
Start-Transcript -Path $report -Force | Out-Null

$results = [ordered]@{}
function Result($name, $ok, $detail = '') {
    $results[$name] = $ok
    $tag = if ($ok -eq $true) { 'PASS' } elseif ($ok -eq $false) { 'FAIL' } else { 'INFO' }
    $col = @{ PASS = 'Green'; FAIL = 'Red'; INFO = 'Cyan' }[$tag]
    Write-Host ("[{0}] {1} {2}" -f $tag, $name, $detail) -ForegroundColor $col
}

$base = 'SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam'

# Same detection logic as onair.ps1, but returns detail
function Get-WebcamEntries {
    $out = @()
    foreach ($hive in 'HKCU') {
        $root = "${hive}:\$base"
        if (-not (Test-Path $root)) { continue }
        $keys = @(Get-ChildItem $root -ErrorAction SilentlyContinue)
        $np = Join-Path $root 'NonPackaged'
        if (Test-Path $np) { $keys += @(Get-ChildItem $np -ErrorAction SilentlyContinue) }
        foreach ($k in $keys) {
            if ($k.PSChildName -eq 'NonPackaged') { continue }
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            $out += [pscustomobject]@{
                Name  = $k.PSChildName
                Start = $p.LastUsedTimeStart
                Stop  = $p.LastUsedTimeStop
                Value = $p.Value
            }
        }
    }
    $out
}
function Test-CameraActiveLikeScript {   # mirrors onair.ps1 exactly (Stop -eq 0)
    foreach ($e in Get-WebcamEntries) { if ($null -ne $e.Stop -and $e.Stop -eq 0) { return $true } }
    $false
}

# ------------------------------------------------------------------ Stage 0
Write-Host "`n=== Stage 0: environment ===" -ForegroundColor Yellow
$os = Get-CimInstance Win32_OperatingSystem
Result 'os' $null "$($os.Caption) $($os.Version) build $($os.BuildNumber); UBR=$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR)"
Result 'powershell' $null "$($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"
Result 'language-mode' ($ExecutionContext.SessionState.LanguageMode -eq 'FullLanguage') $ExecutionContext.SessionState.LanguageMode
Write-Host "ExecutionPolicy list:"; Get-ExecutionPolicy -List | Format-Table | Out-String | Write-Host
Result 'conhost.exe present' (Test-Path "$env:windir\System32\conhost.exe")
Result 'Register-WmiEvent available (needs WinPS 5.1)' ($null -ne (Get-Command Register-WmiEvent -ErrorAction SilentlyContinue))
Result 'onair.ps1 found' (Test-Path $onairPath) $onairPath
$wmi = Get-Service winmgmt -ErrorAction SilentlyContinue
Result 'WMI service running' ($wmi.Status -eq 'Running')
try { $dt = Get-ItemProperty 'HKCU:\Console\%%Startup' -ErrorAction Stop; Result 'default terminal (conhost --headless can behave differently under Windows Terminal)' $null "DelegationTerminal=$($dt.DelegationTerminal)" } catch { Result 'default terminal' $null 'not configured (system default)' }
try { $ci = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
      Result 'WDAC/code-integrity policy status' $null "UsermodeCodeIntegrityPolicyEnforcementStatus=$($ci.UsermodeCodeIntegrityPolicyEnforcementStatus) (2 = enforced)" } catch { Result 'WDAC status' $null 'unavailable' }
try { $sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop).VerifiedAndReputablePolicyState
      Result 'Smart App Control state (0 off, 1 on, 2 eval)' $null "$sac" } catch { Result 'Smart App Control' $null 'unavailable' }
$ap = Get-AppLockerPolicy -Effective -ErrorAction SilentlyContinue
Result 'AppLocker rules present' $null "$(@($ap.RuleCollections).Count) collection(s)"
Write-Host "Webcam consent (global value):"
foreach ($h in 'HKCU','HKLM') {
    $v = (Get-ItemProperty "${h}:\$base" -ErrorAction SilentlyContinue).Value
    Result "ConsentStore webcam Value in $h" $null "$v"
}

# ------------------------------------------------------------------ Stage 1
Write-Host "`n=== Stage 1: registry layout ===" -ForegroundColor Yellow
$entries = @(Get-WebcamEntries)
Result 'ConsentStore\webcam exists in HKCU' (Test-Path "HKCU:\$base")
Result 'entries found' ($entries.Count -gt 0) "$($entries.Count)"
$entries | Format-Table Name, Start, Stop, Value -AutoSize | Out-String -Width 300 | Write-Host
$withTimes = @($entries | Where-Object { $null -ne $_.Start -and $null -ne $_.Stop })
Result 'entries carry LastUsedTimeStart/Stop' ($withTimes.Count -gt 0) "$($withTimes.Count) of $($entries.Count)"
Result 'camera currently reported active (should be False now - close camera apps)' $null "$(Test-CameraActiveLikeScript)"

# ------------------------------------------------------------------ Stage 2
Write-Host "`n=== Stage 2: where does Windows record camera use now? (snapshot diff) ===" -ForegroundColor Yellow

function Get-Snapshot {
    $snap = @{}
    foreach ($root in 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager',
                      'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager',
                      'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy',
                      'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy') {
        if (-not (Test-Path $root)) { continue }
        foreach ($k in @(Get-Item $root) + @(Get-ChildItem $root -Recurse -ErrorAction SilentlyContinue)) {
            foreach ($n in $k.GetValueNames()) { $snap["REG $($k.Name)\$n"] = "$($k.GetValue($n))" }
        }
    }
    foreach ($d in "$env:ProgramData\Microsoft\Windows\CapabilityAccessManager") {
        Get-ChildItem $d -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { $snap["FILE $($_.FullName)"] = "$($_.LastWriteTime.Ticks)/$($_.Length)" }
    }
    foreach ($svc in 'FrameServer','FrameServerMonitor','camsvc') {
        $s = Get-Service $svc -ErrorAction SilentlyContinue; if ($s) { $snap["SVC $svc"] = "$($s.Status)" }
    }
    # Candidate replacement signal: camera PnP power state (D0 = streaming, D3 = idle)
    foreach ($d in @(Get-PnpDevice -PresentOnly -Class Camera,Image -ErrorAction SilentlyContinue)) {
        $pd = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName DEVPKEY_Device_PowerData -ErrorAction SilentlyContinue).Data
        if ($pd) { $snap["PNPPOWER [$($d.Class)] $($d.FriendlyName)"] = 'D' + ([BitConverter]::ToInt32($pd, 4) - 1) }
    }
    Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $snap["PROC $($_.ProcessName)"] = 'running' }
    $snap
}
function Show-Diff($a, $b, $title) {
    Write-Host "--- diff: $title ---" -ForegroundColor Cyan
    $n = 0
    foreach ($k in ($a.Keys + $b.Keys | Sort-Object -Unique)) {
        if ($a[$k] -ne $b[$k]) { $n++; Write-Host ("  {0}`n      {1}  ->  {2}" -f $k, $a[$k], $b[$k]) }
    }
    if ($n -eq 0) { Write-Host '  (no differences)' }
    $n
}

$sid  = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$regp = "$sid\$base".Replace('\', '\\')
$q    = "SELECT * FROM RegistryTreeChangeEvent WHERE Hive='HKEY_USERS' AND RootPath='$regp'"
Get-Event -SourceIdentifier 'TestWebcam' -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
Unregister-Event -SourceIdentifier 'TestWebcam' -ErrorAction SilentlyContinue
try { Register-WmiEvent -Query $q -SourceIdentifier 'TestWebcam' -ErrorAction Stop | Out-Null; Result 'WMI subscription registers' $true }
catch { Result 'WMI subscription registers' $false "$_" }

$t0 = Get-Date
$snapOff1 = Get-Snapshot
Read-Host ">>> Step 1/2: open the Windows 'Camera' app, make sure the VIDEO PREVIEW is visible (camera LED on), then press ENTER here"
$tPress1 = Get-Date
Start-Sleep -Seconds 3
$snapOn = Get-Snapshot
$wmiOn = @(Get-Event -SourceIdentifier 'TestWebcam' -ErrorAction SilentlyContinue).Count
Read-Host ">>> Step 2/2: CLOSE the Camera app completely, then press ENTER here"
$tPress2 = Get-Date
Start-Sleep -Seconds 3
$snapOff2 = Get-Snapshot
Write-Host "Watching FrameServer service for up to 60 s after close (do not use the camera)..."
$fsStopped = $null; $sw2 = [Diagnostics.Stopwatch]::StartNew()
while ($sw2.Elapsed.TotalSeconds -lt 60) {
    if ((Get-Service FrameServer).Status -eq 'Stopped') { $fsStopped = [int]$sw2.Elapsed.TotalSeconds; break }
    Start-Sleep -Seconds 1
}
$tEnd = Get-Date
$wmiTotal = @(Get-Event -SourceIdentifier 'TestWebcam' -ErrorAction SilentlyContinue).Count
Unregister-Event -SourceIdentifier 'TestWebcam' -ErrorAction SilentlyContinue

$dOn  = Show-Diff $snapOff1 $snapOn  'camera OFF -> ON'
$dOff = Show-Diff $snapOn   $snapOff2 'camera ON -> OFF'
Result 'anything changed in registry/files/services when camera turned ON'  ($dOn  -gt 0) "diff entries=$dOn (PROC noise is expected)"
Result 'anything changed when camera turned OFF' ($dOff -gt 0) "diff entries=$dOff"
Result 'WMI RegistryTreeChangeEvent fired (ON phase / total)' ($wmiTotal -gt 0) "on=$wmiOn total=$wmiTotal"
Write-Host "Webcam entries now (compare with Stage 1 - did Microsoft.WindowsCamera get a new timestamp?):"
Get-WebcamEntries | Where-Object Start | Sort-Object Start -Descending | Select-Object -First 5 | Format-Table Name, Start, Stop -AutoSize | Out-String -Width 300 | Write-Host
Result 'FrameServer stopped by itself after camera closed' ($null -ne $fsStopped) "after $fsStopped s (null = still running after 60 s)"
Write-Host "Event-log activity per phase (A=opening, B=camera running, C=closing/after). Per event id: count + first sample:"
$logs = Get-WinEvent -ListLog * -ErrorAction SilentlyContinue | Where-Object { $_.RecordCount -gt 0 -and $_.LogName -match 'Camera|FrameServer|MediaFoundation|Capability|Privacy|Sensor|Kernel-PnP|DeviceSetup|Kernel-StreamingCamera|Kernel-Streaming' }
$phases = @(@('A', $t0, $tPress1), @('B', $tPress1, $tPress2), @('C', $tPress2, $tEnd))
foreach ($l in $logs) {
    foreach ($ph in $phases) {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = $l.LogName; StartTime = $ph[1]; EndTime = $ph[2] } -ErrorAction SilentlyContinue)
        if (-not $ev.Count) { continue }
        Write-Host ("  [{0}] {1}: {2} event(s)" -f $ph[0], $l.LogName, $ev.Count)
        $ev | Group-Object Id | Sort-Object { [int]$_.Name } | ForEach-Object {
            $f = $_.Group[-1]   # oldest in the phase
            Write-Host ("       id={0,-5} x{1,-3} {2:HH:mm:ss.fff}  {3}" -f $_.Name, $_.Count, $f.TimeCreated, (($f.Message -split "`n")[0] -replace '\s+',' '))
        }
    }
}
Write-Host "Interpretation:"
Write-Host "  registry (CapabilityAccessManager) differs ON/OFF -> detection source still valid; if WMI silent -> switch to polling"
Write-Host "  only SVC/PROC/FILE entries differ                  -> use that signal (e.g. FrameServer service state) as trigger"
Write-Host "  nothing differs at all                             -> was the camera really active? repeat, and also try Teams"

# ------------------------------------------------------------------ Stage 3
if (-not $Skip3) {
    Write-Host "`n=== Stage 3: end-to-end with the real onair.ps1 + stub keylight ===" -ForegroundColor Yellow
    $stub = Join-Path $work 'stub-keylight.cmd'
    $log  = Join-Path $work 'stub.log'
    # A previous aborted test run can leave an onair.ps1 instance behind (it would double every stub call).
    # Only instances started with the test stub are killed; a real installed task is left alone.
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'stub-keylight\.cmd' } | ForEach-Object {
        Write-Host "Stopping leftover test instance pid=$($_.ProcessId)" -ForegroundColor DarkYellow
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Remove-Item $log -ErrorAction SilentlyContinue
    Set-Content -Path $stub -Encoding ASCII -Value "@echo %date% %time% %* >> `"$log`""
    $out = Join-Path $work 'onair.out.txt'; $err = Join-Path $work 'onair.err.txt'
    $proc = Start-Process powershell.exe -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err `
        -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$onairPath`"",'-KeylightExe',"`"$stub`"",'-ElgatoIP','192.0.2.1','-NumberOfLights','1')
    Start-Sleep -Seconds 4
    Result 'onair.ps1 process stays alive' (-not $proc.HasExited) "pid=$($proc.Id)"
    Write-Host ">>> NOW: open the Camera app (wait ~10 s), then CLOSE it. Waiting up to $WindowSeconds s." -ForegroundColor Magenta
    $sw = [Diagnostics.Stopwatch]::StartNew(); $on = $false; $off = $false
    while ($sw.Elapsed.TotalSeconds -lt $WindowSeconds -and -not ($on -and $off)) {
        if (Test-Path $log) { $t = Get-Content $log -Raw; $on = $t -match '(?m)\bon\s*$'; $off = $t -match '(?m)\boff\s*$' }
        Start-Sleep -Milliseconds 500
    }
    Result 'stub received "on"  (camera start)' $on
    Result 'stub received "off" (camera stop)'  $off
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force }
    Write-Host "--- stub.log ---";  if (Test-Path $log) { Get-Content $log } else { Write-Host '(empty)' }
    Write-Host "--- onair stdout ---"; Get-Content $out -ErrorAction SilentlyContinue
    Write-Host "--- onair stderr ---"; Get-Content $err -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------------ Stage 4
if ($TestTask) {
    Write-Host "`n=== Stage 4: scheduled-task launch via conhost --headless (as -Install does) ===" -ForegroundColor Yellow
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { Result 'admin rights for -TestTask' $false 'run in an elevated prompt' }
    else {
        $tn   = 'WebcamKeylightSync-Test'
        $stub = Join-Path $work 'stub-keylight.cmd'; $log = Join-Path $work 'stub.log'
        Remove-Item $log -ErrorAction SilentlyContinue
        $a = "--headless powershell.exe -WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$onairPath`" -KeylightExe `"$stub`" -ElgatoIP `"192.0.2.1`" -NumberOfLights 1"
        $act = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $a
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        $pri = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive
        Register-ScheduledTask -TaskName $tn -Action $act -Settings $set -Principal $pri -Force | Out-Null
        Start-ScheduledTask -TaskName $tn; Start-Sleep -Seconds 6
        $info = Get-ScheduledTaskInfo -TaskName $tn
        Result 'task LastTaskResult (267009 = still running = good)' ($info.LastTaskResult -eq 267009) "0x$('{0:X}' -f $info.LastTaskResult) ($($info.LastTaskResult))"
        $pp = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'onair\.ps1' })
        Result 'onair.ps1 powershell process exists under task' ($pp.Count -gt 0) "count=$($pp.Count)"
        Write-Host ">>> NOW: open the Camera app (~10 s), then CLOSE it. Waiting up to $WindowSeconds s." -ForegroundColor Magenta
        $sw = [Diagnostics.Stopwatch]::StartNew(); $on = $false; $off = $false
        while ($sw.Elapsed.TotalSeconds -lt $WindowSeconds -and -not ($on -and $off)) {
            if (Test-Path $log) { $t = Get-Content $log -Raw; $on = $t -match '(?m)\bon\s*$'; $off = $t -match '(?m)\boff\s*$' }
            Start-Sleep -Milliseconds 500
        }
        Result 'task: stub received "on"'  $on
        Result 'task: stub received "off"' $off
        Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
        $pp | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Unregister-ScheduledTask -TaskName $tn -Confirm:$false
    }
}

# ------------------------------------------------------------------ Summary
Write-Host "`n=== Summary ===" -ForegroundColor Yellow
$results.GetEnumerator() | Where-Object { $_.Value -ne $null } | ForEach-Object { "{0,-6} {1}" -f $(if ($_.Value) {'PASS'} else {'FAIL'}), $_.Key } | Write-Host
Write-Host "`nReport saved to: $report"
Stop-Transcript | Out-Null
