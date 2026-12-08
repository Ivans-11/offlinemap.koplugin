# Changelog

## [0.2.0]

Adds vector maps, offline place search and saved locations.

- Support WebP image tiles and experimental PBF/MVT vector tiles with a basic grayscale style and place labels.
- Search named places offline using a reusable local index, with results ranked by name match and distance from the current view.
- Save favorite locations and zoom levels separately for each map; jump to, rename or delete favorites.
- Replace the initial-position action with Back and Forward navigation through pans, zooms and location jumps. Double-tap to center and zoom in on a location.
- Move controls to the bottom, use native toolbar icons and place zoom buttons at the lower right.
- Provide map covers and titles to KOReader's file browser.
- Show specific tile decoding errors and improve vector geometry compatibility and error handling.
- Add configurable vector rendering limits under KOReader Settings → Offline maps, defaulting to 8,000 features and 40,000 vertices per tile.

Compatible with KOReader v2026.07.1. Vector rendering remains experimental; complex tiles may exceed the processing limits.

## [0.1.0]

Initial release of an offline MBTiles map viewer for KOReader.

- Open local PNG/JPEG MBTiles maps directly from the file browser, with touch and key controls for panning, zooming and e-ink refresh.
- Restore each map's position and zoom level independently; save on close, device suspend and KOReader exit.
- Adapt to screen rotation without closing the map or losing its position and zoom level.
- Follow KOReader's language, using simplified Chinese for all Chinese locales and English when no translation is available.
- Include a demo grid map and SHA256 checksums in the release.

Compatible with KOReader v2026.07.1. PBF/MVT vector tiles and WebP are not supported yet.
