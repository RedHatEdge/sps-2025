# Xentara (Modbus control alternative)

A second control path for the marketing demo stand's Level 0/1 field devices (buttons, traffic light, servo motor), built on [Xentara](https://www.xentara.io/) instead of CODESYS, and talking Modbus/TCP instead of EtherNet/IP. **Runs on IPC1** (`control1-rt.sps2025`, built from `images/ipc1/`) — CODESYS runs separately on **IPC2**; the two are independent implementations of a similar demo logic, for comparison.

This folder holds the **PLC-logic side only** — the Xentara model and the control plugin source. The **image-build side** (Containerfiles, kickstart config, licence, RPMs — everything that actually produces IPC1's bootc image) lives in [images/ipc1/](../../images/ipc1/), alongside IPC1's base RT image build. Keep that split in mind when changing things: a `model.json`/`control/` change only needs the plugin rebuilt and the file copied in (see [Deploying](#deploying)); a Containerfile/RPM/licence change needs a full image rebuild from `images/ipc1/`.

## What's in this folder

| File/dir | Role |
|---|---|
| `model.json` | The Xentara model: Modbus I/O mapping for the two groov RIO units and the TSM23 servo, plus the `@Skill.CPP.Control` wiring for the sequencing logic below |
| `control/` | Source for the `MotorSequencer` C++ Control plugin (the actual start/stop/step logic — `model.json` alone can't express branching, see [Build the control plugin](#build-the-control-plugin)) |
| `1678_Modbus_TCP_Protocol_Guide.pdf` | Opto 22's own Modbus/TCP memory-map reference for the groov RIO units |
| `Host-Command-Reference_920-0002W_0.pdf` | Applied Motion's Modbus register map / SCL opcode reference for the TSM23 servo (also in `workloads/ETH-IP-StepServoDrive/`) |

### Image-build files, now in `images/ipc1/`

| File/dir | Role |
|---|---|
| `images/ipc1/config.toml` | Bootc image kickstart config (partitioning, hostname `control1-rt.sps2025`, network, `bootc switch` to the built image) |
| `images/ipc1/Containerfile` | Builds the shared RHEL10-realtime bootc base image (tag `ipc-rh10-rt`) |
| `images/ipc1/ContainerfileXentara` | Layered on the base image: installs `libmodbus`/`mosquitto` (the system libraries the converted packages below need), the Xentara runtime RPMs (`xentara`, `xentara-modbus-driver`, `xentara-mqtt-client`, `xentara-cpp-control`), and fixes up the dynamic linker path for their Debian-multiarch library layout |
| `images/ipc1/ContainerfileXentaraLicence` | Layered on top of that: copies in `licence.json` |
| `images/ipc1/licence.json` | Xentara license, already includes the `CPP` (C++ Control), `Modbus`, `MQTT`, `OPCUAServer`, `CoE`, `InfluxDB`, `ONNX`, `TimingMeasurement` skills |
| `images/ipc1/xentara-*.rpm` | The Xentara runtime packages — **alien-converted from Debian packages** (see `images/ipc1/xentara-deb-conversion/`); these ship the engine that *loads* a control plugin, not the SDK needed to *build* one |
| `images/ipc1/realtime-group*`, `images/ipc1/rt-*-tuning*` | Same first-boot realtime-tuning pattern used by the rest of `images/ipc1/` |
| `images/ipc1/xentara-deb-conversion/` | Tool that regenerates the `xentara-*.rpm` files above from embedded ocean's APT repo (download, verify, `alien`-convert in a container). The repo has moved to Xentara **2.1** this way — see its own README for what that took (the `libmodbus`/`mosquitto` deps and the Debian-multiarch library path fix, both now in `ContainerfileXentara`) |

## Hardware mapping

| Xentara device | IP | Real hardware | Confidence |
|---|---|---|---|
| `I/O Terminal 1` | `192.168.100.11:8502` | Opto22 groov RIO1 — buttons + LEDs | Coils 513-515 (LEDs), discrete inputs 516-518 (buttons) |
| `I/O Terminal 2` | `192.168.100.12:8502` | Opto22 groov RIO2 — traffic/stack light + toggles | Coils 512-514 (Red/Yellow/Green Stacklight), discrete inputs 516-517 (Toggle 1/2) — not the same base addresses as RIO1, see Caveat 1 |
| `TSM23 Servo Drive` | `192.168.100.13:502` | Applied Motion TSM23XIP-XD step-servo | Register map below — drive must be in Modbus/TCP mode, see Caveat 2 |

### Caveat 1: groov RIO address numbering is per-unit, not shared across units

Opto 22's own Modbus/TCP Protocol Guide (`1678_Modbus_TCP_Protocol_Guide.pdf`, Chapter 4) is explicit that coil/input numbering isn't a fixed formula — it depends on how many channels are configured as which type, in what order, on *that specific unit*. RIO1 and RIO2 in `model.json` do **not** share the same base addresses, even though they're the same hardware family (see `CLAUDE.md`'s gotchas for the debugging history behind this). RIO2 has no analog/potentiometer channel declared in `model.json` — that channel has never been configured for Modbus access on this unit (groov RIO channels need explicit per-channel Modbus configuration, via groov Manage/PAC Control/a config sequence, before they respond at any address); configure it on RIO2's own groov Manage UI (`https://192.168.100.12`) first if you want it back.

### Caveat 2: the servo drive must be switched to Modbus/TCP mode

Confirmed from `TSM23XB-IP-Hardware-Manual-920-0155B.pdf` (p.3-4) and `Host-Command-Reference_920-0002W_0.pdf` (p.390-391): the TSM23X-IP series supports **both** EtherNet/IP and Modbus/TCP, but the drive must be reconfigured (via Step-Servo Quick Tuner) and rebooted to switch between them — they are not simultaneous. The drive is currently running EtherNet/IP for the CODESYS vPLC (see `CODESYS-Workflow.md`), so the servo half of this workload cannot talk to it yet. **Running this Xentara setup against the real servo means it can't also be running the CODESYS demo at the same time**, until/unless the drive is switched back — see `CLAUDE.md`'s gotchas for what that looks like on the wire while the drive is still in EtherNet/IP mode.

### Register map used for the servo (holding/input registers, 0-indexed from each type's base — manual's `4xxxx` numbers are 1-indexed)

| Xentara register | Manual register | Purpose |
|---|---|---|
| `Alarm Code` (address 0) | 40001 | Fault/alarm bitmask |
| `Status Code` (address 1) | 40002 | Bit `0x0010`=Moving, `0x0008`=In Position, `0x0004`/`0x0200`=Fault/Alarm |
| `Acceleration` (address 27) | 40028 | 10 RPM/sec units |
| `Deceleration` (address 28) | 40029 | 10 RPM/sec units |
| `Velocity` (address 29) | 40030 | 0.25 RPM units |
| `Distance` (address 30, 32-bit) | 40031-32 | Relative move distance, steps |
| `Command Opcode` (address 124) | 40125 | SCL opcode — `0x66` (FL, relative move), `0xE1` (SK, stop) used here |

90° = 5000 steps, reusing the CODESYS project's already-established `StepsPerRotation := 20000.0` (see `CODESYS-Workflow.md` §7) — `20000 / 4`.

## The control logic

`control/src/MotorSequencer.cpp` implements a 3-state machine (`Standby` / `Moving` / `Pausing`):

- **Green button (rising edge)**: writes Accel/Decel/Velocity/Distance, sends the `FL` opcode (relative move), enters `Moving`.
- **While `Moving`**: polls `Status Code`'s Moving bit; once it clears, enters `Pausing`.
- **While `Pausing`**: waits `pauseSeconds` (default 2s, via `RunContext::scheduledTimestamp()`, not wall-clock), then re-issues the move.
- **Red button (rising edge), or a fault/alarm bit from the drive**: always wins regardless of state — sends the `SK` (stop) opcode and returns to `Standby`.
- **Lights**: Green button LED + Green light on while running; Red button LED + Red light on while stopped — mirrors button state onto the traffic light, as asked.

The accel/decel/velocity/distance/pause values are overridable from `model.json`'s `parameters` block (`accelValue`, `decelValue`, `velocityValue`, `distanceSteps`, `pauseSeconds`) without recompiling, the same role the `Par_*` variables play in the CODESYS `MOTOR` POU.

## Build the control plugin

Plain `model.json` (Modbus + Timer + Pipeline) has no branching/comparison primitive — the C++ Control skill (`xentara-cpp-control`) is the only way to get real start/stop/timed-repeat logic. That skill's *runtime* is in the `xentara-cpp-control` rpm already installed by `images/ipc1/ContainerfileXentara`, but the *SDK* (headers + CMake package) to build a plugin against isn't — and Xentara only documents a Debian build environment, not RHEL/RPM.

The verified-working way to build it, from this directory, using Xentara's own build container:

```bash
podman pull docker.io/xentara/xentara-build

cd control
podman run --rm --userns=keep-id -v "$(pwd)":/work:Z -w /work \
  docker.io/xentara/xentara-build bash -c '
    cmake -S . -B build -G Ninja
    cmake --build build
  '
```

`--userns=keep-id` matters under rootless podman — without it, the container (running as uid 1000 inside) can't write to the bind-mounted `build/` directory on a RHEL host. This produces `control/build/libmotor-sequencer-control.so`; the `build/` directory itself is scratch output and shouldn't be committed.

## Deploying

`model.json`'s `controlPath` is `"control/libmotor-sequencer-control.so"` — a relative path resolved against Xentara's standard config directories (`/etc/xdg/xentara/` system-wide). So the built `.so` needs to end up at:

```
/etc/xdg/xentara/control/libmotor-sequencer-control.so
```

alongside `model.json` at `/etc/xdg/xentara/model.json`. `images/ipc1/ContainerfileXentaraLicence` has the lines for copying `model.json` in, but they're currently **commented out** (model deployment is manual for now) — when you uncomment them, remember that Containerfile lives in `images/ipc1/`, one directory up from this folder, so its `COPY model.json ...` line needs either a build context at the repo root with the full `workloads/xentara/...` source path, or a copy of `model.json` staged into `images/ipc1/` before building. The same applies to the plugin itself: build it manually as above, then add a `COPY workloads/xentara/control/build/libmotor-sequencer-control.so /etc/xdg/xentara/control/` step (or copy it onto a running host directly) before deploying — building the plugin isn't wired into any Containerfile yet.

## Inspector

Xentara 2.1 ships a web-based Inspector for watching the live model — data-point values, pipeline/track execution, etc. — in a browser. It runs as a separate container on IPC1, deployed as a rootless Podman Quadlet at `~admin/.config/containers/systemd/xentara-inspector.container`:

```ini
[Unit]
After=xentara@admin.service

[Container]
Image=docker.io/xentara/xentara-inspector:1.0
PublishPort=8090:8080

[Service]
Restart=always

[Install]
WantedBy=default.target
```

This is a **user** quadlet (under `admin`'s systemd user instance, not `/etc/containers/systemd`), managed via `systemctl --user` (e.g. `systemctl --user status xentara-inspector.service`), not `systemctl`. Reach it at `http://control1-rt.sps2025:8090` (or `http://192.168.100.216:8090`). The `xentara` engine itself listens on `*:19670` (confirmed via `ss -tlnp` — this isn't declared anywhere in `model.json`; Xentara 2.1 appears to open it by default) for the Inspector/RPC protocol the browser UI actually talks to; the container at `:8090` just serves the static Inspector web app via nginx. Nothing in this repo builds or configures that `:19670` listener — if it ever needs to be disabled, pinned to localhost, or secured, that'll need to be found in Xentara's own 2.1 docs, not this quadlet.

To make this survive a reinstall, it'd need to be added to the repo — e.g. copied under `images/ipc1/` and installed via a Containerfile `COPY` into `/etc/containers/systemd/` for a system-wide quadlet instead (see [Known open items](#known-open-items)).

## Known open items

- `xentara@admin.service` runs live on IPC1 against the real devices, but `/etc/xdg/xentara/model.json` on that host is kept in sync with this folder manually — redeploy + restart the service after changing `model.json` here.
- The servo drive needs to be switched into Modbus/TCP mode via Step-Servo Quick Tuner before the servo half of this workload does anything against real hardware (see Caveat 2) — and doing so takes it out of EtherNet/IP mode, so the CODESYS vPLC can't drive it at the same time.
- The plugin compiles cleanly against the real SDK and loads under the live service, but the servo-dependent half of its logic (issuing moves, the `Moving`-bit completion check) has **not** been exercised against the real drive yet, since the servo isn't reachable over Modbus until Caveat 2 above is resolved.
- Deploying `model.json` and the built plugin isn't wired into any Containerfile yet — `images/ipc1/ContainerfileXentaraLicence`'s `model.json`-copying lines are currently commented out; see [Deploying](#deploying) for the build-context caveat to handle when wiring them back up.
- The Inspector Quadlet (see above) isn't tracked in this repo yet — it only exists live on IPC1.
