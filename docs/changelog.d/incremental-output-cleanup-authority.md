### Fixed

- Incremental stale-output cleanup now requires internally consistent prior page records and refuses paths that alias a current producer, preserving static handoffs, case-renamed pages and deployment-owned files while still removing retired pages. Links: [HTML output contract](/docs/contracts/html-output.md).
