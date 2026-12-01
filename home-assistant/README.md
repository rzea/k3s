# Home Assistant

Home Assistant (Container mode) runs in the `home-assistant` namespace and is
reachable **only from the home LAN** at:

```text
http://ha.home.arpa
```

There is no public Host for this App — no `websecure` IngressRoute, no
Cloudflare DNS record, no TLS/AOP material. It is unreachable from the internet
by construction (see `.scratch/home-assistant/spec.md` for the reasoning).

## Secrets

**None.** Home Assistant Container uses bundled SQLite on its config PVC, so
there is no CNPG cluster and no `*-db-user` secret; the LAN route needs no TLS
or AOP secrets. This is the first App in the cluster that stands up with zero
imperative secrets ([ADR-0001](../docs/adr/0001-secrets-are-imperative.md) is
satisfied trivially).

## Live layout

- Image: `ghcr.io/home-assistant/home-assistant:2026.10.2` (pinned; bump to upgrade)
- Container mode — **no Supervisor, no add-on store.** Anything an add-on would
  provide (Mosquitto, Zigbee2MQTT, ESPHome) would be its own k8s workload here.
- Config + SQLite DB: PVC `home-assistant-config`, 10 Gi `local-path`, mounted
  at `/config`
- HTTP server settings live in `/config/.storage/http` (HA 2026.8+ moved them
  out of `configuration.yaml`; the YAML block is deprecated and ignored) — see
  Quirks for the first-boot seed
- Deployment strategy: `Recreate` — never two pods writing the SQLite DB
- TZ: `Etc/UTC` (node timezone; set `homeassistant: time_zone` in the UI to match)
- Service: `home-assistant:8123`
- **HACS is on the PVC, not in git.** It (and anything installed through it,
  e.g. LocalTuya, Tuya Local and FoxESS) lives in
  `/config/custom_components/` — installed manually via the official script and
  lost on a fresh PVC stand-up. To reinstall after a clean rebuild:

```sh
ssh upsi-local 'kubectl -n home-assistant exec deploy/home-assistant -- \
  bash -c "wget -q -O - https://get.hacs.xyz | bash -"'
```

Then restart the deployment and re-run the HACS GitHub authorization in the UI.

## Apply

No secrets to create first — apply straight away:

```sh
scp -O -r home-assistant upsi-local:~/k3s/
ssh upsi-local kubectl apply -k ~/k3s/home-assistant
```

Verify:

```sh
ssh upsi-local 'kubectl -n home-assistant get pods,pvc'
ssh upsi-local 'kubectl -n home-assistant rollout status deploy/home-assistant --timeout=10m'
# in-cluster health (HA container has no wget; use its python)
ssh upsi-local 'kubectl -n home-assistant exec deploy/home-assistant -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen(\"http://localhost:8123/\").status)"'
```

DNS record (user step, home resolver `2401:d002:708:7300::1` — same shape as
`immich.home.arpa`):

```text
ha.home.arpa. AAAA 2401:d002:708:7301::100
```

Until that record exists the App is live but unaddressable from the LAN.
Client-side DNS gotchas (macOS resolver file, Private Relay, Private DNS) are
the same as documented for Immich — see [immich/README.md](../immich/README.md).

## Quirks

- **Pods are dual-stack (since the 2026-10-18 conversion).** HA's HTTP server
  binds `::` (seeded `.storage/http` `server_host: ["::"]`), which accepts
  IPv4 via v4-mapped addresses now that pods have both families — the same
  pattern as Docmost's `HOST='::'`. The whole point of the dual-stack
  conversion was HA reaching IPv4-only LAN devices (Tuya et al.): the pod can
  TCP-connect to LAN IPv4 directly (verified to the gateway at conversion
  time).
- **HTTP config is storage, not YAML, since 2026.8.** Listen addresses, Trust
  X-Forwarded-For and Trusted proxies are configured in the UI
  (Settings → System → Network → HTTP server) and persisted to
  `/config/.storage/http`. The `http:` YAML block is deprecated (ignored from
  2027.2) and must NOT be added back to `configuration.yaml`.
- **Headless first boot needs the storage seed.** If the HTTP config is not
  already the confirmed `stable` slot in `.storage/http`, HA starts it as
  *pending*; without an administrator confirming in the frontend within 5
  minutes, HA reverts to the previous (default) settings and restarts —
  silently breaking proxied access with
  `400 "HTTP integration is not set-up for reverse proxies"`. The
  `home-assistant-config-seed` ConfigMap pre-seeds `.storage/http` with our
  config as `stable` (`pending: null`), so first boot skips the confirm
  window entirely. The initContainer copies it **only when the file is
  missing** — HA owns the file afterwards; change these settings via the UI.
  The `stable` dict must be well-formed (every schema key present: server_host,
  server_port, cors_allowed_origins, use_x_forwarded_for, trusted_proxies,
  login_attempts_threshold, ip_ban_enabled, ssl_profile, use_x_frame_options,
  created_at, error, error_message) — HA direct-accesses the values and a
  partial dict crashes setup with a `KeyError`.
- **`trusted_proxies` must list BOTH pod CIDRs** — `["fd42:42:42::/64",
  "10.42.0.0/16"]` — since the cluster is dual-stack: Traefik sources its
  connections from a pod IP in either family, and HA blocks X-Forwarded-For
  from senders not in trusted proxies. Seeded that way in the ConfigMap and
  fixed in the live file during the conversion; if a pod CIDR ever changes,
  update the value in the UI (Settings → System → Network → HTTP server).
- **`zeroconf` works again.** It used to fail on every boot ("no enabled IPv4
  addresses") when pods were IPv6-only; with dual-stack pods it sets up
  cleanly (verified after the conversion).
- The image runs as root by design (Container mode); no `fsGroup` is set.

## Upgrade

1. Edit the image tag in [`home-assistant.yaml`](./home-assistant.yaml) to the
   target release (first Wednesday of the month cadence; check breaking changes
   in the release notes).
2. Re-apply and watch the rollout:

```sh
scp -O home-assistant/home-assistant.yaml upsi-local:~/k3s/home-assistant/
ssh upsi-local 'kubectl apply -k ~/k3s/home-assistant && kubectl -n home-assistant rollout status deploy/home-assistant --timeout=10m'
```

Because the strategy is `Recreate`, expect a short outage during the swap.

The `.storage/http` seed in the ConfigMap matches the schema of the pinned
version (`version: 2`, `minor_version: 2` for 2026.10). HA migrates the live
file itself across upgrades, so the seed only matters for a **fresh stand-up**
(PVC deleted). When bumping to a newer HA major, check whether
`homeassistant/components/http/storage.py` bumped `STORAGE_VERSION` and adjust
the seed before deleting the PVC — otherwise check the seeded file's shape
against that release's `HTTP_STORAGE_SCHEMA`.

## Backups and restores

- Nightly CronJob `home-assistant-config-backup` (03:47 UTC) tars `/config`
  into the `home-assistant-backups` PVC, 14-day retention. This is the
  disaster-copy layer; a tar over the live SQLite DB is not crash-consistent.
- **The authoritative backup is HA's own Settings → Backups** — those tars are
  written under `/config` and are captured by the nightly CronJob as well.
- Restore: recreate the namespace, apply kustomize, then unpack a backup tar
  into `/config` before HA first starts (or use the HA UI restore from a
  Settings → Backups tar once the frontend is up).
- Local-path PVCs are not replicated and are only backed up by this CronJob.
