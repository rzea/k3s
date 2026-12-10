# Immich

Immich is served at [immich.r2z2.cc](https://immich.r2z2.cc) from the `immich` namespace.
The live installation is Helm-managed, with a few imperative settings documented below.
Secrets and certificate material are intentionally not stored in this repository.

## Live layout

- Server and machine-learning images: `v3.4.2`
- Server service: `immich-server:2283`
- PostgreSQL: CloudNativePG cluster `immich-postgres`, one instance, 10 GiB `local-path` PVC
- Redis: `immich-redis-master`, one instance, 1 GiB `local-path` PVC. Current
  image is `bitnamilegacy/redis:latest` pinned by digest to Redis 8.0.3; see
  [Redis image and recovery state](#redis-image-and-recovery-state).
- Library: `immich-library`, 30 GiB `local-path` PVC
- External library: SMB share `//192.168.11.225/photos-8tb` via the
  `smb.csi.k8s.io` driver — static PV `immich-photos-8tb` (8 Ti, RWX, Retain),
  mounted read-write into `immich-server` at `/mnt/photos-8tb`; Immich import
  path `/mnt/photos-8tb/uncompressed/sorted`
- Node: `dmz-k3s-1`

The `local-path` provisioner uses directories on the node filesystem; PVC capacity is
not a hard filesystem quota. Immich may therefore consume the node's available disk,
so monitor disk usage separately.

The node's AppArmor unprivileged-unconfined restriction is temporarily disabled
cluster-wide; without it pods fail to start (CNPG `immich-postgres` first). See
[security/README.md](../security/README.md) for the state and revert procedure.

## External library (SMB share)

The photo archive lives on the TrueNAS share `//192.168.11.225/photos-8tb` and
is imported in place as an Immich external library — nothing is copied into the
`immich-library` PVC.

- CSI driver: `smb.csi.k8s.io` (kubernetes-csi smbplugin `v1.20.4`) installed
  in `kube-system` from the upstream install manifest (`csi-smb-controller`
  deployment, `csi-smb-node` daemonset). Not chart-managed; there is no helm
  on the node.
- Secret: `immich-smb-creds` (namespace `immich`, keys `username` and
  `password`), created imperatively — see Secret bootstrap below.
- The mount is **read-write**: files `0644`, directories `0755`, owned by
  root (`uid=0`/`gid=0`). The container has no `securityContext`, so it runs
  as root and can write; non-root processes could only read.
- Immich deletes nothing on its own; the planned tag-driven deletion CronJob
  does not exist yet (`.scratch/immich-external-library/issues/02-`).
- The node needs the router rule `192.168.40.20` → `192.168.11.225` TCP 445;
  it is managed outside this repository.

The PV and PVC are imperative (never in the repo):

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: immich-photos-8tb
spec:
  accessModes: ["ReadWriteMany"]
  capacity:
    storage: 8Ti
  claimRef:
    name: immich-photos-8tb
    namespace: immich
  csi:
    driver: smb.csi.k8s.io
    nodeStageSecretRef:
      name: immich-smb-creds
      namespace: immich
    volumeAttributes:
      source: //192.168.11.225/photos-8tb
    volumeHandle: 192.168.11.225/photos-8tb
  mountOptions:
    - vers=3.0
    - uid=0
    - gid=0
    - file_mode=0644
    - dir_mode=0755
  persistentVolumeReclaimPolicy: Retain
  volumeMode: Filesystem
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: immich-photos-8tb
  namespace: immich
spec:
  accessModes: ["ReadWriteMany"]
  storageClassName: "" # static binding, no provisioner
  volumeName: immich-photos-8tb
  resources:
    requests:
      storage: 8Ti
```

`deploy/immich-server` carries an imperative strategic patch adding the volume
and mount (in the style of the CA patches in `security/`):

```yaml
spec:
  template:
    spec:
      volumes:
        - name: photos-8tb
          persistentVolumeClaim:
            claimName: immich-photos-8tb
      containers:
        - name: main
          volumeMounts:
            - name: photos-8tb
              mountPath: /mnt/photos-8tb
```

## Database requirements

The PostgreSQL image is:

```text
ghcr.io/tensorchord/cloudnative-vectorchord:17.7
```

The cluster must preload `vchord` through CNPG's
`spec.postgresql.shared_preload_libraries`. The `immich` database contains the
`vchord`, `vector`, `cube`, and `earthdistance` extensions. Immich's database owner
is not a superuser; the extensions must be created by a temporary CNPG superuser
credential during initial setup or migrations, then superuser access should be
disabled again.

Immich connects using these Kubernetes services:

```text
DB_HOSTNAME=immich-postgres-rw
DB_PORT=5432
DB_DATABASE_NAME=immich
DB_USERNAME/DB_PASSWORD=immich-postgres-user Secret
REDIS_HOSTNAME=immich-redis-master
IMMICH_MACHINE_LEARNING_URL=http://immich-machine-learning:3003
```

Redis ingress is restricted to the Immich server on TCP 6379. The live
Helm values set `networkPolicy.allowExternal=false` and add a
`networkPolicy.extraIngress` rule selecting pods with
`app.kubernetes.io/instance=immich` and `app.kubernetes.io/name=server`.
Kubernetes interprets this pod selector within the `immich` namespace. The
chart also permits explicitly labelled Redis client pods and Redis's own pods;
Redis egress remains unrestricted. Preserve these values on Redis Helm
upgrades so the policy is not broadened or overwritten.

## Redis image and recovery state

The Redis chart release is `redis-25.2.0` (app version `8.6.0`), but its
original image value was the mutable `bitnami/redis:latest`. That tag resolved
to Redis 8.10.2, which repeatedly crashed with signal 11 during an `HSET`
called from a Lua script. Immich consequently lost its ready Redis backend and
Traefik returned HTTP 503 `no available server`.

Emergency recovery on 2026-12-09:

- Redis now uses `registry-1.docker.io/bitnamilegacy/redis` pinned by digest
  `sha256:5927ff3702df7106bbb7dcc0f8e3d053d979253c3aecce53f07f40db990f823b`
  (Redis 8.0.3). The chart needs
  `global.security.allowInsecureImages=true` for this substituted image.
- Redis 8.0.3 could not load the existing AOF because it contained RDB format
  version 15. Before starting Redis with a fresh AOF, the old data directory
  was preserved on the PVC as `/data/appendonlydir.pre-reset-20261209`.
  A tar backup was also made at
  `/tmp/immich-redis-data-20261209.tgz` on the operator workstation.
- Redis cache and queue state was not restored. Immich's photo library and
  PostgreSQL data were not changed. Do not move the preserved AOF directory
  back while running Redis 8.0.3; its compatibility with this Redis release
  has not been established.

The `bitnamilegacy` image is a temporary, unsupported fallback. Keep the digest
pinned; do not remove the digest or revert to the mutable `bitnami/redis:latest`.
Before rebuilding or changing the Redis chart, choose a maintained, tested
image compatible with the chart, Redis modules (RediSearch and ReJSON), and
existing persisted data. Export the
live Helm values and preserve the NetworkPolicy settings above. The emergency
Helm values are visible with:

```sh
helm -n immich get values immich-redis --all
```

## TLS and Cloudflare AOP

[`ingressroute.yaml`](./ingressroute.yaml) defines:

- `IngressRoute/immich` for `Host(immich.r2z2.cc)` on `websecure`
- TLS secret `immich-tls`
- namespace-local `TLSOption/cloudflare-aop`
- `RequireAndVerifyClientCert` using `cloudflare-aop-ca`

The Cloudflare DNS record is an orange-cloud proxied `AAAA` record:

```text
immich -> 2401:d002:708:7301::100
```

The TLS certificate and AOP CA are copied from the existing Cloudflare-managed
secrets when bootstrapping the namespace; their contents must never be committed.

## LAN access

For large uploads, use the local HTTP endpoint instead of the Cloudflare URL:

```text
http://immich.home.arpa
```

The LAN route is IPv6-only and resolves to the Traefik LoadBalancer address:

```text
immich.home.arpa. AAAA 2401:d002:708:7301::100
```

The route is restricted to the local IPv6 prefixes `2401:d002:708:7300::/64`
and `2401:d002:708:7301::/64`. Traefik's LoadBalancer service must retain the
client address with `externalTrafficPolicy: Local`; this is currently a live
imperative setting and should be reapplied if the Traefik service is recreated.

Clients must use the home DNS resolver (`2401:d002:708:7300::1`) over Wi-Fi.
If a device can answer `dig` queries but applications cannot resolve
`home.arpa`, check local DNS configuration and disable VPN, iCloud Private Relay,
or Android Private DNS while testing. On macOS, a resolver file may be needed:

```sh
sudo mkdir -p /etc/resolver
sudo sh -c 'printf "nameserver 2401:d002:708:7300::1\n" > /etc/resolver/home.arpa'
sudo dscacheutil -flushcache
sudo killall -HUP mDNSResponder
```

On phones, verify that Wi-Fi DNS is not being overridden by Private Relay,
Private DNS, a VPN, or mobile data. The Immich mobile app should use the local
URL while connected to the LAN and `https://immich.r2z2.cc` when away from it.

## Secret bootstrap

Run on the cluster host, replacing the temporary-directory details as needed:

```sh
kubectl -n immich create secret generic immich-postgres-user \
  --from-literal=username=immich \
  --from-literal=password="$(openssl rand -hex 32)"

# TrueNAS SMB credentials for the external-library PV (csi-driver-smb shape:
# keys `username` and `password`).
kubectl -n immich create secret generic immich-smb-creds \
  --from-literal=username=<truenas-user> \
  --from-literal=password='<truenas-smb-password>'

# Create the TLS and AOP secrets from the existing namespace-local copies.
# Do not print or commit the decoded certificate/key material.
kubectl -n docmost get secret docmost-tls -o ...
kubectl -n docmost get secret cloudflare-aop-ca -o ...
```

The exact certificate-copy operation is intentionally left as an operator-side
step because it handles private key material. The destination names must be
`immich-tls` and `cloudflare-aop-ca` in the `immich` namespace.

## Upgrade procedure

Upgrade the server and machine-learning deployments together, then wait for both
rollouts and verify the service endpoint:

```sh
kubectl -n immich set image deployment/immich-server \
  main=ghcr.io/immich-app/immich-server:vX.Y.Z
kubectl -n immich set image deployment/immich-machine-learning \
  main=ghcr.io/immich-app/immich-machine-learning:vX.Y.Z
kubectl -n immich rollout status deployment/immich-server --timeout=10m
kubectl -n immich rollout status deployment/immich-machine-learning --timeout=10m
kubectl -n immich get pods,svc,endpoints
```

Before upgrades that change PostgreSQL or VectorChord requirements, take a database
backup and confirm the target Immich release's supported extension range.

## Rebuild notes (learned during the 2026-10-18 dual-stack conversion)

The live installation is Helm-managed, but several pieces are imperative and
must be re-applied after any cluster rebuild. In order:

1. **Pre-create the `immich-library` PVC** (30 Gi `local-path`) — the chart
   references it via `immich.persistence.library.existingClaim` and does not
   create it.
2. **Secrets**: `immich-postgres-user`, `immich-tls`, `cloudflare-aop-ca`,
   `immich-smb-creds` (recipes above). The CNPG `*-ca`/`-server`/`-replication`
   secrets are adopted by the operator if pre-existing — restoring them
   preserves the original CA, which the restored PGDATA matches.
3. **The CNPG cluster `immich-postgres` is NOT chart-owned.** The helm release
   renders no Cluster CR. Create it imperatively with the vectorchord image,
   `shared_preload_libraries: [vchord]`, `postgresUID/GID 26`, and the
   `immich-postgres-user` bootstrap secret (full spec captured in
   `.scratch/dual-stack-k3s/exports/cnpg-clusters.yaml` at conversion time).
4. **Re-apply the node AppArmor workaround before starting any pods** — write
   `/etc/sysctl.d/99-apparmor-unconfined.conf` and set
   `kernel.apparmor_restrict_unprivileged_unconfined=0` (see
   [security/README.md](../security/README.md)). Without it, pods fail to
   start; CNPG `immich-postgres` crash-looped first when the restriction was
   active. Drop this step once k3s ships containerd PR #14487.
5. **Reinstall the SMB CSI driver** (`csi-driver-smb`, smbplugin `v1.20.4`) in
   `kube-system` from the upstream install manifest — it is not chart-managed
   and not part of the helm releases.
6. **Helm install both releases** from pinned charts (`immich-0.10.3`,
   `redis-25.2.0`) with the exported values. Note `--set image.tag=…` does
   **not** reach the chart's image-tag path — the deployments come up with the
   chart's app version; bump them with the `kubectl set image` upgrade
   procedure above (live pins at conversion: `v3.2.2`; since 2026-11-28:
   `v3.4.2`).
7. **DB/Redis connection env is imperative.** The chart's deployment template
   ignores top-level `env` values; `deploy/immich-server` must be patched with
   `DB_HOSTNAME=immich-postgres-rw.immich.svc.cluster.local`, `DB_PORT=5432`,
   `DB_DATABASE_NAME=immich`, `DB_USERNAME=imm`, `DB_PASSWORD` (secretKeyRef
   `immich-postgres-user`/`password`), and
   `REDIS_HOSTNAME=immich-redis-master.immich.svc.cluster.local`. Without
   these the server defaults to hostnames `database`/`immich-valkey` and
   crash-loops.
8. **Apply the external-library PV/PVC and mount** — apply the
   `immich-photos-8tb` PV and PVC (spec above), then add the `photos-8tb`
   volume/mount to `deploy/immich-server` (patch above). Requires the router
   rule node → TrueNAS TCP 445.
9. **Routes are repo-managed**: apply [`ingressroute.yaml`](./ingressroute.yaml)
   after the helm install — the chart ships no IngressRoutes (public 404s from
   Traefik mean this file is missing, not that Immich is down).
10. **Redis NetworkPolicy patch** (above) — re-applied at conversion.
11. **Data restore dance**: hibernate the cluster
    (`kubectl -n immich patch cluster immich-postgres --type=merge -p
    '{"metadata":{"annotations":{"cnpg.io/hibernation":"on"}}}'`), rsync the
    PGDATA PV dir contents (`rsync -aHAX --numeric-ids --delete`), unhibernate.
    Library and redis PVCs restore the same way with workloads scaled to 0.

## Backup guidance

Immich's originals and generated files are on the library PVC; PostgreSQL metadata
is separate. Back up both the library data and database. Backblaze B2 is suitable as
an off-site target via `restic`, `kopia`, or `rclone`; use client-side encryption if
end-to-end confidentiality is required. An object-store mount should not replace
the local PostgreSQL volume.
