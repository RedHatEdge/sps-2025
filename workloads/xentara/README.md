# Xentara (Modbus control alternative)

A second control path for the marketing demo stand's Level 0/1 field devices (buttons, traffic light, servo motor), built on [Xentara](https://www.xentara.io/) instead of CODESYS, and talking Modbus/TCP instead of EtherNet/IP. **Runs on IPC1** (`control1-rt.sps2025`, built from `images/ipc1/`) — CODESYS runs separately on **IPC2**. This runs alongside (not instead of, except where noted below) the CODESYS vPLC setup documented in [workloads/Codesys/CODESYS-Workflow.md](../Codesys/CODESYS-Workflow.md) — the two are independent implementations of a similar demo logic, for comparison.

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
| `images/ipc1/Containerfile.base` | Builds the RHEL10-realtime bootc base image and installs the Xentara runtime RPMs (`xentara`, `xentara-modbus-driver`, `xentara-mqtt-client`, `xentara-cpp-control`) |
| `images/ipc1/Containerfile.model_license` | Layers `model.json` (→ `/etc/xdg/xentara/model.json`) and `licence.json` (→ `/usr/local/share/xentara/licence/licence.json`) onto the base image |
| `images/ipc1/licence.json` | Xentara license, already includes the `CPP` (C++ Control), `Modbus`, `MQTT`, `OPCUAServer`, `CoE`, `InfluxDB`, `ONNX`, `TimingMeasurement` skills |
| `images/ipc1/xentara-*.rpm` | The Xentara runtime packages — **alien-converted from Debian packages** (see note in `Containerfile.base`); these ship the engine that *loads* a control plugin, not the SDK needed to *build* one |
| `images/ipc1/realtime-group*`, `images/ipc1/rt-*-tuning*` | Same first-boot realtime-tuning pattern used by the rest of `images/ipc1/` |
| `images/ipc1/xentara-deb-conversion/` | Tool that regenerates the `xentara-*.rpm` files above from embedded ocean's APT repo (download, verify, `alien`-convert in a container) — see its own README before updating the RPMs, since upstream has already moved past the 2.0.11 this setup was built against |

`images/ipc1/` also has its own `Containerfile` and `ContainerfileXentara` from before this reorg — there's current overlap/duplication between those and `Containerfile.base`/`Containerfile.model_license` that the repo owner is aware of and cleaning up separately; don't take this README's file list as the final word on which Containerfile is authoritative.

## Hardware mapping

| Xentara device | IP | Real hardware | Confidence |
|---|---|---|---|
| `I/O Terminal 1` | `192.168.100.11:8502` | Opto22 groov RIO1 — buttons + LEDs | **High** — addresses (coils 513-515, discrete inputs 516-518) were already configured/tested before this was touched |
| `I/O Terminal 2` | `192.168.100.12:8502` | Opto22 groov RIO2 — traffic/stack light + toggles + potentiometer | **Unverified placeholder** — see caveat below |
| `TSM23 Servo Drive` | `192.168.100.13:502` | Applied Motion TSM23XIP-XD step-servo | **Documented, but drive must be in Modbus/TCP mode** — see caveat below |

### Caveat 1: `I/O Terminal 2` addresses are a guess, not a measurement

RIO1's coil/input addresses (513+) were real, tested values already in `model.json` before this work. I mirrored that same numbering for RIO2 on the assumption it was configured the same way, but Opto 22's own Modbus/TCP Protocol Guide (`1678_Modbus_TCP_Protocol_Guide.pdf`, Chapter 4) makes clear this isn't a fixed formula — each unit's coil/input numbering depends on how many channels are configured as which type, in what order, on *that specific unit*. RIO1 (3 outputs, 3 inputs) and RIO2 (3 outputs, 2 inputs, 1 analog input) don't necessarily land on the same numbers.

**Before trusting the traffic light outputs**, check RIO2's own Modbus/TCP configuration page (its web admin) for the real coil numbers of the Red/Yellow/Green Stacklight channels and the discrete input numbers for Toggle 1/2, and update `model.json` accordingly.

### Caveat 2: the servo drive must be switched to Modbus/TCP mode

Confirmed from `TSM23XB-IP-Hardware-Manual-920-0155B.pdf` (p.3-4) and `Host-Command-Reference_920-0002W_0.pdf` (p.390-391): the TSM23X-IP series supports **both** EtherNet/IP and Modbus/TCP, but the drive must be reconfigured (via Step-Servo Quick Tuner) and rebooted to switch between them — they are not simultaneous. The drive is currently running EtherNet/IP for the CODESYS vPLC (see `CODESYS-Workflow.md`). **Running this Xentara setup against the real servo means it can't also be running the CODESYS demo at the same time**, until/unless the drive is switched back.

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

Plain `model.json` (Modbus + Timer + Pipeline) has no branching/comparison primitive — the C++ Control skill (`xentara-cpp-control`) is the only way to get real start/stop/timed-repeat logic. That skill's *runtime* is in the `xentara-cpp-control` rpm already installed by `images/ipc1/Containerfile.base`, but the *SDK* (headers + CMake package) to build a plugin against isn't — and Xentara only documents a Debian build environment, not RHEL/RPM.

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

alongside `model.json` at `/etc/xdg/xentara/model.json` (already handled by `images/ipc1/Containerfile.model_license`, which copies `model.json` from this folder). Building the plugin isn't wired into any Containerfile — for now, build it manually as above and add a `COPY workloads/xentara/control/build/libmotor-sequencer-control.so /etc/xdg/xentara/control/` step to `images/ipc1/Containerfile.model_license` (or copy it onto a running host directly) before deploying. Note the path change: that Containerfile now lives in `images/ipc1/`, one level up from this folder, so a `COPY` there needs the full `workloads/xentara/...` source path (or the build context needs to be the repo root).

## Known open items

- RIO2 ("traffic light") coil/discrete-input addresses need verification against the real device (see Caveat 1).
- The servo drive needs to actually be switched into Modbus/TCP mode via Step-Servo Quick Tuner before this will do anything against real hardware (see Caveat 2) — and doing so takes it out of EtherNet/IP mode, so the CODESYS vPLC can't drive it at the same time.
- The plugin compiles cleanly against the real SDK (verified in this repo's dev environment) but has **not** been run against the live Modbus devices yet — the completion-detection logic (`Moving` bit) in particular should be watched on first real run.
- Building the plugin isn't yet wired into any Containerfile; see [Deploying](#deploying).
- `images/ipc1/Containerfile.model_license`'s `COPY model.json ...` line is left over from when `model.json` lived in the same folder as the Containerfile — now that `model.json` stays in `workloads/xentara/` and the Containerfile moved to `images/ipc1/`, that COPY needs either a build context at the repo root with an updated source path, or a copy of `model.json` staged into `images/ipc1/` before building. (`licence.json` is unaffected — it moved to `images/ipc1/` along with the Containerfile.) Left for the repo owner to fix alongside the `Containerfile`/`ContainerfileXentara` duplication cleanup already in progress.
