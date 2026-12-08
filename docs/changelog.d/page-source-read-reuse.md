### Changed

- Eliminated repeated page source reads across HTML, multi-target, validation, embedded-sink, and IR compilation, replaced the discarded dependency-phase documentation-link rewrite with a scan-only reference pass, and made `page_reads` count every page-source read path honestly (dropping normal builds to one read per page). See [the CLI timings contract](/docs/contracts/cli.md#timing-report---timings) and [the documentation-links contract](/docs/contracts/documentation-links.md).
