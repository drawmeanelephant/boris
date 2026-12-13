# Accessibility notes

- The first focusable element is a skip link to `#main-content`, the `main`
  element (`tabindex="-1"`).
- The page uses header, nav, main, article, section, aside, and footer
  landmarks. The Index wraps the compiler's `nav` inside a `section`
  within the labelled `aside` so navigation landmarks are not nested.
- `color-scheme: light` aligns native chrome with the light canvas, font sizes
  use `rem` units for browser/OS text scaling, and `@media (forced-colors:
  active)` preserves focus outlines, current-nav outlines, and a focused
  skip-link border without flattening base borders.
- There is no search box, login, or other control that would need a runtime.
  Navigation is the graph.
- `:focus-visible` draws a 2px red outline with a 2px offset, and focused
  links also get an underline and a yellow highlight. The outline measures
  5.89:1 on white and 5.73:1 on the yellow highlight (`#c00`), above the 3:1
  non-text floor.
- The draft flag pairs its red-on-yellow color with the word "draft".
- Underlined green links turn plum when visited. The current Index link is
  bold on a yellow highlight and carries `aria-current="page"`.
- Aside titles use white text on a dark background. Danger also has a red frame.
- The breadcrumb is an inline `A > B` trail; the `>` separators are
  decorative (empty alternative text) and the current crumb is bold.
- Georgia prose is capped at 42rem. The Index moves below the text at
  700px. The Notes heading is hidden when there are no children.
- Reduced-motion preferences disable transitions and smooth scrolling.
- `@media print` drops the skip link and nodelets, flattens the grid, removes
  the top-bar fill, and wraps code blocks.
- The on-page TOC nodelet, the status/parent/tags header, the Notes
  list, and the `graph-links` relations/backlinks wrapper are
  `data-boris-search-exclude`, so none of them enter the rendered-search
  index.

This is a theme-level pass. It does not replace a manual screen-reader,
keyboard, zoom, or contrast review of a rendered site.
