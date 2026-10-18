# Immich

Immich is served at [immich.r2z2.cc](https://immich.r2z2.cc) from the `immich` namespace.
The live installation is Helm-managed, with a few imperative settings documented below.
Secrets and certificate material are intentionally not stored in this repository.

## Live layout

- Server and machine-learning images: `v3.2.2`
- Server service: `immich-server:2283`
- PostgreSQL: CloudNativePG cluster `immich-postgres`, one instance, 10 GiB `local-path` PVC
- Redis: `immich-redis-master`, one instance, 1 GiB `local-path` PVC
- Library: `immich-library`, 30 GiB `local-path` PVC
- Node: `dmz-k3s-1`

The `local-path` provisioner uses directories on the node filesystem; PVC capacity is
not a hard filesystem quota. Immich may therefore consume the node's available disk,
so monitor disk usage separately.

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

Redis ingress is restricted by the live `NetworkPolicy/immich-redis` to pods
with labels `app.kubernetes.io/instance=immich` and
`app.kubernetes.io/name=server` on TCP 6379. The policy is created by the
Helm-managed Redis release, but this restriction is an imperative change and
must be reapplied after a Redis Helm upgrade that resets the policy. Run on the
cluster host:

```sh
kubectl -n immich patch networkpolicy immich-redis --type=merge \
  -p '{"spec":{"ingress":[{"from":[{"podSelector":{"matchLabels":{"app.kubernetes.io/instance":"immich","app.kubernetes.io/name":"server"}}}],"ports":[{"protocol":"TCP","port":6379}]}]}}'
```

Kubernetes interprets this pod selector within the `immich` namespace. Redis
egress remains unrestricted. Confirm Immich can still use Redis after applying
the change.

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
2. **Secrets**: `immich-postgres-user`, `immich-tls`, `cloudflare-aop-ca`
   (recipes above). The CNPG `*-ca`/`-server`/`-replication` secrets are
   adopted by the operator if pre-existing — restoring them preserves the
   original CA, which the restored PGDATA matches.
3. **The CNPG cluster `immich-postgres` is NOT chart-owned.** The helm release
   renders no Cluster CR. Create it imperatively with the vectorchord image,
   `shared_preload_libraries: [vchord]`, `postgresUID/GID 26`, and the
   `immich-postgres-user` bootstrap secret (full spec captured in
   `.scratch/dual-stack-k3s/exports/cnpg-clusters.yaml` at conversion time).
4. **Helm install both releases** from pinned charts (`immich-0.10.3`,
   `redis-25.2.0`) with the exported values. Note `--set image.tag=…` does
   **not** reach the chart's image-tag path — the deployments come up with the
   chart's app version; bump them with the `kubectl set image` upgrade
   procedure above (live pins at conversion: `v3.2.2`).
5. **DB/Redis connection env is imperative.** The chart's deployment template
   ignores top-level `env` values; `deploy/immich-server` must be patched with
   `DB_HOSTNAME=immich-postgres-rw.immich.svc.cluster.local`, `DB_PORT=5432`,
   `DB_DATABASE_NAME=immich`, `DB_USERNAME=imm`, `DB_PASSWORD` (secretKeyRef
   `immich-postgres-user`/`password`), and
   `REDIS_HOSTNAME=immich-redis-master.immich.svc.cluster.local`. Without
   these the server defaults to hostnames `database`/`immich-valkey` and
   crash-loops.
6. **Routes are repo-managed**: apply [`ingressroute.yaml`](./ingressroute.yaml)
   after the helm install — the chart ships no IngressRoutes (public 404s from
   Traefik mean this file is missing, not that Immich is down).
7. **Redis NetworkPolicy patch** (above) — re-applied at conversion.
8. **Data restore dance**: hibernate the cluster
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
