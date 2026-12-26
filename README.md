# me/k3s

Manifests for the **dmz-k3s-1** home cluster: single node, k3s, exposed to the internet only through Cloudflare (see [CONTEXT.md](./CONTEXT.md) for the vocabulary).

- **Applying an app**: manifests are plain kustomize, applied from the server over SSH. Apps distributed as official Helm charts are rendered locally and committed as plain YAML first ([ADR-0002](./docs/adr/0002-helm-charts-are-rendered.md)).

  ```sh
  scp -r docmost upsi-local:~/k3s/
  ssh upsi-local kubectl apply -k ~/k3s/docmost
  ```

- **Outbound TLS trust**: the eMudhra CA compromise workaround and refresh
  procedure are documented in [security/README.md](./security/README.md). Run
  its script after host CA bundle updates or after upgrading the imperative
  Immich and custom app deployments.

- **Node hardening workaround**: AppArmor's unprivileged-unconfined restriction
  is temporarily disabled cluster-wide because k3s `v1.33.6+k3s1` ships without
  containerd's fix (PR #14487); the revert procedure is in
  [security/README.md](./security/README.md).

- **Secrets** are never in this repo — they are created imperatively before applying ([ADR-0001](./docs/adr/0001-secrets-are-imperative.md)). Each app's README holds its secret recipe.
- **Public app traffic** uses the remotely managed Cloudflare Tunnel connector in `cluster-networking/cloudflare-tunnel/`; public DNS CNAMEs point to the tunnel, which routes to app ClusterIP Services. Traefik remains the LoadBalancer for LAN-only routes. See [CONTEXT.md](./CONTEXT.md) and [cluster-networking/README.md](./cluster-networking/README.md).
- **Decisions** live in [docs/adr/](./docs/adr/).

| App                    | Namespace                | Public Host(s)              | Repo manifests |
| ---------------------- | ------------------------ | --------------------------- | -------------- |
| Docmost                | `docmost`                | `d.r2z2.cc`                  | Yes            |
| Immich                 | `immich`                 | `immich.r2z2.cc`             | Partial        |
| Paca                   | `paca`                   | `paca.r2z2.cc`               | Yes (rendered Helm chart) |
| Reza Rocks blog        | `rdr-blog`               | `reza.rocks`                 | No             |
| Successor Group Events | `successor-group-events` | `successorgroupevents.com`   | No             |
| GamesGalaxy            | `webapps`                | `gamesgalaxy.cc`             | Yes            |
| Seeshares              | `seeshares`              | `seeshares.r2z2.cc`          | Yes            |
| Dynamics 365 Sales Archive | `d365`              | `d365.r2z2.cc`               | [Yes](./d365/) |
| Home Assistant         | `home-assistant`         | LAN-only `ha.home.arpa`    | Yes            |

Immich and Home Assistant also have LAN-only HTTP hosts (`immich.home.arpa`,
`ha.home.arpa`). Live network addresses, entry points, and exposure notes are
recorded in [CONTEXT.md](./CONTEXT.md).
