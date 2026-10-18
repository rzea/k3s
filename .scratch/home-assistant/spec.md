# Home Assistant — LAN-only install in dmz-k3s

Status: implemented 2026-10-18 at Host `ha.home.arpa` (pod Ready, in-pod
health 200, LAN route serving `/onboarding.html` via the LB address, stable
HTTP config verified past the 5-minute confirm window; pending: user adds the
`ha.home.arpa` AAAA record on the home resolver, CONTEXT.md hosts note once
DNS exists)

## Addendum: HTTP config storage (discovered during install, 2026-10-18)

HA 2026.8 deprecated the `http:` YAML block: HTTP server settings (listen
addresses, Trust X-Forwarded-For, trusted proxies) are UI-managed and stored
in `/config/.storage/http`. Headless installs behind a proxy must pre-seed
that file as the confirmed `stable` slot (see Quirks). Two false starts were
made and corrected on the way: seeding YAML `http:` (reverted after 5 min,
proxied access 400) and seeding a partial `stable` dict (KeyError: ssl_profile,
crashloop). The working seed is in `home-assistant/home-assistant.yaml`
(ConfigMap `home-assistant-config-seed`).

## Goal

Run Home Assistant (Container mode) as an App in `dmz-k3s-1`, reachable **only
from the home LAN** — no Edge route, no Cloudflare DNS record, unreachable from
the internet by construction.

## Is it possible with this setup?

**Yes.** Three reasons grounded in the live cluster:

1. **Public exposure is opt-in and we simply won't opt in.** The only public
   path into the cluster is Edge (Cloudflare) → proxied AAAA DNS → Traefik
   `websecure` with AOP. An app with no public IngressRoute and no DNS record
   has no public path. Additionally, AOP means `websecure` is only ever
   reachable through the Edge — direct-to-origin HTTPS is rejected by design.
   Immich's `immich.home.arpa` LAN-only route is the proven in-repo precedent;
   this plan copies it.
2. **HA publishes a container image but no official Helm chart.** The
   k8s-at-home community charts are archived. So this is a **plain container
   image app**, hand-written manifests in the `docmost/` shape. ADR-0002 is not
   triggered (nothing to render).
3. **Pre-flight (2026-10-18) is clean:** no stale `home-assistant` namespace,
   Traefik CRDs present, `web` entrypoint in use (by `immich-lan`), pod CIDR is
   `fd42:42:42::/64`.

## App identity

| Field | Value |
| --- | --- |
| App | Home Assistant |
| Namespace | `home-assistant` |
| Host | `ha.home.arpa` (LAN-only, on `web`) — **no public Host** |
| Pattern | Hand-written container app (`docmost/` shape) |
| Image | `ghcr.io/home-assistant/home-assistant:2026.10.2` (pin at install time) |
| Database | None — bundled SQLite on the config PVC (CNPG convention only applies to apps that use Postgres) |
| Secrets | **None** — nothing imperative to create (first app in the cluster with zero secrets) |
| TLS / AOP | Not applicable (LAN HTTP route; `home.arpa` cannot get a public CA cert, and AOP would block all LAN clients anyway) |

## Key decisions

- **Container mode means no Supervisor / no add-on store.** Anything an add-on
  would have provided (Mosquitto, Zigbee2MQTT, ESPHome) would be its own k8s
  workload in the namespace if ever needed. Out of scope for v1.
- **No `hostNetwork`** (v1). Without it there is no mDNS/SSDP multicast
  discovery — integrations are added by IP instead, which works for the vast
  majority. Revisit only if discovery is genuinely wanted; `hostNetwork` binds
  8123 on the node, bypasses Traefik, and punches a hole in the isolation story.
- **Egress stays open.** "Off the internet" here means *not reachable from the
  internet*. HA will still call out for updates and cloud integrations. If
  outbound lockdown is also wanted, that is an add-on NetworkPolicy (deny all
  egress except DNS and in-cluster) with the tradeoff that cloud integrations
  and update checks die. Decided at install time, not blocking v1.
- **SQLite over Postgres.** HA's default recorder/history is SQLite on
  `/config`. One less moving part; a CNPG cluster can be added later if recorder
  load justifies it.
- **HTTP on `web`, not TLS on `websecure`** — exactly the Immich LAN pattern:
  `ipAllowList` middleware limited to `2401:d002:708:7300::/64` and
  `2401:d002:708:7301::/64`, HA's own login on top.

## IPv6-only quirks to handle (the Docmost `HOST='::'` lesson)

1. **HA's HTTP server defaults to `0.0.0.0`** → "cannot assign requested
   address" → crashloop on first start in an IPv6-only pod.
2. **HA 2026.8 moved HTTP server config out of YAML.** Listen addresses,
   Trust X-Forwarded-For and trusted proxies now live in the UI, persisted to
   `/config/.storage/http`. Headless installs behind a proxy must pre-seed
   that file as the *confirmed* `stable` slot — otherwise HA runs the config
   as "pending", and after 5 minutes without an administrator confirming in
   the frontend it reverts to defaults and restarts, breaking all proxied
   access with `400 "HTTP integration is not set-up for reverse proxies"`.
   The seed must be well-formed (every schema key present) or http setup
   crashes with a KeyError.
3. Fix for both: an idempotent busybox initContainer seeds
   `configuration.yaml` (just `default_config:`) and `.storage/http`
   (stable: `server_host: ["::"]`, `use_x_forwarded_for: true`,
   `trusted_proxies: ["fd42:42:42::/64"]`, `pending: null`,
   `yaml_migration_done: true`) into `/config` only when the files are absent.
4. **Image runs as root** — no `fsGroup` needed (unlike Docmost's node user).
   local-path creates the volume dir writable for the pod.
5. **`strategy: Recreate`** — avoid two pods writing the SQLite DB during a
   rollout.
6. **`zeroconf` fails on IPv6-only pods** ("no enabled IPv4 addresses") →
   `default_config` reports a setup failure every boot. Expected and harmless
   for a no-discovery install; frontend/onboarding work regardless.

## File layout (app dir `home-assistant/`)

- `namespace.yaml` — namespace + labels.
- `home-assistant.yaml` — 10 Gi `local-path` PVC at `/config`; Deployment
  (1 replica, Recreate, probes on `GET /` port 8123, config-seed initContainer);
  Service `home-assistant:8123`.
- `ingressroute.yaml` — `Middleware/home-assistant-lan-only` (ipAllowList, the
  two LAN prefixes) + `IngressRoute/home-assistant` on `web` for
  `Host(ha.home.arpa)`. No `websecure` route, no TLSOption, no AOP copy.
- `backup.yaml` — nightly CronJob tarring `/config` → `home-assistant-backups`
  PVC, 14-day retention (docmost `backup.yaml` shape, different minute offset).
  Caveat: tar of a live SQLite DB is not crash-consistent; HA's own
  Settings → Backups (writes a tar on `/config`) is the authoritative restore
  artifact — the CronJob is the disaster-copy layer that captures those too.
- `kustomization.yaml`, `README.md` — stand-up from scratch, no secret recipe
  (state that explicitly), upgrade = bump the image tag, DNS user step, quirks.

## Install steps (when approved)

1. Write the app dir above; pin the image to the current stable at install time.
2. `scp -O -r home-assistant upsi-local:~/k3s/` then
   `ssh upsi-local kubectl apply -k ~/k3s/home-assistant`.
3. Verify: pod Ready, PVC Bound, `kubectl -n home-assistant exec ... -- wget -qO- http://localhost:8123` returns the frontend.
4. **User step:** LAN DNS record `ha.home.arpa AAAA 2401:d002:708:7301::100`
   on the home resolver (`2401:d002:708:7300::1`) — same as `immich.home.arpa`.
   Until then the app is live but unaddressable from the LAN.
5. First onboarding: create the admin account at `http://ha.home.arpa`.
6. Optional hardening (separate decision): NetworkPolicy restricting ingress to
   Traefik pods in `kube-system`, mirroring the Immich Redis precedent.

## Documentation to update after install

- Root `README.md`: app table row — Host column: "LAN-only `ha.home.arpa`".
- `CONTEXT.md`: live-layout hosts note (LAN hosts list, like `immich.home.arpa`).
- No new ADR: hand-written container app follows existing decisions; the
  LAN-only exposure pattern already exists.

## Decisions (confirmed with user, 2026-10-18)

1. **LAN route wanted** — `ha.home.arpa` on `web`, Immich pattern. ✅
2. **Egress stays open** — "off the internet" = not reachable *from* it. ✅
3. **No `hostNetwork`** — integrations added by IP. ✅
