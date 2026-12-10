<img src="assets/logo.svg" alt="KOReader Offline Maps logo" width="112" height="112">

# KOReader Offline Maps

**English** | [简体中文](README_ZH.md) · [Changelog](CHANGELOG.md)

Browse local offline maps in KOReader. Search places, save favorite locations and pick up where you left off in each map.

Compatible with KOReader v2026.07.1.

## Install

1. Extract the release ZIP into `koreader/plugins/`. If installing from source, rename the repository folder to `offlinemap.koplugin` and copy it there. Check that `koreader/plugins/offlinemap.koplugin/main.lua` exists.
2. Restart KOReader.
3. Copy a supported map file to the device, then open it in KOReader's file browser.

## Use

- **Swipe or drag and release** to pan. Use **+ / −** at the lower right to zoom, double-tap a location to center it and zoom in, or pinch/spread with two fingers to zoom.
- **Back / Forward** revisit previous views, including pans, zooms and jumps. Moving to a new view after going back clears forward history.
- **Search** finds named places in supported maps (see below). The first search builds a local index and may take a while; later searches reuse it.
- **Favorites** saves the current map center and zoom level. Select an entry to jump there; hold it to rename or delete it. Favorites are saved separately for each map.
- **Info** shows map details and tile errors. **Close** saves your position for the next time you open the map.
- **Keys:** direction keys pan; previous/next page zoom in/out. Press the confirm key to enter the toolbar, use direction keys to select a button and confirm to activate it. Back returns to the map; press Back again to close it.

GEMF and GeoPackage files containing multiple maps offer a selection when opened. Each map saves its own position and zoom level, including when the device suspends or KOReader exits. Gray squares indicate missing or unreadable tiles. Rotating the screen automatically adjusts the layout while keeping your map position.

Under **Settings → Offline maps**, you can adjust the per-tile feature and vertex limits. Higher limits may display denser vector tiles but use more memory and take longer to load. Changes apply when you next open a map. OSM object and reference limits can also be adjusted here.

## Supported maps and languages

| Format | Map content | Place search |
|---|---|---|
| MBTiles (`.mbtiles`) | PNG / JPEG / WebP or PBF/MVT tiles | Named places in vector tiles |
| PMTiles v3 (`.pmtiles`) | PNG / JPEG / WebP or PBF/MVT tiles; uncompressed or gzip | Named places in vector tiles |
| GEMF v4 (`.gemf`) | 256-pixel PNG / JPEG / WebP tiles; split archives supported | No |
| GeoPackage (`.gpkg`) | Image tiles in EPSG:3857, EPSG:4326 or WGS84 UTM | Supported named POINT tables in the same file |
| OSM XML 0.6 / PBF (`.osm`, `.osm.pbf`, `.pbf`) | Basic rendering of places, roads, buildings, water and multipolygons; raw/zlib PBF | Named rendered objects |

Vector rendering and OSM support are experimental, using a basic grayscale style and place labels. Some details or relation types are omitted; geometry exceeding the rendering limits cannot be displayed. GeoPackage feature layers are not rendered as vector maps.

OSM files are limited to 64 MiB; PBF blocks to 16 MiB before and after decompression. History files are not supported.

Supports Chinese and English.
