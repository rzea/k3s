# docmost

Docmost wiki at https://d.r2z2.cc — served via the Cloudflare Edge with AOP; TLS is the wildcard `*.r2z2.cc` Origin CA cert.

**Applying** (from this repo, per [../README.md](../README.md)):

```sh
scp -r docmost upsi-local:~/k3s/
ssh upsi-local kubectl apply -k ~/k3s/docmost
```

## Secret recipe (imperative — see [../docs/adr/0001-secrets-are-imperative.md](../docs/adr/0001-secrets-are-imperative.md))

Run **before** `kubectl apply -k`; `cnpg-cluster.yaml` references `docmost-db-user` at reconcile time.

```sh
ns=docmost
kubectl create ns $ns

# 1. Database credentials — consumed by the CNPG Cluster bootstrap.
#    CNPG requires BOTH keys in the initdb secret.
db_pw=$(openssl rand -hex 24)
kubectl -n $ns create secret generic docmost-db-user \
  --from-literal=username=docmost --from-literal=password=$db_pw

# 2. App configuration/secrets.
#    HOST='::' is required: this cluster is IPv6-only (pod IPs are IPv6) and the
#    image's default 0.0.0.0 bind is IPv4-only, which upstream (IPv4 docker)
#    never notices.
kubectl -n $ns create secret generic docmost-secrets \
  --from-literal=APP_URL=https://d.r2z2.cc \
  --from-literal=APP_SECRET=$(openssl rand -hex 32) \
  --from-literal=DATABASE_URL="postgresql://docmost:${db_pw}@docmost-postgres-rw:5432/docmost" \
  --from-literal=REDIS_URL=redis://docmost-redis:6379 \
  --from-literal=HOST='::'

# 3. Wildcard Origin CA cert for r2z2.cc (generate in Cloudflare: SSL/TLS → Origin Server → Create Certificate)
kubectl -n $ns create secret tls docmost-tls --cert=tls.crt --key=tls.key

# 4. AOP CA — namespace-local copy (every App namespace carries its own)
kubectl -n rdr-blog get secret cloudflare-aop-ca -o json \
  | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.namespace="docmost"' \
  | kubectl apply -f -
```

## Notes

- Image is `:latest` with `imagePullPolicy: Always`; updating = `ssh upsi-local kubectl -n docmost rollout restart deploy/docmost`. Docmost runs its DB migrations on startup.
- Nightly `pg_dump` to the `docmost-backups` PVC at 03:30 UTC (14-day retention). Uploads (`docmost-storage` PVC) are **not** backed up yet.
- Direct curl to the Origin is rejected by AOP by design; verify through the Edge only.

## MCP companion (free, no enterprise license)

Docmost's own `/mcp` endpoint is EE-licensed. Instead, a third-party MCP server talks to Docmost's **REST API** (Community Edition) — same instance, same database, correct integration seam. **Never** point tooling at Postgres directly: pages are TipTap JSON maintained by the collaborative editor; bypassing the app corrupts state.

- Server: `@wisflux/docmost-local-mcp` (stdio, runs locally in the MCP client)
- Config (opencode global `~/.config/opencode/opencode.jsonc`):
  ```jsonc
  "docmost": {
    "type": "local",
    "command": ["npx", "-y", "@wisflux/docmost-local-mcp", "--base-url=https://d.r2z2.cc"],
    "enabled": true
  }
  ```
- Identity: a dedicated **bot user** (not an admin account) invited via the Docmost UI; its space membership is the RBAC boundary for what MCP can read/write. First use opens a browser login; credentials land in the OS keychain, sessions auto-renew.
- First write test should go to a scratch space — the tool surface includes `delete_page`.
- If multi-device/remote agent access is ever needed, the local stdio server assumes a trusted local user; an in-cluster HTTP variant would require Cloudflare Access in front.
