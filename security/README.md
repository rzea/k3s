# Cluster CA bundle workaround

This workaround supplies the host's patched trust bundle to the app containers
that make outbound TLS requests. The node's `ca-certificates` package is already
fixed at `20260816ubuntu0.26.04.1`; the containers have independent CA stores.
The bundle is public certificate data, not secret material.

`cluster-ca-bundle` ConfigMaps are created in the app namespaces. The app
manifests mount the bundle over the image's CA
bundle file and point TLS clients at it. `SSL_CERT_DIR` points to an empty
directory so old per-certificate links in the container cannot re-enable the
distrusted root. Node.js workloads also use OpenSSL's configured CA store;
Python requests-based clients use `REQUESTS_CA_BUNDLE`.

## Apply or refresh

Copy this directory to the node, apply the repo-managed app manifests, then run
the refresh script on the node:

```sh
scp -O -r security upsi-local:~/k3s/
scp -O -r home-assistant docmost paca upsi-local:~/k3s/
ssh upsi-local 'kubectl apply -k ~/k3s/home-assistant && kubectl apply -k ~/k3s/docmost && kubectl apply -k ~/k3s/paca'
ssh upsi-local 'sh ~/k3s/security/refresh-ca-bundles.sh'
```

The Immich chart patches and the `rdr-blog` / `successor-group-events`
patches are imperative because their workload manifests are not stored in
this repository. GamesGalaxy's mounts live directly in its repo-managed
manifest ([`../gamesgalaxy/gamesgalaxy.yaml`](../gamesgalaxy/gamesgalaxy.yaml)),
so it needs no patch. The Sales Archive likewise mounts the bundle in its
[repo-managed manifest](../d365/app.yaml). Reapply the script after chart or custom app upgrades.
When the host CA bundle changes, rerun the script; its
rollout restarts the affected app deployments so their `subPath` mounts pick up
the new ConfigMaps. The Reza Rocks blog image is pinned to the digest already
running on the node because GHCR currently returns 403 for its `latest` tag;
update that digest deliberately when publishing a new blog image.

## AppArmor unprivileged-unconfined restriction (temporarily disabled)

`kernel.apparmor_restrict_unprivileged_unconfined` is set to `0` on the node
via `/etc/sysctl.d/99-apparmor-unconfined.conf` (applied 2026-11-29). This is a
temporary workaround, not the desired posture: the hardening should be
re-enabled.

k3s `v1.33.6+k3s1` embeds a containerd that predates the upstream fix for
Ubuntu's hardened AppArmor kernels (containerd PR #14487, merged 2026-11-16).
With the restriction at its default `1`, pods fail to start — CNPG
`immich-postgres` crash-looped first — so the node-wide disable was applied
while installing the SMB CSI mount for Immich's external library.

Revert once k3s ships a containerd including PR #14487:

1. Upgrade k3s and confirm its containerd includes the fix.
2. `sudo rm /etc/sysctl.d/99-apparmor-unconfined.conf`
3. `sudo sysctl -w kernel.apparmor_restrict_unprivileged_unconfined=1`
4. Recreate every workload in every namespace (rollout restart
   deployments/statefulsets, CNPG-managed pods included) and verify all pods
   come up.

Tracked as
[`.scratch/immich-external-library/issues/01-re-enable-apparmor-hardening.md`](../.scratch/immich-external-library/issues/01-re-enable-apparmor-hardening.md).
