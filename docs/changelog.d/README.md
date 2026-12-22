# Changelog fragments

Feature and fix PRs add exactly one fragment here instead of editing the shared
`CHANGELOG.md` **[Unreleased]** section. This keeps concurrent PRs from
conflicting on the release notes.

## Add a fragment

1. Copy [`TEMPLATE.md`](TEMPLATE.md) to `<short-kebab-slug>.md`, for example
   `cache-cleanup.md`. Do not add the PR number and do not rename the file
   after the PR opens: release assembly orders fragments by category, not by
   number. Pick a slug specific enough not to collide with another open PR.
   Older fragments that start with a PR number stay valid.
2. Keep exactly one of the template's category headings: `Added`, `Changed`,
   `Fixed`, `Security`, or `Docs`.
3. Write one short, user-facing or contract-visible bullet. Include at least one
   repository-root-relative Markdown link such as
   `[the contract](/docs/contracts/acceptance.md)`. Contract-visible work must link
   its updated contract; add fixture, issue, or PR links when they clarify the
   acceptance surface.
4. Do not edit `CHANGELOG.md`'s **[Unreleased]** section in the feature/fix PR.

Before opening the PR, inspect the deterministic release order and whitespace:

```bash
find docs/changelog.d -maxdepth 1 -type f -name '*.md' ! -name README.md ! -name TEMPLATE.md ! -name INVENTORY.md -print | LC_ALL=C sort
git diff --check -- AGENTS.md CHANGELOG.md docs/changelog.d
```

`INVENTORY.md` is release-bookkeeping evidence, not a fragment; the command
above excludes it, so release owners must use that command when assembling
notes.

## Release-owner procedure

1. Keep only **Unreleased** and the latest dated release at the root. Before
   adding a new version, move the previous dated section verbatim to
   `docs/archived/CHANGELOG-<version>.md`. Split large releases at category
   or bullet boundaries into numbered parts below the default 512 KiB
   source-RAG file limit. Link each file from the root history list and
   link back to the root. Repair relative destinations and incoming anchors.
   When revising the same release, update it in place.
2. List fragments with the command above. Process categories in this order:
   `Added`, `Changed`, `Fixed`, `Security`, `Docs`; within each category, retain
   the lexical filename order from that list.
3. Copy each bullet into the matching heading in the dated release section of
   `CHANGELOG.md`, preserving its links. Create a heading only when that release
   has bullets for it.
4. Reset Unreleased to the fragment pointer. Check the version appears once,
   review the notes and run `git diff --check` and `zig build test-doc-links`.
   Remove or archive the assembled fragments. Keep the template, inventory
   and this README.

Fragments are deliberately plain Markdown: no generator, dependency, or product
build change is required.
