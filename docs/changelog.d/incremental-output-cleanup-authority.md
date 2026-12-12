### Fixed

- Incremental stale-output cleanup now requires internally consistent prior page records, resolves producer aliases on the actual target filesystem, and deletes prior outputs only through no-follow parent directories. Static handoffs and case-renamed pages are preserved on case-insensitive targets, genuinely retired case-variant pages are removed on case-sensitive targets, and deployment-owned files outside the output root are not traversed or deleted. Links: [HTML output contract](/docs/contracts/html-output.md).
