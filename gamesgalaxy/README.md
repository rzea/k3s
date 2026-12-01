# gamesgalaxy

Game Galaxy (game portal: Block Breaker, Wizards vs Troll, blog) at
https://gamesgalaxy.cc — served via the Cloudflare Edge with AOP; TLS is the
`gamesgalaxy.cc` Origin CA cert. App source: `~/Dev/me/repos/gamesgalaxy`
(image `ghcr.io/rzea/gamesgalaxy`); this directory holds the cluster
Deployment/Service/Traefik manifests. The App's namespace is `webapps`
(historic name — every namespace is one App, so nothing else is ever
deployed there).

**Applying** (from this repo, per [../README.md](../README.md)):

```sh
scp -r gamesgalaxy upsi-local:~/k3s/
ssh upsi-local kubectl apply -k ~/k3s/gamesgalaxy
```

## Secret recipe (imperative — see [../docs/adr/0001-secrets-are-imperative.md](../docs/adr/0001-secrets-are-imperative.md))

Run **before** `kubectl apply -k`:

```sh
ns=webapps
kubectl create ns $ns

# 1. GHCR pull secret — the app image is in the private ghcr.io/rzea
#    registry. Use a GitHub PAT with read:packages scope.
kubectl -n $ns create secret docker-registry ghcr-secret \
  --docker-server=ghcr.io --docker-username=rzea \
  --docker-password=<PAT> --docker-email=<email>

# 2. Origin CA cert for gamesgalaxy.cc (generate in Cloudflare: SSL/TLS →
#    Origin Server → Create Certificate, hostnames gamesgalaxy.cc + *.gamesgalaxy.cc)
kubectl -n $ns create secret tls gamesgalaxy-tls --cert=tls.crt --key=tls.key

# 3. AOP CA — namespace-local copy (every App namespace carries its own)
kubectl -n rdr-blog get secret cloudflare-aop-ca -o json \
  | jq 'del(.metadata.namespace,.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.annotations,.metadata.managedFields) | .metadata.namespace="webapps"' \
  | kubectl apply -f -

# 4. Cluster CA bundle workaround (see ../security/README.md; normally kept
#    fresh by refresh-ca-bundles.sh, which also restarts this deployment)
sh ../security/refresh-ca-bundles.sh
```

## Notes

- Image tags are versioned (`1.1.0` at time of writing); updating = build and
  push the new tag from the app repo, bump `image:` in `gamesgalaxy.yaml`,
  then apply as above. Do **not** deploy by pushing `:latest` alone: the
  deployment uses `imagePullPolicy: IfNotPresent`, so a restart would reuse
  the node's cached image.
- The `gamesgalaxy-headers` Middleware is wired into the IngressRoute (security
  headers: `nosniff`, `X-Frame-Options: DENY`, referrer policy, spoofed
  forwarded-header stripping). Note `DENY` blocks embedding the site in
  iframes elsewhere; revisit with CSP `frame-ancestors` if that's ever
  needed.
- Direct curl to the Origin is rejected by AOP by design; verify through the
  Edge only (e.g. `curl https://gamesgalaxy.cc/health`).
