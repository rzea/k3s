#!/bin/sh
# Post-processes `helm template` output for the paca chart. stdin -> stdout.
# Run as part of every re-render — see README.md.
#
# The bundled NFS provisioner subchart omits metadata.namespace on its three
# namespaced resources (ServiceAccount, Service, StatefulSet): `helm install`
# defaults them to the release namespace, but our helm-template + kustomize
# path does not. kustomize cannot patch metadata.namespace (its namespace
# transformer would also drag the chart's own paca-sandbox Role/RoleBinding
# into paca), so the fix belongs in the render: insert `namespace: paca`
# right after the metadata: line of exactly those three documents.
# The regex covers both source paths the chart is known to emit
# (helm 4 / OCI: nfs-server-provisioner, helm 3: nfsProvisioner). The
# subchart's cluster-scoped objects (StorageClass, ClusterRole,
# ClusterRoleBinding) need nothing.
#
# The same subchart bug also hardcodes the pod container name from the
# camelCase alias (templates/statefulset.yaml: `- name: {{ .Chart.Name }}`),
# which the API server rejects as a container name. Rename it; nothing else
# references the container name (its probes are exec-based, ports are named
# independently, and the Service selects pods by labels).
perl -0777 -pe '
  s{(# Source: paca/charts/(?:nfs-server-provisioner|nfsProvisioner)/templates/(?:serviceaccount|service|statefulset)\.yaml\napiVersion: [^\n]+\nkind: [^\n]+\nmetadata:\n)}
   {$1  namespace: paca\n}g;
  s{(- name: )nfsProvisioner\n}{$1nfs-provisioner\n}g
'