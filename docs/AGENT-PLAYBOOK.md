# Agent playbook — Boris

This is supporting operational guidance for the binding standing rules in
[`AGENTS.md`](../AGENTS.md). It keeps detailed procedures available without
making them standing context for every task.

## Cold start

Boris is one toolchain, three platforms. CI gates Linux (ubuntu-latest) and
macOS (macos-latest) on Zig 0.17.0; Windows builds the same way but is not in
the required CI matrix — a Windows failure is a finding, not a signal to work
around it silently.

1. Install Zig at or above the `minimum_zig_version` in `build.zig.zon`, from
   the official download index (`https://ziglang.org/download/index.json`),
   verifying the SHA-256 it publishes. Unix convention: unpack under
   `~/.local/opt/`, symlink `~/.local/bin/zig`. Windows: unzip anywhere and
   put it on `PATH`.
2. `zig build` — the first build fetches the pinned Oliver and secp256k1
   packages named in `build.zig.zon`. Never edit a pin to make a fetch pass;
   a `hash mismatch` means wrong bytes, not a stale pin.
3. `zig build test` — the baseline gate (next section).
4. Install the CLI where you need it: `cp zig-out/bin/boris ~/.local/bin/boris`
   on Unix; on Windows copy `zig-out/bin/boris.exe` into a `PATH` directory.
   The specialist tools stay in `zig-out/bin/`.

Known Zig 0.17.0 traps (toolchain bugs, not Boris defects):

- Every network fetch fails with `ResolvConfParseFailed` when
  `/etc/resolv.conf` lacks a trailing newline byte; curl and git still work.
  Fix the file (one byte, needs root), or pre-seed the package cache.
- Pre-seeding must run `zig fetch --save=<name> <tarball>` inside any scratch
  `zig init` project: standalone `zig fetch` packs the cache tarball one
  directory too deep, and later `zig build` runs then report `hash mismatch`
  for packages whose content is actually correct.

## Review and release procedure

For audits, release reviews, or external AI packets, first record the packet's
stated release/version and resolve the authority: review only, review plus
agent/docs guidance, or implementation. External notes are leads, never
repository truth. Use this evidence order:

1. Executable behavior and current code.
2. Canonical [`docs/contracts/`](contracts/) documentation.
3. [`AGENTS.md`](../AGENTS.md), then [`STATUS.md`](STATUS.md), then
   [`CHANGELOG.md`](../CHANGELOG.md).
4. Release-gate docs/scripts, README and narrative RAG seeds, then external or
   historical notes.

Classify every material observation once:

- **Confirmed defect** — reproduced failure, unsafe reachable path, or direct
  code/contract contradiction.
- **Likely defect** — strong code-path evidence without reliable reproduction.
- **Insufficient evidence** — unavailable tests, code, or environment prevent a
  material conclusion.
- **Documented limitation** — behavior matches an explicit current limitation.
- **Non-issue / packet drift** — authoritative current evidence contradicts the
  concern or the packet is stale.

For actionable findings, include severity, classification, exact locus,
evidence/reproduction, user or release impact, smallest remediation card, and
verification command. Keep optional hardening separate.

## Gates and environment evidence

Capture the initial `git status --short`. Run the smallest relevant gates before
an aggregate gate so one failure cannot hide others. For a microrelease, normally
check `zig build`, `zig build test`, `zig build test-render`, `zig build
package`, then `./scripts/release-gate.sh` when scope permits. That is the
closed ship set. When a contract rule lacks coverage, extend a focused test or
an existing script; do not add a claim registry, quote-tether, or
contract-audit runner.

Distinguish product failures from environment interference. A Zig global-cache
`PermissionDenied` or denied symlink operation needs an allowed rerun or an
explicit evidence boundary; it is not a product failure. If cleanup panics after an earlier assertion,
report the primary failure and the masking cleanup defect separately; do not
weaken the test. A reproducibly failing required gate blocks shipping until fixed
or until the release claim is explicitly narrowed in current docs/contracts.

For a concurrency or determinism claim, compare sequential output, parallel
output, and a repeated parallel run of the same input. A small passing smoke does
not overrule a stress failure.

## Branch and recovery operations

Bring the integration line declared by [`docs/STATUS.md`](STATUS.md) up to date
before branching (the block below uses `main`; if the banner declares another
line, use that):

```bash
git fetch origin
git checkout main
git pull --ff-only
git checkout -b codex/short-topic
```

Use one owned branch per concern. Before a PR, inspect `git status -sb` and the
diff, stage only intended paths, and rebase or merge the current integration line
when it moved. After merge, delete the topic branch and return the local checkout
to the integration line. Generated/ignored output is not branch currency.

Make small milestone commits where appropriate: automated workspace/sandbox sync
can otherwise risk local progress. If a workspace is accidentally reset, the IDE
keeps chronological byte-level write history at
`<appDataDir>/brain/<conversation-id>/.system_generated/logs/transcript_full.jsonl`.
Use that transcript to reconstruct only the lost work; never use it to overwrite
unrelated user changes.

## Suggested GitHub protections

Until hosting enforcement exists, `AGENTS.md` remains binding. When available,
protect `refs/heads/main` with PR-required direct-push blocking, no force pushes,
no deletion, stale-review dismissal, zero required approvals while solo, stable
CI checks, and narrowly allowed admin bootstrap bypass. If the STATUS.md banner
declares a frozen or retained staging line, apply the same controls to that ref,
prevent its deletion, and remove or revise the temporary rule when the banner
retires it.

## Task-specific references

Start with [status](STATUS.md) and the relevant [contract](contracts/).
For release, compatibility or regression work, select the relevant version
from the [changelog](../CHANGELOG.md) or its linked history. Check
[pending fragments](changelog.d/) for unreleased changes.
See the [release gate](RELEASE-GATE.md) for ship checks and
[architecture direction](ARCHITECTURE-DIRECTION.md) for long-term plans.

Before opening or editing a PR, validate its [completion report](../.github/PULL_REQUEST_TEMPLATE.md)
with `scripts/check-pr-issue-close.sh --body-file <path>`.
