# Gallery sample site

Specimen Markdown for the shipped [`themes/gallery`](../../themes/gallery/)
theme: a Trunk index, two album Satellites, and one single-image page, each
carrying its own images in a sibling `{stem}.assets/` folder
([content-local assets](../../docs/contracts/content-local-assets.md)).

```bash
./zig-out/bin/boris \
  --input examples/gallery-site/content \
  --theme themes/gallery \
  --layout-rule default id:index themes/gallery/layouts/home.html \
  --html-dir test-output/gallery \
  --quiet
```

Keep generated output under ignored `test-output/`. For live authoring, swap
the build for `boris watch --serve` with the same flags.

## Shape

| Page | Layout | Depth | Shows |
|---|---|---|---|
| `index.md` | `home` | 0 | Cover figure, Aside tip, Details, `{{children}}` album grid |
| `photos/coast.md` | `main` | 1 | `gallery-grid` of three figures, blockquote, definition list, footnote, `see_also` relation |
| `photos/coast/low-tide.md` | `main` | 2 | One full-width figure; `{{parent}}` back link |
| `photos/hills.md` | `main` | 1 | Mixed landscape/portrait grid, table, fenced code, four Aside kinds, backlink |

Image URLs are page-relative at every depth (`index.assets/…`,
`coast.assets/…`, `low-tide.assets/…`); Boris rewrites the Markdown image and
copies the file beside the page.

## Image provenance

These are original drawings made locally for Boris, with no third-party
inputs. The five plates shared with the photo-gallery starter are indexed
PNGs drawn from geometric shapes, layered silhouettes and seeded variations
in water and foliage. The other three use the earlier RGB studies. The
drawing tools are separate from Boris. Only the finished images ship.

| File | Pixels | Bytes | SHA-256 |
|---|---|---:|---|
| `index.assets/tidewater.png` | 1200 × 560 | 6,072 | `f52546bcd4eb42f143697ed0796e06a074cd3cf1fc05d501d558759aff2e2931` |
| `photos/coast.assets/dawn.png` | 1200 × 800 | 5,978 | `88e5d477f8a0c3d0c1aef0f3c894b11dd81b85104c06dcbb92ce5e1522f23814` |
| `photos/coast.assets/noon.png` | 1200 × 800 | 4,983 | `4e97d310b681277e63fdb09d4b519930c2de7bcd7b13a83f471dcde9d30510c6` |
| `photos/coast.assets/dusk.png` | 1200 × 800 | 5,598 | `b3f0e67f2a3fc4b8dc0003770d8b1617a82b26dcb9d072c93f0528c316702878` |
| `photos/coast/low-tide.assets/low-tide.png` | 1200 × 800 | 10,045 | `4cd5a077b74b3b7fbec6405f2ff28bcd042902cfd84171175b20e9ee4b752e63` |
| `photos/hills.assets/ridge.png` | 1200 × 800 | 6,096 | `49fdf04f5ea8dfb1286afe45b4fa49732e521468150b00412cb8b76bc378e598` |
| `photos/hills.assets/fog.png` | 1200 × 800 | 6,377 | `4d29cdd7b1203e025eaab4a47f3067c38639aa40913144c636af0f3ab940c866` |
| `photos/hills.assets/pines.png` | 720 × 960 | 6,113 | `91b10614d679b4f49197be2f35b250ebf6627d3b33ccee1c501b58b139dade7b` |

Released with the repository under its [license](../../LICENSE).

## Check

After building, the shared check in [`examples/README.md`](../README.md)
should print nothing:

```bash
rg -n 'https?://|<script src=|@import' test-output/gallery --glob '*.html' --glob '*.css' || true
```
