# CarVista 文件存储映射

数据根目录由 `CARVISTA_DATA` 决定。容器内是 `/data`，对应宿主机 `${CARVISTA_DATA_DIR:-./data}`。数据库文件与上传文件在同一根目录。种子图片在镜像里，不在数据卷里。

路径列保存绝对路径字符串，不是相对键。读取时 `images.safe_file(data_dir, stored)` 要求：

1. 字符串非空。
2. `Path.resolve()` 之后仍位于数据根目录内。
3. 目标是已存在的普通文件。

不满足则接口 404，不回源到种子目录。

## 数据卷布局

```text
/data/carvista.sqlite
/data/media/<asset_id>/original.jpg|original.png
/data/media/<asset_id>/preview.jpg
/data/works/<device_id>/<work_id>.jpg
/data/works/<device_id>/<work_id>-original.jpg|png
/data/shares/<share_id>/preview.jpg
/data/shares/<share_id>/original.jpg|png
/data/reports/<report_id>.json
```

资产 ID、作品 ID、共享 ID、报告 ID 都是小写 UUID 字符串（种子共享和图库设备是 UUID v5）。作品目录名是设备行的 `devices.id`，不是 `install_id`，也不是内部名。

## 各类文件怎么产生

### 图库资产 `media/`

来源：

- 后台单张上传、编辑替换、`/replace`。
- 后台批量上传 `save_asset()`。
- 种子 `import_file()`：stock、测试图库、以及 `buick_gallery` 为空时的 16 张别克图。

原图按上传文件名或种子后缀决定：`.png` 存 `original.png`，其他存 `original.jpg`。字节是原始文件，不重新编码。预览由 Pillow 生成：转 RGB，最长边 960，JPEG quality 80、optimize。宽高、字节数、内容哈希记录的是原图。

删除资产或删除系列时，删除 `media/<asset_id>/` 下的文件再删除目录。替换文件时如果 jpg/png 后缀变了，新路径会写入数据库，旧后缀文件可能留在同一目录。`remove_asset_files()` 会在删除资产时清掉目录内全部文件。

启动迁移 `move_builtin_assets()` 会把 `collection=builtin` 的文件内容再导入为共享图，然后删除资产行和 `media/<旧 id>/`。新 ID 是按标题算出的 UUID v5，不是原来的资产 ID。

### 作品 `works/`

`POST /v1/works` 把预览字节原样写成 `<work_id>.jpg`，不检查扩展名是否与内容一致，只要求 Pillow 能 `verify`。原图按校验出的格式写成 `<work_id>-original.jpg` 或 `.png`。重复 ID 直接返回，不覆盖已有文件。

180 天清理按数据库里的路径删除，不扫描目录。路径已经失效的文件会留下。

### 精选 `shares/`

客户端上传：预览原样存 `preview.jpg`，原图按格式存 `original.jpg` 或 `original.png`。

种子与 builtin 迁移：经 `store_original()` 重写，因此种子预览是 960 JPEG，原图扩展名受 Pillow 识别结果影响（JPEG 源会写成 `.jpg`）。

删除共享时按数据库路径删两个文件，再 `rmdir` 该目录。目录非空时 `rmdir` 会抛错；正常情况下目录里只有这两个文件。清理任务对非图库设备的过期共享做同样的文件删除。图库设备（`carvista-library`）的共享文件不清理。

### 诊断 `reports/`

正文是请求 JSON 的格式化结果（`indent=2`，`ensure_ascii=False`）。`reports.bytes` 是原始请求长度，通常小于格式化后的文件。清理时按路径删除。后台打不开文件时页面显示「报告文件已丢失。」，不抛 500。

## 种子目录（只读，不在数据卷）

镜像路径 `/seed/wallpapers`，仓库路径 `server/seed/wallpapers/`。`CARVISTA_SEED` 为空字符串时不读种子。

| 路径 | 导入结果 |
| --- | --- |
| `Stock/Wallpaper<Color>-Light\|Dark.jpg` | collection `stock`，标题如「蓝色 · 浅色」 |
| `TestGallery/catalog.json` + 同目录文件 | collection `test`。只使用清单里的 `file` 与 `title`。`file` 含路径分隔符则跳过 |
| `Builtin0.jpg` … `Builtin8.jpg` | 共享标题「壁纸 1」…「壁纸 9」，设备为图库设备 |
| `BuickGallery/01.jpeg` … `16.jpeg` | 仅当 `buick_gallery` 资产数为 0。标题「别克壁纸 1」起 |

`seeded_files.key` 为 `stock/<文件名>` 或 `test/<文件名>`。测试图库清单里的 `id`、`width`、`height` 不被服务端使用，尺寸以解码结果为准。

本地未设置 `CARVISTA_SEED` 且仓库种子不完整时，`seed_root()` 会改看 `ios/BuiltinWallpapers`。Docker 镜像只拷贝 `server/seed/wallpapers`，不会读 iOS 目录。

## 内容规则（Sharp 必须对齐）

| 规则 | 值 |
| --- | --- |
| 原图格式 | JPEG 或 PNG。其他格式拒绝 |
| 原图大小 | 最大 40 * 1024 * 1024 字节 |
| 像素 | 宽和高至少 1，且宽乘高不超过 80_000_000 |
| 作品/共享预览 | 最大 2 * 1024 * 1024 字节，能被解码即可，不限制格式名 |
| 服务端生成的预览 | RGB JPEG，最长边 960，quality 80，optimize |
| 批量上传 | 一次最多 40 个文件；扩展名必须是 `.jpg`、`.jpeg`、`.png` |
| 诊断 JSON | 最大 1_000_000 字节 |

作品预览和共享预览不经过 `store_original()`，所以客户端传来的预览尺寸就是文件尺寸。后台上传和种子导入才会生成 960 预览。

目录穿越：保存时路径由服务端拼接，不使用客户端提供的目录。读取时仍要做 `safe_file` 检查，因为数据库里的字符串可被手工改掉。

## 不在本服务磁盘上的图片

- `kind=bing`：App 自己请求必应，服务器不存文件。
- `kind=commons`：App 自己请求 Wikimedia Commons。
- iOS 包内 `BuiltinWallpapers` 只作为离线回退或种子来源，不是运行时媒体目录。

## 迁移时的文件策略

1.0 数据分两步进入这个仓库。数据库副本已经在 `data/carvista.sqlite`。`media`、`reports`、`shares`、`works` 四个目录稍后从 1.0 原样拷进同一个数据根，名称与库里的路径一致：

```text
data/carvista.sqlite
data/media/<asset_id>/original.jpg|original.png
data/media/<asset_id>/preview.jpg
data/works/<device_id>/<work_id>.jpg
data/works/<device_id>/<work_id>-original.jpg|png
data/shares/<share_id>/preview.jpg
data/shares/<share_id>/original.jpg|png
data/reports/<report_id>.json
```

库里的路径是绝对路径，前缀为 `/data/`。文件迁入后，运行中的数据根仍必须是 `/data`，这样现有字符串不用改写。在 Windows 开发机上直接把目录放在仓库 `data/` 下时，路径对不上，服务会 404。本地验证应使用单独拷贝，并把 `CARVISTA_DATA` 指到一个路径与库内前缀一致的环境，或者等容器把该目录挂到 `/data`。不要为了本机盘符去批量更新路径列。

- 不要把文件内容写进数据库。
- 迁入时保留子目录 UUID 和文件名。作品目录名是 `devices.id`。
- 不在启动或打开页面时运行 `move_builtin_assets()` 和 `prune()`。180 天清理只在后台手动确认后执行，避免刚迁入的 1.0 作品、诊断和普通共享被清掉。
- 文件到达后，用只读核对：每条非空路径在数据根下都能找到文件，并统计缺失数。核对通过前不切换生产写入。
- 备份对象是整个数据目录，而不只是 SQLite 文件。SQLite 在线复制时需要 `VACUUM INTO` 或先停写，否则可能拷到不一致的库。
