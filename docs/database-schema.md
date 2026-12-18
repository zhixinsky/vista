# CarVista SQLite 结构

## 核对范围

2026-11-20 用只读方式打开了 `data/carvista.sqlite`。`PRAGMA integrity_check` 为 `ok`。没有改这个文件。根目录 `.gitignore` 的 `*` 会挡住 `data/`，不要把这份库提交进 Git。

`PRAGMA journal_mode` 是 `delete`，不是 WAL。`PRAGMA user_version` 是 0。列、索引和外键与 `db.py` 建表后再补列的结果一致，没有计划外的表或列。主键在 `table_info` 里显示 `notnull=0`，这是 SQLite 对「只写了 PRIMARY KEY、没有再写 NOT NULL」的声明。实测各表 `id` 都没有空值。

这个目录里只有数据库文件。库中 1997 条文件路径全部指向 `/data/...`，旁边没有 `media/`、`works/`、`shares/`、`reports/`。迁图片之前还需要同一套数据卷里的文件。

禁止对这个文件或生产文件执行 `prisma db push`、`prisma migrate dev` 或任何 `ALTER`。

## 副本里的数据轮廓

行数：`devices` 125（含 1 条 `install_id = carvista-library`）、`assets` 107、`gallery_categories` 18、`events` 2341、`works` 844、`reports` 26、`shares` 35、`share_likes` 16、`seeded_files` 37。没有悬空外键。全部业务 ID 都是小写。事件 `type` 都在代码允许的 8 种之内。`events.ok` 有 NULL 653 行、0 有 87 行、1 有 1601 行。

资产没有 `builtin` 行，说明启动迁移已经把旧内置图搬走。`seeded_files` 为 `stock/` 18 条、`test/` 19 条。

分类与种子默认值已经不同，以库为准：

| id | title | kind | sort_order | hidden | published |
| --- | --- | --- | --- | --- | --- |
| share | 精选壁纸 | share | 0 | 0 | 1 |
| stock | 默认壁纸 | stock | 0 | 0 | 0 |
| bing | 必应壁纸 | bing | 2 | 0 | 0 |
| commons | 主题搜图 | commons | 3 | 0 | 0 |
| buick_gallery | 车机全图 | buick | 4 | 0 | 1 |
| custom-be68ed3c712745368f57acf11ac28b03 | 系列壁纸 | series | 6 | 0 | 1 |
| test | 未调色 | test | 7 | 0 | 1 |

`系列壁纸` 下有 11 个子系列（`kind=catalog`，`published=1`）。资产挂在子系列上，父级没有直接资产。`stock` 有 18 张已发布资产，但分类本身 `published=0`，所以 `GET /v1/catalog/stock` 会 404。`bing`、`commons` 也是下架。`test` 的标题已改成「未调色」，且 `hidden=0`。种子语句只在插入时写 `hidden=1`，不会改已有行。`share` 与 `stock` 的 `sort_order` 都是 0，列表顺序再按 `id`。

共享 31 条上架、4 条下架。`likes_offset` 没有负数。作品里 1 条没有 `original_path`，其余路径都在 `/data/works/`。资产路径在 `/data/media/`，共享在 `/data/shares/`，报告在 `/data/reports/`。

## 连接行为

- 文件：`{CARVISTA_DATA}/carvista.sqlite`。容器内即 `/data/carvista.sqlite`。
- 每次操作新建连接，`row_factory = Row`。
- 每次连接执行 `PRAGMA foreign_keys = ON`。代码没有设置 WAL、`busy_timeout` 或同步级别。
- 主键都是 TEXT。没有使用 SQLite `rowid` 作为对外 ID。
- 布尔值是 INTEGER 0/1。时间是 TEXT。
- 若干写入使用 `BEGIN IMMEDIATE`（新建分类、点赞切换、后台改点赞、种子导入）。

## devices

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY。应用生成的 UUID |
| install_id | TEXT | NOT NULL UNIQUE |
| token_hash | TEXT | NOT NULL。SHA-256 十六进制。没有 UNIQUE 约束 |
| internal_name | TEXT | NOT NULL UNIQUE |
| app_version | TEXT | 可空 |
| ios_version | TEXT | 可空 |
| device_model | TEXT | 可空 |
| device_machine | TEXT | 可空 |
| first_seen | TEXT | NOT NULL |
| last_seen | TEXT | NOT NULL |

图库占位设备的 `install_id` 固定为 `carvista-library`。它的 `token_hash` 是 `sha256(b"carvista-library")`，不是发给 App 的 Token。

## assets

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY |
| collection | TEXT | NOT NULL。等于某个 `gallery_categories.id`，或历史值 `builtin`。没有外键 |
| title | TEXT | NOT NULL |
| sort_order | INTEGER | NOT NULL。同 collection 内上移下移时互换 |
| published | INTEGER | NOT NULL DEFAULT 0。业务插入时通常写 1 |
| original_path | TEXT | 可空。绝对路径字符串 |
| preview_path | TEXT | 可空 |
| width | INTEGER | 可空 |
| height | INTEGER | 可空 |
| bytes | INTEGER | 可空。原图字节数 |
| content_hash | TEXT | 可空。原图 SHA-256 十六进制。批量上传用它在同一 collection 内去重 |
| created_at | TEXT | NOT NULL |
| updated_at | TEXT | NOT NULL。目录 `revision` 取排序后最后一项的此列 |

没有 `(collection, sort_order)` 或 `(collection, content_hash)` 索引。

## gallery_categories

初始 `CREATE TABLE` 只有 `id,title,kind,sort_order,hidden`。随后代码补上 `published` 与 `parent_id`。空库最终为：

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY |
| title | TEXT | NOT NULL |
| kind | TEXT | NOT NULL |
| sort_order | INTEGER | NOT NULL |
| hidden | INTEGER | NOT NULL DEFAULT 0 |
| published | INTEGER | NOT NULL DEFAULT 1。旧库由 ALTER 补上，默认 1 |
| parent_id | TEXT | 可空。没有自引用外键 |

`INSERT OR IGNORE` 种子行：

| id | title | kind | sort_order | hidden | published |
| --- | --- | --- | --- | --- | --- |
| stock | 默认壁纸 | stock | 0 | 0 | 1 |
| share | 精选壁纸 | share | 1 | 0 | 1 |
| bing | 必应壁纸 | bing | 2 | 0 | 1 |
| commons | 主题搜图 | commons | 3 | 0 | 1 |
| buick_gallery | 别克车机壁纸 | buick | 4 | 0 | 1 |
| test | 测试 | test | 5 | 1 | 1 |

若 `share` 的标题仍是旧文案「共享壁纸」，启动时改成「精选壁纸」。已有自定义标题不会被覆盖。

`kind` 的实际取值还有 `catalog`（管理员新建）和 `series`（该分类下出现子系列后，父行从 `catalog` 改为 `series`）。子系列行自己的 `kind` 仍是 `catalog`，靠 `parent_id` 区分。

## events

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY。客户端 UUID |
| device_id | TEXT | NOT NULL，REFERENCES devices(id)。没有 ON DELETE |
| type | TEXT | NOT NULL |
| ok | INTEGER | 可空 |
| at | TEXT | NOT NULL |
| payload | TEXT | NOT NULL。JSON 对象字符串 |
| app_version | TEXT | 可空 |
| ios_version | TEXT | 可空 |

索引：

- `events_device` on `(device_id, at)`
- `events_failures` on `(type, ok, at)`

重复 ID 被 `INSERT OR IGNORE` 忽略。

## works

初始建表没有 `original_path`。空库会先建表再 `ALTER TABLE works ADD COLUMN original_path TEXT`。

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY |
| device_id | TEXT | NOT NULL，REFERENCES devices(id) |
| created_at | TEXT | NOT NULL。来自客户端，经时区换算 |
| source | TEXT | 可空 |
| source_asset_id | TEXT | 可空 |
| width | INTEGER | 可空 |
| height | INTEGER | 可空 |
| mode | TEXT | 可空 |
| preview_path | TEXT | 可空 |
| original_path | TEXT | 可空。补列，旧行保持 NULL |

## reports

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY |
| device_id | TEXT | NOT NULL，REFERENCES devices(id) |
| created_at | TEXT | NOT NULL |
| app_version | TEXT | 可空 |
| ios_version | TEXT | 可空 |
| summary | TEXT | 可空 |
| path | TEXT | NOT NULL。JSON 文件绝对路径 |
| bytes | INTEGER | 可空。原始请求字节数，不是格式化后的文件大小 |

索引：`reports_created` on `(created_at)`。

## shares

初始建表含 `description TEXT NOT NULL DEFAULT ''`。旧库若没有该列，ALTER 为 `TEXT NOT NULL DEFAULT ''`。随后无条件再补这三列（仅当缺失）：

| 补列 | 定义 |
| --- | --- |
| author | TEXT NOT NULL DEFAULT '' |
| likes_offset | INTEGER NOT NULL DEFAULT 0 |
| published | INTEGER NOT NULL DEFAULT 1 |

最终列：

| 列 | 类型 | 约束 |
| --- | --- | --- |
| id | TEXT | PRIMARY KEY |
| device_id | TEXT | NOT NULL，REFERENCES devices(id) |
| title | TEXT | NOT NULL |
| description | TEXT | NOT NULL DEFAULT '' |
| width | INTEGER | 可空 |
| height | INTEGER | 可空 |
| preview_path | TEXT | NOT NULL |
| original_path | TEXT | NOT NULL |
| created_at | TEXT | NOT NULL |
| author | TEXT | NOT NULL DEFAULT '' |
| likes_offset | INTEGER | NOT NULL DEFAULT 0。可为负，用于把展示数对齐到后台填写值 |
| published | INTEGER | NOT NULL DEFAULT 1 |

索引：`shares_created` on `(created_at)`。列表排序用的是计算列「点赞数」，没有对应索引。

种子导入的共享 ID 是 UUID v5，命名空间 `c3a0b1a2-7e4d-4f6a-9c2b-1d5e8f0a6b44`，name 为壁纸标题。图库设备 ID 是同一命名空间下 name=`device` 的 UUID v5。这些 ID 必须保留。

## share_likes

| 列 | 类型 | 约束 |
| --- | --- | --- |
| share_id | TEXT | NOT NULL，复合主键之一。REFERENCES shares(id) ON DELETE CASCADE |
| device_id | TEXT | NOT NULL，复合主键之一。REFERENCES devices(id)。没有 ON DELETE |
| created_at | TEXT | NOT NULL |

后台删除共享时先显式 `DELETE FROM share_likes`。外键级联是第二层。点赞切换与改基数包在 `BEGIN IMMEDIATE` 里。

## seeded_files

| 列 | 类型 | 约束 |
| --- | --- | --- |
| key | TEXT | PRIMARY KEY |

已知键形如 `stock/WallpaperBlue-Dark.jpg`、`test/01.jpg`。只记录 stock 与测试图库。别克图和 Builtin 共享图不写这张表；别克图靠 `buick_gallery` 资产计数是否为 0 决定是否导入。

## 清理对数据的影响

`prune(180)` 以 UTC 现在减去 180 天为界，字符串比较 `created_at` / `at`：

- 删除更早的 `works` 行，并按行内路径删除预览和原图。
- 删除更早的 `events`。
- 删除更早的 `reports` 行和 JSON 文件。
- 删除更早的 `shares`，但保留 `device_id` 属于 `install_id = carvista-library` 的行。级联会删掉对应 `share_likes`。

不删除 `devices`、`assets`、`gallery_categories`、`seeded_files`。

## Prisma 建模时不能改的语义

- 不要把 INTEGER 0/1 改成客户端可见的布尔 JSON。`/v1/gallery/categories` 的 `hidden` 与 `published` 必须仍是数字。
- 不要生成新的自增 ID，也不要把 TEXT UUID 换成二进制。
- `likes_offset` 必须允许负数。
- `events.ok` 必须允许 NULL。
- 路径列保存的是当时写入的绝对路径字符串。换数据目录或换机器后，旧字符串可能指不到文件。`safe_file()` 要求解析后的路径仍在当前数据根目录之内。
- 外键在应用连接上是打开的。删除仍被引用的 `devices` 行会失败。现有后台没有删除设备的功能。
