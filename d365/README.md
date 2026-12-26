# Dynamics 365 Sales Archive

Read-only historical Dynamics 365 archive for `https://d365.r2z2.cc`. The `d365` App namespace holds one Deployment, an IPv6-only ClusterIP Service, and a `local-path` PVC. The App opens `crm.db` read-only; it has no Postgres or other write path. The container image is built from the [Sales Archive app repo](https://github.com/PowerSync-Technologies/viotas-d365-sales-browser) and imported into the single-node k3s containerd store. Neither the image nor the manifests contain the archive data or credentials.

## Stage on the node

Run from the k3s manifests repository on the operator laptop. Set `archive` to the Sales Archive checkout with a completed `crm.db` and a working Entra `.env`. Use the Python environment that installed the App's requirements.

```bash
set -eo pipefail
archive="$HOME/Dev/powersync/repos/d365"
node=(ssh -T -o ClearAllForwardings=yes -o BatchMode=yes upsi-local)
scp -O -r -o ClearAllForwardings=yes -o BatchMode=yes d365 upsi-local:~/k3s/
"${node[@]}" 'kubectl apply -f ~/k3s/d365/namespace.yaml -f ~/k3s/d365/pvc.yaml'
"${node[@]}" 'kubectl -n d365 create configmap cluster-ca-bundle \
  --from-file=ca-certificates.crt=/etc/ssl/certs/ca-certificates.crt --dry-run=client -o yaml | kubectl apply -f -'
```

Before applying the Deployment, create the imperative Entra Secret. This copies the local Entra settings without printing them, and creates a separate Flask signing key for the cluster. Repeat only for credential rotation (this also invalidates archive sessions). The public callback is configured in the Deployment, not taken from the local `.env`.

```bash
python3 - "$archive/.env" <<'PY' | "${node[@]}" 'set -eo pipefail; kubectl -n d365 create secret generic d365-entra --from-env-file=/dev/stdin --dry-run=client -o yaml | kubectl apply --server-side --field-manager=d365-config -f -'
from dotenv import dotenv_values
from secrets import token_urlsafe
import sys

values = dotenv_values(sys.argv[1], interpolate=False)
keys = ('ENTRA_TENANT_ID', 'ENTRA_CLIENT_ID', 'ENTRA_CLIENT_SECRET', 'ENTRA_ALLOWED_GROUP_IDS')
if not all(values.get(key) and not any(c in values[key] for c in '\r\n') for key in keys):
    raise SystemExit('Missing or invalid Entra setting')
for key in keys:
    print(f'{key}={values[key]}')
print(f'FLASK_SECRET_KEY={token_urlsafe(48)}')
PY
```

Build and stage the amd64 image. The tag must match `app.yaml`; choose a new tag for each new build and update `app.yaml` before copying the manifests. The node cannot pull this image from a registry.

```bash
image=localhost:15050/d365:2026-12-22.2
docker buildx build --platform linux/amd64 --provenance=false --load -t "$image" "$archive"
docker save "$image" | gzip -1 | "${node[@]}" \
  'set -eu; umask 077; f="$HOME/k3s/d365/d365-image-amd64.tar.gz"; cat > "$f.part"; mv "$f.part" "$f"'
```

Seed the PVC with the completed SQLite snapshot. This makes a temporary non-root loader Pod, streams the snapshot over SSH and a node-to-Pod connection on the same node, verifies its SHA-256 checksum, and replaces `crm.db` only after the check succeeds. The loader uses no Service; a temporary NetworkPolicy denies connections from other Pods. The loader triggers the initial PVC bind. No CSV dump is needed on the node.

```bash
bash d365/seed-db.sh "$archive/crm.db"
```

## Import and deploy

The Deployment uses `imagePullPolicy: Never`; the exact image reference must be present in the node cache. The `localhost:15050` prefix came from a one-time loopback registry used to bootstrap the cache. That registry was removed and is not needed at runtime. For a fresh node or a new version, import the staged archive with interactive `sudo` on the node:

```bash
ssh -t -o ClearAllForwardings=yes upsi-local
sudo -v
gzip -dc ~/k3s/d365/d365-image-amd64.tar.gz | sudo -n k3s ctr -n k8s.io images import -
sudo -n k3s crictl images | grep d365
kubectl apply -k ~/k3s/d365
kubectl -n d365 rollout status deploy/d365 --timeout=120s
kubectl -n d365 get pvc,pod,svc
```

Check readiness and the unauthenticated archive gate without waiting for DNS:

```bash
# Run this on the node (leave it running while using another node terminal).
kubectl -n d365 port-forward svc/d365 18000:80
```

```bash
curl --fail http://127.0.0.1:18000/healthz    # OK
curl -sSI http://127.0.0.1:18000/accounts   # 302 to /auth/sign-in
```

`/healthz` only reports readiness; it does not expose archive data. `ErrImageNeverPull` means the matching tag still needs to be imported. After importing, the existing Pod normally retries on its own. The app can only receive pod traffic from the Cloudflare Tunnel connector; operator port-forwarding and kubelet probes still work.

## Public Host and Entra callback

- In Microsoft Entra **App registrations → Authentication**, add **`https://d365.r2z2.cc/auth/callback`** as a **Web** redirect URI. Keep the localhost URI if local access is still needed. The ID token must contain group object IDs, and the user must belong to an approved group.
- Add `d365.r2z2.cc` to the existing remotely managed Cloudflare Tunnel as a Public Hostname, with HTTP Service **`http://d365.d365.svc.cluster.local:80`**. Use the same proxied CNAME as the other public Hosts (see [Cloudflare Tunnel](../cluster-networking/cloudflare-tunnel/README.md)). Leave the DNS and route change to the operator. Do not point an A/AAAA record at the node or add a Traefik route. Use HTTPS at the Edge for the Secure session cookie. Don't cache this Host's login or archive responses.
- After DNS is active, verify HTTPS and a sign-in with an approved user. Also verify a user outside the allowed groups is denied. Keep OAuth callback query strings out of any access logs.

## Refresh the data or rotate credentials

To refresh `crm.db`, build the new snapshot using `import_data.py` in the App checkout; stop the import before uploading. Image `2026-12-22.2` and later require the rebuilt snapshot with the indexed activity catalog and import-time summaries. Scale `deployment/d365` to zero, wait for its Pod to exit, run `seed-db.sh` again, then reapply the kustomization. If verification fails, the previous snapshot remains in place. The local-path PVC is node-local and not replicated or backed up by Kubernetes. Keep the authoritative extract and snapshot separately, and don't delete the PVC on a normal update.

To rotate the Entra client secret, update the App checkout's `.env`, repeat the imperative Secret recipe, and run `kubectl -n d365 rollout restart deploy/d365`. The outbound Entra TLS client uses the cluster's patched CA bundle (see [security notes](../security/README.md)).
