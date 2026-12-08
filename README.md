<img src="assets/logo.svg" alt="KOReader Offline Maps logo" width="112" height="112">

# KOReader Offline Maps

**English** | [简体中文](README_ZH.md) · [Changelog](CHANGELOG.md)

Browse local MBTiles maps in KOReader, fully offline. Search places, save favorite locations and pick up where you left off in each map.

Compatible with KOReader v2026.07.1.

## Install

1. Extract the release ZIP into `koreader/plugins/`. If installing from source, rename the repository folder to `offlinemap.koplugin` and copy it there. Check that `koreader/plugins/offlinemap.koplugin/main.lua` exists.
2. Restart KOReader.
3. Copy your `.mbtiles` files to the device, then open one in KOReader's file browser.

The included `demo.mbtiles` is a test grid, not a geographic map.

## Use

- **Swipe or drag and release** to pan. Use **+ / −** at the lower right to zoom, or double-tap a location to center it and zoom in.
- **Back / Forward** revisit previous views, including pans, zooms and jumps. Moving to a new view after going back clears forward history.
- **Search** finds named places in vector maps. The first search builds a local index and may take a while; later searches reuse it.
- **Favorites** saves the current map center and zoom level. Select an entry to jump there; hold it to rename or delete it. Favorites are saved separately for each map.
- **Info** shows map details and tile errors. **Close** saves your position for the next time you open the map.
- **Keys:** direction keys pan; previous/next page zoom in/out. Press the confirm key to enter the toolbar, use direction keys to select a button and confirm to activate it. Back returns to the map; press Back again to close it.

Each map saves its own position and zoom level, including when the device suspends or KOReader exits. Gray squares indicate missing or unreadable tiles. Rotating the screen automatically adjusts the layout while keeping your map position.

Under **Settings → Offline maps**, you can adjust the per-tile feature and vertex limits. Higher limits may display denser vector tiles but use more memory and take longer to load. Changes apply when you next open a map.

## Supported maps and languages

Supports MBTiles containing **PNG, JPEG or WebP image tiles**, plus experimental **PBF/MVT vector tiles** with a basic grayscale style and place labels. Vector maps may omit details or fail to display tiles that exceed the processing limits.

Supports Chinese and English.
