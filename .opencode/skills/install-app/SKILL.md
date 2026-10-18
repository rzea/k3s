---
name: Install an app in dmz-k3s
description: Install, deploy, or update an app in the dmz-k3s home cluster (from an official Helm chart or a plain container image) following this repo's conventions — imperative secrets, CNPG Postgres, Traefik/AOP ingress, rendered charts. Use when the user asks to install, deploy, set up, or upgrade an app in the k3s cluster.
---

# Installing an app in dmz-k3s

## 1. Ground truth first

Read before writing anything (all paths repo-root relative):
1. `CONTEXT.md` — the vocabulary (App, Edge, Origin, Host, Domain, AOP) and live layout. Use these words in all docs and commit messages.
2. `README.md` — the apply workflow and the app table.
3. `docs/adr/0001-secrets-are-imperative.md` and `docs/adr/0002-helm-charts-are-rendered.md` — the two standing decisions.
4. The closest existing app dir: `docmost/` (hand-written container app) or `paca/` (rendered Helm chart). Copy its file shape and README structure.

Done when: you can state the app's public Host, its namespace, and which pattern (hand-written vs rendered chart) it follows.

## 2. Pick the vehicle

- **Official Helm chart exists** → render it per ADR-0002: `helm pull oci://<chart> --version <release>` (published release charts pin their images to the release), `helm template` with a committed `values.yaml` into `rendered-chart.yaml`, keep a committed post-processor if the chart needs output fixes. Point the chart at imperative Secrets via its `existingSecret`-style values.
- **Plain container image** → hand-write manifests like `docmost/`: Deployment + Service + PVC + config in the app dir.
- Either way the app dir gets: `namespace.yaml`, `ingressroute.yaml`, `kustomization.yaml`, `README.md` with the secret recipe, and (when it has Postgres) `cnpg-cluster.yaml` + a `backup.yaml` pg_dump CronJob — copy from `docmost/`, adjust the 03:30 UTC schedule offset so apps don't dump in the same minute.

## 3. Server pre-flight (over SSH)

Everything runs as `ssh upsi-local '<cmd>'`. Always add `-o ClearAllForwardings=yes` (the user's ssh config requests a local forward that collides) and `BatchMode=yes`; use `scp -O` (server has no SFTP subsystem). No passwordless sudo exists: node-level steps (e.g. `apt-get install nfs-common`) are the user's to run — name them explicitly.

Check before creating anything: CNPG + Traefik CRDs exist (`kubectl get crd | grep -E 'clusters.postgresql.cnpg.io|ingressroutes.traefik.io'`), `jq`/`openssl` present, no stale namespace or half-applied release (`kubectl get ns <app>`, `ls ~/k3s/`). Done when: no conflicts with prior state.

## 4. Cluster conventions (all apps)

- **Postgres**: one CNPG Cluster per App, never shared — `<app>-postgres` with `<app>-db-user` initdb secret; connect via `<app>-postgres-rw:5432`.
- **Ingress**: namespace-local copy of the `cloudflare-aop` TLSOption + IngressRoute on `websecure`, TLS = the wildcard `*.r2z2.cc` Origin CA secret copied from `docmost` ns (jq re-namespace trick in docmost README). A chart's own stock Ingress gets deleted via a kustomize `$patch: delete` patch — routing is always our IngressRoute.
- **IPv6-only pod network**: pod IPs are IPv6. Images binding dual-stack by default (Go `:port`, Node `listen(port)`, Caddy) are fine; an app that explicitly binds `0.0.0.0` fails (Docmost needed `HOST='::'`). Check the app's bind config before first apply, expect to verify at rollout.
- **Storage**: `local-path` (RWO) is the base. RWX needs the chart's NFS-provisioner route (see `paca/values.yaml`) plus `nfs-common` on the node.
- **Secrets**: created imperatively BEFORE `kubectl apply -k` (CNPG references the db-user secret at reconcile time). Recipe goes in the app README, never values in git.

## 5. Apply and verify

1. `scp -O -r <app> upsi-local:~/k3s/` then `ssh upsi-local kubectl apply -k ~/k3s/<app>`.
2. All pods Ready and every PVC Bound (a local-path PVC Pending on `WaitForFirstConsumer` is normal until its consuming pod exists). DB-backed apps: CNPG Cluster reports "in healthy state".
3. In-cluster health through the app's own gateway: `kubectl -n <app> exec deploy/<gateway> -- wget -qO- http://localhost/api/healthz` (or the app's equivalent) — done when it returns OK.
4. Public reachability is verified through the Edge only — direct-to-origin curl is rejected by AOP by design. The DNS record (proxied AAAA → `2401:d002:708:7301::100`) is the user's step in Cloudflare; until it exists, the app is live but unreachable.

Done when: pods Ready, PVCs Bound, health endpoint OK, and any remaining user-side steps named.

## 6. Documentation (finish the job)

- Root `README.md`: add the app row to the table.
- App `README.md`: what/where, apply commands, imperative secret recipe, re-render procedure (charts), notes worth remembering (quirks, bugs worked around).
- `CONTEXT.md`: update only live-layout facts (hosts list once DNS exists; new storage classes; namespace exceptions).
- New ADR only for a genuinely new decision (the render-vs-install call already exists as ADR-0002).

Done when: a fresh agent could re-stand-up the app from the app README alone, secrets included.