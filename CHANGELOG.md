# Changelog

## [0.1.0]

Initial release of an offline MBTiles map viewer for KOReader.

- Open local PNG/JPEG MBTiles maps directly from the file browser, with touch and key controls for panning, zooming and e-ink refresh.
- Restore each map's position and zoom level independently; save on close, device suspend and KOReader exit.
- Adapt to screen rotation without closing the map or losing its position and zoom level.
- Follow KOReader's language, using simplified Chinese for all Chinese locales and English when no translation is available.
- Include a demo grid map and SHA256 checksums in the release.

Compatible with KOReader v2026.07.1. PBF/MVT vector tiles and WebP are not supported yet.
