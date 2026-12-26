# Remote Pi relay

Self-hosted Remote Pi relay for phone-to-Pi control. The relay is exposed only
through Traefik's `web` entry point, with no Cloudflare Tunnel or public Host.
Its ClusterIP Service is `remote-pi-relay:3000`; the relay's SQLite membership
metadata is stored on the `local-path` PVC at `/data/mesh.db`.

## Apply

From the repository checkout on the server:

```sh
scp -r remote-pi upsi-local:~/k3s/
ssh upsi-local kubectl apply -k ~/k3s/remote-pi
ssh upsi-local kubectl -n remote-pi rollout status deployment/remote-pi-relay
ssh upsi-local kubectl -n remote-pi get ingressroute,service,pvc
```

The image is pinned to `jacobmoura7/remote-pi-relay:v0.3.1`. Check upstream
release notes and the package security guidance before upgrading.

## Private network access

Create an internal DNS record:

```text
remote-pi.home.arpa -> 192.168.40.20
```

Traefik's `web` NodePort is `32255` on this cluster. Clients connect to
`ws://remote-pi.home.arpa:32255`. The connection uses the VPN when the phone is
remote; it is not TLS-protected between client and Traefik, so access must stay
restricted to trusted networks. Do not publish a Cloudflare route or public DNS
record for this host.

After deployment, add UniFi policies allowing TCP `32255` to `192.168.40.20`
from (1) the VPN network `192.168.3.0/24` and (2) the Geekom server's exact
source address (or its Servers network `192.168.12.0/24` if a host-specific
rule is not practical). Use the narrowest source match supported by the
controller. The destination is the node's DMZ address; the Host header routes
Traefik traffic to this App.

Configure the Remote Pi phone app and Pi extension to use exactly:

```text
ws://remote-pi.home.arpa:32255
```

The Geekom must resolve the same internal record and be able to route to the
DMZ address. Test `/health` with the Host header, for example:

```sh
curl -i -H 'Host: remote-pi.home.arpa' http://192.168.40.20:32255/health
```

## Data and operations

The PVC uses node-local storage (not replicated). Back up the PVC's contents
alongside the node's other local-path data. It holds signed mesh-membership
metadata, not message payloads. The relay has no app credentials or Kubernetes
Secret requirements. For an upgrade, change the pinned image tag, review
upstream changes, then apply and check rollout status. The Deployment uses a
single replica and `Recreate` because the SQLite file is backed by one RWO PVC.

The relay currently binds IPv4 (`0.0.0.0`) only. Its Service is therefore
explicitly IPv4 even though IPv6 is the cluster's primary pod/service family;
readiness and liveness checks use loopback to match that listener.
