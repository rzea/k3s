# Re-enable AppArmor unprivileged-unconfined hardening

Type: task
Status: open

`kernel.apparmor_restrict_unprivileged_unconfined` is disabled node-wide via
`/etc/sysctl.d/99-apparmor-unconfined.conf` because k3s `v1.33.6+k3s1`'s
containerd lacks the fix merged in containerd PR #14487 (2026-11-16). With the
restriction on, pods fail to start (CNPG `immich-postgres` crash-looped first).

Trigger: a k3s upgrade whose embedded containerd includes PR #14487.

Steps:

1. Check k3s release notes for the containerd bump containing PR #14487 and
   upgrade.
2. `sudo rm /etc/sysctl.d/99-apparmor-unconfined.conf`
3. `sudo sysctl -w kernel.apparmor_restrict_unprivileged_unconfined=1`
4. Recreate every workload in every namespace (rollout restart
   deployments/statefulsets, CNPG-managed pods included) and verify all pods
   come up.
5. Remove the temporary-workaround section from `security/README.md` and the
   cross-reference in `immich/README.md` (live layout + rebuild notes).

## Comments
