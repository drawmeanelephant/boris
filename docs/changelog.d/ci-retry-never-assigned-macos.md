### Fixed

- Added narrow automatic partial-rerun recovery for GitHub hosted `macos-latest` runner-acquisition cancellations and improved aggregate `ci` diagnostics to distinguish infrastructure non-execution (`abandoned`/`cancelled` matrix children) from product failures while keeping the aggregate fail-closed. Links: [CI infrastructure retry workflow](/.github/workflows/ci-infra-retry.yml), [retry classifier script](/scripts/ci-retry-never-assigned-macos.sh), [CI workflow](/.github/workflows/ci.yml).
