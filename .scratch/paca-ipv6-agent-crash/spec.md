# paca-ipv6-agent-crash

Upstream bug: agent-runner crashes on every conversation cold start on this
cluster because the pod CIDR is IPv6-only.

## Problem

Asking an agent to do anything (e.g. "write a task description") leaves the
task stuck **queued** with the UI showing "Setting up your environment…"
forever.

Root cause (confirmed 2026-10-15, paca 0.19.0):

- The k8s sandbox backend builds goose serve readiness URLs with
  `fmt.Sprintf("http://%s:%d", podIP, port)` — no IPv6 bracketing
  (`services/agent-runner/internal/sandbox/k8s/manager.go:372`).
- This cluster's pod CIDR is `fd42:42:42::/64` (single-stack IPv6), so every
  sandbox pod IP is an IPv6 literal → `http://fd42:42:42::1f5:3284`.
- Current Go rejects unbracketed multi-colon hosts for http(s) URLs
  (golang/go#75223) → `http.NewRequestWithContext` returns `(nil, err)`.
- `WaitForReady` discarded the error (`req, _ :=`) and dereferenced the nil
  `*http.Request` → SIGSEGV at `addr=0x38` (`Header` field offset),
  `internal/sandbox/sandbox.go:188`.
- A Go panic in any goroutine kills the whole runner: the just-created
  sandbox Job is orphaned (idle reaper died with the process), and the
  conversation's trigger message is stranded unacked in the
  `paca:agent:triggers` Valkey stream PEL. The consumer reads only new
  messages (`>`), so it is never redelivered → UI queued forever.
- Same unbracketed construction exists at 9 sites (k8s manager + 4 k8s
  environment paths; docker manager + environment IP candidates).

Evidence: agent-runner restarted 11× in ~33h, one SIGSEGV per attempt; 4
orphaned `paca-sbx-*` Jobs/Pods; 4 pending stream entries matching the pod
creation timestamps to the second.

## Resolution (2026-10-15)

Deployed `paca-agent-runner:0.19.0-ipv6fix2` (both fixes). First agent
conversation after deploy: cold start → goose ready → agent ran →
`conversation finished (stop_reason=end_turn)` in ~10s of agent work,
sandbox reaped after the turn, **0 runner restarts**. Agent feature fully
working on the cluster. Remaining: PR #572 review upstream; remove the
kustomize image patch when a Paca release ships both fixes.

## Fix

- Upstream PR: https://github.com/Paca-AI/paca/pull/572 — two commits:
  1. `sandbox.GooseURL` via `net.JoinHostPort` (9 call sites) +
     `WaitForReady` handles the request-build error; regression tests.
  2. `sandbox.GooseServeHost = "[::]"` — every sandbox/environment goose
     server binds dual-stack instead of IPv4-only `0.0.0.0`, else the
     sandbox is unreachable over an IPv6-only pod network ("none of
     [http://[fd42:42:42::1fc]:3284]/status became ready after 2m"; the 4
     orphaned pods from the crashed attempts were Running but eternally
     unreachable the same way). Not fixed on upstream master as of
     2026-10-15; no issue existed before ours.
- Interim local deploy: image `ghcr.io/paca-ai/paca-agent-runner:0.19.0-ipv6fix2`
  built from the PR branch and imported into the node's containerd by hand;
  `kustomization.yaml` patches the Deployment image. See `paca/README.md`
  ("IPv6 fix" section) — remove the patch when a release ships the fix.
- Cleanup performed 2026-10-15: deleted the 4 orphaned Jobs (pods cascaded),
  XACK + XDEL'd the 4 stranded `paca:agent:triggers` entries (PEL empty).
- Second blocker found after deploy 1: a zombie `running` conversation
  (`0af27d40…`, an agent chat from the 00:41 panic) held the agent's
  parallelism slot (default limit 1), so every new trigger was parked in
  `agent_pending_triggers` and never dispatched — the queue advances only
  on a terminal-status event (`worker.AgentQueueConsumer` →
  `AdvanceQueue`). Unblocked by replicating the app's own stop flow:
  `UPDATE agent_conversations SET status='stopped'` for the zombie +
  `XADD paca:agent:conversation_status … status stopped`. The parked
  trigger dispatched, the sandbox cold-started cleanly past the old panic
  point, then failed at the bind bug (fix 2 above).
