# Dual-stack k3s conversion (dmz-k3s-1)

Status: **Complete — migration signed off** (2026-10-18 UTC). All sign-off items done: backup CronJobs green, node backup root deleted, exports erased, NOPASSWD sudo confirmed absent, ghcr pulls working, Tuya device confirmed working from the HA UI (user, 2026-10-18) — the migration's driving requirement (LAN IPv4 from pods) is end-to-end verified. Docs shipped: [ADR-0003](../../docs/adr/0003-dual-stack-pod-network.md) (dual-stack decision, v6-first ordering, rebuild rationale, IPv6-only LB), CONTEXT.md live-layout rewrite (dual-stack CIDRs, NodePorts 32255/32005, Jool fallback note), home-assistant/README.md (both-CIDR trusted_proxies, zeroconf resolved, prize verified), immich/README.md (full rebuild checklist: PVC pre-create, imperative CNPG cluster + env, image-tag values-path gotcha, routes repo-managed, restore dance), paca/README.md (NFS-provisioner vfs.conf restore footgun). Final sweep: 18/22 pods Running incl. every data-bearing workload; all PVCs Bound except the two backup PVCs that bind at their CronJobs' next runs; LB `::100` + NodePorts 32255/32005 + `externalTrafficPolicy: Local`. Remaining for sign-off: (1) regenerate the GitHub PAT and update `ghcr-secret` in `webapps` + `successor-group-events` (GamesGalaxy 503, sge 0/2 pre-existing; `paca-agent-runner:0.19.0-ipv6fix2` also missing upstream); (2) confirm the three backup CronJobs green tomorrow ~03:30–03:47 UTC; (3) user confirms a Tuya device from the HA UI; (4) only after a fully green window: delete `/backup/k3s-pre-dualstack`, secure-erase `.scratch/dual-stack-k3s/exports/`, remove the NOPASSWD sudo entry.

Sign-off record (2026-10-18 ~04:00 UTC): the fully green window is achieved. Backup CronJobs green on the new cluster: `docmost-db-backup-29871570`, `paca-db-backup-29871580`, `home-assistant-config-backup-29871587` all completions=1 failed=0 (ran 03:30–03:47 UTC). ghcr pulls working (gamesgalaxy + successor-group-events Running; ImagePullBackOff events remain only on superseded pods). `.scratch/dual-stack-k3s/exports/` secure-erased; temp decode files (`immich-release-blob.gz`, `immich-release.json`) removed. Node-side cleanup done (04:04 UTC, user-run with interactive sudo): `/backup/k3s-pre-dualstack` deleted (verified: `/backup/` empty) and no k3s/NOPASSWD sudo entries remain (`grep` over `/etc/sudoers` + `/etc/sudoers.d/` empty). **Still open (user-side):** none — Tuya device check confirmed working in the HA UI (user, 2026-10-18).

Post-sign-off note (2026-10-18): the recurring `FailedToStartServiceHealthcheck ... on port 32335: bind: address already in use` event is **cosmetic and expected under dual-stack** — kube-proxy runs one proxier per family; the v6 proxier's healthcheck server binds the dual-stack wildcard `[::]:32335` (covering v4 too), and the v4 proxier then loses the bind race and retries forever, emitting the event. Verified the endpoint serves correctly on both families (`curl http://[::1]:32335/healthz` and `127.0.0.1:32335` → `serviceProxyHealthy: true, localEndpoints: 1`). Irrelevant operationally: MetalLB L2 mode does not use HTTP health probes. Do not investigate this warning again on rebuild.

Phase 5 record (2026-10-18 UTC): node dual-stack IPs ✓; test pod v4+v6 ✓; v4 egress ✓; LB `2401:d002:708:7301::100` ✓; Edge Hosts: d.r2z2.cc/immich/paca/reza.rocks 200 (AOP intact) ✓; LAN routes immich.home.arpa 200 / ha.home.arpa 302 ✓; app health: docmost started w/ no pending migrations ✓, HA 200 ✓, immich v3.2.2 started + SPA 200 ✓, paca gateway/api up ✓; DB sanity: docmost users=1 ✓, immich 3431 assets ✓, paca 73 tables ✓, pg_dump of restored DBs succeeded ✓; **prize**: HA pod TCP-connects IPv4 LAN gateway (`192.168.40.1:53`) + IPv4 internet ✓ (Tuya device confirmation = user, via HA UI). NodePorts re-recorded: 32255/32005. **Open (user-side):** (a) `ghcr-secret` PAT expired (ghcr 403) → GamesGalaxy 503 and successor-group-events still 0/2 (pre-existing) until the PAT is regenerated in both namespaces; `paca-agent-runner:0.19.0-ipv6fix2` was also missing (it is a locally built image — rebuilt from `~/Dev/Paca` at `26ed188c` and re-imported into containerd on 2026-10-18; fix recorded in paca README) (was node-cached); (b) backup CronJobs must be confirmed green tomorrow (~03:30–03:47 UTC). **Restore footgun recorded:** rsync `--delete` on the `data-paca-nfs-provisioner-0` PV clobbers the runtime-generated `vfs.conf` (Ganesha export table) — re-add the new-PV export + recreate the PV-named subdir after restoring that PVC.

Phase 4 record (2026-10-18 UTC): secrets restored from export (21 app secrets incl. CNPG CA material, which the operator adopted); repo apps applied (docmost, paca, home-assistant) + `cluster-networking`; non-repo namespaces re-applied from pruned exports (rdr-blog incl. PVC re-created — original export carried stale bind annotations that forced the claim Lost; sge/webapps up except image pulls); immich helm-reinstalled (redis 25.2.0 + immich 0.10.3) with imperative fixes re-applied: DB/Redis env on immich-server (chart never carried them — README-documented), images bumped to v3.2.2 (`--set image.tag` does NOT reach the chart's tag path; `kubectl set image` per README); CNPG clusters re-init then hibernated, PGDATA overwritten from backup via `rsync -aHAX --numeric-ids --delete` — all three "Cluster in healthy state" and pg_dump of the restored DBs succeeded; all 14 PVC data sets verified byte- and file-count-identical (incl. immich-library 91.7 GB and the two-week dump history); HA `.storage/http` trusted_proxies fixed in the restored live file AND the repo seed. **Known reds (user-side, pre-existing or PAT-related):** `successor-group-events` 0/2 (was 0/2 before migration) and `webapps`/GamesGalaxy cannot pull `ghcr.io/rzea/*` — the GitHub PAT in `ghcr-secret` returns 403 (expired); gamesgalaxy previously ran on a cached image. Also `ghcr.io/paca-ai/paca-agent-runner:0.19.0-ipv6fix2` is a **locally built image** (paca README) that lived only in the old node's containerd cache — rebuilt from `~/Dev/Paca` at `26ed188c` and re-imported on 2026-10-18; paca is now 9/9 Running, so the only remaining reds are the PAT-dependent ones (sge + gamesgalaxy).

Phase 2 record (2026-10-18 UTC): k3s `v1.33.6+k3s1` reinstalled on the dual-stack
config; node `dmz-k3s-1` Ready with both InternalIPs (v6 GUA primary +
`192.168.40.20`); test pod got `10.42.0.8` + `fd42:42:42::8`; pod→LAN-gw IPv4
ping OK (0.7 ms); v4 egress masq OK (public v4 `114.129.186.151`); v6 egress
NAT66 OK (SLAAC GUA); NodePorts now **32255 / 32005**. **Config lesson (for
ADR-0003):** k3s requires the primary service-CIDR family to match the API
server public address family (v6 `node-external-ip`) — CIDRs must be ordered
**v6-first** (`fd42:43:43::/112,10.43.0.0/16` etc.), and `node-ip` v6-first
preserves the old primary-node-IP behavior. Also: `k3s-uninstall.sh` wipes
`/etc/rancher/k3s` — the new config must be installed **after** uninstall,
before start.

Phase 1 record (2026-10-18 UTC): cluster frozen (`k3s-killall.sh` run alone at
checkpoint 1); full backup verified at `/backup/k3s-pre-dualstack` (server-db
3,240,114,114 B and k3s-storage 93,870,105,484 B / 25,088 files — byte- and
count-identical to source; dumps present; METADATA.txt + stale /etc/rancher
metallb copies preserved). Phase 0 exports all on the Mac (47 secrets parse,
immich dump archive-valid, 3 chart .tgz pins staged). Open decisions resolved:
k3s-default v4 CIDRs, keep SLAAC GUA, on-node backup root, window today, sge
snapshot-as-is.

## Phase 0 findings (2026-10-18, recorded for the rebuild)

- Datastore is **sqlite** (live `state.db-wal`); `etcd/` under `server/db` is an
  8 KB Dec-2025 leftover. `cp -a` of `server/db` covers both either way.
- Local-path storage is **88 GiB / 25,088 files** across 14 PV dirs (spec said
  ~100+ GiB). Only `rdr-blog` has PVC data among the non-repo apps.
- The node runs **Jool NAT64** (`64:ff9b::/96`, CoreDNS AAAA synthesis,
  host-level `jool.service`) — repo `cluster-networking/` kustomization must be
  re-applied after the rebuild (added to Phase 3).
- HA namespace applied fresh on migration day; live `.storage/http` has
  `trusted_proxies: ["fd42:42:42::/64"]` (Phase 4 gotcha confirmed).
- `/etc/rancher/k3s/metallb-*.yaml` are **stale Dec-2025 copies** (7300
  prefix); the live pool is 7301 (edited in place, generation 2). Re-apply from
  `exports/metallb-crs-reapply.yaml`, not those files.
- immich helm values pin `image.tag: release` (floating) but live pods run
  **v3.2.2** via imperative `set image` — reinstall must set `image.tag=v3.2.2`.
- NodePorts at freeze: web 31044, websecure 32713.

## Goal

Add IPv4 to the pod network so cluster workloads (first: Home Assistant) can
reach IPv4-only LAN devices (Tuya et al.), while keeping the existing IPv6
setup byte-for-byte equivalent: same LB address, same Edge/AOP behavior, same
app data.

## Current state (verified 2026-10-18)

- k3s `v1.33.6+k3s1`, single server, config at `/etc/rancher/k3s/config.yaml`:
  `cluster-cidr: fd42:42:42::/56`, `service-cidr: fd42:43:43::/112`,
  `node-ip`/`node-external-ip` = SLAAC GUA `2401:d002:708:7301:8647:9ff:fe59:3082`,
  `flannel-backend: vxlan`, `flannel-ipv6-masq: true` (NAT66 pod egress),
  `flannel-iface: enp1s0`, `disable: [servicelb]`, `tls-san: 2401:d002:708:7301::10`.
- Node is dual-stack on the LAN: IPv4 `192.168.40.20/24` (gw `192.168.40.1`),
  IPv6 GUAs on `2401:d002:708:7301::/64`.
- MetalLB (plain manifest install, no helm release) with
  `public-ipv6-pool 2401:d002:708:7301::100-1ff` + `public-ipv6-l2` L2Advertisement.
- Helm releases: `cnpg-operator` (CNPG 1.28.1, cnpg-system),
  `immich` + `immich-redis` (immich ns) — helm runs on the **Mac** (no helm on
  server, no kubeconfig context on Mac today). Traefik is the k3s built-in chart.
- Namespaces/apps: repo-managed `docmost`, `paca` (+`paca-sandbox`),
  `home-assistant`; Helm-managed `immich`; **no repo manifests**:
  `rdr-blog`, `successor-group-events` (currently 0/2 Ready — pre-existing),
  `webapps` (GamesGalaxy); platform: `cnpg-system`, `metallb-system`,
  `cloudflare-mtls` (Origin CA / TLS material), k3s built-ins.
- PVC data ≈ 100+ GiB across local-path (docmost, immich 30Gi library + 10Gi
  postgres, paca 20Gi rustfs + 10Gi postgres + 5Gi NFS-backed plugins, HA, …).
- **No passwordless sudo** — every root step is a user-run step.

## Approach: rebuild the cluster datastore (not a live flag change)

k3s cannot change `cluster-cidr`/`service-cidr` on a running cluster: pod IPs
are allocated at pod creation, ClusterIPs at Service creation, and flannel
subnets are baked into the datastore. In-place flag edits produce a mixed/broken
state. Rejected alternatives:

- **In-place flag change + hope**: mixed old/new CIDRs, kube-proxy conflicts. No.
- **New node, migrate over**: identical work plus new hardware. No.
- **Rebuild with backup/restore** (chosen): single node, all desired state is
  in this repo or in a bounded list of imperative objects; local-path data is
  plain dirs we can copy out and back. This repo's re-stand-up doctrine exists
  for exactly this.

**The hard rule**: nothing under `/var/lib/rancher/k3s` gets wiped before a
verified copy exists **outside** that tree — `k3s-uninstall.sh` deletes
`/var/lib/rancher` including all local-path data.

## Target addressing (IPv6 unchanged)

```yaml
# /etc/rancher/k3s/config.yaml — only these keys change
cluster-cidr: "10.42.0.0/16,fd42:42:42::/56"     # add v4, keep v6 /56
service-cidr: "10.43.0.0/16,fd42:43:43::/112"    # add v4, keep v6
node-ip: "192.168.40.20,2401:d002:708:7301:8647:9ff:fe59:3082"
node-external-ip:
  - "2401:d002:708:7301:8647:9ff:fe59:3082"      # unchanged (v4 is LAN-only)
```

- `10.42.0.0/16` / `10.43.0.0/16` are k3s defaults; no overlap with
  `192.168.40.0/24`. Everything else in the config stays.
- `flannel-ipv6-masq` stays (ULA pod egress NAT66); flannel does IPv4 pod
  masquerade automatically once pods have v4.
- **LB stays IPv6-only** (MetalLB pool untouched). No public IPv4 exists;
  adding a private-IPv4 LB pool is explicitly out of scope.
- Apps with IPv6-only bind workarounds keep working: `::` binds accept IPv4
  via v4-mapped addresses once the pod has both stacks (Docmost `HOST='::'`,
  HA `server_host: ["::"]`).

## Phases

### Phase 0 — inventory & export (read-only, ~1h)

1. Confirm datastore type (sqlite vs etcd — `ls /var/lib/rancher/k3s/server/db`)
   and the **real local-path storage dir** (the `du` as non-root returned
   nothing — verify with sudo: expected `/var/lib/rancher/k3s/storage`, or a
   custom `data-dir`), sizes, and `df -h` for backup headroom (~120 GiB needed).
2. From the Mac (scp `k3s.yaml`, temp context): `helm -n cnpg-system get values
   cnpg-operator`, `helm -n immich get values immich immich-redis` + chart
   versions; save under `.scratch/dual-stack-k3s/exports/` (git-ignored —
   secrets may be present).
3. Export full YAML of everything not in the repo:
   - all Secrets cluster-wide **minus** `kubernetes.io/service-account-token`
     (covers Origin CA/AOP material in `cloudflare-mtls` + per-ns copies, DB
     user secrets, app secrets — ADR-0001 state),
   - `rdr-blog`, `successor-group-events`, `webapps`, `cloudflare-mtls`
     namespaces in full (deploy/svc/pvc-spec/cm/secret/ingressroute),
   - MetalLB CRs, all NetworkPolicies, all IngressRoutes/Middlewares/TLSOptions,
   - Traefik `helmchartconfig` (if any) + the live `traefik` Service
     (`externalTrafficPolicy: Local` is imperative).
4. Trigger ad-hoc `pg_dump` of all three CNPG clusters (docmost, immich, paca)
   into their backup PVCs so fresh dumps exist pre-freeze.
5. Pin the reinstall: same k3s version `v1.33.6+k3s1`, same MetalLB manifest
   URL/version, CNPG chart 1.28.1.

### Phase 1 — freeze & backup (user-run sudo, ~1h)

1. Announce window; all public apps go 5xx at the Edge during it.
2. `sudo k3s-killall.sh`.
3. `sudo cp -a /var/lib/rancher/k3s/server/db` and
   `sudo cp -a <storage-dir>` to a backup root **outside** `/var/lib/rancher`
   (location = open decision), plus `scp -O` the Phase-0 exports to the Mac.
4. Verify: dir sizes match source, dump files present, secret export loads.

### Phase 2 — rebuild k3s (user-run sudo, ~30min)

1. Edit `config.yaml` per Target addressing.
2. `k3s-uninstall.sh`, then reinstall pinned k3s with the edited config
   (install script env: `INSTALL_K3S_VERSION=v1.33.6+k3s1`).
3. Verify before anything else: node has both internal IPs; a busybox test pod
   shows one IPv4 + one IPv6; flannel `ip-masq` for v4 works; `kube-proxy`
   NodePorts re-check (may differ from 31044/32713 — record for CONTEXT.md).

### Phase 3 — platform re-apply (~1h)

1. MetalLB: reinstall from the captured manifest version, re-apply the
   exported pool + L2Advertisement CRs, confirm Traefik LB re-acquires
   `2401:d002:708:7301::100`.
2. Traefik (k3s auto-installs): re-apply captured `helmchartconfig` (if any)
   and the `externalTrafficPolicy: Local` Service patch.
3. CNPG operator: helm install `1.28.1` from the Mac with the temp kubeconfig.

### Phase 4 — apps & data restore (~2-3h)

Restore dance per PVC: apply manifests → PVC binds → new local-path dir
(`<uid>_<ns>_<name>`) appears → scale workload to 0 → `sudo rsync` data from
backup into the new dir **matching original ownership** → scale to 1.

- `docmost`, `paca`, `home-assistant`: repo manifests (`scp` + `kubectl apply -k`).
- `immich`: helm reinstall from Mac with Phase-0 values (keeps release
  management); then its PVC restores (library, postgres, redis).
- CNPG clusters (docmost/immich/paca): let the operator init, then stop the
  instance pod, overwrite `PGDATA` contents with the preserved dir (keeps
  system identifier), fix ownership (postgres uid), start, verify. Fallback:
  `pg_restore` from the Phase-0 dumps (docmost has nightly dumps; immich/paca
  from the ad-hoc dumps).
- `rdr-blog`, `successor-group-events`, `webapps`, `cloudflare-mtls`: apply
  exported YAML; re-copy their PVC data.
- Re-apply documented imperative bits: `immich-redis` NetworkPolicy patch
  (immich README), Traefik Service patch (done in Phase 3).
- **Home Assistant**: `.storage/http` `trusted_proxies` must become
  `["fd42:42:42::/64", "10.42.0.0/16"]` — Traefik may now dial HA over IPv4,
  and HA blocks X-Forwarded-For from untrusted peers. Update via UI after
  onboarding (or `kubectl exec` edit + restart). Repo seed ConfigMap gets both
  CIDRs in the same change.

### Phase 5 — verification checklist

- [ ] Node shows both internal IPs; test pod has v4+v6; v4 egress works
- [ ] Traefik LB still `2401:d002:708:7301::100`; all six public Hosts reachable
      through the Edge (AOP intact)
- [ ] LAN routes: `immich.home.arpa`, `ha.home.arpa` from the Mac
- [ ] App health: docmost `/api/health`, HA in-pod 200, immich + paca endpoints
- [ ] DB sanity: docmost login, immich library count, paca app functional
- [ ] Backup CronJobs succeed next night
- [ ] **The prize**: HA pod reaches IPv4 LAN (`192.168.40.1`), then a Tuya
      device; `trusted_proxies` still accepts the Traefik route
- [ ] `k3s-uninstall`-grade cleanup only after a full green checklist

### Phase 6 — docs

- **ADR-0003**: cluster is dual-stack; CIDRs chosen; rebuild-over-in-place
  rationale; LB stays IPv6-only.
- `CONTEXT.md`: live network layout rewrite (dual-stack pods, both CIDRs,
  NodePorts), storage notes unchanged.
- App READMEs: HA quirks (both CIDRs), immich (helm reinstall note), docmost/paca
  unchanged.

## Risks & rollback

- **Data loss**: mitigated by Phase-0 dumps + Phase-1 full-dir copies; backup
  root is only deleted after Phase 5 is fully green.
- **Secret loss**: full export before wipe (Origin CA regenerating = Cloudflare
  dashboard work per ADR-0001 — avoided by the export).
- **Downtime**: one evening (~4-6h); Edge serves 5xx during the window.
- **Rollback**: reinstall k3s with the *old* config.yaml + restore db/storage
  dirs + re-apply (the procedure is symmetric; that's why the old config and
  db backup are kept until sign-off).
- **Exports contain secrets**: stored git-ignored, `chmod 600`, secure-erase
  after sign-off.

## Open decisions (user, before implementation)

1. **IPv4 CIDRs** — propose k3s defaults `10.42.0.0/16` pods, `10.43.0.0/16`
   services (no overlap with home LAN).
2. **node-ip IPv6 component** — keep today's SLAAC GUA (behavior-preserving,
   recommended) vs pin the static `2401:d002:708:7301::10`.
3. **Backup root location** — needs ~120 GiB outside `/var/lib/rancher`
   (on-node spare dir vs off-node to the Mac/external disk).
4. **Downtime window** — one evening.
5. **`successor-group-events` is 0/2 today** — snapshot as-is and investigate
   separately after the migration (recommended), or fix during.
