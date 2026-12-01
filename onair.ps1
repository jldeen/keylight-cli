# 1. Parameter definition (Now with IP, lights, and an Install switch)
param (
    [string]$KeylightExe = ".\keylight.exe",
    
    [Parameter(Mandatory=$false)]
    [string]$ElgatoIP,
    
    [int]$NumberOfLights = 1,

    # Seconds between camera power-state checks
    [int]$PollSeconds = 2,

    # Camera must be idle (D3) this long before the light is switched off (Teams shows a ~3 s D3 blip at call start)
    [int]$OffDelaySeconds = 5,

    # Optional regex on the camera's friendly name (e.g. "Kiyo"). When set, also searches device class "Image".
    [string]$DeviceName,

    # Cameras matching this regex are ignored by default (Windows Hello IR sensors)
    [string]$ExcludeName = 'Infrared|\bIR\b|Hello',

    [string]$LogFile = (Join-Path $env:LOCALAPPDATA 'keylight\onair.log'),

    [switch]$Install,
    [switch]$Help
)

$scriptName = $MyInvocation.MyCommand.Name
$scriptPath = $MyInvocation.MyCommand.Path

# --- HELP BLOCK ---
if ($Help) {
    Write-Host "`nWebcam to Elgato Keylight Sync" -ForegroundColor Cyan
    Write-Host "==============================" -ForegroundColor Cyan
    Write-Host "This script monitors your Windows webcam state and automatically toggles an Elgato Keylight."
    Write-Host "`nUSAGE:" -ForegroundColor Yellow
    Write-Host "  .\$scriptName -ElgatoIP <IP_ADDRESS> [OPTIONS]"
    Write-Host "`nPARAMETERS:" -ForegroundColor Yellow
    Write-Host "  -ElgatoIP <IP>        (REQUIRED) The local IP address of your Elgato Keylight."
    Write-Host "  -KeylightExe <Path>   (OPTIONAL) Path to keylight.exe. Default: '.\keylight.exe'"
    Write-Host "  -NumberOfLights <Num> (OPTIONAL) Number of lights to control. Default: 1"
    Write-Host "  -PollSeconds <n>      (OPTIONAL) Camera check interval. Default: 2"
    Write-Host "  -OffDelaySeconds <n>  (OPTIONAL) Camera idle time before light off. Default: 5"
    Write-Host "  -DeviceName <regex>   (OPTIONAL) Only watch cameras whose name matches (e.g. 'Kiyo')."
    Write-Host "  -ExcludeName <regex>  (OPTIONAL) Ignore matching cameras. Default: Windows Hello IR sensors."
    Write-Host "  -LogFile <Path>       (OPTIONAL) Log file. Default: %LOCALAPPDATA%\keylight\onair.log"
    Write-Host "  -Install              (OPTIONAL) Installs this script as a hidden Windows background task."
    Write-Host "  -Help                 (OPTIONAL) Shows this help message."
    Write-Host " "
    Write-Host "EXAMPLES:" -ForegroundColor Yellow
    Write-Host "  Test in console: .\$scriptName -ElgatoIP `"192.168.178.21`""
    Write-Host "  Install task:    .\$scriptName -Install -ElgatoIP `"192.168.178.21`" -KeylightExe `"C:\tools\keylight.exe`""
    exit
}
# --- END OF HELP BLOCK ---

# Check if ElgatoIP is provided (since we made it optional for the Help screen)
if (-not $Install -and -not $ElgatoIP) {
    Write-Warning "Missing required parameter: -ElgatoIP"
    Write-Host "Run '.\$scriptName -Help' for usage instructions."
    exit
}

# --- SETUP / INSTALLATION BLOCK ---
if ($Install) {
    $taskName = "WebcamKeylightSync"
    
    # Check for Admin rights before trying to install
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Warning "Installation requires Administrator privileges!"
        Write-Host "Please run PowerShell as Administrator and try again." -ForegroundColor Yellow
        exit
    }

    # WICHTIG: Resolve the absolute path for keylight.exe
    try {
        $absoluteKeylightPath = Convert-Path $KeylightExe -ErrorAction Stop
    } catch {
        Write-Warning "Could not find keylight.exe at '$KeylightExe'. Please provide a valid path."
        exit
    }

    Write-Host "Installing Scheduled Task: $taskName..." -ForegroundColor Cyan
    Write-Host "Resolved Keylight path: $absoluteKeylightPath" -ForegroundColor DarkGray
    
    # Use the absolute path in the arguments
    $actionArgs = "--headless powershell.exe -WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`" -KeylightExe `"$absoluteKeylightPath`" -ElgatoIP `"$ElgatoIP`" -NumberOfLights $NumberOfLights -PollSeconds $PollSeconds -OffDelaySeconds $OffDelaySeconds -ExcludeName `"$ExcludeName`" -LogFile `"$LogFile`""
    if ($DeviceName) { $actionArgs += " -DeviceName `"$DeviceName`"" }
    
    $action = New-ScheduledTaskAction -Execute "conhost.exe" -Argument $actionArgs
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $settings.ExecutionTimeLimit = "PT0S"
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive

    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
        
        Write-Host "Task successfully installed!" -ForegroundColor Green
        Write-Host "It will start automatically on your next login."
        Write-Host "To start it right now in the background, run: Start-ScheduledTask -TaskName '$taskName'" -ForegroundColor Yellow
    }
    catch {
        Write-Error "Failed to install the scheduled task. Error details: $_"
    }
    
    exit
}
# --- END OF SETUP BLOCK ---

# --- MONITOR ---
# Windows 11 (26H2 / 25H2 after Oct 2026 updates) no longer updates the CapabilityAccessManager\ConsentStore
# registry values, so the old registry/WMI detection never fires. Instead we poll the camera's PnP power
# state (DEVPKEY_Device_PowerData): D0 = streaming, D3 = idle. Verified with tests\windows\Test-OnAir.ps1.

function Write-Log([string]$Message, [string]$Color = 'Gray') {
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line -ForegroundColor $Color
    try {
        $dir = Split-Path $LogFile -Parent
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 1MB) { Move-Item $LogFile "$LogFile.old" -Force }
        Add-Content -Path $LogFile -Value $line
    } catch { }
}

function Get-CameraDevices {
    $classes = if ($DeviceName) { @('Camera', 'Image') } else { @('Camera') }
    @(Get-PnpDevice -PresentOnly -Class $classes -ErrorAction SilentlyContinue | Where-Object {
        (-not $DeviceName -or $_.FriendlyName -match $DeviceName) -and
        (-not $ExcludeName -or $_.FriendlyName -notmatch $ExcludeName)
    })
}

# Returns the names of cameras currently in D0 (streaming)
function Get-ActiveCameras($devices) {
    foreach ($d in $devices) {
        $pd = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName DEVPKEY_Device_PowerData -ErrorAction SilentlyContinue).Data
        # CM_POWER_DATA: DWORD size, then PowerState (1 = D0 ... 4 = D3)
        if ($pd -and $pd.Length -ge 8 -and [BitConverter]::ToInt32($pd, 4) -eq 1) { $d.FriendlyName }
    }
}

function Set-Light([string]$State) {
    $cmdArgs = @("--elgato-ip", $ElgatoIP, "--number-of-lights", $NumberOfLights.ToString(), $State)
    try {
        & $KeylightExe @cmdArgs 2>&1 | ForEach-Object { Write-Log "keylight: $_" 'DarkGray' }
        if ($LASTEXITCODE -ne 0) { Write-Log "keylight exited with code $LASTEXITCODE" 'Red' }
    } catch { Write-Log "Error switching light $State : $_" 'Red' }
}

$devices = Get-CameraDevices
Write-Log "Monitoring started. Target IP: $ElgatoIP. Cameras: $(if ($devices) { ($devices.FriendlyName -join ', ') } else { '(none found yet)' })" 'Cyan'
Write-Host "Press Ctrl+C to exit..."

$cameraActive = $false
$idleSince = $null
$loops = 0
while ($true) {
    # re-scan devices now and then so hot-plugged cameras are picked up
    if ((++$loops % 30) -eq 0 -or -not $devices) { $devices = Get-CameraDevices }

    $active = @(Get-ActiveCameras $devices)
    if ($active.Count -gt 0) {
        $idleSince = $null
        if (-not $cameraActive) {
            $cameraActive = $true
            Write-Log "Event: Camera START ($($active -join ', '))" 'Green'
            Set-Light 'on'
        }
    } elseif ($cameraActive) {
        if ($null -eq $idleSince) { $idleSince = Get-Date }
        if (((Get-Date) - $idleSince).TotalSeconds -ge $OffDelaySeconds) {
            $cameraActive = $false
            $idleSince = $null
            Write-Log "Event: Camera STOP" 'Yellow'
            Set-Light 'off'
        }
    }
    Start-Sleep -Seconds $PollSeconds
}
