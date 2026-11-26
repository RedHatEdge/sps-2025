# Xentara .deb → .rpm conversion

Xentara is only published as Debian ("bookworm") packages, in embedded ocean's own APT repository. IPC1 is RHEL in image mode (bootc) — `images/ipc1/Containerfile.base` installs Xentara by `COPY`ing pre-converted `.rpm` files (`images/ipc1/xentara-*.rpm`) and running `dnf install` on them at build time, same as any other package. This folder is the tool that produces those RPMs, so they can be regenerated/updated instead of being an opaque blob someone alien-converted by hand once.

## What's here

| File | Role |
|---|---|
| `fetch-and-convert.sh` | Run this. Downloads the current Xentara packages this repo needs from the official APT repo, verifies them (GPG + SHA256, same checks embedded ocean's own installer does), and converts them to RPM using `alien` inside a throwaway Debian 12 container (podman/docker) — mirrors `images/ipc1/Containerfile.base`'s note that the shipped RPMs are alien-converted. Leaves the results in `output/`; it does **not** install anything or touch the host, so it can run anywhere with podman/docker, not just on IPC1. |
| `output/` | Where `fetch-and-convert.sh` puts the converted `.rpm` files. Not meant to be committed as-is (and already covered by the repo's blanket `*.rpm` gitignore rule) — review them, then copy the ones you want up into `images/ipc1/` to replace the existing `xentara-*.rpm` files there, for `Containerfile.base`'s `COPY` step to pick up. |

## Usage

```bash
cd images/ipc1/xentara-deb-conversion
./fetch-and-convert.sh
# or, to convert a different package set:
./fetch-and-convert.sh xentara xentara-modbus-driver xentara-mqtt-client xentara-cpp-control xentara-opc-ua-server
```

With no arguments it converts the four packages `images/ipc1/Containerfile.base`/`ContainerfileXentara` currently install: `xentara`, `xentara-modbus-driver`, `xentara-mqtt-client`, `xentara-cpp-control`. It needs outbound HTTPS to `download.xentara.io` and a working `podman` (or `docker`) — no `sudo` is used anywhere in this script.

## Current state (as of 2026-11-26)

Running it against the `debian-bookworm/stable` suite converted cleanly and produced:

| Package | Repo's existing `images/ipc1/*.rpm` | Latest from `fetch-and-convert.sh` |
|---|---|---|
| `xentara` | `2.0.11-1.el10` | `2.1.1+deb12-1` |
| `xentara-modbus-driver` | `2.0+1.2.1-1.el10` | `2.1+1.2.1+deb12-1` |
| `xentara-mqtt-client` | `2.0+2.2-1.el10` | `2.1+2.2+deb12-1` |
| `xentara-cpp-control` | `2.0+1.0.2-1.el10` | `2.1+1.1+deb12-1` |

**This is a 2.0 → 2.1 upgrade, not a patch bump** — the rest of this repo (`workloads/xentara/model.json`, the `MotorSequencer` C++ Control plugin, and the main `README.md`) was built and tested against **2.0.11**, including the note that 2.0.11 predates the web Inspector. Don't drop the `output/` RPMs into `images/ipc1/` and rebuild without first checking the 2.0 → 2.1 changelog at [docs.xentara.io](https://docs.xentara.io) for breaking changes to the Modbus/CPP-Control/MQTT skills or the C++ Control SDK/ABI the plugin is compiled against. To get a same-version conversion instead, pin it: `./fetch-and-convert.sh` reads `debian-bookworm/stable`, which always tracks Xentara's latest stable release — there is no "2.0.x stable" suite to pin to upstream (the installer's own `--version=MAJOR.MINOR` option selects a *major.minor* suite, and `debian-bookworm/2.0` may or may not still exist upstream; verify before relying on it).

**Two Debian system libraries have no RPM available to the conversion and are not installed by `Containerfile.base`:** `libmodbus5` (needed by `xentara-modbus-driver`) and `libmosquitto1` (needed by `xentara-mqtt-client`) are real third-party libraries, not Xentara packages, and they aren't in Xentara's own APT repo either — `fetch-and-convert.sh` prints them as dropped dependencies rather than silently ignoring them. They likely have RHEL/EPEL equivalents (e.g. `libmodbus`, `mosquitto-libs`), but that hasn't been verified in this repo — if the modbus or MQTT skills fail to load at runtime with a missing-`.so` error, this is the first place to look. (`adduser` and `libc-bin` are also flagged, but those are trivial base-OS packages already present on any RHEL system.)

## Why this doesn't just run embedded ocean's own installer

embedded ocean publishes an interactive RPM-distro installer (`xentara-installer-rpm.sh` in [lucamaf/xentara-tutorial](https://github.com/lucamaf/xentara-tutorial)) that does the same download/verify/convert, but then prompts for which skills to install and finishes with `sudo dnf install` run live on the machine, plus host setup (creates the `realtime` group, sets up the Debian multiarch library path, reloads udev/systemd). That's the right tool for installing Xentara on a regular, mutable RPM-based host. IPC1 isn't one — it's RHEL in image mode, so "installing" Xentara means baking RPMs into `images/ipc1/Containerfile.base` at build time, not running an installer against a live filesystem. `fetch-and-convert.sh` is the download-and-convert half of that script, trimmed to a fixed package list and stopped right before the install step, so it only ever produces `.rpm` files for the Containerfile to `COPY` in.
