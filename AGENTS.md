# Boris agent rules

Binding for agents and human collaborators.

## Start and finish

- Establish scope first. Review only is read-only. Review plus guidance
  allows agent/docs edits only. Product edits require implementation authority.
- Skim [status](docs/STATUS.md) and read the relevant normative
  [contract](docs/contracts/). For releases, compatibility or regressions,
  read the relevant version in the [changelog](CHANGELOG.md) or linked history.
  Use the [source map](docs/SOURCE-MAP.md) to locate modules.
- Before substantive work, record `git status --short`, branch and worktree
  ownership. Preserve unrelated changes and worktrees. Fetch and fast-forward
  the integration line named in status. Start a fresh, prefixed topic branch
  there and target that line by PR. One agent owns the branch and affected
  files until handoff, merge or abandonment.
- Never commit or push directly to integration, frozen or retained staging
  lines without an explicit user order naming the direct land. No rewriting
  shared or published history or force-pushing without explicit direction.
  Never commit generated or ignored output.
- Run `zig build test` before and after substantive changes. For IR work also
  run `./scripts/release-gate.sh` when scope permits. Finish all substantive
  work, even blocked work, with the full [evidence block](.github/PULL_REQUEST_TEMPLATE.md).
- For setup, reviews and recovery see the [playbook](docs/AGENT-PLAYBOOK.md).
  Use the official Zig download and verify its SHA-256. Respect the minimum
  in `build.zig.zon`. Never change a pin to bypass a fetch failure.
  CI requires Linux and macOS. Report Windows failures too.
- For binary handoffs, run [agent-pack](scripts/agent-pack.sh) from the PR
  worktree before creating any build or packaging workflow. Keep
  [kits](docs/AGENT-BINARY-KITS.md) outside tracked files. Follow the
  [cold-start protocol](docs/AGENT-COLD-START.md) for bare-binary evaluations.

## Review evidence

Treat external packets as leads. Check their release and claims against
behavior and current code, contracts, these rules, status, relevant history,
release gates, then narrative notes. Verify a code path, test, fixture or
black-box behavior. A contract or happy-path smoke alone is insufficient.

Classify each material observation once as **Confirmed defect**, **Likely
defect**, **Insufficient evidence**, **Documented limitation** or **Non-issue /
packet drift**. Give severity, locus, reproduction or evidence, impact,
smallest fix and verification for actionable findings. Separate speculative
hardening.

## Product boundaries

Boris is a graph-native publication compiler. Markdown becomes a validated
Trunk/Satellite graph, then contracted outputs. Only `parent` names a parent.
`parentEntry` and `parent_entry` fail with `EFRONTMATTER`. Aside tokens stay
in-page. HTML `dist/` is the default. GitHub Pages and Standard.site are
verified registry targets. Nostr plan/sign/publish ships outside that set.

Without an explicit user request, preserve these boundaries:

- Keep the compiler on Zig 0.17+, `build.zig` / `build.zig.zon` and pinned
  Oliver in-process. No new application languages, toolchains, render
  subprocesses, shell architecture, frameworks, SSGs, Node dependencies,
  bundlers, hydration runtimes or web app in site compilation. Limit shell
  to unavoidable local debugging and C to pinned Oliver or explicitly
  approved native libraries under `vendor/`.
- Preserve concurrency, multiprocessing and graph semantics. No arbitrary
  MDX, executable components, JS expressions or parallel pipelines. Use
  registered components.
  Migration labs and source-RAG stay standalone. Never widen author grammar
  from lab findings.
- Improve the local editor on its existing Zig host and Svelte 5, Vite,
  TypeScript and npm UI. The compiler owns parsing, graph, validation,
  rendering and publication. Downstream apps are out of scope.
  Teach `boris watch --serve [--port N]` and `--watch-json` in onboarding.
  Keep one dev server.
- Extend focused tests and fixtures alongside changes. No parallel verification
  systems, claim registries, contract worklists, divergence ratchets or
  duplicate gates.

Keep authorized exceptions narrow. Retain Zig and Oliver unless removal is
explicit. Record exceptions in the PR or commit and, when relevant, docs and
a changelog fragment.

## Changes

- Update contracts and fixtures with IR, frontmatter, graph or diagnostic
  changes, or explicitly record temporary drift in status. Fix contract
  mismatches in code or contract in the same change. Breaking IR changes
  bump `schemaVersion` and relevant compiler identifiers.
- Feature/fix PRs add one unique [fragment](docs/changelog.d/README.md).
  Leave shared release notes to the release owner. Keep status under 80
  lines and edit only for phase, integration or next-work changes, apart
  from required drift notes.
- Prefer `std`, single-pass arena-friendly work, explicit structures,
  existing module boundaries, current Zig APIs and plain feature names.
  Keep claims measurable. Do not duplicate source as per-function prose.
