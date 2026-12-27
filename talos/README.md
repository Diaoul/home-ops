# Talos Patching

Machine configs are assembled by [topf](https://postfinance.github.io/topf/) from
`topf.yaml` plus the strategic merge patches in this directory.

<https://www.talos.dev/latest/talos-guides/configuration/patching/>

## Patch Directories

Patches merge in this order, alphabetically within each directory, with later
patches taking precedence:

- `all/`: applied to every node
- `control-plane/`: applied to control-plane nodes
- `worker/`: applied to worker nodes
- `node/${hostname}/`: applied to the node with the specified name

Filenames follow the numbering used by
[onedr0p/cluster-template](https://github.com/onedr0p/cluster-template), so the
`60-encryption` and `61-kernel-modules` slots are left free for those upstream
patches; local additions start at `62-`.

Files ending in `.yaml.tpl` are Go-templated per node; see the
[topf configuration model](https://postfinance.github.io/topf/main/configuration-model/)
for the available template variables. Cluster-wide values (cert SANs, CIDRs) live
under `data:` in `topf.yaml` and are reachable as `.Data.<key>`.

## What is and is not committed

| Path                                                    | Committed | Note                                                     |
| ------------------------------------------------------- | --------- | -------------------------------------------------------- |
| `topf.yaml`, `schematic.yaml`, `all/`, `control-plane/` | yes       | no secrets                                               |
| `bitwarden.key`                                         | no        | Bitwarden access token, read-only on the `Talos` project |
| `talosconfig`                                           | no        | generated with `just talos talosconfig`                  |
| `rendered/`                                             | no        | plaintext machine configs, `just talos render`           |
| `images/`                                               | no        | downloaded installer ISOs                                |

## Secrets bundle

The bundle `talosctl gen secrets` writes is the Bitwarden secret `talos`, in the `Talos` project.
The cluster's own machine account has no access to that project: the bundle controls the nodes.

`secrets-provider.sh` reads it each time topf needs it, with the access token in `bitwarden.key`:
a machine account with **Can read** on `Talos` only. On a new laptop, create a token and write it there.

For a new cluster with new keys, replace the value in Bitwarden with the output of
`talosctl gen secrets -o -`.

## Adding or renumbering a node

Node IPs are hardcoded in two places outside `talos/`:

- `NODES` in `.github/workflows/image-pull.yaml`, the nodes the `Image Pull`
  workflow spreads its pulls over. A node missing from it gets no pulls; one that
  no longer exists costs a failed attempt before the next node is tried.
- The GitHub Actions runner's CiliumNetworkPolicy at
  `kubernetes/apps/actions-runner-system/actions-runner-controller/runners/home-ops/networkpolicy.yaml`,
  which excepts `10.0.3.24/29` (`10.0.3.24`–`10.0.3.31`) so the runner can reach the
  Talos API for `talosctl image pull`. The range is tighter than the `10.0.3.0/24`
  SERVER VLAN on purpose — the NAS shares that VLAN and is intentionally out of
  reach. Widen the `except` entry when you add a node outside it.

## Resizing the system disk partitions

`all/62-volumes.yaml` splits the system disk between `EPHEMERAL` (`/var`: images,
logs, emptyDirs) and the `r-miroir` raw volume (miroir's thin pool, which holds the
`postgres` instances' `miroir-local` volumes). Talos sizes partitions only when it
creates them: a running node keeps its split until its system disk is wiped, and
`miroir` sits right after `EPHEMERAL`, so neither can grow in place.

`just talos reset-node` wipes only STATE and EPHEMERAL, which keeps the old
`r-miroir` partition, and Talos activates the LVM volume group on it at every boot,
maintenance mode included, so `talosctl wipe disk` refuses it there. The reset can
wipe it instead: it drops every partition it wipes and keeps EFI and META, so the
node reboots from disk without the installer ISO. The 120 GB disk holds the 2.2 GB
secure-boot EFI partition, META, STATE, `EPHEMERAL` and `r-miroir`; a `minSize`
that leaves less than that fails `r-miroir` with `no disks matched for volume`. To
move a node to the split in `62-volumes.yaml`, one node at a time:

1. If the node holds a `postgres` instance (`kubectl get pods -n database -o wide`),
   cordon the node, switch the primary away first if it is the primary
   (`kubectl cnpg promote postgres <other instance> -n database`), and remove the
   instance with `kubectl cnpg destroy postgres <instance> -n database` (`3` for
   `postgres-3`), which deletes its pod and volume; CNPG recreates it on another
   node. Wait for `kubectl cnpg status postgres -n database` to show every instance
   streaming.
2. Reset, wiping the three volumes; Ceph's OSD is on `nvme0n1` and is not touched:
   `talosctl -n <ip> reset --graceful=true --reboot=true --system-labels-to-wipe STATE
   --system-labels-to-wipe EPHEMERAL --system-labels-to-wipe r-miroir`
3. The node comes back in maintenance mode on its usual IP after about 4 minutes.
   `talosctl -n <ip> get discoveredvolumes --insecure` must list only `EFI` and
   `META` on `sda`.
4. `topf apply --nodes-filter "^<node>$" --confirm=false`, then check the sizes with
   `talosctl -n <ip> get volumestatus` (`EPHEMERAL` and `r-miroir` both `ready`) and
   uncordon the node.
5. Wait for the node to be `Ready`, Ceph `HEALTH_OK`, the node's miroir agent `2/2`
   and `just health` clean. The drain and the descheduler move pods around, and
   their image pulls share the system disk with etcd: wait for etcd's fsync latency
   to settle before resetting the next control-plane node.

Nodes without a `postgres` instance go first.

## Upgrades

Talos version upgrades are driven **in-cluster by tuppr** (`TalosUpgrade` in
`kubernetes/apps/system-upgrade/tuppr/upgrades/talosupgrade.yaml`), which gates
each node on Ceph and kopiur health. `talosVersion` in `topf.yaml` only selects
the installer image used by `topf apply`; Renovate bumps both in one PR.

`just talos upgrade` / `upgrade-node` exist as a manual fallback.
