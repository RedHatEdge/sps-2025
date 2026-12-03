# IPC4 MicroShift Crashloop — Troubleshooting Summary (July 2026)

Host: IPC4 (`ssh admin@100.121.77.69`) — hosts MicroShift, DNS, DHCP, NTP, etc.

## Summary

The IPC4 microshift crashloop had **three independent, stacked root causes**, each masking the next:

1. **etcd data bloat (3.8 GB, no compaction)** — `auto-compaction` was disabled, so etcd never trimmed history. The DB had to defragment on every boot (~30s, fully blocking reads/health checks), and 533K of the 1M+ keys were stale `Event` objects that had accumulated because the crashloop never let MicroShift's own garbage-collection controllers run long enough to expire them. **Fixed**: compacted, purged events, defragged → 84 MB.

2. **Corrupted raft/WAL state** — after ~101,000 historical restarts, etcd's raft log itself was pathological: even as sole leader of its own single-node cluster, it couldn't commit its own membership record, spinning at 100–300% CPU indefinitely. **Fixed**: rebuilt a clean data directory via `etcdutl snapshot restore` from the (healthy) key-value snapshot, discarding the entire corrupted log history — raft term dropped from 101,437 back to 1.

3. **The actual dominant, deterministic cause**: `/var/lib/microshift/lvms/lvmd.yaml` (a config file MicroShift regenerates from detected volume groups on every boot) was corrupted on disk — two different writes smashed together with no separator, causing a YAML parse failure that made `infrastructure-services-manager` intentionally stop MicroShift, every single time (194/194 occurrences in the final hour). **Fixed**: removed the corrupted file and let MicroShift regenerate it fresh.

Also added a systemd drop-in (`TimeoutStartSec=900`, `RestartSec=10`) as a safety margin. Full backups of every prior state (original 3.8GB etcd data, corrupted WAL, corrupted lvmd.yaml) are saved under `/var/lib/microshift-etcd-backup/` and `/var/lib/microshift/etcd-old-corrupted-wal`.

## Result

MicroShift stabilized to `active (running)` with 0 restarts and a `Ready` node after the fixes above.

## Follow-up: storage/PV recovery and root cause (same day)

Several application pods (flightctl, gitea, oc-mirror, ocp-agent-install) were still crashlooping/pending after the node stabilized, with very high restart counts (1000+).

**Root cause of the storage layer**: `setup-storage.service` (`Type=oneshot`, runs on every boot, not just first boot) never checked whether its target disk already held LVM data. On every reboot it re-selected `/dev/nvme0n1` (still "unpartitioned" by its own check) and destructively re-ran `sgdisk -Z` + `pvcreate` + `vgcreate`, wiping the entire `microshift-storage` volume group — thin-pool and every logical volume — even though it was already correctly provisioned. Confirmed directly from the boot journal at 08:01:12 CEST the same day:
```
Found unpartitioned disk: /dev/nvme0n1
GPT data structures destroyed!
Physical volume "/dev/nvme0n1" successfully created.
Volume group "microshift-storage" successfully created
```
This is what destroyed the underlying data behind every existing PVC (Kubernetes PV/PVC *records* survived in etcd; the real volumes did not). It also never tagged the VG `@lvms`, so LVMS refused to adopt/manage it (`VolumeGroupsReady: False, reason: VGsFailed`).

**Fixed**:
- Tagged the VG live (`vgchange --addtag @lvms microshift-storage`) so LVMS adopts it.
- Deleted and recreated every broken PVC so each provisioned a fresh, real volume: `flightctl-alertmanager-data` (StatefulSet scale 0→1), `oc-mirror` `registry-pvc`/`oc-mirror-scratch-pvc` and `ocp-agent-install` `installer-iso` (reapplied from their `manifests.d/` source files), `gitea` `code-pvc`/`postgresql-code-pvc` (recreated by restarting `gitea-operator`, which owns them), and the orphaned `default/lvms-smoke` health-check PVC.
- Found and fixed the missing `flightctl-db` PVC (60Gi, never recreated after the wipe since it's a plain Helm-deployed `Deployment`, not something continuously reconciled) — extracted its exact spec from `helm get manifest flightctl -n flightctl` and applied it directly. This single fix cascade-recovered 7 other flightctl pods that were blocked on their `wait-for-database-app` init container.
- **Patched `images/ipc4/setup-storage.sh`** in this repo: added a guard that skips disk selection/zap/create entirely if `microshift-storage` already exists (just ensures the `@lvms` tag), and added `--addtag @lvms` to the `vgcreate` call for genuinely fresh disks. This only takes effect on the *next image rebuild/redeploy* of IPC4.
- **Stop-gap on the live host**: `/usr/local/bin/setup-storage.sh` can't be edited directly (bootc/ostree read-only `/usr`), so `storage-setup.service` was disabled (`systemctl disable`) on IPC4 to prevent the destructive wipe on any reboot before the rebuilt image is deployed. **Re-enable this service once the rebuilt IPC4 image (with the idempotent script) is deployed.**

**Note**: `VolumeGroupsReady` still reports `VGsDegraded` — LVMS still expects a thin-pool (`thin-pool-1`) that was lost in the same wipe and hasn't been recreated. This doesn't block current workloads since they use the `topolvm-provisioner` storage class (plain LVs, not the thin-pool path), but would matter if anything targets the `lvms-default`/`lvms-microshift-storage` storage classes.

Clarification: `ocp-agent-install` has no `Job` resource — `install-iso` is a plain `Pod` (`images/ipc4/ocp-agent-install/pod.yaml`). It was deleted/recreated directly from `persistentvolumeclaim.yaml` + `pod.yaml` in that manifests directory, not via a Job.

## Follow-up: install-iso still failing — invalid/expired quay.io credentials (unrelated to storage)

After the storage recovery, `install-iso`'s init container (`create-installer-iso`, an Ansible playbook running `openshift-install agent create image`) still failed. Root cause turned out to be unrelated to anything fixed above:

- `oc-mirror/registry`'s storage is genuinely empty (`du -sh /var/lib/registry` → 0) — the mirrored OCP release content was lost in the same disk wipe, not just the PVC.
- Re-running the `run-oc-mirror` Job (deleted + reapplied `images/ipc4/oc-mirror/job.yaml`) to repopulate it failed immediately with: `unable to read image quay.io/openshift-release-dev/ocp-release@...: unauthorized: Could not find robot with specified username`.
- This is a **quay.io credential problem**, not a data/storage problem: `run-oc-mirror-configjson-secret` does have a `quay.io` auth entry, but the token is invalid or expired. This blocks oc-mirror from populating the registry at all, and (as a side effect) blocks `install-iso` from generating an ISO, since it needs the same release images.
- Stopped the failing Job (it would otherwise keep retrying up to `backoffLimit: 25` uselessly). **Needs a fresh/valid quay.io pull-secret credential from the account owner before oc-mirror (and install-iso) can work again** — this isn't something fixable from the cluster side.

## Follow-up: IPC4 DNS forwarders blocked, and IPC3 xrdp crash (same day, separate issues)

**IPC4 — oc-mirror still failing after the pull secret was updated**: a new, unrelated error appeared — `lookup registry.redhat.io: i/o timeout`. Root cause: the `dns` namespace pod (BIND9, serving all of `192.168.100.0/24` — the whole lab subnet, not just IPC4) had its forwarders hardcoded to public DNS (`8.8.8.8`, `1.1.1.1`) in `images/ipc4/dns/configmap.yaml`. This network blocks outbound queries to public DNS resolvers (confirmed: `ping 8.8.8.8` works, `dig @8.8.8.8` times out on both UDP and TCP), while the corporate resolvers already listed in the host's own `/etc/resolv.conf` (`10.45.248.15`, `10.11.5.19`) work fine. **Fixed**: updated the forwarders to those two corporate resolvers in both the repo (`images/ipc4/dns/configmap.yaml`) and live (`/etc/microshift/manifests.d/dns/configmap.yaml`), applied the ConfigMap, and restarted the `dns` pod. Confirmed `registry.redhat.io` now resolves from both the pod and the host. Re-triggered `run-oc-mirror` afterward — **completed successfully** (16 min, mirrored the full OCP 4.20.15 release plus the Gitea and Red Hat operator catalogs; registry went from 0 bytes to 60.2 GB). Re-ran `install-iso` afterward as well now that its dependencies (registry content, quay.io credentials, DNS) are all working.

**IPC3 — xrdp X session crashing** (`ssh admin@100.106.179.13`): `xrdp-sesman` failed to start an X session with `(EE) parse_vt_settings: Cannot open /dev/tty0 (Permission denied)`. Root cause: `xorgxrdp` — the driver package that lets xrdp's `[Xorg]` session type run headless without touching a real console — was never installed on this host. A large system upgrade (449 packages, RHEL 9.7→9.8, including `xorg-x11-server-Xorg` and `systemd-udev`) had run ~80 minutes before the crash and evidently tightened VT permission handling, so plain Xorg (with no driver to avoid needing a real console) started failing to grab `/dev/tty0`. **Fixed**: installed `xorgxrdp` from EPEL (already enabled, same repo `xrdp` itself comes from) and restarted `xrdp`/`xrdp-sesman`. Not verified end-to-end (would need an actual RDP client reconnect from the user) — flag if the issue recurs.

## Follow-up: OCP4 SNO cluster (node0) wouldn't come back up — expired control plane certificates

Host: `ssh core@192.168.100.10` (single-node OpenShift 4.20.15, hostname `node0`, the actual `api.acp`/`*.apps.acp` cluster referenced by IPC4's DNS zone — separate from the IPC4 MicroShift host).

The node itself booted fine, but the cluster never came up. `kubelet.service` logged: `"No valid client certificate is found but the server is not responsive. A restart may be necessary to retrieve new initial credentials."` Direct inspection confirmed the actual root cause:
```
kubelet-client-current.pem: notBefore=Apr 7 2026   notAfter=Apr 30 2026   (expired ~2.5 months ago)
kubelet-server-current.pem: notBefore=Apr 13 2026  notAfter=Apr 30 2026  (same)
```
This matches OCP's known "recovering from expired control plane certificates" scenario (typically hit after a cluster is powered off/unreachable past a cert rotation window). Since OCP 4.4.8+, the cluster can mostly self-recover — confirmed here too: the `node-bootstrapper` client CSRs and the kube-apiserver's own aggregator cert had already auto-regenerated at boot. The documented gap is that **kubelet's own client and serving CSRs still require manual approval**, which is exactly what was stuck: `oc get csr` (via the API server's own `/etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/localhost.kubeconfig`, which works independent of kubelet's expired cert) showed two `Pending` CSRs — a `kubelet-serving` and a `kube-apiserver-client` request for `node0`.

**Fixed**: approved both (`oc adm certificate approve <csr-name>` using the `localhost.kubeconfig` above). Kubelet immediately picked up a fresh client cert (valid to Aug 15 2026) and resumed normally — pods started coming up across every namespace within seconds. Verified `oc get co` (all `Available=True/Degraded=False`, only `ingress` briefly `Progressing` on its router rollout) and `oc get node` (`Ready`). No further pending CSRs. Worth a quick `oc get csr` recheck if reconnecting later, in case any late-cycling component needs one more manual approval.

## Follow-up: automated CSR approval, and gitea admin login not working (IPC4)

**SNO cluster — automating the manual CSR approval gap**: to avoid needing to manually approve kubelet CSRs every time the cluster comes back up after being off for a while (the exact scenario above), added `workloads/csr-approver/` — a `CronJob` (every 5 minutes) that auto-approves *only* `Pending` CSRs matching:
- signer in `kubernetes.io/kubelet-serving`, `kubernetes.io/kube-apiserver-client`, `kubernetes.io/kube-apiserver-client-kubelet`
- requester matching `system:node:*` (node self-renewal) or `system:serviceaccount:openshift-machine-config-operator:node-bootstrapper`

This mirrors exactly what an admin does by hand for this scenario — nothing broader is auto-approved. RBAC is scoped via the `signers` resource with `resourceNames` restricted to those three signers (least-privilege, per the [Kubernetes CSR docs](https://kubernetes.io/docs/reference/access-authn-authz/certificate-signing-requests/)), not a blanket CSR-approval grant. Runs as the `openshift/cli` image (referenced by digest — `quay.io/openshift-release-dev/ocp-v4.0-art-dev@sha256:1a4195c6ae1e0d71d0ef1505a108a133e2d0a2fe3032035f30b6310c3df2e688` — same one the `cli` imagestream resolves to), since that digest is already covered by the cluster's `ImageDigestMirrorSet` and pulls through the IPC4 mirror; the `image-registry.openshift-image-registry.svc:5000/...` internal-registry hostname form didn't work here (node-level image pulls couldn't resolve that `.svc` DNS name — a separate, unrelated quirk of this cluster's DNS setup, not investigated further since the digest reference sidesteps it). Applied live and verified with a manual test run (`oc create job --from=cronjob/csr-approver ...`) — completed successfully, correctly found no pending CSRs and exited cleanly.

**IPC4 — gitea admin login not working**: root cause was the same storage wipe from earlier in this doc, just not noticed until now. `setup-gitea-admin` (the Job that creates the `admin` user) shows `Completed`, but from **March 10** — while `code-pvc`/`postgresql-code-pvc` were recreated **today at 10:38 UTC** during the storage recovery work above. The admin account existed only in the old database that got wiped; confirmed directly (`SELECT count(*) FROM public.user` on the fresh `giteadb` → `0` rows). The Job's `Completed` status is just a historical record of the old run — it doesn't mean the account currently exists. **Fixed**: deleted and reapplied `setup-gitea-admin` from `/etc/microshift/manifests.d/gitea/job.yaml` — recreated the `admin` user successfully, verified with a live API login (`curl -u admin:<password> .../api/v1/user` → `200`). Also re-ran `mirror-repo` for the same reason (its mirrored GitHub repo was in the same wiped database) — recreated `admin/acp-standard-services-public` successfully.

## Follow-up: SNO cluster `local-storage` ArgoCD app permanently OutOfSync — `nvme2n1` is the boot disk, and it can never be removed via the API

**Symptom**: the `local-storage` ArgoCD Application (`openshift-gitops`) shows `OutOfSync` on the `LVMCluster` resource. Git (`charts/local-storage`, `dev` branch) correctly specifies `deviceSelectorPaths: [/dev/nvme0n1, /dev/nvme1n1]`, but the live `LVMCluster` spec still has `[/dev/nvme0n1, /dev/nvme2n1]` from install time.

**First, a near-miss discovery**: `/dev/nvme2n1` is not a spare data disk — it's `node0`'s own boot/root disk (`nvme2n1p2` = EFI vfat, `p3` = ext4 `/boot`, `p4` = 446.6G XFS root filesystem). The live spec also has `forceWipeDevicesAndDestroyAllData: true`. The only reason this never destroyed the node is that LVMS's controller won't claim a disk with active mounted partitions — instead, on every reconcile, it was (and is) stuck trying to **delete `thin-pool-1`** (which holds 8 real PVC volumes, one at 75% data usage) because the device class it computes from the (wrong) spec never successfully renders, and the controller treats "device class missing from lvmd's config" as "this volume group should be torn down." Confirmed directly in the [`lvm-operator` source](https://github.com/openshift/lvm-operator/blob/main/internal/controllers/vgmanager/controller.go) — this path (`processDelete`) genuinely calls `lvchange -an` then `lvremove` on the thin pool, not just a Kubernetes-level cleanup. It has been failing safely every single time only because `lvremove` refuses an unattended `[y/n]` prompt while dependent volumes exist — a fragile safety net, not a real guarantee.

**Why GitOps can't fix it — confirmed via the admission webhook (`vlvmcluster.kb.io`), both directions blocked**:
```
Removing nvme2n1 from paths     → "devices can not be removed from the LVMCluster once added"
Moving nvme2n1 to optionalPaths → "device paths can not be added after a device class has been initialized"
```
Once a device class is initialized, its entire device selector is permanently frozen at the API level. This isn't a GitOps bug or a missing sync option — there is no supported way to change it for this existing device class, ever. The real (physical) volume group already correctly spans only `nvme0n1` + `nvme1n1` (verified directly via `vgs`/`pvs`/`lvs` — matches git exactly); only the CR's declared `spec` is stuck on the wrong value.

**What was tried**:
1. Patch `paths` to `[nvme0n1, nvme1n1]` (remove nvme2n1) → rejected by the webhook.
2. Patch to keep all three / move nvme2n1 to `optionalPaths` (additive only) → also rejected by the webhook, and even if it had been accepted, a dry-run-adjacent test showed it wouldn't have stopped the render failure anyway (any unclaimable device in the list poisons the whole class, regardless of what else is listed correctly).
3. As an immediate safety measure while investigating, paused `vg-manager` (`oc patch daemonset vg-manager -n openshift-storage` with an impossible `nodeSelector`) — this is also the CSI node driver for the cluster, so it stops *new* volume provisioning while paused; already-mounted volumes are unaffected (kernel-level mounts, independent of the controller).

**Decision** (explicitly made, accepted risk): unpaused `vg-manager` to restore normal CSI/provisioning function, accepting that the recurring `lvremove` delete-thin-pool attempt will keep happening on every reconcile and keep failing on the confirmation prompt, exactly as observed in every instance so far. Verified after unpausing: same failure, same safe outcome, 5 consecutive reconciles logged; LV count unchanged (9 — 8 volumes + thin-pool); `csinode node0` shows `topolvm.io` registered again.

**Genuinely fixing this** requires a real data migration, not a config change: provision correctly-configured replacement volumes, copy each of the 8 PVCs' data across, repoint the consuming workloads, and only then delete the old `LVMCluster` (once it has zero dependents, `lvremove` will have nothing left to refuse). Not started — flagged as a real project to scope out, not a quick fix. Until then: **do not delete the `LVMCluster` or `LVMVolumeGroup` resources**, and be aware `local-storage` will show `OutOfSync` in ArgoCD indefinitely (worth adding an `ignoreDifferences` entry for this resource in the Application, purely to stop the false alarm, once/if that's wanted — not done here since it doesn't change the underlying risk either way).

## Follow-up: oc-mirror fixes (IPC4) needed while adding a new mirrored operator

While mirroring a new operator package into IPC4's registry (`images/ipc4/oc-mirror/`), two unrelated pre-existing problems surfaced and were fixed:

**1. Live/repo drift on `oc-mirror-configmap` caused a spurious failure.** After adding the new package to the `ImageSetConfiguration`, the mirror job failed with `unauthorized: access to the requested resource is not authorized` on `criticalmanufacturing.io/3rd-party/traefik:3.5.2`. This had nothing to do with the new package — the **live** `configmap.yaml` on IPC4 had an entire block of `criticalmanufacturing.io`/`nexus.alm.oncite.io` image entries left *uncommented* (active), while the **repo** copy of the same file already had them correctly commented out (no credentials available for that registry). `diff` between live and repo confirmed the scope of the drift (also included a stale `openshift-gitops-operator` channel `maxVersion` pin). **Fixed**: overwrote the live file with the repo's exact content rather than patch piecemeal, since this class of drift had already been seen once before in this doc (the DNS forwarders/`gitops` version mismatch) — worth periodically diffing live `/etc/microshift/manifests.d/` against the repo to catch this proactively rather than per-incident.

**2. Registry doesn't support image deletion, breaking oc-mirror's prune step.** After fixing the above, the job still failed later in the run: `error pruning from registry ... image deletion is not permitted on registry registry.oc-mirror.svc.cluster.local:5000 ... UNSUPPORTED: The operation is unsupported.` The mirror registry (`docker.io/library/registry:2`, `images/ipc4/oc-mirror/pod.yaml`) had no `REGISTRY_STORAGE_DELETE_ENABLED` env var set, so it defaulted to disabled — and oc-mirror's incremental-mirror runs always end with a prune pass that deletes superseded manifests no longer referenced by the current catalog snapshot. This had never surfaced before because earlier runs were either the first full mirror (nothing yet to prune) or didn't happen to have prunable content. **Fixed**: added `REGISTRY_STORAGE_DELETE_ENABLED: "true"` to the registry pod spec (repo + live, also found and fixed the same live/repo drift on this file — live had the short `registry:2` image name and no resource limits), recreated the pod, re-ran the mirror job — completed cleanly in 5m26s (vs. repeatedly failing/retrying before).

**Separately**: noticed (and initially attempted to clean up) an unrelated stale kubelet artifact on IPC4 — `/var/lib/kubelet/pods/26440fd7-1d80-4bc5-9363-19b2dea46ec7`, dated April 20 (predates this doc entirely), for a pod UID that no longer exists anywhere in the cluster. It was spamming `UnmountVolume failed` errors into the system log every reconcile. Confirmed no live pod referenced that UID and removed the on-disk directory — **but the errors kept recurring anyway**. Two more stale UIDs later turned up the same way, from gitea's old `code`/`postgresql-code` pods (force-deleted/scaled down earlier in this doc's storage recovery work). Root cause: kubelet tracks CSI volume mount/unmount state in an **in-memory** reconciler cache ("actual state of world"), independent of whatever exists on disk — deleting the pod directory doesn't touch that cache, so it kept retrying the same phantom unmounts regardless. The only real fix is a kubelet restart to rebuild that cache from scratch, which (since kubelet runs embedded inside the `microshift` process on MicroShift, not as its own systemd unit) means restarting `microshift.service` itself.

**Fixed**: with the original root causes (etcd corruption, storage wipe, corrupted lvmd config) all resolved and the service having run stably for 2+ weeks with 0 restarts, did a controlled `systemctl restart microshift` — came back in 5s, `NRestarts` stayed at 0, all pods stayed healthy, and the stale-volume errors stopped completely (confirmed 0 occurrences in the following minutes). While verifying, also noticed MicroShift's manifest reconciler retrying gitea's already-completed `mirror-repo` Job every ~10s forever, hitting the same "field is immutable" pattern seen elsewhere in this doc — deleted the completed Job so the reconciler could recreate it fresh; it completed in 6s (a clean no-op, since the mirror-repo script itself checks whether the repo already exists before doing anything) and the recurring error stopped.

## Follow-up: bridged network interface for Win11 VM industrial-network access (SNO)

Goal: let the Win11 VM (running via OpenShift Virtualization on the SNO/ACP cluster) reach the legacy 192.168.1.x industrial network directly, instead of via NAT/masquerade (10.0.2.x). Physical NIC `eno8603` was confirmed cabled and link-up to that network as a plain untagged/access port.

Before patching anything, checked whether this required a dedicated Gitea branch (see `HOW_IT_WORKS.md` §5) or could go through `dev` via Helm values alone. Cloned the `dev` branch of `acp-standard-services-public` and inspected both relevant charts directly:

- `charts/network-interface-management/templates/nodenetworkconfigurationpolicy.yaml` just `range`s over `.Values.networkInterfaceManagement` — no node/interface names hardcoded.
- `charts/virtualization/templates/networkattachmentdefinition.yaml` just `range`s over `.Values.virtualization.vlanNetworkAttachmentDefinitions` — same, fully generic `cnv-bridge` NAD built from whatever `bridgeInterface` is supplied.

Both child Applications (rendered by `charts/acp-standard-services`'s umbrella templates) already track `dev` via the shared `gitBranch` value. So this needed no chart-template edits and no dedicated branch — just the same live-values-patch pattern already used for `pipelines`.

**Applied** (durable two-step process from `HOW_IT_WORKS.md` §3c / `SNO-GitOps-Workflow.md`):

1. **Live**: `oc patch application acp-standard-services -n openshift-gitops --type merge` adding:
   ```yaml
   networkInterfaceManagement:
     - name: node0-bridge-eno8603
       node: node0
       interfaces:
         - name: br-eno8603
           type: linux-bridge
           state: up
           bridge:
             port:
               - name: eno8603
             options:
               stp:
                 enabled: false
   virtualization:
     vlanNetworkAttachmentDefinitions:
       - vlan: 1              # naming label only — plain access port, no real 802.1Q tagging applied
         bridgeInterface: br-eno8603
   ```
   (kept all other existing values unchanged). The `network-interface-management` child Application appeared automatically, installed the `kubernetes-nmstate-operator`, and the `NodeNetworkConfigurationPolicy` reached `Available/SuccessfullyConfigured` — confirmed `br-eno8603` is `UP` on node0 via `oc debug node/node0`. The `virtualization` Application picked up the new `vlan1` `NetworkAttachmentDefinition` (`cnv-bridge` CNI bound to `br-eno8603`).
2. **Bootstrap source**: added the same two blocks to the baked-in values in `images/ipc4/ocp-agent-install/configmap.yaml` (this repo), and synced the change to IPC4's live manifest copy at `/etc/microshift/manifests.d/ocp-agent-install/configmap.yaml` — verified via byte-for-byte diff that only the intended two blocks were added (live already had several pieces of pre-existing, previously-flagged drift from the repo — a missing `pipelines` key, missing `gitRepoURL`/`catalogSource`, `commonBootImageImport: true` vs. live cluster's actual `false` — none of that was touched here, left as-is per the existing note in `SNO-GitOps-Workflow.md` "The catch").

**Next step (not yet done)**: attach the `vlan1` NAD as a second network interface on the Win11 VM spec, so it gets an address from the 192.168.1.x network directly instead of relying on masquerade/NAT.

## Follow-up: IPC4 host couldn't resolve its own `*.apps.ipc4.sps2025.com` names (separate from the earlier DNS-pod fix)

Found while investigating why FlightCtl wasn't applying config changes pushed to IPC1 (see `workloads/xentara/`'s MQTT/control work) — using the `flightctl` CLI directly on IPC4 failed with `dial tcp: lookup api.apps.ipc4.sps2025.com ... no such host`, even though the `dns` namespace pod (BIND9, serving `192.168.100.0/24`) is correctly authoritative for that zone and answers it fine when queried directly.

**Root cause**: this is a different bug from the one already documented above (that one was the `dns` pod's own *forwarders* pointing at blocked public resolvers) — this time it was IPC4 **host-level** DNS ordering. `/etc/resolv.conf` (NetworkManager-generated) listed the corporate resolvers (`10.45.248.15`, `10.11.5.19`, via the `enp4s0` external interface) *before* the lab's own DNS pod (`192.168.100.1`, via the `lan`/`eno1` interface) — both connections had the same, unset `ipv4.dns-priority` (`0`), so NetworkManager's merge order put the external interface first. Since `10.45.248.15` has no idea about the internal-only `sps2025.com` zone and returns a confident `NXDOMAIN` (not a timeout), glibc's resolver accepted that negative answer and never tried the second nameserver, which would have answered correctly. Confirmed directly with `dig @<each nameserver>`: both corporate resolvers return `NXDOMAIN` for `api.apps.ipc4.sps2025.com`; `192.168.100.1` returns `NOERROR`/authoritative.

**Fixed**: gave the `lan` connection explicit precedence without excluding the corporate resolvers as a fallback (a negative `dns-priority` would have done that, which isn't wanted — see below):
```bash
sudo nmcli connection modify lan ipv4.dns-priority 10
sudo nmcli connection modify enp4s0 ipv4.dns-priority 50
sudo nmcli device reapply eno1
sudo nmcli device reapply enp4s0
```
`nmcli device reapply` avoids bouncing either link. Confirmed `/etc/resolv.conf` now lists `192.168.100.1` first, `api.apps.ipc4.sps2025.com` resolves correctly, and external names (`registry.redhat.io`) still resolve fine too (the `dns` pod forwards to the same two corporate resolvers per the fix earlier in this doc, so external resolution is unaffected — it just gets one extra, effectively-free local hop through the pod instead of hitting the corporate resolvers directly). This is a **host-level NetworkManager setting**, not tracked in any repo file — it would need to be reapplied if IPC4 is ever reprovisioned from scratch.

**Caveat worth knowing**: if the `dns` pod itself ever goes down, host-level DNS resolution (not just internal names) would now have to wait out a timeout on the unresponsive `192.168.100.1` before falling through to the corporate resolvers, instead of hitting them directly and immediately like before this fix. Given DHCP/DNS for the whole lab already depends on that same pod being up, this isn't a new independent failure mode so much as a secondary symptom of a bigger outage — but it's a real tradeoff, not a free fix.

**Separate, still-open finding from the same investigation**: the `flightctl` CLI's cached session token on IPC4 was also expired (issued in August, ~4 months stale) — refreshed via `flightctl login https://api.apps.ipc4.sps2025.com --insecure-skip-tls-verify --token "$(oc create token flightctl-admin -n flightctl --duration=24h)"`. After that, `flightctl get devices` fails with `error unmarshaling field kvm: json: cannot unmarshal object into Go value of type string` — a CLI/server schema mismatch (the API returns `kvm` as an object, `{"enabled": true}`, the installed CLI's types expect a string), unrelated to DNS. The raw REST API (`curl` against `api.apps.ipc4.sps2025.com` directly) is unaffected and was used throughout this investigation instead. Not fixed — would need a matching `flightctl-cli` version, or a code change upstream.
