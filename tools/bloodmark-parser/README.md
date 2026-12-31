# Blood Mark parser adapter

`bloodmark-parser` is a standalone Zig 0.17 executable for the syntax-only
[Blood Mark parser contract](https://github.com/drawmeanelephant/bloodmark).
It reads one complete source file from standard input and writes exactly one
UTF-8 JSON value to standard output: either a single diagnostic or the
parser's JSON projection. It exits `0` when a projection or diagnostic was
written.

The tool is fully standalone: it has no dependencies, does not import `src/`,
and is not wired into the root Boris build or the legacy `boris` CLI. It
performs no schema validation, Markdown parsing, graph resolution, publication
or Blood execution. Duplicate fields and unknown record names remain
syntactically valid here, as the contract requires.

## Build

From the repository root:

```bash
zig build --build-file tools/bloodmark-parser/build.zig
# Optional optimized build:
zig build --build-file tools/bloodmark-parser/build.zig -Doptimize=ReleaseSafe
```

The binary is written to `tools/bloodmark-parser/zig-out/bin/bloodmark-parser`.
Running `zig build` inside `tools/bloodmark-parser/` produces the same path.

## Run the parser-contract suites

The binary takes no required arguments and ignores extra arguments, so the
contract runners can use it directly (the optional `--projection-json` flag in
the protocol example is accepted and ignored). From a Blood Mark workspace
root containing `parser-contract/`:

```bash
BORIS=${BORIS:-$HOME/dev/boris}
zig build --build-file "$BORIS/tools/bloodmark-parser/build.zig"
python3 parser-contract/conformance.py -- \
  "$BORIS/tools/bloodmark-parser/zig-out/bin/bloodmark-parser"
python3 parser-contract/test_adapter.py \
  "$BORIS/tools/bloodmark-parser/zig-out/bin/bloodmark-parser"
```

A direct smoke check:

```bash
printf 'const DOCUMENT: Document = Document {x: 1}' \
  | tools/bloodmark-parser/zig-out/bin/bloodmark-parser
```

## Implementation summary

- Input pre-checks run in order: 8,388,608-byte file limit (`ELIMIT`), leading
  UTF-8 BOM (`EUTF8`, `[0,3]`), then strict UTF-8 validation (`EUTF8`, one byte
  at the first ill-formed sequence start).
- Lexing covers CRLF/LF whitespace, lone `CR` rejection, `//` comments,
  identifiers and reserved words, bounded decimal integers, punctuation,
  strings with only `\\`, `\"`, `\n`, `\r`, `\t`, and `\u{24}` escapes, and the
  1,048,576-byte decoded string limit. The whole input is tokenized before
  parsing, so lexical errors win over earlier syntax errors.
- Parsing is left-to-right and stops at the first `ESYNTAX` or nesting
  `ELIMIT` (128 value containers counting the root record as 1).
- The JSON projection preserves field order and duplicates, node and field
  spans, scalar JSON types, and one source span per decoded string byte.

## Tests

```bash
zig build --build-file tools/bloodmark-parser/build.zig test
```

The parser milestones and fixture corpus live in the Blood Mark workspace;
this repository's tool has focused unit tests plus the external contract
runners documented above.
