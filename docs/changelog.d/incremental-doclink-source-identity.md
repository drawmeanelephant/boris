### Fixed

- Incremental HTML freshness now follows canonical Markdown-link source-path resolution, preventing stale hrefs after explicit-ID swaps and matching clean-build route failures when linked paths move; generated links remain Markdown-structure-safe for punctuation-bearing page ids, so destination rewrites cannot alter link text or harvested heading ids. Links: [documentation links](/docs/contracts/documentation-links.md), [heading IDs](/docs/contracts/heading-ids.md), [HTML output](/docs/contracts/html-output.md).
