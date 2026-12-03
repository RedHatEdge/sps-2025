# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Setup/automation for a physical Red Hat edge-manufacturing demo stand (SPS 2025, Munich/Singapore lab): bootc Containerfiles for the edge hosts, Kubernetes/Kustomize manifests deployed via GitOps, Ansible playbooks, and the CODESYS PLC project that drives the physical stand. It is infrastructure-as-code for a lab, not an application with its own build/test suite — there is no app-level lint/test command; "correctness" here means "does the manifest/Containerfile/playbook do what the docs say," checked by reading the YAML/Containerfiles and cross-referencing the markdown docs below, not by running a test runner.

**Read these first, in this order, before making non-trivial changes:**
- [README.md](README.md) — setup steps, per-device/per-workload instructions, access info
- [HOW_IT_WORKS.md](HOW_IT_WORKS.md) — IPC4 image → MicroShift → Gitea/GitOps → ACP end-to-end flow
- [SNO-GitOps-Workflow.md](SNO-GitOps-Workflow.md) — ArgoCD Application / umbrella-chart mechanics on ACP
- [Troubleshoot-July2026.md](Troubleshoot-July2026.md) — incident history/root causes (IPC4/IPC3/ACP)
- [workloads/Codesys/CODESYS-Workflow.md](workloads/Codesys/CODESYS-Workflow.md) — the PLC logic itself (Purdue L0/L1)

## Physical / logical topology

```mermaid
flowchart LR
  subgraph Control
    ACP[ACP — Single Node OpenShift]
  end
  subgraph Edge
    IPC4[IPC4 — MicroShift bootc<br/>DHCP/DNS/NTP, Gitea, oc-mirror, agent-ISO gen]
    IPC3[IPC3 — RHEL bastion<br/>RDP/Firefox/oc/kubeconfig access]
    IPC1[IPC1 — control1-rt.sps2025<br/>RHEL10 RT + Xentara, Modbus/TCP]
    IPC2[IPC2 — control2-rt.sps2025<br/>RHEL10 RT + CODESYS vPLC container]
    Jetson[NVIDIA Jetson — defect-detector]
  end
  subgraph Field["Level 0 field devices — 192.168.100.0/24"]
    RIO1[Opto22 groov RIO 1<br/>buttons/LEDs/relay]
    RIO2[Opto22 groov RIO 2<br/>toggles/pot/stack lights]
    SERVO[Applied Motion TSM23XIP-XD<br/>step-servo]
  end

  ACP ---|management/configs| IPC4
  ACP ---|management/configs| IPC3
  IPC4 ---|mirror/registry/microshift| IPC3
  IPC3 ---|orchestrates/provisions| Jetson
  Jetson ---|MQTT telemetry/results| ACP
  IPC2 -- "EtherNet/IP scanner, eno1" --> RIO1
  IPC2 -- "EtherNet/IP scanner, eno1" --> RIO2
  IPC2 -- "EtherNet/IP scanner, eno1" --> SERVO
  IPC1 -. "Modbus/TCP — alternate path" .-> RIO1
  IPC1 -. "Modbus/TCP — alternate path" .-> RIO2
  IPC1 -. "Modbus/TCP — alternate path" .-> SERVO

  classDef control fill:#e3f2fd,stroke:#0288d1;
  classDef edge fill:#fff3e0,stroke:#fb8c00;
  classDef field fill:#f3e5f5,stroke:#6a1b9a;
  class ACP control;
  class IPC4,IPC3,IPC1,IPC2,Jetson edge;
  class RIO1,RIO2,SERVO field;
```

- **IPC4** runs MicroShift from a bootc image built out of `images/ipc4/`; it provides DHCP/DNS/NTP for the `192.168.100.0/24` lab network, hosts Gitea (the GitOps source of truth) and a local `oc-mirror` registry, and generates/serves the agent ISO used to install ACP.
- **ACP** (Single Node OpenShift) is installed from that agent ISO and bootstraps ArgoCD, pointed at Gitea, which deploys the demo's OpenShift-hosted workloads (MQTT broker, Windows VMs via OpenShift Virtualization, simulated OPC-UA/defect services, GEC Oncite, MES, etc.).
- **IPC1** (`control1-rt.sps2025`, built from `images/ipc1/`) is a RHEL10 realtime bootc host running **Xentara**, talking **Modbus/TCP** to the same field devices IPC2 drives over EtherNet/IP — a second, independent control path (`workloads/xentara/`). The two can't drive the real servo at the same time (see the gotchas below).
- **IPC2** (`control2-rt.sps2025`) is a RHEL10 realtime bootc host running the CODESYS Virtual Control SL soft-PLC as a Podman container — the actual Level-1 controller for the physical stand.
- **IPC3** is the RHEL bastion used to drive/administer everything above (RDP, browser, `oc`/kubeconfig access, Ansible control node for `automate-cycle/`).
- **Jetson** runs the camera-based defect-detector inference app, talking MQTT to both the PLC and ACP-side services.

## Repository layout

```
images/            bootc Containerfiles + MicroShift manifests, one subdir per host image
  ipc1/              shared RHEL10-realtime bootc base (tag ipc-rh10-rt, Containerfile) + Xentara layers
                      (ContainerfileXentara, ContainerfileXentaraLicence, config.toml, licence.json, RPMs)
                      → IPC1's image (xentara-deb-conversion/ regenerates those RPMs from upstream .debs)
  ipc2/              CODESYS/CodeMeter layer on top of ipc1's base → IPC2's image
  ipc3/              (empty — IPC3 is a manually-installed RHEL9 bastion, no image built)
  ipc4/              MicroShift bootc image: Containerfile + per-component manifests
                      (dhcp/, dns/, ntp/, gitea/, gitea-operator/, oc-mirror/, ocp-agent-install/)
  ntp/, run-oc-mirror/  supporting images used by ipc4's manifests
playbooks/         Ansible playbooks for appliance/agent-ISO generation (ACP installer side)
execution-environment/  Containerfile + requirements for an Ansible execution environment
automate-cycle/    Ansible playbooks + systemd timers that power ACP on/off on a schedule (run from IPC3)
scripts/           scripts/create-iso.sh — bakes a bootc image + kickstart into a bootable ISO
kickstarts/        example kickstart file consumed by create-iso.sh
workloads/         everything deployed on top of IPC4/ACP, or run on Jetson/IPC2 — one subdir per workload
physical-layout/   wiring diagrams and electrical drawings for the physical stand (PDF/PNG)
```

### `workloads/` — one subdirectory per workload

| Path | What it is |
|---|---|
| `Codesys/` | The CODESYS project (`.projectarchive`/`.project`/`.xml`, via Git LFS) deployed to IPC2's vPLC, plus [CODESYS-Workflow.md](workloads/Codesys/CODESYS-Workflow.md) documenting the PLC logic and deployment process |
| `gitea/` | Screenshots documenting the Gitea→ArgoCD GitOps wiring (manifests live in `images/ipc4/gitea*`) |
| `mqtt-broker/` | Mosquitto broker manifests, deployed to ACP via ArgoCD |
| `defect-rec-sim/` | Simulated defect-recognition app (random output on an MQTT topic), runs on ACP |
| `defect-detector-jetson/` | YOLO model weights (`models/best-hat.pt` etc., via LFS) and annotated training images for the real camera-based detector that runs on the Jetson (app code lives in the separate `edge-defect-detector` GitHub repo, linked from README) |
| `csr-approver/` | CronJob + RBAC that auto-approves kubelet CSRs |
| `GEC/HelmCharts/`, `GEC/VM/` | German Edge Cloud Oncite: Helm charts, image-mirroring scripts/systemd units, ImageDigest/TagMirrorSet mappings |
| `ETH-IP-IO-Module/`, `ETH-IP-StepServoDrive/` | Manuals/EDS files/discovery tools for the Opto22 groov RIO I/O modules and the Applied Motion step-servo — the Level 0 field devices |
| `SwitchingNetworking/` | Datasheets for the network switches used on the stand |
| `WIN11-VM/`, `FTView-VM/` | OpenShift Virtualization manifests / exported VM image for the Windows VMs hosting CODESYS IDE and FactoryTalk View |
| `xentara/` | A second, Modbus/TCP-based control path for the same field devices CODESYS drives — the PLC-logic side only: Xentara model (`model.json`), the `MotorSequencer` C++ Control plugin (`control/`), and Podman Quadlets for IPC1-local containers this workload needs (`containers/`: a local Mosquitto broker for MQTT start/stop, plus the Inspector). The image-build side (Containerfiles, RPMs, licence) lives in `images/ipc1/` instead — see [workloads/xentara/README.md](workloads/xentara/README.md) for the hardware mapping, build steps, and open caveats. |

## How the pieces fit together (GitOps flow)

1. `podman build images/ipc4/ --tag localhost/ipc4:latest --build-arg-file=build-args.txt` builds the MicroShift bootc image; `scripts/create-iso.sh` turns it + a kickstart into a bootable ISO for IPC4.
2. On boot, MicroShift applies everything under `/etc/microshift/manifests.d/<component>` (copied in from `images/ipc4/<component>/` at build time): DHCP/DNS/NTP, Gitea (+ operator), the `oc-mirror` job, and `ocp-agent-install`.
3. Gitea registers `acp-standard-services-public` (GitHub) as an **hourly pull mirror** with `enable_prune = false` — any local-only branch (e.g. `ipc4-local`, used for lab-specific chart customizations not meant for upstream) survives the sync; anything pushed to `dev`/`main` directly does not.
4. `ocp-agent-install`'s one-shot bootstrap Job creates exactly **one** ArgoCD `Application` (`acp-standard-services`) on ACP once, at install time. Its Helm chart is an app-of-apps: each `values.<key>` (`localStorage`, `virtualization`, `itAutomation`, `pipelines`, `networkInterfaceManagement`) gates whether a corresponding **child** Application gets rendered.
5. Chart **templates** are git-tracked and auto-sync normally. The parent Application's own `spec.source.helm.values` is **not** git-tracked — it only lives live on the cluster and baked into this repo's `images/ipc4/ocp-agent-install/configmap.yaml`. **Changing which services are enabled requires updating both** (live `oc patch` for immediate effect, the repo/IPC4 manifest for the next reinstall) — see [SNO-GitOps-Workflow.md](SNO-GitOps-Workflow.md) for the full mechanics and why this matters.

## Known gotchas worth knowing before touching related files

- **`automate-cycle/sno_on.service` / `sno_off.service` reference `/home/admin/Scripts/...` on IPC3, not this repo's `automate-cycle/` path** — the deployed units and the repo have drifted; update one or the other if you touch the power-cycle automation.
- **`images/ipc4/setup-storage.sh`** was patched (see [Troubleshoot-July2026.md](Troubleshoot-July2026.md)) to stop destructively re-wiping `microshift-storage` on every boot — the fix only takes effect on IPC4's *next* image rebuild, not the live host.
- **Defect-detector model swap** (`workloads/defect-detector-jetson/models/`) is a bind-mount, not baked into the image — replacing the `.pt` file and restarting the container/Quadlet is enough, no rebuild needed.
- Large binaries (`*.projectarchive`, `*.exe`, `*.img.gz`, `*.pt`, `*.jpg`) are tracked via **Git LFS** (`.gitattributes`) — make sure `git lfs` is set up before touching those files.
- **Xentara's `model.json` alone cannot express branching/state-machine logic** (no comparison or conditional primitive in the declarative skills) — real sequencing logic there has to be a C++ Control plugin (`workloads/xentara/control/`). Building one requires Xentara's SDK, which is **only documented for Debian** — the working approach found so far is building inside `docker.io/xentara/xentara-build` (needs `podman run --userns=keep-id` on this rootless-podman RHEL setup, or the bind-mounted build dir isn't writable).
- **`@Skill.CPP.Control`'s `controlPath` resolves against a `control/` subdirectory Xentara adds itself — don't include `control/` in the path.** `workloads/xentara/model.json` originally declared `"controlPath": "control/libmotor-sequencer-control.so"`, which (with the `.so` deployed at `/etc/xdg/xentara/control/libmotor-sequencer-control.so`) doubled up to a non-existent `.../control/control/...` path and showed as a path error in the Inspector's Control section. Fixed 2026-11-27 by dropping the prefix to just `"libmotor-sequencer-control.so"`. Confirmed as the documented, intended behavior (not a quirk of this setup) by checking embedded ocean's own [WagoAlex/wago-xentara-example](https://github.com/WagoAlex/wago-xentara-example) repo, whose `ethercat-kbus-rtt-probe` control README states the same rule explicitly and expects the built `.so` to be copied into the control directory as a bare filename. That example also confirms two other Xentara-wide behaviors worth knowing: **exactly one `@Skill.CPP.Control` can be enrolled per Xentara instance** (don't try to load a second plugin alongside `MotorSequencer`), and its own build workflow is the same `xentara/xentara-build` container + CMake/Ninja pattern already used here (plus cross-compiling via `-DCMAKE_TOOLCHAIN_FILE=/usr/share/xentara/toolchains/<arch>.toolchain.cmake` for non-x86_64 targets, not currently needed since IPC1 is x86_64, but worth knowing if a plugin ever needs building for something like the Jetson).
- **Xentara's MQTT skill (`@Skill.MQTT.Client`/`@Skill.MQTT.Command`) and the core "SignalFlow" Register element, verified against embedded ocean's official docs (docs.xentara.io) rather than guessed, for `workloads/xentara/`'s MQTT start/stop feature:**
  - `@Skill.MQTT.Client` fields: `name`, `UUID`, `brokerAddress` (host, optionally `host:port` — default port 1883 plain / 8883 TLS, no separate port field, no `mqtt://` scheme), `TLS` (`{"enabled": bool, ...}`), `clientID`, `MQTTVersion` (`"5"`/`"3.1.1"`/`"3.1"`, default `"5"`), `username`/`password`, `keepaliveInterval`, `birth`/`will`, `children`.
  - `@Skill.MQTT.Command` (inbound/subscribe only — there's no publish-from-Command): `name`, `UUID`, `topic`, `payload` (array of `{"@DataPoint": {"jsonPath": ..., "dataPoint": ..., "asJSONText": bool}}`). The payload **must be valid JSON per RFC 8259** — a bare unquoted string like `start` is rejected; publish `"start"` (with literal quote characters) instead. `jsonPath: "$"` addresses the whole message, which is what lets a scalar JSON string/bool/number land directly on a data point without `asJSONText`.
  - Publishing (the reverse direction) is a different element, `@Skill.MQTT.Topic` (not `Command`), with its own `QoS`/`retained`/`requireForBirth` fields and needs a `publish` task scheduled in a pipeline — not used anywhere in this repo yet.
  - `@Skill.SignalFlow.Register` (`{"name", "UUID", "defaultValue": ["<type>", <value>]}`, type keywords include `string`/`bool`/`int16`/etc.) is a plain software variable — confirmed **part of the core engine, no separate skill license needed** (unlike Modbus/MQTT/CPP.Control, which do need a `licence.json` entry). Used as the write target for the MQTT Command above, then read by `MotorSequencer` as a normal `StringInput` — any skill's output can target one, and any input (including a C++ Control plugin's) can read one, the same as any other data point.
  - No message-arrival/"new data" flag is exposed through the generic C++ Control `Input<T>` API — only the current value. `MotorSequencer`'s MQTT handling is therefore value-*change* detection, not edge-on-arrival; sending the identical command twice in a row with nothing different in between won't re-trigger (documented as an accepted limitation, not fixed).
- **Pattern worth stealing from that same example if `MotorSequencer` ever needs hardening**: it tracks a `Connected`-style flag per device that only ever flips **false→true** on an actually-observed good value, never on a timeout — so a disconnected/misbehaving device reads as "not connected" rather than a stale or plausible-looking wrong number. `MotorSequencer` currently has no equivalent latch; it infers servo health implicitly from the Status/Alarm registers each cycle, which is adequate for now but wouldn't necessarily fail safe the same way if the servo returned plausible-but-wrong data instead of the outright malformed responses it returns today (see the EtherNet/IP-vs-Modbus caveat below).
- **The `xentara-*.rpm` files `images/ipc1/ContainerfileXentara` installs are alien-converted from Debian packages**, via `images/ipc1/xentara-deb-conversion/fetch-and-convert.sh` (downloads from embedded ocean's APT repo, converts with `alien` in a throwaway `debian:bookworm` container). Lessons learnt getting this working, in order:
  - The converted RPMs still ship their libraries under the Debian multiarch path `/usr/lib/x86_64-linux-gnu/`, which isn't on RHEL's default dynamic linker search path — without a fix, `xentara` fails at startup with `error while loading shared libraries: libxentara-plugin.so.2.1: cannot open shared object file`. Fixed in `ContainerfileXentara` with an `/etc/ld.so.conf.d/xentara-debian-multiarch.conf` + `ldconfig` step after installing the RPMs; the equivalent live-host fix (e.g. if this shows up again on an already-running host) is `echo "/usr/lib/x86_64-linux-gnu" | sudo tee /etc/ld.so.conf.d/xentara-debian-multiarch.conf && sudo ldconfig`.
  - Two Debian system libraries the conversion can't produce an RPM for — `libmodbus5` (needed by `xentara-modbus-driver`) and `libmosquitto1` (needed by `xentara-mqtt-client`) — turned out to have RHEL/EPEL equivalents (`libmodbus`, `mosquitto`) that `ContainerfileXentara` installs before the Xentara RPMs; not an unresolved gap.
  - Running the conversion against `debian-bookworm/stable` (2026-11-26) pulled Xentara **2.1** (`xentara 2.1.1+deb12-1` etc.), while the repo's original pre-converted RPMs and everything in `workloads/xentara/` (model, plugin, the note that 2.0.11 predates the web Inspector) were built against **2.0.11**. The repo has since moved to 2.1 on purpose (`ContainerfileXentara` installs from `xentara-deb-conversion/output/`) — re-check the 2.0→2.1 changelog at [docs.xentara.io](https://docs.xentara.io) first if anything in the model/plugin starts behaving differently.
- **Opto22 groov RIO coil/register numbering isn't guaranteed to carry over between units** (per Opto 22's own Modbus/TCP Protocol Guide) **— verify by probing, don't assume**, even when (as it turned out here) two units end up needing the same addresses. Found by probing each unit directly over raw Modbus/TCP (bypassing Xentara) while debugging `workloads/xentara/model.json`, rather than guessing:
  - A "Potentiometer" `InputRegister` on RIO2 (`192.168.100.12:8502`), mirrored from a RIO1-style address, returned Modbus exception 2 (`ILLEGAL DATA ADDRESS`) at *every* input/holding register address 0-10 — that channel was simply never configured for Modbus access on that unit (groov RIO channels need explicit per-channel Modbus configuration, via groov Manage/PAC Control/a Modbus config sequence, before they respond at any address). That's what the repeating `Error executing Modbus command: ... error: No such file or directory` in `xentara`'s journal actually was — `libmodbus` mistranslating that Modbus exception. Fixed 2026-11-26 by removing the entry from `model.json` (unused by `MotorSequencer` anyway) rather than guessing a replacement address.
  - RIO2's stacklight coils, declared at 513/514/515 (copied from RIO1's original LED numbering), were off by one: raising "Green" did nothing, "Yellow" lit the physical Green light, "Red" lit the physical Yellow light. Probing coil 512 confirmed it's also real and responsive on this unit. Fixed 2026-11-27 by shifting to 512/513/514 for Red/Yellow/Green.
  - Turned out **RIO1 had the exact same off-by-one**, not just RIO2: declared Red Button LED (513) lit the physical Green LED, declared Green (514) lit the physical Blue LED — same symptom, same probe (coil 512 confirmed real/responsive on RIO1 too), same fix, applied 2026-11-27: Red/Green/Blue Button LED shifted to 512/513/514. So both RIO1 and RIO2 have one extra output channel (coil 512, purpose unknown — possibly the relay RIO1's docs mention) ahead of the three LEDs/stacklight colours actually used; this wasn't unit-specific after all, just something both units' original address choices got wrong in the same way. The Red/Green/Blue **Button discrete inputs** (516-518) weren't reported as wrong and haven't been re-probed — if a button misbehaves next, check those the same way before assuming they're fine.
- **The servo has been switched into Modbus/TCP mode (2026-12-03) — CODESYS on IPC2 can no longer drive the real servo until it's switched back.** This was a deliberate, real operational change, not just the caveat below being theoretical anymore. History of getting the Modbus side actually working, for whoever debugs this drive next:
  - Before the switch, `xentara`'s journal showed continuous (every single 100ms poll cycle, confirmed over a 5-minute window on 2026-11-26) `invalid Modbus message` / `no response received from Modbus server` errors against `192.168.100.13:502`. Raw Modbus/TCP probes (bypassing Xentara, isolated — `xentara@admin.service` stopped, confirmed no other connection open) got back responses with the right transaction ID but the **wrong function code relative to what was requested, inconsistently between identical back-to-back requests** (e.g. an FC03 request answered as if it were FC04, then FC01, then nothing at all) — not an addressing or framing-convention problem (tried both 0-indexed and literal `40001`/`40002`-style addresses; tried multiple unit/slave IDs; a byte-for-byte identical request got a different outcome each of 5 tries in a row). That non-determinism is what pinned this down to "nothing coherent is actually running a Modbus server on this port" rather than a wrong-register-number mistake — the port was open and completed TCP handshakes, but whatever answered wasn't a real, stable Modbus/TCP implementation (consistent with the drive still running its EtherNet/IP stack for CODESYS).
  - Enabling Modbus/TCP mode in Step-Servo Quick Tuner **alone wasn't enough** — per `TSM23XB-IP-Hardware-Manual-920-0155B.pdf` (p.3-4), the mode switch needs an actual **reboot/power-cycle** of the drive to take effect, not just a saved setting. After enabling but before rebooting, the drive answered with the exact same per-port-reachable-but-no-coherent-protocol symptom (now consistent silence instead of garbled data, but still no real responses) — the tell that a reboot, not just re-probing, was the missing step.
  - After rebooting, raw probes against our actual register map (`Alarm Code`, `Status Code`, `Acceleration`, `Deceleration`, `Velocity`, `Distance`, `Command Opcode`) came back with the function code finally matching the request and sensible decoded values (`Alarm Code`=0, `Status Code`=0x0009, `Distance`=0x00001388=5000 steps — matching the plugin's own 90°-move default). `xentara`'s own error rate against this device dropped from every single poll cycle to roughly one every 5-7 seconds — a large improvement, not yet fully silent; worth re-checking the journal periodically rather than assuming it's fully resolved.
  - **Confirmed (2026-12-03), not just suspected: this drive's Modbus/TCP stack doesn't isolate concurrent connections.** With `xentara@admin.service` running normally (its own persistent connection open and polling), a separate raw probe script querying the servo got back a response containing the servo's *actual current* Accel/Decel/Velocity/Distance values (`0x0032`/`0x0032`/`0x0078`/`0x00001388` = 50/50/120/5000, `xentara`'s own live parameter values at the time) tacked onto the end of an unrelated reply — i.e. the drive is bleeding one open connection's response data into another connection's. This means **any second client that connects to the servo while `xentara` is running risks corrupting what `xentara`'s own poll reads that cycle** — avoid running ad hoc probes/test tools against `192.168.100.13:502` while the service is live; stop it first if a clean isolated test is needed. This is also the leading theory for occasional unexplained stops — see the fault-debounce entry below.
- **Tuned `accelValue`/`decelValue` down from the plugin's hardcoded default (2026-12-03) — the old value caused real, visible oscillation when stopping on the physical hardware**, same failure mode CODESYS's own tuning notes already describe (`CODESYS-Workflow.md`'s `Par_AccelDeccel = 0.4 rev/sec²` ⇒ ~24 RPM/sec, vs. this plugin's default of 50 in `10 RPM/sec` units ⇒ 500 RPM/sec — 20x more aggressive). Fixed by setting `accelValue`/`decelValue` to `2` (20 RPM/sec) in `model.json`'s `Control` parameters, not by editing the plugin's compiled-in default, since that override path existed but had never actually been used. **Confirmed on the real hardware (2026-12-03): no oscillation, and the sequence that previously stopped on its own after a few cycles now ran without stopping.** That outcome points to the real root cause of the unexplained stop being an actual drive fault (following-error/overcurrent-style) provoked by the old, too-aggressive accel/decel — simpler than the Modbus-cross-talk-corrupted-read theory below, though that bug is real too and worth keeping in mind separately.
- **Added fault debounce + latched diagnostics to `MotorSequencer` (2026-12-03), while investigating the sequence stopping on its own after some number of cycles with the drive itself showing no fault afterward** (`Alarm Code`=0, `Status Code`=0x0009/In-Position, checked live right after the unexplained stop). The plugin's fault check previously acted on a single bad Modbus read with zero tolerance — given the confirmed cross-connection-bleed bug above, one corrupted `Status`/`Alarm Code` read looking like a fault bit was a plausible cause at the time. Turned out the more likely explanation was the accel/decel tuning above (fixing that alone stopped the unexplained stops in testing) — but the debounce and the two new registers (`Last Fault Status`/`Last Fault Alarm`, latched whenever a debounced fault *does* stop the sequence) are still in place, since the plugin has no other way to log anything (no logging API is exposed to C++ Control plugins — checked the SDK headers directly, nothing in `Control.hpp`/`RunContext.hpp`/`InitContext.hpp`) and they're cheap insurance against a genuine fault being misread as noise or vice versa. Check those two registers via the Inspector if an unexplained stop shows up again.
- **The Xentara Inspector web UI** runs on IPC1 as a **system-level** Podman Quadlet (`/etc/containers/systemd/xentara-inspector.container`: image `docker.io/xentara/xentara-inspector:1.0`, `PublishPort=8090:8080`), managed via plain `systemctl` — reachable at `http://192.168.100.216:8090`. `xentara` itself listens on `*:19670` for the Inspector/RPC protocol the browser UI talks to (confirmed via `ss -tlnp`; not declared anywhere in `model.json`, so presumably a Xentara 2.1 default). Now tracked in the repo at `workloads/xentara/containers/xentara-inspector.container` (moved there from initially being untracked, then from a rootless user quadlet to system-level — see that folder's sibling `mosquitto-xentara.container` for why a system quadlet can't use the `%h` specifier).
- **The Applied Motion TSM23X-IP servo supports *either* EtherNet/IP or Modbus/TCP, never both at once** (confirmed in `workloads/ETH-IP-StepServoDrive/TSM23XB-IP-Hardware-Manual-920-0155B.pdf` and `Host-Command-Reference_920-0002W_0.pdf`) — **it is currently in Modbus/TCP mode for `workloads/xentara/` (since 2026-12-03), so the CODESYS vPLC on IPC2 cannot drive the real servo right now.** Switching it back to EtherNet/IP for a CODESYS demo (via Step-Servo Quick Tuner, then a reboot — see above) is a real, disruptive action affecting both workloads, not a config file change; check with whoever needs the servo before switching either direction.
