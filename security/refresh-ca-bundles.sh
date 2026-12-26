#!/bin/sh
set -eu

bundle=/etc/ssl/certs/ca-certificates.crt
if [ ! -r "$bundle" ]; then
  echo "Cannot read the host CA bundle at $bundle" >&2
  exit 1
fi
ca_version=$(dpkg-query -W -f='${Version}' ca-certificates)
if ! dpkg --compare-versions "$ca_version" ge 20260816ubuntu0.26.04.1; then
  echo "Host ca-certificates is too old: $ca_version" >&2
  exit 1
fi

apply_bundle() {
  kubectl create configmap cluster-ca-bundle \
    --namespace "$1" \
    --from-file=ca-certificates.crt="$bundle" \
    --dry-run=client -o yaml | kubectl apply -f -
}

for namespace in home-assistant paca docmost immich rdr-blog successor-group-events webapps; do
  apply_bundle "$namespace"
done

if [ -n "$(kubectl -n d365 get deployment d365 --ignore-not-found -o name)" ]; then
  apply_bundle d365
  kubectl -n d365 rollout restart deployment/d365
fi

kubectl patch deployment immich-server --namespace immich \
  --type=strategic --patch-file="$HOME/k3s/security/immich-server-ca-patch.yaml"
kubectl patch deployment immich-machine-learning --namespace immich \
  --type=strategic --patch-file="$HOME/k3s/security/immich-machine-learning-ca-patch.yaml"
kubectl patch deployment rdr-blog --namespace rdr-blog \
  --type=strategic --patch-file="$HOME/k3s/security/rdr-blog-ca-patch.yaml"
kubectl patch deployment successor-group-events --namespace successor-group-events \
  --type=strategic --patch-file="$HOME/k3s/security/successor-group-events-ca-patch.yaml"

for target in \
  home-assistant/deployment/home-assistant \
  paca/deployment/paca-api \
  paca/deployment/paca-agent-runner \
  docmost/deployment/docmost \
  immich/deployment/immich-server \
  immich/deployment/immich-machine-learning \
  rdr-blog/deployment/rdr-blog \
  successor-group-events/deployment/successor-group-events \
  webapps/deployment/gamesgalaxy; do
  namespace=${target%%/*}
  workload=${target#*/}
  kubectl rollout restart "$workload" --namespace "$namespace"
done
