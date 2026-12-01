# paca

[Paca](https://github.com/Paca-AI/paca) — self-hosted, AI-native project
management (Jira/Trello alternative where AI agents join the Scrum board) —
at https://paca.r2z2.cc — served via the Cloudflare Edge with AOP; TLS is the
wildcard `*.r2z2.cc` Origin CA cert.

This app is **not hand-written manifests**: it is the official Helm chart,
rendered locally to plain YAML (`rendered-chart.yaml`) and applied with the
repo's normal kustomize flow. `values.yaml` holds the render inputs; nothing
secret lives in this repo ([ADR-0001](../docs/adr/0001-secrets-are-imperative.md)).

**Applying** (from this repo, per [../README.md](../README.md)):

```sh
scp -r paca upsi-local:~/k3s/          # if scp fails on the SFTP subsystem: scp -O -r
ssh upsi-local kubectl apply -k ~/k3s/paca
```

`kubectl apply -k` creates the `paca` namespace, but the Secrets below must
exist **before** applying (`cnpg-cluster.yaml` references `paca-db-user` at
reconcile time; every pod reads `paca-secrets`/`paca-rustfs-creds`).

## One-time node prerequisite

The `nfs` StorageClass (plugin volume) is served by an in-cluster NFS-Ganesha
provisioner, and kubelet needs the NFS mount helper on the node:

```sh
ssh upsi-local sudo apt-get install -y nfs-common
```

Without it the `paca-plugins` PVC stays Pending / mounts fail.

### Restore footgun: the NFS provisioner's backing PV is not a plain data copy

The provisioner's own PV (`data-paca-nfs-provisioner-0`) holds both the
plugin data (in `/export/<old-pv-uid>/` subdirs) **and** the runtime-generated
Ganesha export table (`vfs.conf`), which maps one `Path = /export/<pv-uid>/`
entry per RWX PV. During the 2026-10-18 restore, `rsync --delete` of that PV
reverted `vfs.conf` to the pre-rebuild export (old PV uid) and removed the
freshly-created subdir for the new PV uid — every `paca-plugins` mount failed
with `access denied by server`. Fix used then, and the rule for any future
restore of that PVC:

- Recreate `/export/<current-plugins-pv-uid>/` inside the backing PV.
- Copy the plugin data from the old-uid subdir into it (`rsync -aHAX
  --numeric-ids`), preserving the setgid dirs.
- Rewrite the `Path`/`Pseudo` entries in `vfs.conf` to the current PV uid.
- Restart the provisioner pod; bounce the pods mounting `paca-plugins`.

## Secret recipe (imperative — see [../docs/adr/0001-secrets-are-imperative.md](../docs/adr/0001-secrets-are-imperative.md))

Run **before** `kubectl apply -k`:

```sh
ns=paca
kubectl create ns $ns

# 1. Database credentials — consumed by the CNPG Cluster bootstrap.
db_pw=$(openssl rand -hex 24)
kubectl -n $ns create secret generic paca-db-user \
  --from-literal=username=paca --from-literal=password=$db_pw

# 2. App credentials. Key names match the chart's templates/secret.yaml.
kubectl -n $ns create secret generic paca-secrets \
  --from-literal=JWT_SECRET=$(openssl rand -hex 32) \
  --from-literal=ADMIN_PASSWORD=$(openssl rand -base64 18) \
  --from-literal=ENCRYPTION_KEY=$(openssl rand -hex 32) \
  --from-literal=INTERNAL_API_KEY=$(openssl rand -hex 32) \
  --from-literal=DATABASE_URL="postgres://paca:${db_pw}@paca-postgres-rw:5432/paca?sslmode=disable" \
  --from-literal=REDIS_URL="redis://paca-valkey:6379/0"

# 3. Bundled RustFS (S3-compatible storage) credentials — same key names the
#    rustfs chart envFrom expects; 16/32 alnum mirrors upstream's generator.
kubectl -n $ns create secret generic paca-rustfs-creds \
  --from-literal=RUSTFS_ACCESS_KEY=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16) \
  --from-literal=RUSTFS_SECRET_KEY=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)

# 4. Wildcard Origin CA cert — reuse the one already in the docmost namespace.
kubectl -n docmost get secret docmost-tls -o json \
  | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.namespace="paca" | .metadata.name="paca-tls"' \
  | kubectl apply -f -

# 5. AOP CA — namespace-local copy (every App namespace carries its own).
kubectl -n docmost get secret cloudflare-aop-ca -o json \
  | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.namespace="paca"' \
  | kubectl apply -f -

# Retrieve the admin login (username: admin):
kubectl -n paca get secret paca-secrets -o jsonpath='{.data.ADMIN_PASSWORD}' | base64 -d
```

## Re-rendering the chart (fresh install or upgrade)

Requires helm locally (`brew install helm`). Pin `<version>` to a [release
tag](https://github.com/Paca-AI/paca/releases) without the leading `v` — the
published chart pins all `ghcr.io/paca-ai/*` images to that same version.

```sh
version=0.19.0   # bump here
helm pull oci://ghcr.io/paca-ai/charts/paca --version $version --destination /tmp
{ printf '# Rendered from the official Paca Helm chart (oci://ghcr.io/paca-ai/charts/paca\n# version %s) with values.yaml — DO NOT EDIT BY HAND.\n# Regenerate with the commands in README.md.\n' $version
  helm template paca /tmp/paca-$version.tgz --namespace paca \
    --values paca/values.yaml | paca/render-postprocess.sh; } > paca/rendered-chart.yaml

scp -r paca upsi-local:~/k3s/ && ssh upsi-local kubectl apply -k ~/k3s/paca
```

### Pre-pull the sandbox image

The agent-runner spawns one sandbox pod per active conversation, running
`ghcr.io/paca-ai/paca-agent-server-goose:<version>` (pulled at runtime, not
part of the rendered chart). That pod must start within a hardcoded 60s
timeout — a cold registry pull over a home connection can blow it, failing
the conversation with
`no pod matching selector "job-name=paca-sbx-..." got an IP after 1m0s`
(observed 2026-10-19 after the node migration: the image was never pulled,
so the first agent action timed out).

Pre-pull it onto the node whenever the version bumps — before or right
after `kubectl apply -k`:

```sh
ssh upsi-local sudo k3s ctr images pull ghcr.io/paca-ai/paca-agent-server-goose:$version
```

(`k3s ctr` needs root, hence the sudo; the image lands in the node's
containerd cache, where the sandbox pod's default `IfNotPresent` pull policy
finds it instantly.)

`render-postprocess.sh` fixes a bundled NFS-provisioner subchart bug: its
namespaced resources omit `metadata.namespace` (helm install would default
them to the release namespace; our helm-template + kustomize path does not,
and kustomize cannot patch namespace without also moving the chart's
`paca-sandbox` RBAC into paca). If a future chart version fixes the subchart,
the script simply matches nothing.

DB migrations run automatically on api startup. `kustomization.yaml` deletes
two things the chart renders but we don't want: its stock Ingress (Traefik
would route `paca.r2z2.cc` on plain HTTP without AOP) and the rustfs
helm-test pod.

## IPv6 fix (temporary image override)

**Remove this once a Paca release ships
[Paca-AI/paca#572](https://github.com/Paca-AI/paca/pull/572).** Upstream
0.19.0 has two IPv6-only-cluster bugs that together broke every agent
conversation on this cluster (pod CIDR `fd42:42:42::/64`):

1. Sandbox readiness URLs are built as `http://<podIP>:3284` with no IPv6
   bracketing — the URL fails `url.Parse` and `WaitForReady` nil-derefs the
   failed request, a Go panic killing the whole agent-runner process on
   every conversation cold start. Symptom: every agent action leaves the
   task stuck "queued" with "Setting up your environment…" forever, one
   runner restart per attempt, orphaned `paca-sbx-*` Jobs in `paca-sandbox`,
   and a stranded trigger message in the Valkey stream's pending list.
2. Every sandbox goose server binds `--host 0.0.0.0` (IPv4-only), which is
   unreachable over an IPv6-only pod network — after fixing (1), every
   conversation failed cleanly with "none became ready after 2m".

`kustomization.yaml` carries a patch overriding the Deployment image to
`ghcr.io/paca-ai/paca-agent-runner:0.19.0-ipv6fix2` — built from the PR
branch and imported into the node's containerd by hand (no registry):

```sh
docker buildx build --platform linux/amd64 \
  -f services/agent-runner/Dockerfile \
  -t ghcr.io/paca-ai/paca-agent-runner:0.19.0-ipv6fix2 --load . \
  # in the cloned Paca repo at the PR's commit
docker save ghcr.io/paca-ai/paca-agent-runner:0.19.0-ipv6fix2 \
  | ssh upsi-local 'cat > /tmp/agent-runner.tar'
ssh -t upsi-local 'sudo k3s ctr images import /tmp/agent-runner.tar \
  && rm /tmp/agent-runner.tar'
```

`k3s ctr` needs root, so the import runs interactively on `upsi-local`
(piping straight into sudo over ssh has no TTY for the password prompt —
save to a file first). After upgrading the chart version, delete the patch
from `kustomization.yaml` and re-render; verify the new chart's
agent-runner image tag includes both fixes first
(`net.JoinHostPort` in `internal/sandbox/k8s/manager.go`, and
`sandbox.GooseServeHost` in the server-launch args).

Investigation notes: `.scratch/paca-ipv6-agent-crash/spec.md`.

## Notes

- **Two namespaces**: `paca` (the app) and `paca-sandbox` (created by the
  chart) where each active AI-agent conversation gets its own sandbox pod
  (1 CPU / 2Gi, only while the conversation runs). The chart's RBAC for the
  agent-runner is scoped to `paca-sandbox` only — that isolation is why it is
  not the app namespace.
- **Cluster-scoped additions**: the bundled NFS-Ganesha provisioner creates
  the `nfs` StorageClass and a ClusterRole/Binding (needed for plugins' RWX
  volume). Uninstalling Paca means removing those by hand too.
- The gateway (Caddy) serves plain HTTP on :80 — TLS terminates at Traefik
  (Origin CA + AOP), matching the chart's own "Ingress in front" mode.
  Direct curl to the Origin is rejected by AOP by design; verify through the
  Edge only.
- Nightly `pg_dump` of `paca-postgres` to the `paca-backups` PVC at 03:40 UTC
  (14-day retention). Uploads/attachments live in RustFS (`paca-rustfs-data`
  PVC) — **not** backed up yet.
- DNS: `paca.r2z2.cc` needs a proxied AAAA record to the LB address
  (`2401:d002:708:7301::100`) in Cloudflare — managed outside this repo.
  After it's live, add the Host to [../CONTEXT.md](../CONTEXT.md)'s list.
- The NFS provisioner runs on local-path; its `nfs` StorageClass is what the
  `paca-plugins` PVC (ReadWriteMany) uses.

## MCP companion

Paca ships its own MCP server (`@paca-ai/paca-mcp`) — unlike Docmost, no
third-party shim needed. Create an API key in the Paca UI (Settings → API
Keys), then (opencode global `~/.config/opencode/opencode.jsonc`):

```jsonc
"paca": {
  "type": "local",
  "command": ["npx", "-y", "@paca-ai/paca-mcp"],
  "env": {
    "PACA_API_KEY": "<from Settings → API Keys>",
    "PACA_API_URL": "https://paca.r2z2.cc"
  },
  "enabled": true
}
```