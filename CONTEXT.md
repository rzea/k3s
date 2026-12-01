# dmz-k3s (home cluster)

One-node k3s cluster (`dmz-k3s-1`) on the home server. Public app requests enter through Cloudflare. Immich also has a LAN-only route for local access.

## Live network layout

The pod network is **dual-stack** since 2026-10-18 ([ADR-0003](./docs/adr/0003-dual-stack-pod-network.md)):
the CIDR space holds both families — pods in `fd42:42:42::/56` (primary,
v6) plus `10.42.0.0/16`, Services in `fd42:43:43::/112` (primary) plus
`10.43.0.0/16`. The CIDR space being dual-stack does not make every Service
dual-stack: app Services are deliberately single-stack IPv6 (k3s defaults
new Services to `ipFamilyPolicy: SingleStack` with the primary family). Only
kube-system Services (`kube-dns`, `metrics-server`, `traefik`) are actually
dual-stack. Flip a Service to `PreferDualStack` only when a workload
genuinely needs to dial it over IPv4; revisit if that ever happens.

The node is dual-stack on the LAN (v6 SLAAC GUA primary,
`192.168.40.20`). Pod egress: NAT66 for ULA v6, automatic masquerade for v4;
Jool NAT64 (`64:ff9b::/96` + CoreDNS AAAA synthesis) remains available as a
fallback for v6-only workloads.

Traefik is the only Kubernetes `LoadBalancer` service. MetalLB advertises the
IPv6 address `2401:d002:708:7301::100` from its `public-ipv6-pool` using an
L2Advertisement. The pool currently covers `2401:d002:708:7301::100` through
`::1ff` — the LB is IPv6-only by decision; there is no IPv4 LB pool. Traefik
exposes TCP 80 and 443 and uses `externalTrafficPolicy: Local`
to preserve client addresses. Kubernetes also allocates NodePorts 32255 and
32005 for those service ports (re-allocated at the rebuild; was 31044/32713);
reachability of those ports depends on the host
and upstream firewall.

All public HTTPS routes use Traefik's `websecure` entry point and Cloudflare
Authenticated Origin Pulls. The live public Hosts are `d.r2z2.cc`,
`immich.r2z2.cc`, `reza.rocks`, `successorgroupevents.com`, and
`gamesgalaxy.cc`. Immich additionally has an HTTP-only `immich.home.arpa` route
on `web`, restricted to the local IPv6 prefixes below; Home Assistant has the
HTTP-only `ha.home.arpa` route on `web` (see `home-assistant/`). DNS records
and firewall rules are managed outside this repository.

The cluster has no general NetworkPolicy default-deny. The Immich Redis policy
restricts Redis ingress to the Immich server pods; other pod traffic is not
segmented by repository-managed network policies.

## Language

### Routing

**Edge**:
Cloudflare's reverse proxy — the only public entry point to the cluster.
_Avoid_: CDN, front door

**Origin**:
The cluster itself, as seen from the Edge. Edge→Origin traffic rides HTTPS to the LB address.
_Avoid_: backend, upstream

**LB address**:
The single public IPv6 address every public Host resolves to (proxied AAAA records). Currently `2401:d002:708:7301::100`.
_Avoid_: node IP

**Host**:
A DNS name routed to an App, e.g. `d.r2z2.cc`.
_Avoid_: domain (reserved for zones), hostname

**Domain**:
A Cloudflare-managed zone served from the cluster (`reza.rocks`, `gamesgalaxy.cc`, `successorgroupevents.com`, `r2z2.cc`). One Origin CA cert per Domain covers all its Hosts.

**Origin CA cert**:
A Cloudflare-signed server cert for a Domain, installed in the cluster as the Origin's TLS cert. Public CAs are deliberately not used; only the Edge needs to trust it.

**AOP**:
Authenticated Origin Pulls — the Origin requires every TLS client to present a Cloudflare-signed client certificate. Only the Edge can reach apps; direct-to-origin access is rejected by design.
_Avoid_: mTLS (too vague), client-cert auth

### Ownership

**App**:
A product the cluster hosts (e.g. Docmost). Exactly one App per namespace; the namespace is its boundary. One exception: Paca also owns `paca-sandbox`, a second namespace its chart creates for AI-agent sandbox pods — kept separate from `paca` so the sandbox RBAC the chart grants there cannot touch the App's own workloads.
_Avoid_: service, workload, deployment

**App namespace**:
The namespace named after the App, holding everything it owns — including namespace-local TLS secrets and its own AOP TLSOption copy.

### Data

**local-path**:
The base storage class: local disk on the one node. Not replicated; backed up only where a Job explicitly says so. A second, cluster-scoped `nfs` class (ReadWriteMany) exists alongside it, created by the Paca chart for the `paca-plugins` volume only: an in-cluster NFS-Ganesha provisioner pod serves it from a local-path volume, and kubelet needs `nfs-common` on the node to mount it.

**SMB external library**:
Immich's photo archive on TrueNAS, mounted by the `smb.csi.k8s.io` driver from the static PV `immich-photos-8tb` (8 Ti, RWX) into `immich-server` at `/mnt/photos-8tb`. Not a StorageClass — one static PV bound to one PVC, with the SMB credentials in an imperative Secret. The node reaches the NAS over a router firewall rule (TCP 445) managed outside this repository.

**CNPG**:
The CloudNativePG operator, owner of Postgres clusters. Each App gets its own CNPG cluster; apps never share one.
_Avoid_: shared database
