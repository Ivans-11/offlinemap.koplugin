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
- **Search → Search places** finds map places and favorites. Select a result to jump there, or hold a map result to save it as a favorite. Initial indexing may take a while.
- **Search → Go to coordinates** jumps to a latitude, longitude and zoom level. If the location is outside known map coverage, you can choose whether to continue.
- **Favorites** saves the current map center and zoom level. Select an entry to jump there; hold it to rename or delete it. Favorites are saved separately for each map.
- **Info** shows map details and tile errors. **Close** saves your position for the next time you open the map.
- **Keys:** direction keys pan; previous/next page zoom in/out. Press the confirm key to enter the toolbar, use direction keys to select a button and confirm to activate it. Back returns to the map; press Back again to close it.

GEMF and GeoPackage files containing multiple maps offer a selection when opened. Each map saves its own position and zoom level, including when the device suspends or KOReader exits. Gray squares indicate missing or unreadable tiles. Rotating the screen automatically adjusts the layout while keeping your map position.

The scale bar shows distances in meters or kilometers.

## Settings

Open **Settings → Offline maps** in KOReader.

- **Display:** adjust the font size of vector map labels.
- **Search:** choose whether to include favorites (on by default), and show distance from the map center (default) or coordinates beside results.
- **Vector tile limits:** adjust the maximum features and vertices per tile. Changes apply when you next open a map.
- **OSM import limits:** adjust the maximum objects and references per file. Changes apply to new imports; existing caches are reused.

Higher limits allow more data but may increase processing time and resource usage.

## Supported maps and languages

| Format | Map content | Map place search |
|---|---|---|
| MBTiles (`.mbtiles`) | PNG / JPEG / WebP or PBF/MVT tiles | Named places in vector tiles |
| PMTiles v3 (`.pmtiles`) | PNG / JPEG / WebP or PBF/MVT tiles; uncompressed or gzip | Named places in vector tiles |
| GEMF v4 (`.gemf`) | 256-pixel PNG / JPEG / WebP tiles; split archives supported | No |
| GeoPackage (`.gpkg`) | Image tiles in EPSG:3857, EPSG:4326 or WGS84 UTM | Supported named POINT tables in the same file |
| OSM XML 0.6 / PBF (`.osm`, `.osm.pbf`, `.pbf`) | Basic rendering of places, roads, buildings, water and multipolygons; raw/zlib PBF | Named rendered objects |

Favorite search and coordinate navigation work with all supported map formats.

Vector rendering and OSM support are experimental, using a basic grayscale style and place labels. Some details or relation types are omitted; geometry exceeding the rendering limits cannot be displayed. GeoPackage feature layers are not rendered as vector maps.

OSM files are limited to 64 MiB; PBF blocks to 16 MiB before and after decompression. History files are not supported.

Supports Chinese and English.
