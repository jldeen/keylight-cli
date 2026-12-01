[![CI](https://github.com/jldeen/keylight-cli/actions/workflows/build-ci.yml/badge.svg)](https://github.com/jldeen/keylight-cli/actions/workflows/build-ci.yml)

# Elgato Keylight CLI

This is a cross platform lightweight CLI tool to simply and easily control your [Elgato Keylights](https://www.elgato.com/key-light) via local IP address. 

## Work To Be Done

- [X] ~~Support for `on` / `off` toggle arguements.~~ **Added in v0.2.0**
- [X] ~~Add help menu with `-h` flag.~~ **Added in v0.2.0**
- [X] ~~Add status to query for on/off~~ **Added in v0.2.2**
- [ ] Support for brightness and temperature via preset arguments, I.E, `low`, `medium`, and `high` or `warm`, `medium`, and `cool`.
- [ ] Support for brightness by percentage.
- [ ] Autodiscovery support.
- [ ] Testing with more than 1 Elgato Keylight.

## Building The App

This app should build with minimal dependencies.  It's been tested with Rust 1.60 on macOS Sonoma 14.4.1 and 1 Elgato Keylight.

```sh
cargo build
sudo mv target/debug/keylight /usr/local/bin/keylight
keylight status --elgato-ip <ip-address-here> --number-of-lights 1
```

## Running The App

This CLI tool has three mandatory parameters and two optional ones (that have default values).  There are environment variables that can be provided in place of CLI arguments.

```
keylight v0.2.3
Jessica Deen <jessicadeen@me.com>
Easy CLI to control Elgato Keylight

USAGE:
    keylight [OPTIONS] --elgato-ip <elgato_ip> --number-of-lights <number_of_lights> <on/off/status>

ARGS:
    <on/off/status>    Toggle light on, off, or query current power state [possible values: off,
                       on, status]

OPTIONS:
    -b, --brightness <brightness>
            Brightness value for light [env: brightness=] [default: 20]

    -h, --help
            Print help information

    -i, --elgato-ip <elgato_ip>
            Elgato Keylight IP address [env: elgato_ip=192.168.184.166]

    -n, --number-of-lights <number_of_lights>
            Number of Elgato Keylights in use [env: number_of_lights=1]

    -t, --temperature <temperature>
            Temperature value for light [env: temperature=] [default: 213]

    -v, --verbose
            Log Level

    -V, --version
            Print version information
```

## Setting up as daemon on macOS

```sh
# clone this repo
# from within root of this repo folder
mkdir -p ~/bin && cp onair.sh ~/bin # makes a bin directory in your user's home folder, copies onair script to that folder

# add your ip address and system username to the plist file
sed -i 's/<REPLACE_IP_ADDRESS>/your-elgato-ip-address-here/g' com.keylight.daemon.plist
sed -i 's/<REPLACE_USER>/your-username-here/g' com.keylight.daemon.plist

# copy updated plist to launchdaemon folder
cp com.keylight.daemon.plist /Library/LaunchDaemons/com.keylight.daemon.plist

# load/start daemon/plist
sudo launchctl load -w /Library/LaunchDaemons/com.keylight.daemon.plist

# view logs
tail -f /tmp/keylight.stdout #standard out logs
tail -f /tmp/keylight.stderr #standard error logs
```

## Setting up on Windows

`onair.ps1` watches your webcam and runs `keylight.exe on` / `off` automatically. Use Windows PowerShell 5.1 (`powershell.exe`).

```powershell
# try it in a console first (Ctrl+C to stop)
.\onair.ps1 -ElgatoIP "192.168.178.21" -KeylightExe "C:\tools\keylight.exe"

# install as a hidden scheduled task that starts at logon (needs an admin PowerShell)
.\onair.ps1 -Install -ElgatoIP "192.168.178.21" -KeylightExe "C:\tools\keylight.exe"
Start-ScheduledTask -TaskName WebcamKeylightSync
```

Re-running `-Install` replaces the existing `WebcamKeylightSync` task but does not stop an instance that is already running. Run `Stop-ScheduledTask -TaskName WebcamKeylightSync` first.

Options: 

- `-NumberOfLights`
- `-PollSeconds` (default 2)
- `-OffDelaySeconds` (default 5)
- `-DeviceName <regex>` (watch only matching cameras, e.g. `Kiyo`)
- `-ExcludeName <regex>` (default: Windows Hello IR sensors)
- `-LogFile` (default `%LOCALAPPDATA%\keylight\onair.log`).
  
Also see `.\onair.ps1 -Help`.

### How the camera is detected

Recent Windows 11 builds (reported on 25H2 after the October 2026 updates and on 26H2) no longer update the `CapabilityAccessManager\ConsentStore` registry values that older versions of this script relied on, so the registry/WMI approach stopped triggering. The script now polls each camera's PnP power state (`DEVPKEY_Device_PowerData`): D0 means streaming, D3 means idle. The light goes off only after the camera has been idle for `-OffDelaySeconds`, because some apps (e.g. Teams) briefly drop to D3 when a call starts.

This was verified on one machine (Windows 11 build 26300) with a Razer Kiyo Pro. The Microsoft side of the change is undocumented as far as I could find. If the light stops reacting, check the log file first.

### Testing on Windows

`tests\windows\Test-OnAir.ps1` is a diagnostic/functional test that uses a stub instead of the real light. It asks you to open and close the Windows Camera app, and writes `tests\windows\out\report.txt` (gitignored).

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\windows\Test-OnAir.ps1
# add -TestTask in an admin prompt to also test the scheduled-task launch; -Skip3 skips the end-to-end stage
```
