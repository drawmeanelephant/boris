### Security

- Documented Boris's post-quantum TLS behavior and the protocol-mandated ES256
  and BIP-340 migration boundaries for AT Protocol OAuth and Nostr, with a
  regression test that the TLS ClientHello offers hybrid key agreement first.
  Links:
  [security policy](/SECURITY.md),
  [AT Protocol OAuth contract](/docs/contracts/atproto-oauth.md), and
  [Nostr publication contract](/docs/contracts/nostr-publication.md).
