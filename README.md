# SPS Munich-Singapore Lab
This repository contains setup information/automation for the Red Hat demos for SPS 2025. It is provided "as-is", for educational and informative reasons only.

<!-- vscode-markdown-toc -->
* 1. [0. Physical setup](#Physicalsetup)
* 2. [Demo Architecture](#DemoArchitecture)
* 3. [Setup](#Setup)
	* 3.1. [Basic setup](#Basicsetup)
		* 3.1.1. [Setting basic variables](#Settingbasicvariables)
	* 3.2. [Setup bootstrap on IPC4](#SetupbootstraponIPC4)
	* 3.3. [Setup the SNO (ACP)](#SetuptheSNOACP)
		* 3.3.1. [Setup ACP Operator Catalog for disconnected scenario](#SetupACPOperatorCatalogfordisconnectedscenario)
		* 3.3.2. [Adding / mirroring new container image on ACP](#AddingmirroringnewcontainerimageonACP)
		* 3.3.3. [Additional disconnected procedures](#Additionaldisconnectedprocedures)
	* 3.4. [Setup Nvidia Jetson device](#SetupNvidiaJetsondevice)
	* 3.5. [Setup Groov IO Modules - GRV-R7-MM1001](#SetupGroovIOModules-GRV-R7-MM1001)
	* 3.6. [Setup AppliedMotion Servo Drive - TSM23X3B-IP](#SetupAppliedMotionServoDrive-TSM23X3B-IP)
	* 3.7. [Automating the SNO (ACP) power cycle](#AutomatingtheSNOACPpowercycle)
* 4. [Workloads](#Workloads)
	* 4.1. [IPC4](#IPC4)
		* 4.1.1. [GitOps & Gitea manual deployment](#GitOpsGiteamanualdeployment)
	* 4.2. [Nvidia Jetson](#NvidiaJetson)
		* 4.2.1. [Defect detector application](#Defectdetectorapplication)
	* 4.3. [Single Node Openshift (ACP)](#SingleNodeOpenshiftACP)
		* 4.3.1. [MES Critical Manufacturing](#MESCriticalManufacturing)
		* 4.3.2. [German Edge Cloud Oncite](#GermanEdgeCloudOncite)
		* 4.3.3. [MQTT Broker](#MQTTBroker)
		* 4.3.4. [Codesys IDE - Win11 on OCP-V](#CodesysIDE-Win11onOCP-V)
		* 4.3.5. [Codesys Application](#CodesysApplication)
		* 4.3.6. [FTView - Win2019 VM](#FTView-Win2019VM)
		* 4.3.7. [OPCUA Manufacturing Server (simulated process)](#OPCUAManufacturingServersimulatedprocess)
		* 4.3.8. [OPCUA / MQTT gateway (Takebishi)](#OPCUAMQTTgatewayTakebishi)
		* 4.3.9. [Defect recognition application (simulated process)](#Defectrecognitionapplicationsimulatedprocess)
		* 4.3.10. [HMI open source connected to MQTT Broker](#HMIopensourceconnectedtoMQTTBroker)
		* 4.3.11. [Dell iDrac Service Module](#DelliDracServiceModule)
	* 4.4. [Xentara (Modbus control alternative)](#XentaraModbuscontrolalternative)
* 5. [Access to systems for SPS 2025](#AccesstosystemsforSPS2025)

<!-- vscode-markdown-toc-config
	numbering=true
	autoSave=true
	/vscode-markdown-toc-config -->
<!-- /vscode-markdown-toc -->

##  1. <a name='Physicalsetup'></a>0. Physical setup



##  2. <a name='DemoArchitecture'></a>Demo Architecture

The diagram below shows the main systems involved: ACP, IPC4, IPC3, and an NVIDIA Jetson edge device.

```mermaid
flowchart LR
  subgraph Control
    ACP[ACP]
  end

  subgraph Edge
    IPC4[IPC4]
    IPC3[IPC3]
    Jetson[NVIDIA Jetson]
  end

  ACP ---|management / configs| IPC4
  ACP ---|management / configs| IPC3
  IPC4 ---|mirror / registry / microshift| IPC3
  IPC3 ---|orchestrates workloads / provisioning| Jetson
  Jetson ---|telemetry / inference results| ACP

  classDef control fill:#e3f2fd,stroke:#0288d1;
  classDef edge fill:#fff3e0,stroke:#fb8c00;
  class ACP control;
  class IPC4,IPC3,Jetson edge;
```

##  3. <a name='Setup'></a>Setup
The setup for this demo is broken up into several parts:

0. Basic setup
1. Setup bootstrap on IPC4
2. Setup the ACP
3. Setup the NVIDIA Jetson

###  3.1. <a name='Basicsetup'></a>Basic setup
A basic x86 Linux-ish system with sufficient disk space and podman should be able to handle the setup of the demos. You will also need a flash drive, or method to mount installation ISOs to devices.


#### Setting up bastion host IPC3

Installed RHEL9.8 RPM on **IPC3** and enabled RDP.  
Firefox is also installed to provide a visual access to OpenShift Console and the rest of the graphical Applications.  
Tailscale Mesh VPN client is installed too (port **UDP:41641** is open on the Firewalld to allow direct, peer-to-peer WireGuard tunnels between devices, reducing latency and avoiding relay servers).  
The system is registered with Red Hat to be able to pull bootc and bootc-image-builder images.  


####  3.1.1. <a name='Settingbasicvariables'></a>Setting basic variables
Create a copy of the `build-args.txt.example` file, and populate it with your information:

```
# RSHM args
RHSM_ORG=123456789
RHSM_AK=ak-whatever

# IPC4 Args
INTERNAL_INTERFACE=enp2s0
EXTERNAL_INTERFACE=enp0s31f6

# IPC4 app args
GITEA_ADMIN_PASSWORD=your-password-here

# OCP install args
# Note: Don't single-quote your pull secret
PULL_SECRET=your-pull-secret
ACP_INSTALL_DEVICE=/dev/sda
ACP_INTERFACE_NAME=enp3s0
ACP_INTERFACE_MAC_ADDRESS=11:22:33:44:55:66
COREOS_SSH_KEY=ssh-ed25519 blahblahblah you@your-computer
```

###  3.2. <a name='SetupbootstraponIPC4'></a>Setup bootstrap on IPC4
Assuming your values are correct in your args file, all that needs to be done is to build the IPC4 image and install the device - all other steps are handled through containers on Microshift.

To build the image, run:

```bash
$ podman build images/ipc4/ --tag localhost/ipc4:latest --build-arg-file=build-args.txt
```

To create an installation ISO, a script is available in the [scripts](scripts/) directory, which takes 4 arguments:

1. The image to add to the ISO
2. A path to a kickstart file
3. A path to a RHEL boot ISO
4. Where to output the created ISO

An example kickstart file is available in the [kickstarts](kickstarts/) directory.

*You would need to install `skopeo` and `mkksiso` to run the script*  
*Make sure to select the drive in the kickstart which is smaller, since the other one is going to be used to mirror OCP4 images*  

Example script run:

```bash
$ scripts/create-iso.sh localhost/ipc4:latest  $(pwd)/kickstarts/home-testing.ks ~/Downloads/rhel-9.6-x86_64-boot.iso $(pwd)/test.iso
```

Mount the ISO to the device using your preferred method (probably USB drive), boot from it, and wait a few moments for the install to complete.

To see progress during the installation, switch to one of the other panes using `alt` + `ctrl` +`F2`, and run (10 minutes approximately):

```bash
$ tail -f /tmp/anaconda.log
```

Once the device reboots, everything should start up on its own.

To get the microshift kubeconfig, log in as your created user and run:

```bash
$ get-microshift-kubeconfig.sh
```

*If you installed something on the other disk on IPC4, make sure to wipe it, so that the LVM of Microshift can use that with something like `fdisk`*  

This will place the kubeconfig into the default path, so future `oc` commands will work without needing to specify a kubeconfig.

> [!WARNING]  
> `gitea-operator` install plan is set to Manual because the `latest` tag point to an invalid catalog source component (*gcr.io/kubebuilder/kube-rbac-proxy*) so once Microshift is up and running you need to approve the `installplan` manually doing `$ oc edit installplans.operators.coreos.com -n gitea-operator install-SOMETHING`  
All services are ready when all pods reach `Running` or `Completed`:

```bash
$ oc get pods -A
NAMESPACE                              NAME                                                              READY   STATUS      RESTARTS      AGE
dhcp                                   dhcp                                                              1/1     Running     0             31m
dns                                    dns                                                               1/1     Running     0             31m
gitea-operator                         603b4118f8198b060bdc8e06ec74d38a6422d65b43d1fc6195be91491a29lrl   0/1     Completed   0             30m
gitea-operator                         gitea-operator-controller-manager-7fcc5585f5-dhwkn                2/2     Running     0             30m
gitea-operator                         redhat-rhpds-gitea-jjrhw                                          1/1     Running     0             31m
gitea                                  code-694b97bbf5-xk848                                             1/1     Running     0             28m
gitea                                  deploy-gitea-8fs9l                                                0/1     Completed   0             31m
gitea                                  postgresql-code-c45c7d5cc-nwbwr                                   1/1     Running     0             29m
gitea                                  setup-gitea-admin-s2tx4                                           0/1     Completed   0             31m
kube-system                            csi-snapshot-controller-5d77bbb59c-h2swq                          1/1     Running     0             32m
oc-mirror                              registry                                                          1/1     Running     0             31m
oc-mirror                              run-oc-mirror-p2zzv                                               1/1     Running     3 (10m ago)   31m
ocp-agent-install                      install-iso                                                       1/1     Running     0             31m
openshift-dns                          dns-default-7jt67                                                 2/2     Running     0             31m
openshift-dns                          node-resolver-x25vn                                               1/1     Running     0             32m
openshift-ingress                      router-default-7567c7c4df-s2tvt                                   1/1     Running     0             32m
openshift-operator-lifecycle-manager   catalog-operator-7b75665d5b-qf5pl                                 1/1     Running     0             32m
openshift-operator-lifecycle-manager   olm-operator-6d4dd7cd64-x2894                                     1/1     Running     0             32m
openshift-ovn-kubernetes               ovnkube-master-fz5t4                                              4/4     Running     1 (31m ago)   32m
openshift-ovn-kubernetes               ovnkube-node-jxgkq                                                1/1     Running     1 (31m ago)   32m
openshift-service-ca                   service-ca-5b4769d488-jntnk                                       1/1     Running     0             32m
openshift-storage                      lvms-operator-86566ddc69-x9w2l                                    1/1     Running     0             32m
openshift-storage                      vg-manager-nlrqd                                                  1/1     Running     0             31m
```

At this point, connect your computer to the internal demo network - you should get an address in the `192.168.100.0/24` subnet, and have internet access.

###  3.3. <a name='SetuptheSNOACP'></a>Setup the SNO (ACP)
The ACP setup is an agent-based install using a local mirror registry located on IPC4. A job on IPC4 will generate the installation ISO for you, all you need to do is download it, mount it to the target installation device, and boot from it. The install should happen automatically from there.

To download the installation ISO, grab it from IPC4:

```bash
$ curl -k https://serve-iso-ocp-agent-install.apps.ipc4.sps2025.com/agent.x86_64.iso -o agent.iso
```

Mount this media to the target installation device (USB drive, etc), and boot from it. The cluster installation should begin and complete automatically.

The cluster kubeconfig and kubeadmin-password files are also available on IPC4:

```bash
$ curl -k https://serve-iso-ocp-agent-install.apps.ipc4.sps2025.com/auth/kubeconfig -o kubeconfig
$ curl -k https://serve-iso-ocp-agent-install.apps.ipc4.sps2025.com/auth/kubeadmin-password -o kubeadmin-password
```

To watch the installation process, two methods are useful:

1. SSH into the CoreOS node and run `sudo journalctl -f`
2. Watch the operators come up: `watch -d "oc get co"`

The cluster has baked-in manifests that will be deployed during the install - these should bootstrap GitOps, and link back to Gitea on IPC4.

You can easily access the cluster from IPC3 (copying over `kubeconfig` file) while leaving IPC4 for local `microshift` access.  

>[!TIP]
> In case you lost access to Single Node OpenShift (ACP) for any reasons you should still be able to access the physical node given you provided an authorized ssh key while installing.  
> Use that and just `ssh core@192.168.100.10` into it.  
> Once inside you can reuse the local kubeconfig 
> `$ export KUBECONFIG=/etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/lb-ext.kubeconfig` 
> here is also the KCS on how to regenerate a valid `kubeconfig`:  https://access.redhat.com/solutions/7137471

####  3.3.1. <a name='SetupACPOperatorCatalogfordisconnectedscenario'></a>Setup ACP Operator Catalog for disconnected scenario
Based on a [blog entry](https://www.redhat.com/en/blog/deploying-red-hat-openshift-operators-disconnected-environment) we can now disable the default OpenShift catalogs, which otherwise in a disconnected environment would just trigger unnecessary errors. Let's disable the default OperatorHub catalog sources first:

```bash
$ oc patch OperatorHub cluster --type json -p '[{"op": "add", "path": "/spec/disableAllDefaultSources", "value": true}]'
```

Create a new catalog referring to your private registry using the YAML files generated by the oc-mirror plugin output, accessible from IPC4.

```bash
$ oc debug -n oc-mirror pods/run-oc-mirror-5xcfd 
Starting pod/run-oc-mirror-5xcfd-debug-j5zk5 ...
Pod IP: 10.42.0.36
If you don't see a command prompt, try pressing enter.
sh-5.1$ ls
oc-mirror  oc-mirror-workspace	oc-mirror.tar.gz
sh-5.1$ cd oc-mirror-workspace/
sh-5.1$ ls
publish  results-1773163370  results-1773218678
sh-5.1$ cd results-1773218678/
catalogSource-cs-gitea-catalog.yaml          charts/                                      mapping.txt                                  
catalogSource-cs-redhat-operator-index.yaml  imageContentSourcePolicy.yaml                release-signatures/                          
sh-5.1$ cat results-1773218678/catalogSource-cs-redhat-operator-index.yaml 
apiVersion: operators.coreos.com/v1alpha1
kind: CatalogSource
metadata:
  name: cs-redhat-operator-index
  namespace: openshift-marketplace
spec:
  image: registry.oc-mirror.svc.cluster.local:5000/redhat/redhat-operator-index:v4.20
  sourceType: grpc
```

Now you can create the ICSP file on the cluster pointing to the mirror registry (remember to change the internal URL `registry.oc-mirror.svc.cluster.local:5000` with `registry-oc-mirror.apps.ipc4.sps2025.com`):

```bash
$ oc apply -f imageContentSourcePolicy.yaml
```

You should now be able to access the catalog and see only the mirrored operators:

![disconnected catalog](image.png)

Make sure to change any catalog source to the new local one, in particular the **GitOps operator** that is installed as part of the bootstrap procedure and the rest of the Operators deployed with **acp-standard-services** 

And in case there are some images that you mirrored by **Tag** instead of **Digest**, make sure to update the **ImageTagMirrorSet** of the cluster:

```yaml
apiVersion: config.openshift.io/v1
kind: ImageTagMirrorSet
metadata:
  name: mirror-config
spec:
  imageTagMirrors:
    - source: registry.redhat.io/openshift4/ose-cli
      mirrors:
      - registry-oc-mirror.apps.ipc4.sps2025.com/openshift4/ose-cli
    
```

>**NOTE**  
> Gitops will try to install all acp-standard-services among which is Local Storage with LVM Operator. If you have a prexisting installation you would need to wipe the local volumes to make sure the installation succeeds with something like this directly on node0 (ACP):
>
>```bash
>sh-5.1# vgreduce node0-local-storage --removemissing
>  WARNING: Couldn't find device with uuid fkC1B6-kH4a-2s1p-JoAj-i5cJ-Dhl1-c4LyMy.
>  WARNING: VG node0-local-storage is missing PV fkC1B6-kH4a-2s1p-JoAj-i5cJ-Dhl1-c4LyMy (last written to [unknown]).
>  WARNING: Couldn't find device with uuid fkC1B6-kH4a-2s1p-JoAj-i5cJ-Dhl1-c4LyMy.
>  Wrote out consistent volume group node0-local-storage.
>sh-5.1# vgs
>  VG                  #PV #LV #SN Attr   VSize  VFree 
>  node0-local-storage   1   0   0 wz--n- <1.75t <1.75t
>sh-5.1# pvs
>  PV           VG                  Fmt  Attr PSize  PFree 
>  /dev/nvme1n1 node0-local-storage lvm2 a--  <1.75t <1.75t
>sh-5.1# vgremove node0-local-storage
>  Volume group "node0-local-storage" successfully removed
>sh-5.1# pvremove /dev/nvme1n1
>  Labels on physical volume "/dev/nvme1n1" successfully wiped.
>sh-5.1# pvremove /dev/nvme0n1
>```

####  3.3.2. <a name='AddingmirroringnewcontainerimageonACP'></a>Adding / mirroring new container image on ACP
How to use a new image not included in the original ACP Mirror installation:

- build the image and push it to a public repo (like Quay.io)
- add it to the oc-mirror/configmap.yaml file
- apply the new configuration: `$ oc -n oc-mirror apply -f /etc/microshift/manifests.d/oc-mirror/configmap.yaml`
- rerun the import images job by creating and applying a copy of `/etc/microshift/manifests.d/oc-mirror/job.yaml` or delete the job and restart **microshift**
- the configmap for `install-config.yaml` of the cluster is immutable (since the cluster is installed) so you would need to modify on the ACP (SNO) the CRD `ImageDigestMirrorSet` to map the new image to the corresponding image on the mirror registry
- beware if you are using Tags to identify images (instead of Digest) you should modify instead the `ImageTagMirrorSet`:

```bash
$ oc -n oc-mirror get job run-oc-mirror -o json | \
jq -r '.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration"' | \
oc -n oc-mirror replace --save-config --force -f -
```

####  3.3.3. <a name='Additionaldisconnectedprocedures'></a>Additional disconnected procedures

Some additional tweaks:

- Disabled [Insights reporting](https://docs.redhat.com/en/documentation/openshift_container_platform/4.17/html-single/support/index#insights-operator-new-pull-secret_remote-health-reporting)
- Disabled cluster updates checks: cleared `spec.channel` in the ClusterVersion object
- configured NTP in disconnected environment with [MachineConfig](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/machine_configuration/machine-configs-configure#installation-special-config-chrony_machine-configs-configure), pointing at IPC4 NTP service running on Microshift (UDP:123) Master `MachineConfig` is [required](images/ntp/99-master-chrony.bu)
- added local users using [htpasswd identity provider](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/authentication_and_authorization/configuring-identity-providers). You can check the systems credentials repo for a list of created users.
- I also setup for good practice a Script that wakes up and shutdowns ACP Monday to Friday (office hours), using IPMI, ssh and Ansible — see [§2.7](#AutomatingtheSNOACPpowercycle) for the full setup.  
- I added Flightctl on IPC4 to manage any Bootc image in this environment. You can find that at https://ui.apps.ipc4.sps2025.com accessible from IPC3 browser. 
- I deployed it with:
  ```bash
  $ oc create ns flightctl
  $ helm upgrade --install  --version=1.4.1  --namespace flightctl     flightctl oci://quay.io/flightctl/charts/flightctl     --set global.baseDomain=apps.ipc4.sps2025.com     --set global.exposeServicesMethod=route  --set global.auth.insecureSkipTlsVerify=true --set ui.auth.insecureSkipTlsVerify=true --set db.builtin.storage.size=10Gi
  $ oc adm policy add-scc-to-user privileged -z flightctl-delta-worker -n flightctl
  $ oc rollout restart deployment/flightctl-delta-worker -n flightctl
  $ oc adm policy add-scc-to-user privileged -z flightctl-imagebuilder-worker -n flightctl
  $ oc rollout restart deployment/flightctl-imagebuilder-worker -n flightctl
  ```
- to login you can generate a service account token like this: `oc create token flightctl-admin -n flightctl --duration=24h` directly on IPC4 which is running *Microshift* and *Flightctl*. Flightctl cli tool is also found on IPC4 so you can generate the config and the token like this:  
  ```bash
  $ oc create token flightctl-admin -n flightctl --duration=100h
  $ flightctl login https://api.apps.ipc4.sps2025.com -t ${K8S_TOKEN}
  $ flightctl certificate request --signer=enrollment --expiration=365d --output=embedded > config.yaml
  ```
![alt text](image-3.png)
- Flightctl manages IPC4 itself
  ![alt text](image-4.png)

###  3.4. <a name='SetupNvidiaJetsondevice'></a>Setup Nvidia Jetson device
You can follow the instructions [here](https://github.com/lucamaf/edge-defect-detector#flashing-your-nvidia-device-to-latest-jetpack) to flash the device and then build a Bootc Image for it.  

###  3.5. <a name='SetupGroovIOModules-GRV-R7-MM1001'></a>Setup Groov IO Modules - GRV-R7-MM1001
Detailed [specs and manual](workloads/ETH-IP-IO-Module/2324_groov_RIO_Users_Guide.pdf) for GroovIO Opto22.  
Additional [quick start online](https://corsosystems.com/posts/configuring-an-opto22-groov-rio)  

To find the IO on the network install [groov find](workloads/ETH-IP-IO-Module/groovFind.exe)

> On Windows make sure you are on the same network subnet as the devices to look for them with this discovery tool. You might have to setup the IP addresses manually

![alt text](image-6.png)

There are 2 identical IO Modules installed.

You can use the credentials found in [here](https://github.com/RedHatEdge/sps-2025-systems) to access the web interface to configure the IO Module.  

![alt text](image-5.png)

![alt text](image-11.png)

Inside the web console you can also change the IP address of the IO Module.  

![alt text](image-12.png)


###  3.6. <a name='SetupAppliedMotionServoDrive-TSM23X3B-IP'></a>Setup AppliedMotion Servo Drive - TSM23X3B-IP
![alt text](image-14.png)  

Detailed [specs and manual](workloads/ETH-IP-StepServoDrive/TSM23XB-IP-Hardware-Manual-920-0155B.pdf) for TSM23X3B-IP 

To find the drive on the network install the [step-servo-tuner](workloads/ETH-IP-StepServoDrive/Step-Servo-Quick-Tuner-Setup-3.0.21.1120(AMP).exe)

> On Windows make sure you are on the same network subnet as the devices to look for them with this discovery tool. You might have to setup the IP addresses manually  

On connecting the Drive you will be asked if you want to download the current configuration  

![alt text](image-7.png)
![alt text](image-8.png)
You can change the IP address in the following interface, by first selecting which network interface to use for discovering:    

![alt text](image-9.png)
![alt text](image-10.png)

###  3.7. <a name='AutomatingtheSNOACPpowercycle'></a>Automating the SNO (ACP) power cycle

The Dell server running the SNO (ACP) doesn't need to be powered on outside working hours, so it's cycled automatically Monday-Friday via a pair of Ansible playbooks, each triggered by its own systemd timer. Everything is in the [automate-cycle](automate-cycle/) folder, run from IPC3 (same host referenced in [§2.1](#Basicsetup)):

| File | Role |
|---|---|
| `sno_on.yaml` | Powers the host on via IPMI and waits for OpenShift to come back healthy |
| `sno_off.yaml` | Gracefully shuts the host down |
| `sno_on.timer` / `sno_on.service` | Runs `sno_on.yaml` Mon-Fri at 10:00 (`Europe/Paris`) |
| `sno_off.timer` / `sno_off.service` | Runs `sno_off.yaml` Mon-Fri at 18:00 (`Europe/Paris`) |
| `inventory.ini` | `[sno_hosts]` (the CoreOS node itself) and `[ipmi_hosts]` (unused by the current plays, kept for reference) — gitignored, environment-specific |
| `ansible.cfg` | Points Ansible's log output at `/home/admin/.ansible/logs/sno_on.log` |

**`sno_on.yaml`** runs as two plays:

1. Against `localhost` — registers the BMC/IPMI address (`192.168.100.60`) and the node's real SSH address (`192.168.100.10`) as in-memory inventory hosts, powers the host on via `community.general.ipmi_power`, then waits (up to 5 minutes) for SSH to come up on the node.
2. Also against `localhost` — pauses a further 10 minutes to cover the Dell hardware's slow POST/boot sequence, then polls `https://api.acp.sps2025.com:6443/healthz` (up to 10 retries, 15s apart) until the OpenShift API reports healthy.

**`sno_off.yaml`** runs as two plays:

1. Against `localhost` — queries the cluster for every `VirtualMachine` object (OpenShift Virtualization/KubeVirt), finds the ones currently running (this cluster hosts the Windows VMs from [§3.3.4](#CodesysIDEwin11onOCP-V)/[§3.3.6](#FTView-Win2019VM)), and patches each to `spec.running: false` — the KubeVirt-native way to request a graceful ACPI shutdown of the guest OS, equivalent to `virtctl stop`. It then polls each VM's status and waits for it to actually report `Stopped` (up to 5 minutes per VM) before moving on, so the host shutdown below never races a VM that's still mid-shutdown.
2. Against `sno_hosts` — connects to the node as user `core` and issues `shutdown -h +5` (a 5-minute graceful delay), fired asynchronously so the playbook doesn't block waiting for the host to actually go down.

> [!NOTE]
> The VM-shutdown play needs the `kubernetes.core` Ansible collection (`ansible-galaxy collection install kubernetes.core`) and a working kubeconfig for the SNO cluster on whatever host runs the playbook (IPC3) — the `kubeconfig_path` variable at the top of `sno_off.yaml` defaults to `/home/admin/.kube/config`, adjust it to match wherever that's actually kept (see [§2.3](#SetuptheSNOACP) for how the kubeconfig is obtained). It stops *every* running VM cluster-wide rather than a hardcoded list, so it doesn't need updating if VMs are added or renamed later.

> [!NOTE]
> The `sno_on.service`/`sno_off.service` units as written reference `/home/admin/Scripts/{ansible.cfg,inventory.ini,sno_on.yaml,sno_off.yaml}` rather than this repo's `automate-cycle/` path — that's where they're actually deployed on IPC3 today. Keep that in mind if you redeploy from this repo: either update the `ExecStart`/`ANSIBLE_CONFIG` paths in the unit files to point at `automate-cycle/`, or copy/symlink the folder's contents into `/home/admin/Scripts/` to match what's currently installed.

To install from scratch on a host that will run the timers:

```bash
$ cp automate-cycle/sno_on.service automate-cycle/sno_on.timer \
     automate-cycle/sno_off.service automate-cycle/sno_off.timer \
     ~/.config/systemd/user/   # or /etc/systemd/system/ for a system-wide unit, adjusting paths in the .service files accordingly
$ systemctl --user daemon-reload
$ systemctl --user enable --now sno_on.timer sno_off.timer
```


##  4. <a name='Workloads'></a>Workloads
Basically eveything under [this folder](workloads/)

###  4.1. <a name='IPC4'></a>IPC4
####  4.1.1. <a name='GitOpsGiteamanualdeployment'></a>GitOps & Gitea manual deployment 

Gitea and GitOps are preinstalled, but we will add the steps here in case you want to reproduce the gitops style deployment somewhere else.

First install Red Hat GitOps Operator, this will automatically deploy an ArgoCD instance, accessible from inside the cluster and with the local cluster already imported. You can login using the OpenShift integrated OAuth.

Then you would need to install Gitea. There is Red Hat maintained operator [here](https://github.com/rhpds/gitea-operator).  

You can create the operator by simply applying the YAML files from the Github repository

`$ oc apply -k https://github.com/rhpds/gitea-operator/OLMDeploy`

This installs the operator cluster wide - which means you (or your users) can create instances of Gitea in any project on the cluster.

Create a new project for your Gitea instance:

```bash
$ oc new-project gitea
```

The Gitea Operator can set up a PostgreSQL database alongside the Gitea Pod. This is the default deployment.

If an Admin User ID is specified you can specify a password for the admin user as well. If no password is specified a password is generated with a certain length. The length of the generated password can be set via the password length variable.  
The operator will report the status of the admin user creation as well as the user password in the fields `.status.adminSetupComplete: true` and `.status.adminPassword`.  
To deploy a simple Gitea instance:

```yaml
apiVersion: pfe.rhpds.com/v1
kind: Gitea
metadata:
  name: my-gitea
  namespace: gitea
spec:
  giteaAdminEmail: admin@example.com
  giteaAdminPassword: ''
  giteaAdminPasswordLength: 12
  giteaAdminUser: admin
  giteaSsl: true
  giteaVolumeSize: 4Gi
  postgresqlVolumeSize: 4Gi```
```

You can now create a repo on Gitea and sync that to ArgoCD.  

In case Gitea certificate is self signed you can use the following option in git:  

` -c http.sslVerify=false `

In case you want to deploy applications across different spoke / managed clusters beside the local one you can follow this [tutorial](https://developers.redhat.com/articles/2025/06/24/how-automate-multi-cluster-deployments-using-argo-cd?source=sso).  

![gitea repo](workloads/gitea/gitea-repo.png)  

![gitea repo](workloads/gitea/argocd-repo.png)  

![gitea repo](workloads/gitea/argocd-repo-connection.png)  

We can now create helm charts and / or kustomize files to sync Applications to managed clusters.  
The basic ACP services have already been deployed and the source can be found [here](https://github.com/RedHatEdge/acp-standard-services-public/tree/dev)  

###  4.2. <a name='NvidiaJetson'></a>Nvidia Jetson  
####  4.2.1. <a name='Defectdetectorapplication'></a>Defect detector application  
For Device flashing you can find the instructions [here](https://github.com/lucamaf/edge-defect-detector#installing-rhel-imagemode-98-on-nvidia-jetson)  

For building the Defect Detector Application you can find the instructions [here](https://github.com/lucamaf/edge-defect-detector#how-to-build-and-run-the-container)  

The training of the model based on the annotated images was already executed using [LabelStudio as explained](https://github.com/lucamaf/edge-defect-detector/tree/main#how-to-train-the-model) and the dataset of images is [here in case you want to train more the model](workloads/defect-detector-jetson/annotated-images-yolo-31082024/)

You can either use Flightctl to deploy Quadlets for autostarting Defect Detector Application and AMQ Artemis or [manually deploy them](https://github.com/lucamaf/edge-defect-detector#how-to-start-everything-automatically-at-system-boot)  

![alt text](image-16.png)  

**Using the correct model**: the app loads its YOLO weights from `models/best.pt` by default (overridable via the `MODEL_PATH` environment variable), and that folder is **bind-mounted** into the container at runtime (`-v "$(pwd)/models":/app/models` in the manual run command, or the equivalent volume in the Quadlet unit) rather than baked into the image — so switching models is just a matter of replacing the file on the host, no rebuild required. **`app.py` itself does not need any changes** for this — the model-loading mechanism already supports swapping weights this way.

The correct, currently-working model file is tracked in this repo at [`workloads/defect-detector-jetson/models/best-hat.pt`](workloads/defect-detector-jetson/models/best-hat.pt) (`best.pt` also found in the same repo, classifies defective metal pieces instead). To use it:

1. Copy/sync `workloads/defect-detector-jetson/models/best-hat.pt` to the `models/` directory the container/Quadlet actually mounts on the Jetson (i.e. wherever you run the `podman run`/Quadlet command from — see the [build/run instructions](https://github.com/lucamaf/edge-defect-detector#how-to-build-and-run-the-container) for the exact working directory).
2. Adjust the env variables **PIECE_CLASS_NAME** and **DEFECT_CLASS_NAME** accordingly
3. **Restart** the Defect Detector Application container/service — the model is loaded once at process startup, not hot-reloaded, so replacing the file alone isn't enough; the running process needs to pick it up on a fresh start.

![alt text](image-17.png)

> [!NOTE]  
> Given the model was trained with different light conditions (most likely) I suggest to lower the minimum confidence and deploy the defect-detector application with the following environment variable values:  
>`Environment=PIECE_MIN_CONFIDENCE=0.3`  
>`Environment=YOLO_IOU_THRESHOLD=0.3`  
>`Environment=PIECE_CLASS_NAME='red-hat'`  
>`Environment=DEFECT_CLASS_NAME='scratch'`  

The resulting payload sent to `defect_detection/results` topic is in this format:  

```json
{
  "piece_present": true, 
  "piece_count": 1, 
  "defective": true, 
  "confidence": 0.659, 
  "timestamp": "2026-08-17T13:10:13", 
  "piece": 3
}
```
###  4.3. <a name='SingleNodeOpenshiftACP'></a>Single Node Openshift (ACP)  
####  4.3.1. <a name='MESCriticalManufacturing'></a>MES Critical Manufacturing

The [oc-mirror job](images/ipc4/oc-mirror/) mirrors all required CM MES images to the local registry on ipc4 for disconnected installation.

**Initial setup or re-installation:**

1. Download the offline installer artifacts from the CM DevOps Portal.
2. Extract the `CustomerEnvironment_cmf-sps-demo-agent-*.zip` and locate `criticalmanufacturing.io-cred-secret.yaml`.
3. Decode the `.dockerconfigjson` field from that secret and merge the `criticalmanufacturing.io` auth entry into the oc-mirror pull secret:
   - **Fresh install:** add to the pull secret in the ipc4 install variables before running the installer.
   - **Existing install:** update `/etc/microshift/manifests.d/oc-mirror/secret.yaml` directly on ipc4, then restart MicroShift.

**Version update:**

1. Update the image tags for all MES images in the [oc-mirror configmap](images/ipc4/oc-mirror/configmap.yaml).
2. Update the pull secret as above if the CM credentials have changed.
3. Restart MicroShift to re-run the oc-mirror job.

####  4.3.2. <a name='GermanEdgeCloudOncite'></a>German Edge Cloud Oncite

- Pull Secret: add pull secret from GEC to `run-oc-mirror-configjson-secret` secret under `oc-mirror` namespace. To do that modify it at the origin under `/etc/microshift/manifests.d/oc-mirror/secret.yaml` and restart Microshift
- Image list: update the list of mirrored images under `/etc/microshift/manifests.d/oc-mirror/configmap.yaml` with the [images listed](workloads/GEC/HelmCharts/oncite-container-refs.txt), delete the ran job (`run-oc-mirror`) and restart Microshift to let the mirror job run
- Modify the BASEDOMAIN value in the helm chart with a valid one
- Charts available and version  
  dps-operators - 26.2.0  
  oncite-dps - 26.2.6  
  doctrain - 9.1.0-rc.0  
  k6doctrain - 9.1.0-rc.2  
- ImageTagMirrorSet: since all images for Oncite are mirrored based on *tag* and not *digest*, we would need to delete and recreate the `ImageTagMirrorSet` of the cluster and add all [needed mapping](workloads/GEC/HelmCharts/bytag-mirror.yaml)
- Installation: install first the Helm charts (we are overriding kafka operator version because of installed kubernetes version) and then the application itself
  
  ```bash
  $ oc new-project oncite-dps
  $ helm install dps-operators charts/dps-operators-26.2.0.tgz -f kafka-operator-values.yaml
  $ helm install oncite-dps -f oncite-dps-value-overwrite.yaml charts/oncite-dps-26.2.6.tgz
  ```
- created a dedicated admin user on cluster (`gec`)
- installed **acme.sh** on **IPC3** to generate a valid certificate for the SPA [application Ingress](https://oncite.apps.acp.sps2025.com). Had to buy a valid domain (**sps2025.com**) to perform validation on AWS Route53


####  4.3.3. <a name='MQTTBroker'></a>MQTT Broker

We will be using Mosquitto as MQTT Broker, you can find the related manifests in the [folder](workloads/mqtt-broker/)
These can be pushed to our Gitea repo and synced as ArgoCD Application.

>[!NOTE] Make sure that ArgoCD can manage deployment over other [namespaces](https://access.redhat.com/solutions/7007638) and clusters first.  

![app-configuration](workloads/mqtt-broker/app-config-argocd.png)

![sync](workloads/mqtt-broker/argocd-sync.png)

![openshift](workloads/mqtt-broker/openshift-mqtt.png)  

You can now access the broker using a client like [MQTT5 Explorer](https://github.com/Omniaevo/mqtt5-explorer). You would require with the current configuration a valid username / password `admin:password`  

![mqtt explorer](workloads/mqtt-broker/mqtt-explorer.png)

####  4.3.4. <a name='CodesysIDE-Win11onOCP-V'></a>Codesys IDE - Win11 on OCP-V

Windows VM creation adapted from [here](https://github.com/kubevirt/kubevirt-tekton-tasks/tree/main/templates-pipelines/windows-efi-installer)

> For the full picture of how the CODESYS project itself maps to the physical demo stand's field devices and network, see [workloads/Codesys/CODESYS-Workflow.md](workloads/Codesys/CODESYS-Workflow.md).

1. Obtain Windows 11 ISO download URL
    - Go to https://www.microsoft.com/en-us/software-download/windows11
    - Fill in the edition and English language (other languages need to be updated in windows11-autounattend ConfigMap) and go to the download page.
    - Right-click on the 64-bit download button and copy the download link. The link should be valid for 24 hours.
2. Download WIN11 iso on IPC3  
   `$ curl "https://software.download.prss.microsoft.com/dbazure/Win11_25H2_EnglishInternational_x64.iso?t=A_TOKEN" -o win11_x64.iso`
3. Create a new project (for example `codesys`)
4. Create the configmap that contains the [unattended.xml file](https://raw.githubusercontent.com/kubevirt/kubevirt-tekton-tasks/refs/heads/main/release/pipelines/windows-efi-installer/configmaps/windows-efi-installer-configmaps.yaml):  
   `$ oc --kubeconfig kubeconfig -n codesys create -f workloads/WIN11-VM/windows-efi-installer-configmaps.yaml`  
5. Run the pipeline that download, imports, create golden image of WIN11 (using unattended configuration) and delete the temp VMI:  
   `$ oc --kubeconfig kubeconfig create -f workloads/WIN11-VM/pipelineruns.yaml`  
6. Before starting the VM (*Create VM from InstanceType*), make sure to assing a `e1000` network driver to the VMI, Windows doesn't like `virtio` card much at first installation. After that, make sure to make to switch, since `virtio` network card is much more performant (after installing the `virtio-win` drivers). 
7. In case you find with a smaller disk than expected, you can force delete the Recovery Partition(s) using `cmd`:
   - Open the Windows Start menu, type `cmd`, right-click Command Prompt, and choose Run as administrator
   - Type `diskpart` and press Enter to launch the tool
   - Type `list disk` to view all connected storage drives
   - Type `select disk X` (replace X with the disk number that contains your recovery partition, such as disk 0)
   - Type `list partition` to display all partitions on that disk
   - Identify the recovery partition number from the list (look for type "Recovery" or a matching size)
   - Type `select partition Y` (replace Y with the recovery partition number, such as partition 4)
   - Type `delete partition override` to force-delete the protected partition without disabling the recovery agent first
   - Open **Disk Management** from the Start menu
   - Right-click your primary C: drive and select Extend Volume
8. Enable Remote desktop in Windows and create a NodePort service to access WIN11 remotely  
9. Add optional feature OpenSSH server to Windows and enable ssh access, while adding a NodePort to it too
10. Download Codesys IDE 3.5 SP22 and install complete
11. Install Codesys Virtual Control for Linux SL too (the vPLC component)
12. Copy the project archive you find [here](workloads/Codesys/09_19_426pmRedHat_Demo_MarketingStand_Working.projectarchive). Remember to use GIT LFS to push and pull this file.  

In case you cannot connect, make sure to check this blog entry to terminate installation offline: https://medium.com/@zorozeri/windows-11-arm-having-no-network-connection-on-vmware-fusion-pro-5b06e894811e  

####  4.3.5. <a name='CodesysApplication'></a>Codesys Application
On opening the [projectarchive](workloads/Codesys/RedHat_Demo_MarketingStand_Working_IMPROVED-ABSOLUTE.projectarchive) with Codesys IDE, do not update any library (as suggested) and download the missing devices description (with right click).
For Groov RIO you can find the missing Codesys package in the [Opto22 store](https://www.opto22.com/support/resources-tools/downloads/opto-22-library-package-for-codesys-development-sy)  
Install it and the then right-click and perform an **Update device**, keep the preselected one, and click **Update**  

![alt text](image-13.png)

For the AppliedMotion servo, install the [EDS](workloads/ETH-IP-StepServoDrive/TSM23XIP-XD%20r3.03.eds), from the **Device Repository** in Codesys IDE and the warning should clear.

![alt text](image-15.png)

Once these steps are completed you can move to the dedicated documentation on [how to operate](workloads/Codesys/CODESYS-Workflow.md#how-the-flow-works-operators-pov) Codesys Application and how to [deploy it manually](workloads/Codesys/CODESYS-Workflow.md#4-manual-deployment-of-the-codesys-application-to-softplc) as a container to an IPC

**Operator's-eye view of the running application** — the physical stand and what each part does:

![Demo stand annotated](image-18.png)  
*[original diagram](https://app.diagrams.net/#G1nafMcz4oA_08DUpREM1S5jCziQ4VeVl_#%7B%22pageId%22%3A%22oqdLFQcAnJ3wYx7_nz2n%22%7D)*

- **Camera** — inspects each piece once the disk stops moving.
- **Disk** — holds 4 pieces at 4 fixed positions, indexes one position per cycle.
- **Stack Light** — Yellow blinking = Standby, Green (3s) = piece OK, Red = defective piece, hold for acknowledge.
- **Buttons** — Green starts the run; Red stops it, and also doubles as the acknowledge button while a defective piece is being held (red light on).

And the flow those parts go through, start to stop:

```mermaid
flowchart TD
    STANDBY["🟡 STANDBY&nbsp;&nbsp;&nbsp;Yellow stack light blinking&nbsp;&nbsp;&nbsp;Green button LED blinking"]
    START(["Press Green Button&nbsp;&nbsp;or send MQTT 'start'"])

    subgraph RUNNING["RUNNING — repeats automatically"]
        direction TB
        INDEX["Motor indexes to the next position"]
        SETTLE["Brief pause &mdash; disk settles before the camera looks"]
        ANALYZE["Camera + AI checks the piece"]
        GOODCHECK{"Defective?"}
        GOOD["🟢 Green light &mdash; 3 seconds"]
        BAD["🔴 Red light + Red button LED stay ON &mdash; cycle paused"]
        ACK(["Press Red Button&nbsp;&nbsp;or send MQTT 'continue'"])

        INDEX --> SETTLE --> ANALYZE --> GOODCHECK
        GOODCHECK -- "No, piece OK" --> GOOD --> INDEX
        GOODCHECK -- "Yes, defective" --> BAD --> ACK --> INDEX
    end

    STOP(["Press Red Button (outside a hold)&nbsp;&nbsp;or send MQTT 'stop' &mdash; any time"])

    STANDBY --> START --> RUNNING
    RUNNING -.-> STOP -.-> STANDBY

    classDef standby fill:#fff9c4,stroke:#f9a825;
    classDef good fill:#c8e6c9,stroke:#2e7d32;
    classDef bad fill:#ffcdd2,stroke:#c62828;
    classDef action fill:#e3f2fd,stroke:#1565c0;
    class STANDBY standby;
    class GOOD good;
    class BAD bad;
    class START,ACK,STOP action;
```

`'stop'` can be sent at any point during `RUNNING` — including while a defective piece is being held — and always stops the run. The physical Red Button is contextual instead (Stop normally, Acknowledge during a hold), since there's only the one button; `'continue'` is the dedicated MQTT equivalent of acknowledging a hold. Full detail, including the underlying state machine and MQTT topics, is in [CODESYS-Workflow.md](workloads/Codesys/CODESYS-Workflow.md#7-defect-check-workflow-improved).

####  4.3.6. <a name='FTView-Win2019VM'></a>FTView - Win2019 VM
You can find the zipped image here: https://drive.google.com/file/d/15HqzSuJ-Bt8H59C7CkSe4P1LT49a9kGi/view?ts=6920940b
Unzip it with: `$ gzip -d SPS/sps-2025/workloads/FTView-VM/export-ftview-win2019.img.gz`

####  4.3.7. <a name='OPCUAManufacturingServersimulatedprocess'></a>OPCUA Manufacturing Server (simulated process)

Based on [this](https://github.com/lucamaf/edge-manufacturing-server?tab=readme-ov-file) we will be deploying a NOdeRED based OPCUA server, which simulates a process with multiple sensors.

####  4.3.8. <a name='OPCUAMQTTgatewayTakebishi'></a>OPCUA / MQTT gateway (Takebishi)

####  4.3.9. <a name='Defectrecognitionapplicationsimulatedprocess'></a>Defect recognition application (simulated process)

This will run on ACP and will be simulating the defects recognition machine learning app (that should be running on Nvidia GPU). Based on random function it will be providing an output on a **MQTT Broker** topic following this [source](https://medium.com/@API4AI/mes-integration-real-time-defect-feeds-to-erp-a54c9243bdfc):  

```json
{
  "defect_type": 1,
  "defective": true,
  "confidence_score": 0.05,
  "timestamp": "2024-11-20T15:30:00Z",
  "line_id": 24,
  "station_id": 10,
  "batch_id": "X345678",
  "id": 12001
}
```

You can find the relative manifests in the [folder](workloads/defect-rec-sim/)

![app logs](workloads/defect-rec-sim/app-logs.png)

####  4.3.10. <a name='HMIopensourceconnectedtoMQTTBroker'></a>HMI open source connected to MQTT Broker



####  4.3.11. <a name='DelliDracServiceModule'></a>Dell iDrac Service Module

Installed the ISM container on ACP to provide more detailed information about the server and running OS to iDrac.

###  4.4. <a name='XentaraModbuscontrolalternative'></a>Xentara (Modbus control alternative)

A second, independent control path for the same buttons/traffic-light/servo-motor field devices covered in [§3.5](#SetupGroovIOModules-GRV-R7-MM1001)/[§3.6](#SetupAppliedMotionServoDrive-TSM23X3B-IP), built on [Xentara](https://www.xentara.io/) talking Modbus/TCP, instead of CODESYS talking EtherNet/IP. **Runs on IPC1** (`control1-rt.sps2025`, built from `images/ipc1/`), separate from the CODESYS vPLC on **IPC2**. Sequencing logic (green button → spin 90°, pause 2s, repeat; red button → stop; traffic light mirrors run state) is implemented as a Xentara C++ Control plugin, since a plain Xentara model file has no branching/state-machine primitive.

**The servo drive is currently switched into Modbus/TCP mode for this workload — the CODESYS path (§3.6) cannot drive the real servo until it's switched back**, since the drive only supports one fieldbus protocol at a time. Full detail — hardware/address mapping, the control plugin, how to build it (verified working via `docker.io/xentara/xentara-build`), and known open items — is in [workloads/xentara/README.md](workloads/xentara/README.md).

##  5. <a name='AccesstosystemsforSPS2025'></a>Access to systems for SPS 2025  

Please check the repo to find all systems credentials and licensing information [here](https://github.com/RedHatEdge/sps-2025-systems)

>[!IMPORTANT]
> **ON RESTART**, when connecting to a new WAN network remember to change the `/etc/microshift/manifests.d/dns/configmap.yaml` with the correct local nameservers assigned by the public WAN on IPC4