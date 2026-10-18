# Cluster networking

Cluster-level networking configuration for dmz-k3s-1.

## IPv6-only pod egress to IPv4 destinations

Jool runs on the node as the NAT64 translator, using `64:ff9b::/96` and the
node's existing IPv4 egress. CoreDNS synthesizes AAAA records for IPv4-only
destinations so IPv6-only pods can use that translator. The CoreDNS setting
affects all IPv6-only pods that use cluster DNS.

The Jool host setup is documented in `/etc/jool/jool.conf` on `dmz-k3s-1` and
is managed by the `jool` systemd service. Before applying this manifest, make
sure `jool.service` is active and its NAT64 instance uses the same prefix.

Apply from the repo checkout on the server:

```sh
scp -r cluster-networking upsi-local:~/k3s/
ssh upsi-local kubectl apply -k ~/k3s/cluster-networking
```

CoreDNS imports `*.override` entries from `coredns-custom` into its default
server block. Restart the CoreDNS deployment after applying so it loads the
new imported file:

```sh
ssh upsi-local kubectl -n kube-system rollout restart deployment/coredns
ssh upsi-local kubectl -n kube-system rollout status deployment/coredns
```

This briefly interrupts cluster DNS while the single CoreDNS pod restarts.
Verify that an AAAA lookup for `github.com` from a pod returns an address
under `64:ff9b::/96`, then test HTTPS from the pod.
