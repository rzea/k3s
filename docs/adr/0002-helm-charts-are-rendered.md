# Third-party Helm charts are rendered, never installed

Apps distributed as official Helm charts (first: Paca) are rendered locally to
plain YAML and committed, then applied through this repo's normal
`scp` + `kubectl apply -k` flow. The render is pinned: `helm pull oci://<chart>
--version <release>` from the publisher's OCI artifact, `helm template` with a
committed values file, and the output stored as the app's `rendered-chart.yaml`
(the command lives in the app's README). Secrets never enter the render: the
chart is pointed at imperative Secrets via its `existingSecret`-style values
([ADR-0001](./0001-secrets-are-imperative.md)).

Chart-specific deviations are made in the kustomization (delete-patches, extra
manifests like the app's IngressRoute) or in a committed render post-processor
when kustomize cannot express them (e.g. `paca/render-postprocess.sh`, which
fixes subchart bugs inside the rendered output).

## Considered Options

- **helm install/upgrade on the server**: adds a second apply tool to the
  workflow and makes chart-owned resources (a stock Ingress, auto-generated
  Secret names) harder to rein in; rejected.
- **kustomize `helmCharts` field**: kubectl's embedded kustomize does not
  support it, and the apply path must stay `kubectl apply -k` over SSH.
- **Hand-writing manifests** for multi-service charts: high drift risk against
  fast-moving upstream releases — Paca's chart alone needed agent-sandbox RBAC,
  gateway routing, and subchart wiring that would have to be re-derived on
  every upgrade. Rejected.

## Consequences

- Upgrading = bump the pinned chart version, re-render, re-apply. Published
  release charts pin their app images to the same version, so chart and image
  versions move together; no `:latest` drift.
- helm is needed on the Mac only, never on the server.
- Rendered output is diffable and reviewable like any other manifest in the
  repo — including the chart's bugs, which is the point: Paca chart v0.19.0
  shipped an NFS-provisioner subchart with camelCase-alias resource/container
  names (RFC 1123-invalid) and no `metadata.namespace` on its namespaced
  resources. Both are fixed reproducibly by values override +
  `render-postprocess.sh`, not by hand-editing the render.
- kustomize cannot patch `metadata.namespace` (its namespace transformer would
  also move resources that legitimately live in another namespace, like the
  chart's `paca-sandbox` RBAC) — that limitation is why the namespace fix
  happens at render time.
- Rendered manifests may include cluster-scoped objects (e.g. the NFS
  provisioner's StorageClass/ClusterRole); removing an app means deleting
  those by hand.