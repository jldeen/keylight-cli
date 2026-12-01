# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

`keylight` is a small Rust CLI (binary crate, no library) that controls Elgato Key Lights over the local network by sending a `PUT` to `http://<ip>:9123/elgato/lights`. The repo also ships "on-air" helper scripts that run the CLI automatically when a webcam turns on/off.

## Commands

```sh
cargo build                 # debug build -> target/debug/keylight
cargo build --release
cargo run -- --elgato-ip <ip> --number-of-lights 1 on   # on | off | status
cargo fmt --all -- --check  # CI lint step
cargo clippy                # CI lint step
cargo test                  # CI runs this, but there are currently no tests
```

CI (`.github/workflows/build-ci.yml`) runs check, test, fmt, and clippy on ubuntu. Pushing a `v*` tag triggers `release.yml`, which builds per-OS binaries (e.g. `keylight-linux`). Bump `version` in `Cargo.toml` when releasing — the CLI version string comes from `CARGO_PKG_VERSION`.

`keylight-linux` in the repo root is a committed prebuilt binary, not a source file.

## Architecture

- `src/cli.rs` — `get_app_cli(version)` builds the clap 3 `Command` (positional `on/off/status`, `--brightness`, `--temperature`, `--elgato-ip`, `--number-of-lights`, `--verbose`). Most options can also come from env vars (`brightness`, `temperature`, `elgato_ip`, `number_of_lights`; lowercase names).
- `src/main.rs` — single async `main` (tokio + reqwest): parses args, sets up `env_logger` (verbosity from `-v` count, overridable via `LOG_LEVEL`), builds the JSON body, sends one PUT, and for `status` reads `lights[0].on` from the response.

Things to know before changing behavior:
- The same PUT is sent for `on`, `off` **and** `status` (switch value 2). `status` therefore also sends the default brightness/temperature in the body, and `on` always applies `--brightness` (default 20) / `--temperature` (default 213, Elgato's raw mireds-style value, not Kelvin).
- `on`/`off` print the power state locally before the request is made, regardless of whether it succeeds.
- Only `lights[0]` is addressed; `--number-of-lights` is just passed through as `numberOfLights`.
- Uses clap 3.x API (`possible_values`, `occurrences_of`, `takes_value`); don't copy clap 4 idioms.

## On-air scripts

These shell out to the installed `keylight` binary and are not part of the Cargo build:
- `onair.sh` + `com.keylight.daemon.plist` — macOS: tails `log stream` for `UVCAssistant` start/stop events and runs `keylight on|off`. The plist has `<REPLACE_IP_ADDRESS>` / `<REPLACE_USER>` placeholders (see README for the `sed` + `launchctl` install steps).
- `onair.ps1` — Windows: polls each camera's PnP power state (`DEVPKEY_Device_PowerData`, D0 = streaming, D3 = idle; Hello IR sensors excluded, OFF debounced by `-OffDelaySeconds`) and calls `keylight.exe`. It used to watch the `ConsentStore\webcam` registry via a WMI event, but recent Windows 11 builds stopped updating that key, so don't go back to it. `-Install` registers a hidden scheduled task (via `conhost.exe`); `-Help` lists parameters; logs go to `%LOCALAPPDATA%\keylight\onair.log`.
- `tests/windows/Test-OnAir.ps1` — Windows-only diagnostic/functional test (stub light, needs a human to open/close the Camera app). It can't run in the Linux dev container; the user runs it on the Windows host and reads `tests/windows/out/report.txt`.
