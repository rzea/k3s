#!/usr/bin/env bash
set -euo pipefail

source_db=${1:?Usage: bash d365/seed-db.sh /path/to/crm.db}
if [[ ! -s "$source_db" || -e "$source_db-wal" || -e "$source_db-journal" ]]; then
  echo 'Use a complete, closed SQLite snapshot (no WAL or journal file).' >&2
  exit 1
fi
remote=(ssh -T -o ClearAllForwardings=yes -o BatchMode=yes upsi-local)
if [[ $("${remote[@]}" 'kubectl -n d365 get deployment d365 --ignore-not-found -o jsonpath="{.spec.replicas}"') == [1-9]* ]]; then
  echo 'Scale deployment/d365 to zero and wait for its app pod to exit before refreshing the database.' >&2
  exit 1
fi
if [[ -n $("${remote[@]}" 'kubectl -n d365 get pods -l app.kubernetes.io/name=d365 -o name') ]]; then
  echo 'Wait for the d365 app pod to exit before refreshing the database.' >&2
  exit 1
fi

expected=$(shasum -a 256 < "$source_db")
expected=${expected%% *}
"${remote[@]}" 'kubectl create -f "$HOME/k3s/d365/seed-pod.yaml"'
trap '"${remote[@]}" "kubectl delete -f \"\$HOME/k3s/d365/seed-pod.yaml\" --ignore-not-found --wait=false" >/dev/null 2>&1 || true' EXIT
"${remote[@]}" 'kubectl -n d365 wait --for=condition=Ready pod/d365-seed --timeout=180s'

echo 'Uploading the SQLite snapshot over SSH…'
gzip -1 -c < "$source_db" | "${remote[@]}" 'set -eu; ip=$(kubectl -n d365 get pod d365-seed -o jsonpath="{.status.podIP}"); nc -6 -N -w 120 "$ip" 18081'
"${remote[@]}" "kubectl -n d365 exec d365-seed -- sh -ec 'for i in 1 2 3 4 5; do [ ! -f /tmp/upload-complete ] || break; sleep 1; done; test -f /tmp/upload-complete; cd /data; umask 077; gzip -dc .crm.db.upload.gz > .crm.db.incoming; echo \"$expected  .crm.db.incoming\" | sha256sum -c -; chmod 0440 .crm.db.incoming; mv -f .crm.db.incoming crm.db; rm -f .crm.db.upload.gz'"
echo 'Snapshot verified and installed on d365-data.'
