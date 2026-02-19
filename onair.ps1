# 1. Parameter definition (Now with IP, lights, and an Install switch)
param (
    [string]$KeylightExe = ".\keylight.exe",
    
    [Parameter(Mandatory=$false)]
    [string]$ElgatoIP,
    
    [int]$NumberOfLights = 1,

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
    $actionArgs = "--headless powershell.exe -WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`" -KeylightExe `"$absoluteKeylightPath`" -ElgatoIP `"$ElgatoIP`" -NumberOfLights $NumberOfLights"
    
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

# Make variables globally available for the event runspace
$global:IsCameraActive = $false
$global:KeylightExePath = $KeylightExe
$global:ElgatoIP = $ElgatoIP
$global:NumberOfLights = $NumberOfLights

# 2. Define the code block (Action) to be executed WHEN an event occurs
$EventAction = {
    $WebcamPath = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam"
    $NonPackagedPath = "$WebcamPath\NonPackaged"
    $currentState = $false

    # Check Packaged Apps (UWP / Store Apps)
    if (Test-Path $WebcamPath) {
        $packagedApps = Get-ChildItem -Path $WebcamPath -ErrorAction SilentlyContinue
        foreach ($app in $packagedApps) {
            if ($app.Name -match "NonPackaged") { continue }
            $stopTime = (Get-ItemProperty -Path $app.PSPath -Name "LastUsedTimeStop" -ErrorAction SilentlyContinue).LastUsedTimeStop
            if ($null -ne $stopTime -and $stopTime -eq 0) { $currentState = $true; break }
        }
    }

    # Check classic desktop programs
    if (-not $currentState -and (Test-Path $NonPackagedPath)) {
        $nonPackagedApps = Get-ChildItem -Path $NonPackagedPath -ErrorAction SilentlyContinue
        foreach ($app in $nonPackagedApps) {
            $stopTime = (Get-ItemProperty -Path $app.PSPath -Name "LastUsedTimeStop" -ErrorAction SilentlyContinue).LastUsedTimeStop
            if ($null -ne $stopTime -and $stopTime -eq 0) { $currentState = $true; break }
        }
    }

    # State has changed? -> Toggle Keylight!
    if ($currentState -ne $global:IsCameraActive) {
        $global:IsCameraActive = $currentState
        
        if ($currentState) {
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Event: Camera START" -ForegroundColor Green
            $cmdArgs = @("--elgato-ip", $global:ElgatoIP, "--number-of-lights", $global:NumberOfLights.ToString(), "on")
            try { & $global:KeylightExePath $cmdArgs } catch { Write-Warning "Error starting the light" }
        } else {
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Event: Camera STOP" -ForegroundColor Yellow
            $cmdArgs = @("--elgato-ip", $global:ElgatoIP, "--number-of-lights", $global:NumberOfLights.ToString(), "off")
            try { & $global:KeylightExePath $cmdArgs } catch { Write-Warning "Error stopping the light" }
        }
    }
}

# 3. Determine the user SID and build the escaped WMI path
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$userSID = $currentUser.User.Value
$hive = "HKEY_USERS"
$registryPath = "$userSID\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam".Replace('\', '\\')
$wmiQuery = "SELECT * FROM RegistryTreeChangeEvent WHERE Hive='$hive' AND RootPath='$registryPath'"

Unregister-Event -SourceIdentifier "WebcamMonitorEvent" -ErrorAction SilentlyContinue

# 4. Register event and keep open
try {
    Write-Host "Registering event listener... Target IP: $global:ElgatoIP" -ForegroundColor Cyan
    Register-WmiEvent -Query $wmiQuery -SourceIdentifier "WebcamMonitorEvent" -Action $EventAction | Out-Null

    Write-Host "Monitoring is running. Press Ctrl+C to exit..."
    while ($true) { 
        Wait-Event 
    }
}
finally {
    # 5. Clean up properly on exit
    Write-Host "`nExiting script and cleaning up event listener..." -ForegroundColor Yellow
    Unregister-Event -SourceIdentifier "WebcamMonitorEvent" -ErrorAction SilentlyContinue
}
