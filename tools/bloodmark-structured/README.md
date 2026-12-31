# Blood Mark structured page adapter

`bloodmark-structured` is a standalone Zig 0.17 executable that inspects one
restricted Blood Mark page and its included fragments. It matches the native
Blood `markpage` probe boundary: on success it writes exactly five
LF-terminated lines to standard output (`body.json`, `provenance.json`,
`dependencies.json`, `sources.json`, and a JSON-quoted HTML fragment) and exits
`0`. On content failure it writes one compact diagnostic array to standard
error, writes nothing to standard output, and exits `1`.

The tool is fully standalone: it has no dependencies, does not import `src/`,
and is not wired into the root Boris build or the legacy `boris` CLI.

## Build

From the repository root:

```bash
zig build --build-file tools/bloodmark-structured/build.zig
# Optional optimized build:
zig build --build-file tools/bloodmark-structured/build.zig -Doptimize=ReleaseSafe
```

The binary is written to
`tools/bloodmark-structured/zig-out/bin/bloodmark-structured`. Running
`zig build` inside `tools/bloodmark-structured/` produces the same path.

## Run

Run from the content root with content-root-relative paths. The first path is
the document page; the remaining paths are the available `includes/*.bmark`
fragments.

```bash
cd /path/to/content-root
/path/to/bloodmark-structured pages/hello.bmark [includes/FRAGMENT.bmark ...]
```

Files are opened without following symlinks and must be regular files bounded
to 8,388,608 bytes. Usage errors and I/O failures exit `2`.

The tool parses the restricted Blood Mark data subset, then validates metadata,
records, include paths and needs closure, include cycles and depth, heading
order/title/IDs, footnotes, endnote reference order, HTML escaping, and
provenance coverage. Successful artifacts use canonical JSON with sorted keys,
minimal escapes, lowercase C0 `\u00xx` escapes, and a final LF. Provenance
records every body object and scalar pointer, including exact UTF-8 source
spans, repeated-include origins, and include chains.

## Verification

From a Blood Mark workspace root containing the reviewed fixtures
(`jsonschema` is required by the fixture validators):

```bash
python3 host-checks/check_structured.py /path/to/bloodmark-structured
python3 acceptance/run.py --actual /tmp/acceptance-actual -- \
  python3 -B host-checks/structured_adapter.py /path/to/bloodmark-structured
python3 acceptance/compare.py --actual /tmp/acceptance-actual
```

The tool also accepts the `compare_hosts.py` differential harness through
`host-checks/structured_adapter.py`; see `host-checks/COMPARISON.md` for the
paired `bloodmark-differential/1` metadata and invocation contract.

## Tests

```bash
zig build --build-file tools/bloodmark-structured/build.zig test
```

Focused parser unit tests live with this tool. The structured contract,
acceptance, and paired differential fixtures live in the Blood Mark workspace;
the external runners above exercise the executable as a black box.
