# Spec: Immich external library (TrueNAS SMB)

Status: **Implemented** (2026-11-29) — mount live, external library registered;
deletion workflow and AppArmor revert pending (issues 01/02).

## Goal

Import the TrueNAS photo archive (`//192.168.11.225/photos-8tb`) into Immich in
place as an external library — no copy into the `immich-library` PVC — and
document the temporary node workaround introduced along the way.

## Implemented

- `csi-driver-smb` (smbplugin `v1.20.4`) in `kube-system` from the upstream
  install manifest (no helm on the node): `csi-smb-controller` deployment +
  `csi-smb-node` daemonset.
- Secret `immich-smb-creds` (keys `username`/`password`), imperative.
- Static PV/PVC `immich-photos-8tb` (8 Ti, RWX, Retain; source
  `//192.168.11.225/photos-8tb`; mount options `vers=3.0`, `uid=0`, `gid=0`,
  `file_mode=0644`, `dir_mode=0755`).
- `deploy/immich-server` mounts the PVC read-write at `/mnt/photos-8tb`.
- Immich external library "New External Library" with import path
  `/mnt/photos-8tb/uncompressed/sorted`.
- Router firewall rule: node `192.168.40.20` → TrueNAS `192.168.11.225` TCP
  445 (user-managed, outside the repo).
- Temporary node workaround: `/etc/sysctl.d/99-apparmor-unconfined.conf`
  disables `kernel.apparmor_restrict_unprivileged_unconfined` (k3s
  `v1.33.6+k3s1`'s containerd lacks PR #14487); documented in
  `security/README.md`.

## Pending

- Tag-based deletion CronJob (issue 02).
- Re-enable AppArmor hardening when k3s ships the fix (issue 01).
