# Boris authoring spine

**Status:** teaching layer — **non-normative**. Every step links to a
normative contract instead of restating it; if this page and a contract seem
to disagree, the contract wins (see the [rules of use](contracts/README.md#rules-of-use)).

This is the shortest honest path from a blank directory to a published,
verified Boris site. HTML `dist/` is the default target; hosted targets are
named in step 5. Six steps, each about a screen of guidance, grounded in
the starter tree that `boris init` writes; step 7 then adds the Boris Editor,
the compiler-backed surface where steps 2–4 happen:

```
start → content & frontmatter → links & graph → layout → publish → verify
```

## 1. Start

```bash
boris init my-site      # writes the starter tree, then:
cd my-site
boris build --profile boris.json
```

For live feedback, run `boris watch --profile boris.json --serve` and open
`http://127.0.0.1:8090/__boris/`. The preview reloads after a successful build.

`boris init [DIR]` writes a complete starter, not archaeology: `content/`
with an `index.md` trunk and two satellites
(`guides/getting-started.md`, `guides/publishing.md`), a working theme
(`themes/boris/` with `layouts/main.html` and `assets/css/boris.css`; the
product default also ships `footer.html`), and
a `boris.json` publication profile. Every page in the spine trail below is
already present in that tree.

- Contracts: [CLI routing](contracts/cli.md) · [publication profile](contracts/publication-profile.md)

## 2. Content & frontmatter

Open the docs starter's Trunk, `content/index.md`, to see `title` and
`tags`. Its Satellite `content/guides/publishing.md` also declares
`parent: index` and `relations: [relates_to=guides/getting-started]`.

Boris rejects unknown frontmatter keys. The
[closed key list](contracts/frontmatter.md#canonical-author-facing-keys-closed-set)
includes `servings`. The Cooklang exception
also accepts `serves` and `yield` as aliases. Editors can use the JSON schema
below to check the parsed fields.

- Contracts: [frontmatter grammar](contracts/frontmatter.md) ·
  [`boris-frontmatter-1.schema.json`](contracts/schemas/boris-frontmatter-1.schema.json)

## 3. Links & graph

Pages are nodes in a validated graph, not loose files:

- `parent: <id>` builds the Trunk/Satellite hierarchy and navigation;
- `[[entity-id]]` wiki-links and `{{include}}` transclusions are checked
  against the frozen graph before anything is written;
- broken parents, links, headings, includes, and cycles fail with
  actionable diagnostics (`EPARENTMISSING`, `EREFERENCEMISSING`, …) instead
  of quietly producing a broken site.

The starter's `publishing.md` links `[[guides/getting-started]]` and
declares a `relations` edge so the graph has something to inspect.

- Contracts: [identity & paths](contracts/identity-and-paths.md) ·
  [IR graph & Trunk/Satellite](contracts/ir-schema.md) ·
  [includes & wiki-links](contracts/includes-and-wiki-links.md) ·
  [graph-backed markdown links](contracts/documentation-links.md) ·
  [diagnostics](contracts/diagnostics.md)

## 4. Layout

A theme is local HTML + assets, shaped by the **closed layout vocabulary**:
eleven slots (`{{content}}`, `{{title}}`, `{{nav}}`, `{{breadcrumb}}`,
`{{toc}}`, `{{children}}`, `{{metadata}}`, `{{relations}}`,
`{{backlinks}}`, `{{footer}}`, `{{head}}`) plus the repeatable
`{{asset-url}}` helper. The docs starter includes the full default theme
under `themes/boris/`.

Schema-aware themes: the completion index's `layout_slots` enum
(`boris-completion-1.schema.json`) is the machine-readable closed slot set.

- Contracts: [templating & themes](contracts/templating-and-themes.md) ·
  [content-local assets](contracts/content-local-assets.md) ·
  [`boris-completion-1.schema.json`](contracts/schemas/boris-completion-1.schema.json)

## 5. Publish

The starter's `boris.json` declares one public HTML output in `dist/`.
It does not configure a hosting provider. Run `boris plan --profile boris.json`
to inspect the plan without publishing.

A first-time author should do this, in this order:

1. `boris build --profile boris.json` builds a local `dist/` you can inspect.
2. Host that tree as static files — the [Surge.sh recipe](surge.md) is one
   worked commodity-host example — **or** use the official
   [GitHub Pages](github-pages.md) workflow when you want the first verified
   hosted target (location identity, inventory-only upload, retained evidence).
3. Reach for [Standard.site](standard-site.md) only when you mean to publish
   Atmosphere records. That is a second verified target (`boris standard-site`),
   not a replacement for the HTML site. First testers on bsky.social use the
   app-password path, not browser OAuth.

For a hosted site, the deployment URL is publication truth: `base_url`,
`origin`, and `base_path` must agree or the build fails closed
(`EPUBLICATIONLOCATION`). Nostr is a later, explicit family
(`boris nostr plan` / `sign` / `publish`), not a step on this trail.

- Contracts: [publication profile](contracts/publication-profile.md) ·
  [publication plan](contracts/publication-plan.md) ·
  [profile cookbook](profile-cookbook.md) ·
  [GitHub Pages](github-pages.md) ·
  [Standard.site](standard-site.md) ·
  [Surge.sh recipe](surge.md) ·
  [publication platform model](contracts/publication-platforms.md)

## 6. Verify

Verification is a chain, each layer bound to the one before it:

- `boris validate --profile boris.json` checks the site without writing output;
- `boris check` / `boris impact` — graph health and dependency impact;
- after a publish, the target-local evidence chain records exactly what was
  committed (`artifacts.json` → `checks.json` → `claims.json` →
  `touches.json` → `proof-pack.json`), and the optional deployment audit
  observes the live site against that evidence.

A successful build is not a deployment claim; the audit step is what (optionally)
binds the deployed site back to the committed inventory.

- Contracts: [validation](contracts/validation.md) ·
  [documentation intelligence](contracts/documentation-intelligence.md) ·
  [artifact inventory](contracts/publication-artifacts.md) ·
  [checks](contracts/publication-checks.md) · [claims](contracts/publication-claims.md) ·
  [Touch Atlas](contracts/publication-touches.md) · [Proof Pack](contracts/publication-proof-pack.md) ·
  [deployment evidence](contracts/github-pages-deployment-evidence.md)

## 7. Edit with the Boris Editor

The Boris Editor is a local, browser-served authoring surface for the trail
above. It is an interaction layer only: Boris stays the sole parser, graph,
validation, completion, rendering, and publication authority, and Oliver
stays the markup authority.

- **Schema- and graph-aware completion** — the frontmatter schema
  (`boris-frontmatter-1.schema.json`) completes step 2's keys and enums; a
  successful IR build's `completion.json` completes step 3's entity ids,
  wiki-links, parents, and relations, and step 4's layout slots. Insertion is
  explicit and undoable, never a typing-time rewrite.
- **Compiler-backed commands and problems** — a fixed allowlist wraps the
  step 3 and step 6 commands (`validate`, IR build, HTML build, `check`,
  `impact`). Problems group by source, severity, and code; navigate to exact
  UTF-8 positions; and copy metadata-only diagnostic packets. Exits 1, 2,
  and 3 stay distinct.
- **Live preview** uses the starter's `boris.json` for incremental builds.
  It serves the committed `dist/` tree and marks the last good output stale
  if the build fails or the profile no longer targets `dist/`.

Saving is explicit and never automatic: the editor writes nothing to your
repository without a save. See the guide for the launch command and the full
surface:

- [Boris Editor: compiler-backed authoring](../content/guides/editor.md)

## Schema-aware authoring

Two published schemas are the machine twins of the spine's closed
vocabularies, for editors, agents, and CI:

| Step | Closed vocabulary | Machine twin |
|---|---|---|
| 2 — frontmatter | the closed keys, including the `servings` exception | [`boris-frontmatter-1.schema.json`](contracts/schemas/boris-frontmatter-1.schema.json) |
| 3 & 4 — graph and layout | entity ids, parent targets, relation kinds, layout slots | `completion.json` ([`boris-completion-1.schema.json`](contracts/schemas/boris-completion-1.schema.json)) |

`completion.json` is emitted alongside the IR artifact set on a successful
freeze, so an editor can offer schema-aware completion without re-deriving
the vocabulary from prose.

## Acceptance trail

The newcomer path this spine guarantees:

1. `boris init my-site` and `cd my-site`
2. Write one page with closed frontmatter (step 2) and one wiki-link (step 3)
3. `boris build --profile boris.json` builds the site or reports a diagnostic
4. Edit the starter layout's slots (step 4) and rebuild
5. `boris plan --profile boris.json`, then publish the local `dist/` (or the
   GitHub Pages workflow). Standard.site is a second, explicit target — not
   step one.
6. `boris validate --profile boris.json` before and `boris check` after (step 6)

Nothing in that path requires reading a compiler module. The contracts
remain the source of truth; this spine only orders the trail through them.
