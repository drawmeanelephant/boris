# Security Policy

## Reporting a vulnerability

Please do not open public issues for security problems.

Report privately through GitHub: open this repository's **Security** tab
and choose **Report a vulnerability**. That opens a private channel with
the maintainers — it stays private until we agree on disclosure with you.

Include what you ran, what you expected, and what happened, plus a minimal
reproduction if you have one. This is a small project, so responses are
best effort — but we will acknowledge your report and coordinate a fix and
disclosure with you.

## Supported versions

Fixes land on `main` and ship in the next release. We don't maintain
backport branches for security fixes.

## Scope and trust model

Boris is a local compiler plus a local editor and preview server. The
generated HTML assumes **trusted author input** by design: raw HTML in
your own Markdown passes through. Putting a `<script>` in content you own
is not a vulnerability.

In scope:

- Escaping failures where a contract promises escaping (page titles,
  link text, generated attributes, IR fields).
- Path or symlink escapes — compilation or editor writes landing outside
  the project/output tree.
- Crashes, hangs, or resource exhaustion on crafted Markdown,
  frontmatter, or component input.
- Secrets leaking into logs, `dist/` output, or diagnostics — including
  the Nostr signing key and Standard.site OAuth/app-password material.
- The loopback servers (`boris watch --serve`, the editor host) being
  reachable from browser pages on other origins, e.g. via DNS rebinding
  or missing Origin/Host checks.
- Process-spawning paths (job runner, editor validation daemon, the
  OAuth browser launch) being driven into running unintended commands.

Out of scope: bugs with no security impact (file a normal issue — they're
welcome too), and vulnerabilities in hosting environments that serve the
generated static output.

## Cryptographic behavior and quantum readiness

Boris does not terminate inbound TLS. Its outbound HTTPS and `wss://` clients
use Zig's TLS client. Zig 0.17.0, the pinned CI and minimum build toolchain,
offers hybrid post-quantum X25519MLKEM768 key agreement first, followed by
classical groups for interoperability. Hybrid protection applies only when the
remote server selects that group. Otherwise the server can still negotiate
classical ECDHE. Report a Boris defect when Boris fails to offer the
hybrid group, weakens certificate or hostname verification, or accepts a
non-loopback plaintext connection. A server that does not support hybrid key
agreement is outside Boris's control.

Two publication protocols fix their signature algorithms:

- AT Protocol OAuth requires every client and server to support ES256 for
  DPoP. Boris emits ES256 proofs because that is the interoperable algorithm
  in the current profile. Migration belongs in the AT Protocol OAuth profile
  and its metadata negotiation, not in a local Boris-only `alg` substitution.
  See the
  [AT Protocol OAuth contract](docs/contracts/atproto-oauth.md#algorithm-boundary).
- Nostr NIP-01 defines event signatures as secp256k1 BIP-340 Schnorr
  signatures. Boris cannot emit a different signature algorithm and remain a
  Nostr implementation. Migration requires an upstream Nostr protocol change
  and a deliberate Boris contract revision. See the
  [Nostr publication contract](docs/contracts/nostr-publication.md#nip-01-event-id-and-signature).

These signatures authenticate requests and events. They do not encrypt the
request, event, token, or site content. The presence of a protocol-required
classical algorithm is a compatibility constraint, not by itself a Boris
vulnerability. In-scope cryptographic reports include missing certificate or
hostname verification, unsafe key generation or storage, secret leakage,
accepting an algorithm the relevant contract forbids, and silently weakening a
transport or signature check.
