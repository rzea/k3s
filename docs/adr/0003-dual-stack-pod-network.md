# The pod network is dual-stack; the LB stays IPv6-only

Since 2026-10-18 the cluster pod network is dual-stack: the pod and Service
CIDR spaces hold both families. Pods always get both addresses. Services do
too only where configured — kube-system Services (`kube-dns`,
`metrics-server`, `traefik`) are dual-stack; all app Services are
deliberately single-stack IPv6, because no workload needs to dial an app
Service over v4. Flip one to `PreferDualStack` if that ever changes.

The driver was Home Assistant needing to
reach IPv4-only LAN devices (Tuya et al.) — previously only reachable through
the node's Jool NAT64 (`64:ff9b::/96` + CoreDNS AAAA synthesis), which
LAN-local IPv4 devices cannot use. The IPv6 setup is unchanged in every
observable way: same pod/service ULA CIDRs, same LB address
`2401:d002:708:7301::100`, same Edge/AOP behaviour, same MetalLB pool, same
`node-external-ip`.

## Decision

- **CIDRs**: k3s-default IPv4 added to the existing ULA IPv6 — pods
  `10.42.0.0/16`, services `10.43.0.0/16`. No overlap with the home LAN
  (`192.168.40.0/24`).
- **Ordering is v6-first, and that is load-bearing**: `cluster-cidr:
  "fd42:42:42::/56,10.42.0.0/16"`, `service-cidr:
  "fd42:43:43::/112,10.43.0.0/16"`, `node-ip: "<SLAAC GUA>,192.168.40.20"`.
  k3s fatal-errors on boot with v4-first ("service IP family ... must match
  public address family ...") because the API server advertises the v6 GUA
  (`node-external-ip`). v6-first also preserves the old primary-family
  semantics (pod IPs, ClusterIPs and the node's primary InternalIP stay v6).
- **Rebuild over in-place flag change**: `cluster-cidr`/`service-cidr` are
  baked into the datastore (pod IPs at pod creation, ClusterIPs at Service
  creation, flannel subnets). The conversion was a full rebuild: freeze →
  verified backup of the sqlite datastore + all local-path data outside
  `/var/lib/rancher` → `k3s-uninstall.sh` → reinstall pinned
  `v1.33.6+k3s1` → re-apply everything from this repo + exports. The
  `k3s-uninstall.sh`-wipes-`/etc/rancher/k3s` gotcha matters: the new
  config.yaml goes in **after** uninstall, before first start.
- **LB stays IPv6-only**: MetalLB's `public-ipv6-pool` and the single
  `::100` address are unchanged. No IPv4 LB pool exists — there is no public
  IPv4, and LAN clients reach apps via the existing LAN HTTP routes
  (`immich.home.arpa`, `ha.home.arpa`).
- **App bind workarounds unchanged**: `::` binds (Docmost `HOST='::'`, HA
  `server_host: ["::"]`) accept IPv4 via v4-mapped addresses now that pods
  have both stacks.
- Datastore is sqlite (the `etcd/` dir under `server/db` is a Dec-2025
  leftover, not in use).

## Considered Options

- **In-place flag change on the running cluster**: mixed old/new CIDRs,
  kube-proxy conflicts, flannel subnet mismatch — rejected.
- **New node + migrate**: identical work plus new hardware — rejected.
- **Rebuild with backup/restore** (chosen): all desired state lives in this
  repo plus a bounded export set (secrets, non-repo namespaces, MetalLB/Traefik
  CRs, helm values); local-path data is plain dirs that copy out and back.
- **NAT64 for everything instead of dual-stack**: cannot reach LAN-internal
  IPv4 (Jool uses the node's upstream v4 egress, not the LAN) and adds
  translation quirks per protocol — rejected as the primary mechanism; Jool
  remains as a fallback for v6-only workloads.

## Consequences

- NodePorts are re-allocated on rebuild (now `32255`/`32005`; was
  `31044`/`32713`) — recorded in [CONTEXT.md](../../CONTEXT.md).
- Home Assistant (and any workload) can reach LAN IPv4 directly; HA's
  `trusted_proxies` must list **both** pod CIDRs — Traefik dials apps over
  either family (see [home-assistant/README.md](../../home-assistant/README.md)).
- `zeroconf` works in HA again (it needed an IPv4 address).
- The dual-stack CIDRs do not make app Services dual-stack: they default to
  `SingleStack` IPv6 (primary family), and that is deliberate — see
  [CONTEXT.md](../../CONTEXT.md).
- A cluster rebuild re-pulls every container image (containerd content is
  wiped); image-cache-only artifacts stop working (this bit
  `paca-agent-runner:0.19.0-ipv6fix2`, whose tag is gone upstream).
- Restoring the NFS-provisioner PV has a footgun (runtime-generated
  `vfs.conf`) — see [paca/README.md](../../paca/README.md).
- The old cluster's backup root (`/backup/k3s-pre-dualstack`) is retained
  until a fully green window (incl. a night of successful backup CronJobs),
  then deleted; the Mac-side exports are git-ignored and secure-erased after
  sign-off ([ADR-0001](./0001-secrets-are-imperative.md) hygiene).
