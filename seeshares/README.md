# Seeshares

Kubernetes deployment for `https://seeshares.r2z2.cc`. Image: locally built `seeshares:local`, imported into the single-node k3s containerd store (not pushed to a registry).

## One-time setup

Run from this repository root. Set DB/app credentials locally and don't commit them:

```sh
ns=seeshares
kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
db_pw=$(openssl rand -hex 24)
auth_secret=$(openssl rand -base64 32)
printf 'Save these privately; DB password is required for future access/rotation.\nDB password: %s\n' "$db_pw"
kubectl -n "$ns" create secret generic seeshares-db-user \
  --from-literal=username=seeshares --from-literal=password="$db_pw"
kubectl -n "$ns" create secret generic seeshares-secrets \
  --from-literal=DATABASE_URL="postgresql://seeshares:${db_pw}@seeshares-postgres-rw:5432/seeshares?schema=seeshares" \
  --from-literal=REDIS_URL=redis://seeshares-redis:6379 \
  --from-literal=BETTER_AUTH_SECRET="$auth_secret" \
  --from-literal=BETTER_AUTH_URL=https://seeshares.r2z2.cc \
  --from-literal=SHADOW_DATABASE_URL="postgresql://seeshares:${db_pw}@seeshares-postgres-rw:5432/seeshares_shadow?schema=seeshares" \
  --from-literal=NODE_OPTIONS=--use-openssl-ca

# Use existing wildcard Origin CA cert and Cloudflare AOP CA from cluster.
kubectl -n rdr-blog get secret rdr-blog-tls -o json \
 | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.name="seeshares-tls" | .metadata.namespace="seeshares"' \
 | kubectl apply -f -
kubectl -n rdr-blog get secret cloudflare-aop-ca -o json \
 | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.namespace="seeshares"' \
 | kubectl apply -f -
```

Create `seeshares-db-user` and both TLS secrets before applying the manifests. Postgres Cluster needs time to initialize.

## Build, import, migrate, deploy

```sh
# Build a single-platform image for the amd64 k3s node. Disable provenance so
# containerd/CRI sees a platform manifest instead of an OCI attestation index.
docker buildx build --platform linux/amd64 --provenance=false --load \
  -t seeshares:local ../repos/seeshares
docker save seeshares:local | gzip -1 | ssh upsi-local \
  'cat > ~/k3s/seeshares/seeshares-image-amd64.tar.gz'
# On the server, import into the k8s.io containerd namespace:
ssh -t upsi-local \
  'sudo sh -c "gunzip -c ~/k3s/seeshares/seeshares-image-amd64.tar.gz | k3s ctr -n k8s.io images import -"'
# Verify the CRI runtime can see it:
ssh -t upsi-local 'sudo k3s crictl images | grep seeshares'

# Start the database and cache first; wait for CNPG to become ready.
kubectl apply -f seeshares/namespace.yaml -f seeshares/cnpg-cluster.yaml -f seeshares/redis.yaml
kubectl -n seeshares wait --for=condition=Ready cluster/seeshares-postgres --timeout=10m

# Apply checked-in Prisma migrations once before starting the app.
kubectl -n seeshares run seeshares-migrate --image=seeshares:local \
  --image-pull-policy=Never --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"seeshares-migrate","image":"seeshares:local","imagePullPolicy":"Never","command":["node_modules/.bin/prisma","migrate","deploy"],"envFrom":[{"secretRef":{"name":"seeshares-secrets"}}]}]}}' \
  -- node_modules/.bin/prisma migrate deploy
kubectl -n seeshares wait --for=jsonpath='{.status.phase}'=Succeeded pod/seeshares-migrate --timeout=10m
kubectl -n seeshares logs pod/seeshares-migrate
# Deploy the app and HTTPS route after successful migrations.
kubectl apply -k seeshares/
kubectl -n seeshares rollout status deploy/seeshares
```

On subsequent application updates, rebuild/export/import again, then `kubectl -n seeshares rollout restart deploy/seeshares`. Run the migrate command before restarting when migrations changed (delete the old `seeshares-migrate` pod first).

## Public routing

`seeshares.r2z2.cc` is a Public Hostname on the remotely managed Cloudflare Tunnel. Its Tunnel Service is `http://seeshares.seeshares.svc.cluster.local:80`; public DNS is a proxied CNAME to `7d2714ec-0ee7-4b09-bd8d-a9918f6769c4.cfargotunnel.com`, not a record to the internal Kubernetes Service name or Traefik LB address. The `seeshares` Traefik IngressRoute remains configured for direct-Origin access and uses the namespace-local Origin CA and AOP secrets; Tunnel traffic bypasses Traefik and AOP. See [cluster networking](../cluster-networking/cloudflare-tunnel/README.md).
