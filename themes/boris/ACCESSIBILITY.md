# Accessibility notes

What the default theme guarantees, checked against the built output and
`assets/css/boris.css`.

- The first focusable element is a skip link to `#main-content`, which is the
  `main` element (`tabindex="-1"`, so focus lands on it in every browser).
- The page has a named `main`, a labelled site sidebar (`aside`), a `footer`,
  a labelled search region, and the graph navigation inside a native `<details>`
  disclosure. It starts open without JavaScript. On narrow screens the search
  script initially collapses it to keep the article in view.
  The "Browse the docs" summary is real DOM text rather than CSS generated
  content, and purely decorative toggle/breadcrumb/section markers use empty
  CSS alt text (`content: "…" / ""`) with a single-value fallback.
- Under `forced-colors: active`, focus rings and the current navigation link
  use `Highlight` outlines, and the focused skip link gains a `CanvasText`
  border while base borders and callout stripes are preserved. Heading targets
  carry `scroll-margin-top` for fragment jumps.
- Every focusable element gets a 3px `:focus-visible` outline in the theme's
  accent ink, offset 3px. Measured against the page canvas it is 5.68:1 in
  light mode (`#ae4622` on `#fff`) and 5.6–6.3:1 in dark mode (`#e17955` on
  `#1e1e1e`–`#121212`), above the 3:1 non-text contrast floor.
- Aside titles are mixed from the kind colour and `CanvasText` on a kind tint
  of `Canvas`. Measured title contrast in light mode: note/info 8.51:1
  (`#254b5e` on `#f0f5f8`), tip 7.2:1, warning 7.18:1, danger 9.99:1. In dark
  mode (`#121212` canvas): note/info 8.77:1, tip 9.32:1, warning 9.66:1,
  danger 7.26:1. Body text in every Aside is above 17:1.
- Colors come from system `Canvas`/`CanvasText`, so `prefers-color-scheme`
  and forced-colors modes keep the browser's own contrast.
- Relations and backlinks keep their compiler `aria-label`s ("Semantic
  relations", "Backlinks"). The theme adds a visible heading and the relation
  kind as CSS text; the link text itself is the target page title.
- `prefers-reduced-motion: reduce` disables all animations and transitions.
- `@media print` drops the skip link, search, and menu, flattens the grid,
  removes card chrome, and wraps code blocks.
- Search is a progressive enhancement: without JavaScript a `<noscript>`
  message points back to the navigation, and a submitted search lands on
  `assets/search.html` — a static page that explains the fallback — rather
  than a missing route. The TOC, compiler metadata, and the
  `graph-links` relations/backlinks wrapper stay out of the rendered-search
  index (`data-boris-search-exclude`, compiler chrome rules), so a page's
  entry holds only its authored text.

This is a theme-level pass. It does not replace a manual screen-reader,
keyboard, zoom, or contrast review of a rendered site.
