# Xentara (Modbus control alternative)

A second control path for the marketing demo stand's Level 0/1 field devices (buttons, traffic light, servo motor), built on [Xentara](https://www.xentara.io/) instead of CODESYS, and talking Modbus/TCP instead of EtherNet/IP. **Runs on IPC1** (`control1-rt.sps2025`, built from `images/ipc1/`) — CODESYS runs separately on **IPC2**; the two are independent implementations of a similar demo logic, for comparison.

This folder holds the **PLC-logic side only** — the Xentara model and the control plugin source. The **image-build side** (Containerfiles, kickstart config, licence, RPMs — everything that actually produces IPC1's bootc image) lives in [images/ipc1/](../../images/ipc1/), alongside IPC1's base RT image build. Keep that split in mind when changing things: a `model.json`/`control/` change only needs the plugin rebuilt and the file copied in (see [Deploying](#deploying)); a Containerfile/RPM/licence change needs a full image rebuild from `images/ipc1/`.

## System overview

Everything that actually talks to each other at runtime. The control logic itself is a simple 3-state machine (see [The control logic](#the-control-logic)):

```mermaid
flowchart LR
  Button["Physical buttons<br/>on the stand"]
  Publisher["mosquitto_pub /<br/>MQTT client"]
  Browser["Operator's browser"]

  subgraph IPC1["IPC1 — control1-rt.sps2025"]
    direction TB
    Xentara["xentara engine<br/>(xentara@admin.service)<br/>model.json + MotorSequencer.so"]
    Mosquitto["Mosquitto broker<br/>container — :1883 / :9001"]
    Inspector["Inspector<br/>container — :8090"]
  end

  subgraph Field["Field devices — 192.168.100.0/24"]
    RIO1["RIO1 — :8502<br/>buttons, LEDs"]
    RIO2["RIO2 — :8502<br/>stacklight, toggles"]
    Servo["TSM23 servo — :502"]
  end

  Button --> RIO1
  RIO1 <-->|Modbus/TCP poll + write| Xentara
  RIO2 <-->|Modbus/TCP poll + write| Xentara
  Servo <-->|Modbus/TCP poll + write| Xentara

  Publisher -->|publish xentara/motor/control| Mosquitto
  Mosquitto -->|subscribe| Xentara

  Browser -->|HTTP :8090, static UI| Inspector
  Browser -.->|RPC :19670, direct| Xentara

  classDef engine fill:#e3f2fd,stroke:#0288d1;
  classDef container fill:#fff3e0,stroke:#fb8c00;
  classDef field fill:#f3e5f5,stroke:#6a1b9a;
  class Xentara engine;
  class Mosquitto,Inspector container;
  class RIO1,RIO2,Servo field;
```

A few things this makes explicit that are easy to miss reading the files alone:
- `MotorSequencer` isn't a separate process — it's a `.so` loaded *into* the `xentara` engine (the `@Skill.CPP.Control` element), so there's no network hop between the two, just a function call once per 100ms cycle.
- The Inspector container only serves the static browser UI on `:8090` — once loaded, that UI talks **directly** to `xentara`'s own RPC port (`:19670`) from the browser, not through the container. Blocking `:19670` at a firewall would break the Inspector even with `:8090` reachable.
- The Mosquitto broker is `xentara`'s *client* (the engine connects out to `127.0.0.1:1883`), not the other way around — `xentara` never listens for MQTT connections itself.


## What's in this folder

| File/dir | Role |
|---|---|
| `model.json` | The Xentara model: Modbus I/O mapping for the two groov RIO units and the TSM23 servo, plus the `@Skill.CPP.Control` wiring for the sequencing logic below |
| `control/` | Source for the `MotorSequencer` C++ Control plugin (the actual start/stop/step logic — `model.json` alone can't express branching, see [Build the control plugin](#build-the-control-plugin)) |
| `containers/` | Podman Quadlets for IPC1-local containers this workload depends on, not baked into the bootc image: the local MQTT broker and the Inspector — see [MQTT remote control](#mqtt-remote-control) and [Inspector](#inspector) |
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
| `I/O Terminal 1` | `192.168.100.11:8502` | Opto22 groov RIO1 — buttons + LEDs | Coils 512-514 (Red/Green/Blue Button LED), discrete inputs 516-518 (buttons) |
| `I/O Terminal 2` | `192.168.100.12:8502` | Opto22 groov RIO2 — traffic/stack light + toggles | Coils 512-514 (Red/Yellow/Green Stacklight), discrete inputs 516-517 (Toggle 1/2) |
| `TSM23 Servo Drive` | `192.168.100.13:502` | Applied Motion TSM23XIP-XD step-servo | Register map below — drive is currently in Modbus/TCP mode, see Caveat 2 |

### Caveat 1: groov RIO address numbering is per-unit, not shared across units

Opto 22's own Modbus/TCP Protocol Guide (`1678_Modbus_TCP_Protocol_Guide.pdf`, Chapter 4) is explicit that coil/input numbering isn't a fixed formula — it depends on how many channels are configured as which type, in what order, on *that specific unit*, so don't assume a working address from one groov RIO unit carries over to another without checking (see `CLAUDE.md`'s gotchas for the debugging history behind this). RIO2 has no analog/potentiometer channel declared in `model.json` — that channel has never been configured for Modbus access on this unit (groov RIO channels need explicit per-channel Modbus configuration, via groov Manage/PAC Control/a config sequence, before they respond at any address); configure it on RIO2's own groov Manage UI (`https://192.168.100.12`) first if you want it back.

### Caveat 2: the servo drive can only be in one mode at a time — it's currently set up for this workload, not CODESYS

Confirmed from `TSM23XB-IP-Hardware-Manual-920-0155B.pdf` (p.3-4) and `Host-Command-Reference_920-0002W_0.pdf` (p.390-391): the TSM23X-IP series supports **both** EtherNet/IP and Modbus/TCP, but the drive must be reconfigured (via Step-Servo Quick Tuner) and rebooted to switch between them — they are not simultaneous. **The drive is currently in Modbus/TCP mode for this workload** — the CODESYS vPLC (see `CODESYS-Workflow.md`) cannot drive the real servo until someone switches it back (Quick Tuner + reboot) and takes it away from Xentara in turn. Check with whoever needs the servo before switching it either direction; see `CLAUDE.md`'s gotchas for the debugging history behind getting Modbus/TCP mode actually working.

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
- **Red button (rising edge), or a fault/alarm bit from the drive held for 3 consecutive 100ms cycles**: always wins regardless of state — sends the `SK` (stop) opcode and returns to `Standby`. The fault check is debounced (not acted on until it's seen 3 cycles in a row) — see "Tuning" below for why.
- **Lights**: Green button LED + Green light on while running; Red button LED + Red light on while stopped — mirrors button state onto the traffic light, as asked.
- **MQTT `"start"`/`"stop"`** (see [MQTT remote control](#mqtt-remote-control)): treated exactly like a Green/Red button press — both sources are OR'd together, so the physical buttons keep working alongside MQTT.
- **Diagnostics**: whenever a debounced fault actually triggers a stop, the `Status`/`Alarm Code` values at that moment are latched into two plain registers, `Last Fault Status`/`Last Fault Alarm` — check these via the Inspector after an unexplained stop instead of guessing, since the drive's own live registers will have moved on by the time anyone looks.

### Tuning

`accelValue`/`decelValue` (10 RPM/sec units) are currently **2** (20 RPM/sec) in `model.json`'s `Control` parameters, the plugin's own hardcoded default is 50 (500 RPM/sec), which caused visible oscillation when stopping. CODESYS's own tuned value for the same servo (`CODESYS-Workflow.md`, `Par_AccelDeccel = 0.4 rev/sec²`) works out to ~24 RPM/sec or 2 (20 RPM/sec) is close to that, erring slightly gentler. Re-tune via these two `parameters` keys, not by editing the plugin's defaults, if it still oscillates or feels too slow.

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

alongside `model.json` at `/etc/xdg/xentara/model.json`. `images/ipc1/ContainerfileXentaraLicence` has the lines for copying `model.json` in, but they're currently **commented out** .

## MQTT remote control

Since the physical buttons aren't always reachable, `model.json` also declares a Xentara MQTT client (the `xentara-mqtt-client` skill) that feeds the exact same start/stop logic:

- **Broker**: a local, unauthenticated Mosquitto instance on IPC1 — see `containers/mosquitto-xentara.container` + `containers/mosquitto-xentara.conf`. Listens on `1883` (plain MQTT/TCP) and `9001` (MQTT over websockets, for a browser-based client), `allow_anonymous true`, no TLS. **Lab-only, by design** — don't expose this beyond the `192.168.100.0/24` network.
- **Topic**: `xentara/motor/control`, single shared topic for both commands — mirrors the CODESYS side's own MQTT pattern (`plc_application/control`, see `CODESYS-Workflow.md`'s "MQTT variables and others") rather than inventing a different convention. This is a **separate, new broker**, not the one CODESYS/the defect-detector use — deliberately, so the two control paths don't share a command channel.
- **Payloads**: `"start"` / `"stop"`, published as **valid JSON string literals** — i.e. the raw MQTT payload bytes must include the quote characters, `"start"` not `start`. Xentara's MQTT skill requires RFC 8259-compliant JSON on every message; a bare unquoted string isn't valid JSON and gets rejected.
- **Wiring**: `model.json`'s `@Skill.MQTT.Client` ("Local MQTT") has one `@Skill.MQTT.Command` child subscribed to that topic, writing into a plain software `@Skill.SignalFlow.Register` ("MQTT Motor Command", a string, core-engine feature — no extra skill license needed). `MotorSequencer` reads that register and treats a **value change** to `"start"`/`"stop"` as a trigger, OR'd with the physical button edges (see [The control logic](#the-control-logic)). This is change detection, not a true "new message" flag — sending the same command twice in a row with nothing different in between won't re-trigger, the same way holding a physical button down doesn't re-trigger either.

Test it with `mosquitto_pub` from any machine on the lab network:
```bash
mosquitto_pub -h 192.168.100.216 -t xentara/motor/control -m '"start"'
mosquitto_pub -h 192.168.100.216 -t xentara/motor/control -m '"stop"'
```

## Inspector

Xentara 2.1 ships a web-based Inspector for watching the live model — data-point values, pipeline/track execution, etc. — in a browser. It runs as a separate container on IPC1, deployed as a system-level Podman Quadlet: `containers/xentara-inspector.container` (tracked here; deployed live at `/etc/containers/systemd/xentara-inspector.container`).

This is a **system-level** quadlet, at `/etc/containers/systemd/xentara-inspector.container`, managed via plain `systemctl` (e.g. `sudo systemctl status xentara-inspector.service`). Reach it at `http://control1-rt.sps2025:8090` (or `http://192.168.100.216:8090`). The `xentara` engine itself listens on `*:19670` (confirmed via `ss -tlnp` — this isn't declared anywhere in `model.json`; Xentara 2.1 appears to open it by default) for the Inspector/RPC protocol the browser UI actually talks to; the container at `:8090` just serves the static Inspector web app via nginx. Nothing in this repo builds or configures that `:19670` listener — if it ever needs to be disabled, pinned to localhost, or secured, that'll need to be found in Xentara's own 2.1 docs, not this quadlet.

## Deploying `containers/`

Both Quadlets in `containers/` are **system-level** (`/etc/containers/systemd/`), deployed by hand for now (see [Known open items](#known-open-items) for the plan to move this to FlightCtl instead):
```bash
# on IPC1 - copy both containers/*.container and mosquitto-xentara.conf into the same directory
sudo cp containers/*.container containers/mosquitto-xentara.conf /etc/containers/systemd/
sudo systemctl daemon-reload
sudo systemctl enable --now mosquitto-xentara.service xentara-inspector.service
```
`mosquitto-xentara.container`'s `Volume=` is an absolute path, `/etc/containers/systemd/mosquitto-xentara.conf` — it has to be, since a system-level quadlet has no `User=` and can't use the `%h` (home directory) specifier; that specifier gets passed through unresolved into `ExecStart` instead of causing an error, so the symptom is a service that stays inactive with no journal entries at all, not a visible failure. Keep the `.conf` file next to the `.container` file if you ever move either.

## Known open items

- `xentara@admin.service` runs live on IPC1 against the real devices, but `/etc/xdg/xentara/model.json` on that host is kept in sync with this folder manually — redeploy + restart the service after changing `model.json` here.
- The servo is now reachable over Modbus/TCP (see Caveat 2), but `xentara`'s journal still shows occasional (not continuous) Modbus errors against it — worth monitoring rather than assuming it's fully resolved.
- The plugin compiles cleanly against the real SDK and loads under the live service; the servo-dependent half of its logic (issuing moves, the `Moving`-bit completion check) can now be exercised against the real drive, but hasn't been confirmed working end-to-end yet.
- Deploying `model.json` and the built plugin isn't wired into any Containerfile yet — `images/ipc1/ContainerfileXentaraLicence`'s `model.json`-copying lines are currently commented out; see [Deploying](#deploying) for the build-context caveat to handle when wiring them back up.
- `containers/`'s Quadlets are deployed by hand today; the plan is to move this to **FlightCtl**-managed deployment instead (IPC1's `images/ipc1/Containerfile` already installs `flightctl-agent`/`flightctl-cli`, currently with enrollment commented out) — not done yet.
- The MQTT command register is change-detected, not edge-detected on message arrival (see [MQTT remote control](#mqtt-remote-control)) — fine for this demo, but worth knowing if it ever needs to tolerate repeated identical commands.
- The gentler `accelValue`/`decelValue` (see "Tuning" above) are confirmed working on the real hardware — no oscillation, no more unexplained stops. The fault debounce and `Last Fault Status`/`Last Fault Alarm` registers are still in place as a safety net, but haven't themselves been exercised against a real fault since the actual cause turned out to be the acceleration, not a corrupted read.
