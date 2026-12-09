# Fixture: Unicode portable filesystem entity id collision

**Expect:** exit `1`, `EINVALIDPATH`.

Uses ASCII filenames with frontmatter `id:` overrides so the fixture checks out
cleanly on case-insensitive and normalizing filesystems while exercising
`graph.diagnoseDuplicateIds`:

- `lower.md` (`id: å`) vs `upper.md` (`id: Å`) — non-ASCII letter-case collision
  (`EINVALIDPATH` reported on `upper.md`).
- `nfc.md` (`id: café`, precomposed `U+00E9`) vs `nfd.md` (`id: cafe` + `U+0301`,
  canonically decomposed) — canonical NFC/NFD collision without any case
  difference (`EINVALIDPATH` reported on `nfd.md`).
