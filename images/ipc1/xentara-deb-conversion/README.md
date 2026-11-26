# Xentara .deb → .rpm conversion

Xentara is only published as Debian ("bookworm") packages, in embedded ocean's own APT repository. IPC1 is RHEL in image mode (bootc) — `images/ipc1/ContainerfileXentara` installs Xentara by `COPY`ing pre-converted `.rpm` files and running `dnf install` on them at build time, same as any other package. This folder is the tool that produces those RPMs, so they can be regenerated/updated instead of being an opaque blob someone alien-converted by hand once.

## What's here

| File | Role |
|---|---|
| `fetch-and-convert.sh` | Run this. Downloads the current Xentara packages this repo needs from the official APT repo, verifies them (GPG + SHA256, same checks embedded ocean's own installer does), and converts them to RPM using `alien` inside a throwaway Debian 12 container (podman/docker). Leaves the results in `output/`; it does **not** install anything or touch the host, so it can run anywhere with podman/docker, not just on IPC1. |
| `output/` | Where `fetch-and-convert.sh` puts the converted `.rpm` files. Not meant to be committed as-is (and already covered by the repo's blanket `*.rpm` gitignore rule) — this is also where `images/ipc1/ContainerfileXentara`'s `COPY xentara-deb-conversion/output/*.rpm /tmp/` step reads from directly. |

## Usage

```bash
cd images/ipc1/xentara-deb-conversion
./fetch-and-convert.sh
# or, to convert a different package set:
./fetch-and-convert.sh xentara xentara-modbus-driver xentara-mqtt-client xentara-cpp-control xentara-opc-ua-server
```

With no arguments it converts the four packages `images/ipc1/ContainerfileXentara` currently installs: `xentara`, `xentara-modbus-driver`, `xentara-mqtt-client`, `xentara-cpp-control`. It needs outbound HTTPS to `download.xentara.io` and a working `podman` (or `docker`) — no `sudo` is used anywhere in this script.

## Current state (as of 2026-11-26)

Running it against the `debian-bookworm/stable` suite converted cleanly and produced Xentara **2.1** (`xentara 2.1.1+deb12-1`, `xentara-modbus-driver 2.1+1.2.1+deb12-1`, `xentara-mqtt-client 2.1+2.2+deb12-1`, `xentara-cpp-control 2.1+1.1+deb12-1`), where the repo's original `images/ipc1/xentara-*.rpm` blobs were **2.0.11**. `images/ipc1/ContainerfileXentara` now installs from this folder's `output/`, so the repo has moved to 2.1 — if anything in `workloads/xentara/model.json` or the `MotorSequencer` C++ Control plugin (both written against 2.0.11, including the note that 2.0.11 predates the web Inspector) misbehaves, check the 2.0→2.1 changelog at [docs.xentara.io](https://docs.xentara.io) first.

**Two Debian system libraries the conversion can't provide an RPM for:** `libmodbus5` (needed by `xentara-modbus-driver`) and `libmosquitto1` (needed by `xentara-mqtt-client`) are real third-party libraries, not Xentara packages, and aren't in Xentara's own APT repo either — `fetch-and-convert.sh` prints them as dropped dependencies rather than silently ignoring them. **Resolved**: the RHEL/EPEL packages `libmodbus` and `mosquitto` provide compatible libraries, and `images/ipc1/ContainerfileXentara` installs them (`dnf -y install libmodbus mosquitto`) before the Xentara RPMs. (`adduser` and `libc-bin` are also flagged by the script, but those are trivial base-OS packages already present on any RHEL system.)

**The alien-converted RPMs ship their libraries under the Debian multiarch path** (`/usr/lib/x86_64-linux-gnu/`), which isn't on RHEL's default dynamic linker search path — without a fix, `xentara` fails at startup with `error while loading shared libraries: libxentara-plugin.so.2.1: cannot open shared object file`. `images/ipc1/ContainerfileXentara` fixes this with an `/etc/ld.so.conf.d/xentara-debian-multiarch.conf` + `ldconfig` step after installing the RPMs. If you hit this error on an already-running host (rather than at image-build time), the equivalent live fix is:
```bash
echo "/usr/lib/x86_64-linux-gnu" | sudo tee /etc/ld.so.conf.d/xentara-debian-multiarch.conf
sudo ldconfig
```

## Why this doesn't just run embedded ocean's own installer

embedded ocean publishes an interactive RPM-distro installer (`xentara-installer-rpm.sh` in [lucamaf/xentara-tutorial](https://github.com/lucamaf/xentara-tutorial)) that does the same download/verify/convert, but then prompts for which skills to install and finishes with `sudo dnf install` run live on the machine, plus host setup (creates the `realtime` group, sets up the Debian multiarch library path, reloads udev/systemd). That's the right tool for installing Xentara on a regular, mutable RPM-based host. IPC1 isn't one — it's RHEL in image mode, so "installing" Xentara means baking RPMs into `images/ipc1/ContainerfileXentara` at build time, not running an installer against a live filesystem. `fetch-and-convert.sh` is the download-and-convert half of that script, trimmed to a fixed package list and stopped right before the install step, so it only ever produces `.rpm` files for the Containerfile to `COPY` in.
