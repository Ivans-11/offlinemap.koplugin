<img src="assets/logo.svg" alt="KOReader 离线地图标志" width="112" height="112">

# KOReader Offline Maps

[English](README.md) | **简体中文** · [更新记录](CHANGELOG.md)

在 KOReader 中离线浏览本地 MBTiles 地图，支持平移、缩放，并记住每张地图的上次浏览位置。

兼容 KOReader v2026.07.1。

## 安装

1. 将发布版 ZIP 解压到 `koreader/plugins/`。若使用源码，将仓库文件夹命名为 `offlinemap.koplugin` 后复制到该目录。确认存在 `koreader/plugins/offlinemap.koplugin/main.lua`。
2. 重启 KOReader。
3. 将 `.mbtiles` 文件复制到设备，在 KOReader 文件浏览器中打开即可。

附带的 `demo.mbtiles` 是测试网格，并非真实地理地图。

## 使用

- **滑动或拖动后松手**平移地图。点击 **+ / −** 缩放，双击地图也可放大。
- **按键操作**：方向键平移，上一页键放大，下一页键缩小。确认键进入工具栏，方向键选择按钮，确认键执行；返回键回到地图，再按一次关闭地图。
- **起点**：返回地图初始位置。
- **刷新**：清理墨水屏残影。**信息**：查看地图详情和错误。
- **退出**：保存位置，下次打开同一个文件即可继续。

每张地图分别保存位置和缩放级别，设备休眠或退出 KOReader 时也会保存。灰色方块表示缺失或无法读取的瓦片；旋转屏幕后会自动调整布局，保留当前地图位置。

## 地图与语言支持

支持包含 **PNG/JPEG 图片瓦片**的 MBTiles。暂不支持 PBF/MVT 矢量瓦片和 WebP。

支持中文和英文。
