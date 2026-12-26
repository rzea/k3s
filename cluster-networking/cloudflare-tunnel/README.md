# Cloudflare Tunnel connector

`cloudflared` runs as a connector for the remotely managed Cloudflare Tunnel. The tunnel token is imperative and must never be committed.

Create the Kubernetes Secret from the token saved on the operator laptop, then deploy:

```sh
kubectl apply -f cluster-networking/cloudflare-tunnel/namespace.yaml
token=$(tr -d '\r\n' < /tmp/cloudflare-tunnel-token.txt)
kubectl -n cloudflare-tunnel create secret generic cloudflared-token \
  --from-literal="token=${token}"
unset token
kubectl apply -k cluster-networking/cloudflare-tunnel/
kubectl -n cloudflare-tunnel rollout status deploy/cloudflared
kubectl -n cloudflare-tunnel logs deploy/cloudflared
```

## Cloudflare dashboard routes and DNS

The Tunnel is remotely managed. Configure a Public Hostname route for each public Host in the Cloudflare dashboard; its Service is the matching in-cluster HTTP Service below. These routes bypass Traefik, including its AOP TLSOptions. Keep `ha.home.arpa` and `immich.home.arpa` out of the public Tunnel.

| Public Host | Tunnel Service |
| --- | --- |
| `d.r2z2.cc` | `http://docmost.docmost.svc.cluster.local:80` |
| `immich.r2z2.cc` | `http://immich-server.immich.svc.cluster.local:2283` |
| `paca.r2z2.cc` | `http://paca-gateway.paca.svc.cluster.local:80` |
| `seeshares.r2z2.cc` | `http://seeshares.seeshares.svc.cluster.local:80` |
| `d365.r2z2.cc` | `http://d365.d365.svc.cluster.local:80` |
| `gamesgalaxy.cc` | `http://gamesgalaxy.webapps.svc.cluster.local:80` |
| `reza.rocks` | `http://rdr-blog.rdr-blog.svc.cluster.local:80` |
| `successorgroupevents.com` | `http://successor-group-events.successor-group-events.svc.cluster.local:80` |

In each Cloudflare DNS zone, the public Host record is a proxied CNAME to `7d2714ec-0ee7-4b09-bd8d-a9918f6769c4.cfargotunnel.com`. Remove any old A/AAAA records for that Host that point directly to the Origin. The DNS target is the tunnel name; the `*.svc.cluster.local` URL is only the Tunnel's Service destination.

Verify every Host over HTTPS and confirm the tunnel connectors are healthy before changing the UniFi `IPv6 Cloudflare` firewall policy. The Traefik LoadBalancer remains for LAN-only Immich and Home Assistant routes. Tunnel requests travel over outbound connector sessions and do not require inbound Cloudflare-to-Origin firewall access. The tunnel token is a credential: rotate it in Cloudflare and update the Kubernetes Secret if it is exposed.
