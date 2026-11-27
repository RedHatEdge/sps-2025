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

## Current state

The repo runs Xentara **2.1** (`images/ipc1/ContainerfileXentara` installs from this folder's `output/`). Two things downstream of the conversion that aren't handled by this script itself, both already resolved in `ContainerfileXentara`:
- `fetch-and-convert.sh` flags `libmodbus5` and `libmosquitto1` (needed by `xentara-modbus-driver`/`xentara-mqtt-client`) as dropped dependencies it can't provide an RPM for — they're real third-party libraries, not in Xentara's own APT repo. `ContainerfileXentara` installs the RHEL/EPEL equivalents (`libmodbus`, `mosquitto`) before the Xentara RPMs. (`adduser`/`libc-bin` are also flagged but are trivial base-OS packages, not a real gap.)
- The converted RPMs ship their libraries under the Debian multiarch path `/usr/lib/x86_64-linux-gnu/`, which isn't on RHEL's default dynamic linker search path. `ContainerfileXentara` fixes this with an `/etc/ld.so.conf.d/xentara-debian-multiarch.conf` + `ldconfig` step after installing the RPMs; the equivalent live-host fix is `echo "/usr/lib/x86_64-linux-gnu" | sudo tee /etc/ld.so.conf.d/xentara-debian-multiarch.conf && sudo ldconfig`.

See `CLAUDE.md`'s gotchas for the history behind both of these (and the 2.0.11→2.1 version jump this conversion caused).

## Why this doesn't just run embedded ocean's own installer

embedded ocean publishes an interactive RPM-distro installer (`xentara-installer-rpm.sh` in [lucamaf/xentara-tutorial](https://github.com/lucamaf/xentara-tutorial)) that does the same download/verify/convert, but then prompts for which skills to install and finishes with `sudo dnf install` run live on the machine, plus host setup (creates the `realtime` group, sets up the Debian multiarch library path, reloads udev/systemd). That's the right tool for installing Xentara on a regular, mutable RPM-based host. IPC1 isn't one — it's RHEL in image mode, so "installing" Xentara means baking RPMs into `images/ipc1/ContainerfileXentara` at build time, not running an installer against a live filesystem. `fetch-and-convert.sh` is the download-and-convert half of that script, trimmed to a fixed package list and stopped right before the install step, so it only ever produces `.rpm` files for the Containerfile to `COPY` in.
