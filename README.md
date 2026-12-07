<img src="assets/logo.svg" alt="KOReader Offline Maps logo" width="112" height="112">

# KOReader Offline Maps

**English** | [简体中文](README_ZH.md) · [Changelog](CHANGELOG.md)

Browse local MBTiles maps in KOReader, fully offline. Pan, zoom and pick up where you left off in each map.

Compatible with KOReader v2026.07.1.

## Install

1. Extract the release ZIP into `koreader/plugins/`. If installing from source, rename the repository folder to `offlinemap.koplugin` and copy it there. Check that `koreader/plugins/offlinemap.koplugin/main.lua` exists.
2. Restart KOReader.
3. Copy your `.mbtiles` files to the device, then open one in KOReader's file browser.

The included `demo.mbtiles` is a test grid, not a geographic map.

## Use

- **Swipe or drag and release** to pan. Tap **+ / −** to zoom, or double-tap the map to zoom in.
- **Keys:** direction keys pan; previous/next page zoom in/out. Press the confirm key to enter the toolbar, use direction keys to select a button and confirm to activate it. Back returns to the map; press Back again to close it.
- **Start** returns to the map's initial position.
- **Refresh** clears e-ink ghosting. **Info** shows map details and errors.
- **Close** saves your position. Reopen the same file to continue.

Each map saves its own position and zoom level, including when the device suspends or KOReader exits. Gray squares indicate missing or unreadable tiles. Rotating the screen automatically adjusts the layout while keeping your map position.

## Supported maps and languages

Supports MBTiles containing **PNG/JPEG image tiles**. PBF/MVT vector tiles and WebP are not supported yet.

Supports Chinese and English.
