# Dual-stack conversion runbook — dmz-k3s-1

Decisions (user, 2026-10-18): k3s-default v4 CIDRs; keep SLAAC GUA in node-ip;
backup root **`/backup/k3s-pre-dualstack`** (on-node); window **today**;
successor-group-events **snapshot as-is**.

Sudo is NOPASSWD for this exercise (temporary — remove at the end).
Rule: destructive commands (killall / uninstall / rm) always run **alone**,
never chained. Both hard checkpoints are explicit questions to the user.

## Phase 1 — freeze & backup (downtime starts at killall)

1. Announce window (done in chat).
2. **CHECKPOINT 1 → user says go →** run ALONE:
   `ssh upsi-local 'sudo /usr/local/bin/k3s-killall.sh'`
3. Backup (all `cp -a`, non-destructive) into `/backup/k3s-pre-dualstack`:
   - `server-db/`  ← `/var/lib/rancher/k3s/server/db` (sqlite; `etcd/` leftover included)
   - `k3s-storage/` ← `/var/lib/rancher/k3s/storage` (88 GiB, all local-path PVC data)
   - `config.yaml.old`, `k3s.yaml.old`, `metallb-ipv6-pool.yaml`+`metallb-l2.yaml`
     (stale 7300 copies, kept for forensics), `METADATA.txt`
4. Verify: `du -sb` source vs backup for db + storage; dump files present
   (docmost-2026-10-17.dump, paca-2026-10-17.dump in their PVC dirs inside the
   backup); secrets-all.json parses on the Mac (already scp'd — exports were
   generated on the Mac directly; immich dump + charts already local).
5. Update spec Status.

## Phase 2 — rebuild k3s

> **Executed 2026-10-18 with two corrections learned the hard way:**
> 1. `k3s-uninstall.sh` wipes `/etc/rancher/k3s` — install `config.yaml.new`
>    **after** uninstall, before first start (staging it earlier loses it and
>    k3s boots config-less; recovery = killall + `rm -rf
>    /var/lib/rancher/k3s/server` + place config + start).
> 2. CIDRs must be **v6-first**: k3s fatal-errors with v4-first
>    ("service IP family ... must match public address family ...") because
>    `node-external-ip` is the v6 GUA. v6-first also preserves old primary
>    family semantics (pods/services/node primary = v6).

1. **CHECKPOINT 2 → user says go →** run ALONE:
   `ssh upsi-local 'sudo /usr/local/bin/k3s-uninstall.sh'`
2. ALONE: install config
   `scp config.yaml.new` → `/etc/rancher/k3s/config.yaml`
3. ALONE: reinstall pinned k3s:
   `ssh upsi-local 'sudo bash -c "curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.33.6+k3s1 sh -s - server"'`
4. Verify (all green on 2026-10-18): node `dmz-k3s-1` Ready, InternalIPs = v6
   GUA + `192.168.40.20` (v6 primary); busybox pod → `10.42.0.8` +
   `fd42:42:42::8`; pod→`192.168.40.1` ping OK; v4 egress masq → public v4;
   v6 egress NAT66 → SLAAC GUA; NodePorts **32255/32005** (was 31044/32713);
   kubeconfig 640 root:adm; servicelb absent.
   Note: all container images were wiped → first pod starts re-pull (slow).

## Phase 3 — platform re-apply

1. MetalLB: apply pinned manifest (Mac copy `exports/metallb-native.yaml`,
   scp + apply) → wait controller+speaker → apply `exports/metallb-crs-reapply.yaml`
   → Traefik svc (auto-created by k3s) gets `2401:d002:708:7301::100` again.
2. Traefik: patch `externalTrafficPolicy: Local` on `svc/traefik -n kube-system`
   (recorded in `exports/traefik-service.yaml`). No helmchartconfig existed.
3. Re-apply repo `cluster-networking/` kustomization (coredns-custom) +
   restart coredns (Jool NAT64 intact — `jool.service` is host-level).
4. CNPG operator from Mac (temp kubeconfig):
   `helm -n cnpg-system install cnpg-operator ./cloudnative-pg-0.27.1.tgz`

## Phase 4 — apps & data restore

Order: secrets/exports first, then namespaces with PVCs, then data rsync,
then workloads.

1. `cloudflare-mtls` + `rdr-blog` + `successor-group-events` + `webapps`:
   apply `exports/ns-*.yaml` (they contain their Secrets; strip
   `status`, `resourceVersion`, `uid`, `creationTimestamp`, `managedFields`
   server-side tolerates but cleaner to prune; use `kubectl apply -f -` with
   pruned output). rdr-blog PVC data: rsync from backup after PVC binds.
2. docmost/paca/home-assistant: repo manifests via scp + `kubectl apply -k`
   (secrets included in ns exports — but repo doctrine: recreate imperatively
   from exports. The ns-*.yaml covers docmost? NO — docmost/paca/HA namespaces
   are repo-managed; their Secrets are NOT in ns exports. They ARE in
   secrets-all.json → restore via that (create from export) or re-run README
   recipes. Simplest faithful path: create Secrets from secrets-all.json for
   docmost/paca/home-assistant ns, then apply -k, then rsync PVC data.)
3. PVC data restore dance per PVC (scale to 0 → rsync from
   `/backup/k3s-pre-dualstack/k3s-storage/<old-uid>_<ns>_<claim>/` into the new
   `<new-uid>_<ns>_<claim>/` dir, `rsync -aHAX` to preserve ownership → scale to 1).
   Old→new PVC uid mapping recorded as we go.
4. CNPG clusters: operator recreates them from manifests (docmost/paca from
   repo cnpg-cluster.yaml; immich from helm). Let each init an EMPTY cluster,
   then stop instance, replace PGDATA contents with backup dir (rsync -aHAX,
   match postgres uid of the fresh cluster), start, verify.
   Fallback: pg_restore from pre-freeze dumps.
5. immich: helm install both releases from Mac tgz files with Phase-0 values
   BUT `--set image.tag=v3.2.2` (live image pin; chart default `release` would
   float). DB_PASSWORD must match `immich-postgres-user` secret (verify from
   secrets export). Then NetworkPolicy patch (immich README).
6. HA: `.storage/http` trusted_proxies → `["fd42:42:42::/64","10.42.0.0/16"]`
   (live file via kubectl exec + restart; seed ConfigMap updated in repo too).

## Phase 5 — checklist (spec) → Phase 6 docs (ADR-0003, CONTEXT.md, READMEs)

## Rollback (kept until sign-off)

Reinstall old config.yaml + restore `server-db/` + `k3s-storage/` (same
procedure symmetric) + re-apply platform/apps.
