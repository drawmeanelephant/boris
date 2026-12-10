### Added

- Added a bounded scheduled CI recovery scanner for hosted macOS runner-acquisition failures: after a 30-minute quiet period it can request at most one first-attempt partial failed-jobs rerun per scan, only when every non-aggregate lane is green/skipped except exact zero-step `macos-latest` acquisition casualties, with offline fixture tests executing before any write-capable scan. Links: [CI macOS acquisition recovery](/docs/CI-MACOS-RECOVERY.md).
