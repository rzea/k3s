# Secrets are created imperatively, never stored in the repo

There is no sealed-secrets/SOPS tooling on this cluster and this repo has no public remote. We decided that manifests here contain zero secret material: every Secret is created with `kubectl` before an app is applied — passwords generated with `openssl rand`, TLS material generated in the Cloudflare dashboard and pasted straight into `kubectl create secret tls`. Per-app creation recipes live in each app's README.

## Considered Options

- **sealed-secrets / SOPS + age**: robust, but requires controllers and tooling this cluster deliberately does not run.
- **Committing secrets**: rejected — once in git history, unrevokable, and the repo may be pushed somewhere public later.

## Consequences

- Standing up an app from manifests requires re-running that app's secret recipe.
- Origin CA certs exist only in the Cloudflare dashboard and cluster secrets; losing one means regenerating it.
- Generated passwords (DB, APP_SECRET) are write-once: rotating a DB password means also `ALTER USER` inside Postgres.
