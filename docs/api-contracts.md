# CarVista `/v1` API 契约

对照来源：`server/app/main.py` 与 iOS 调用方。错误正文除另行说明外，均为 FastAPI 默认形式 `{"detail": "<message>"}`。缺必填表单字段时，FastAPI 返回 422，`detail` 为校验错误数组。iOS 当前请求都带齐了字段，兼容测试仍需锁住 422 与手写 400 的差别。

成功 JSON 由 Starlette `JSONResponse` 输出：UTF-8、紧凑分隔符。目录接口自己用 `json.dumps(..., ensure_ascii=False, separators=(",", ":"))` 生成字节，并以此计算 ETag。中文不能被转成 `\uXXXX`，否则现有 ETag 对不上。

媒体 URL 的主机名规则见架构审计里的 `public_base()`。

## 通用约定

- 设备头：`Authorization: Bearer <token>`。大小写不敏感的 `Bearer ` 前缀。Token 只以 SHA-256 十六进制哈希入库。
- 时间：写入数据库的是 UTC `YYYY-MM-DDTHH:MM:SSZ`。解析接受末尾 `Z` 或带偏移的 ISO8601。
- ID：创建作品、事件、共享、设备时，把传入 UUID 规范成小写。共享相关的路径参数不做这步转换。iOS `UUID.uuidString` 是大写。创建时服务端会改成小写再入库；之后 App 用服务端返回的 `id` 发点赞。直接用本地大写 UUID 访问 `/v1/shares/{id}/metadata` 会查不到行。这是现有行为，迁移时必须原样保留，或在改动前单独确认。
- 文本裁剪：`clip()` 先 `strip` 再按字符截断。版本与机型字段 40，标题与作者 60，共享描述与报告摘要 200，作品 `source`/`mode` 20，`source_asset_id` 40。
- 限流触发时状态码 429，正文为对应中文 `detail`。限额见架构审计。

## GET /v1/health

无鉴权。200 `{"ok": true}`。

## POST /v1/devices

无鉴权。`Content-Type: application/json`。

请求字段（iOS 都会发）：

| 字段 | 规则 |
| --- | --- |
| `install_id` | 必须是 UUID，否则 400 `install_id 无效` |
| `app_version` | 可选，截断 40 |
| `ios_version` | 可选，截断 40 |
| `device_model` | 可选，截断 40 |
| `device_machine` | 可选，截断 40 |

200 `{"device_token": "<urlsafe>"}`。不返回内部名、设备 ID、install_id。

副作用：已有 `install_id` 时更新哈希与资料、`last_seen`，保留原 `id` 与 `internal_name`，旧 Token 失效。没有则插入新行，`first_seen` 与 `last_seen` 相同，内部名为 `cv-` 加 8 位字母数字（去掉 `l`、`o`、`0`、`1`）。限流 429 `登记过于频繁`。

## GET /v1/gallery/categories

无鉴权。200：

```json
{"items":[{"id":"stock","title":"默认壁纸","kind":"stock","hidden":0,"published":1}]}
```

只返回 `published = 1` 且 `parent_id IS NULL` 的行，按 `sort_order, id`。`hidden`、`published` 是整数 0/1，不是布尔值。iOS `GalleryCategory` 按这个形状解码，并要求 `id` 不重复，否则整份列表丢弃。响应头 `Cache-Control: no-store`。

内置种子行的 `id` / `kind`：`stock/stock`、`share/share`、`bing/bing`、`commons/commons`、`buick_gallery/buick`、`test/test`（`hidden=1`）。管理员新建的顶层分类 `kind=catalog`。一旦某分类下创建了系列，父级 `kind` 会被改成 `series`。

## GET /v1/gallery/categories/{category_id}/groups

无鉴权。父级必须已发布且没有 `parent_id`，否则 404 `{"detail":"Not Found"}`。

200 `{"items":[...]}`，`Cache-Control: no-store`。每项：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `id` | string | 系列分类 ID；末尾「未分组」项的 ID 等于父级 ID |
| `title` | string | 系列标题；松散资产的标题固定为 `未分组` |
| `hidden` | int | 未分组恒为 0 |
| `count` | int | 该 collection 里 `published = 1` 的资产数 |
| `preview_url` | string | 第一张已发布资产的预览地址；没有则为 `""` |

只统计直接挂在父级 `collection` 上、且已发布的资产时，才追加「未分组」。子系列本身也必须 `published = 1`。

## GET /v1/gallery/categories/{category_id}/pairs

无鉴权。用于「全图壁纸」等需要浅色/深色成对展示的分类。分类必须已发布、`kind` 属于 `catalog`、`buick`、`test`、`stock`、`series`，且父级链全部已发布，否则 404。`Cache-Control: no-store`。

200 `{"items":[...]}`，每项：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `id` | string | 分组 ID |
| `title` | string | 分组名称 |
| `light` | object? | 浅色槽位的资产，未上传时字段缺省 |
| `dark` | object? | 深色槽位的资产，未上传时字段缺省 |

槽位资产对象与 `/v1/catalog/{collection}` 的 item 相同：`id`、`title`、`width`、`height`、`preview_url`、`original_url`、`updated_at`。只返回 `hidden = 0` 的分组与 `published = 1` 的槽位资产，排序为分组 `sort_order, created_at`。分组与槽位存放在 `v2_gallery_pairs`、`v2_gallery_pair_slots`，由后台 `/api/admin/pairs*` 维护。

## GET /v1/catalog/{collection}

无鉴权。路径别名：`buick` 与 `buick_gallery` 都读 collection `buick_gallery`。其他路径按原字符串当 collection。

除 `builtin` 外，collection 必须是一条已发布分类，且 `kind` 属于 `catalog`、`buick`、`test`、`stock`、`series`。否则 404。因此 `share`、`bing`、`commons` 作为目录路径会 404。`builtin` 不查分类表；现有启动种子会把 builtin 资产挪走，所以这个目录经常是空列表，但仍然 200。

200 正文（紧凑 JSON）：

```json
{"revision":"<最后一项的 updated_at，空列表为 \"\">","items":[{"id":"","title":"","width":0,"height":0,"preview_url":"","original_url":"","updated_at":""}]}
```

只含 `published = 1`，排序 `sort_order, created_at`。宽高为空时输出 0。响应头 `ETag: "<sha256 hex>"`，哈希覆盖上述紧凑字节。请求头 `If-None-Match` 与该值完全相等时返回 304，无正文，仍带 ETag。iOS 当前拉目录时不发送 `If-None-Match`，但测试锁定了 304，必须保留。

iOS 只解码 `items` 里的 `id,title,width,height,preview_url,original_url,updated_at`。`revision` 必须继续出现，避免把目录响应当成另一份结构。

## GET /v1/media/{asset_id}/{kind}

无鉴权。`kind` 只能是 `preview` 或 `original`，否则 404。资产必须 `published = 1`，且路径经 `safe_file` 落在数据目录内，否则 404。

`preview` 固定 `image/jpeg`。`original` 在后缀为 `.jpg`/`.jpeg` 时为 `image/jpeg`，否则 `image/png`（含无后缀）。这与共享媒体「非 png 即 jpeg」的判断不同，迁移时不要合成一个函数后悄悄改 Content-Type。

## POST /v1/events

需要设备 Token。JSON：`{"events":[ ... ]}`。`events` 不是数组，或长度大于 50：400 `events 无效`。空数组合法，返回空的 accepted/rejected。限流 429 `上报过于频繁`。

单条接受条件：

- `id` 为 UUID（入库为小写）
- `type` 属于：`launch`、`catalog_shown`、`pick_catalog`、`import_source`、`save_wallpaper`、`scan_result`、`apply_result`、`restore_result`
- `at` 可解析为时间
- `payload` 缺省或非对象时按 `{}`；序列化后不超过 8000 字符
- `ok` 缺省或 JSON null 时库存 NULL；`true/false` 存 1/0
- 可选 `app_version`、`ios_version`，各截断 40

非法条目：能解析出 `id` 字符串时放入 `rejected`，否则跳过。合法条目 `INSERT OR IGNORE`，重复 ID 仍算 `accepted`。200：`{"accepted":["..."],"rejected":["..."]}`。并更新该设备 `last_seen`。

iOS 在 401 时清掉 Keychain 里的 Token 并重新登记。2xx 时从本地队列删除 accepted 与 rejected 的并集。

## POST /v1/reports

需要设备 Token。原始 JSON 对象，最大 1_000_000 字节。空正文或更大：400 `诊断报告过大或为空`。非法 JSON 或非对象：400 `诊断报告无效`。限流 429 `诊断报告过于频繁`。

200 `{"id":"<新 uuid>"}`。不回显内部名。文件写入 `reports/<id>.json`（缩进 2、UTF-8）。摘要优先取 `network.summary`，再拼 `message` 或 `lastApply` 或 `lastScan`，总长 200。列 `app_version` 来自 JSON 字段 `appVersion`，`ios_version` 来自 `system`。更新 `last_seen`。

## POST /v1/works

需要设备 Token。`multipart/form-data`。限流 429 `作品上报过于频繁`。

| 字段 | 规则 |
| --- | --- |
| `id` | UUID，否则 400 `作品信息不完整` |
| `created_at` | 可解析时间，否则同样 400 |
| `source` | 可选，截断 20 |
| `source_asset_id` | 可选，截断 40，空则 NULL |
| `width`,`height` | 整数，0–20000，否则 400 `尺寸无效` |
| `mode` | 可选，截断 20 |
| `preview` | 必填文件。空、超过 2MB、或 Pillow 无法校验：400 `预览图无效` |
| `original` | 可选。有文件名时必须通过原图校验 |

已存在相同作品 ID：200 `{"ok": true, "duplicate": true}`，不再写文件。否则 200 `{"ok": true}`。

预览原样写入 `works/<device_id>/<work_id>.jpg`（不重新编码）。原图写入 `works/<device_id>/<work_id>-original.jpg` 或 `.png`。

## GET /v1/shares

设备 Token 可选。无效 Token 不当成错误。200 `{"items":[...]}`，最多 100 条，`published = 1`，排序 `likes DESC, created_at DESC`。

| 字段 | 说明 |
| --- | --- |
| `id,title` | 字符串 |
| `description` | 字符串，空时 `""`。iOS 解码键为 `description`，映射到 `intro` |
| `author` | 字符串，空时 `""`。iOS 字段可选 |
| `width,height` | 整数，空时 0 |
| `likes` | 整数，`max(0, likes_offset + share_likes 行数)` |
| `liked` | 布尔。无设备或该设备未点赞时为 false |
| `preview_url,original_url` | `{base}/v1/shares/{id}/preview` 与 `.../original` |
| `created_at` | UTC `Z` 字符串。iOS 解码时忽略该字段 |

响应里不应出现 `cv-` 内部名。测试锁定了这一点。

## POST /v1/shares

需要设备 Token。`multipart/form-data`。限流 429 `共享过于频繁`。

| 字段 | 规则 |
| --- | --- |
| `id` | UUID，否则 400 `共享信息不完整` |
| `title` | 截断 60，空则用 `精选壁纸` |
| `description` | 截断 200 |
| `author` | 截断 60。iOS 会自己先截到 60 和 200 |
| `width,height` | 必须 1–20000，否则 400 `尺寸无效` |
| `preview` | 必填，规则同作品预览 |
| `original` | 必填，JPEG/PNG，最大 40MB，最大 8000 万像素 |

同一 ID 已存在且属于当前设备：200 `{"ok": true, "duplicate": true}`，不覆盖文件。属于其他设备：403 `只能编辑自己共享的壁纸`。成功：200 `{"ok": true}`。预览写入 `shares/<id>/preview.jpg`，原图写入 `shares/<id>/original.jpg` 或 `.png`。新行使用表默认值：`published = 1`，`likes_offset = 0`。`created_at` 为服务器当前 UTC，不用客户端时间。

## GET /v1/shares/{share_id}/metadata

需要设备 Token。404 `精选壁纸不存在`。不是上传者：403 `只能编辑自己共享的壁纸`。这里不检查 `published`。200：`{"title":"","description":"","author":""}`。

## PATCH /v1/shares/{share_id}/metadata

需要设备 Token。`application/x-www-form-urlencoded`，字段 `title`、`description`、`author`。iOS 用 URLComponents 的 query 百分号编码作为正文。`title` 去掉空白后为空：400 `请输入壁纸名称`。权限与 404 文案同 GET。成功 200 `{"ok": true}`，更新这三列，不改 `published`、点赞和文件。

## POST /v1/shares/{share_id}/like

需要设备 Token。无正文。限流 429 `点赞过于频繁`。共享必须存在且 `published = 1`，否则 404，无自定义文案。

切换当前设备的 `share_likes` 行。200：`{"likes": <int>, "liked": <bool>}`。`likes` 用切换前读到的 `likes_offset` 加上切换后的行数，再与 0 取最大。`liked` 为切换后的状态。

## GET /v1/shares/{share_id}/{kind}

无鉴权。`kind` 为 `preview` 或 `original`，且 `published = 1`，否则 404。Content-Type：后缀 `.png` 为 `image/png`，其余 `image/jpeg`。

## 管理员 HTTP 行为（不是 `/v1`，迁移后台时要覆盖同等副作用）

这些接口返回 HTML 或 303，除批量上传外不是 JSON。新后台应做成 `/api/admin/*`，同时保留这些副作用。未登录页面为 303 到 `/admin/login`。CSRF 失败为 403。

| 方法与路径 | 行为 |
| --- | --- |
| POST `/admin/login` | 表单 `username,password,csrf`。成功 303 `/admin`。失败 303 回登录页。限流文案在查询参数 `msg` |
| POST `/admin/logout` | 清会话，303 `/admin/login` |
| POST `/admin/assets` | 单张上传。校验失败时 303 回图库并带 `msg`，不是 400 |
| POST `/admin/assets/batch` | JSON `{"added","skipped","failed"}`。超过 40 张为 400。同 collection 内 SHA-256 相同则 skipped。`mode=folders` 时用相对路径倒数第二段创建系列 |
| POST `/admin/assets/{id}` | 改标题与发布开关 |
| POST `/admin/assets/{id}/edit` | 改标题，可选替换文件 |
| POST `/admin/assets/{id}/replace` | 只替换文件 |
| POST `/admin/assets/{id}/move` | `direction=up\|down`，与相邻 `sort_order` 互换 |
| POST `/admin/assets/{id}/delete` | 删行并删 `media/<id>/` |
| POST `/admin/categories` | 新建顶层分类并 303 到该分类图库 |
| POST `/admin/categories/{id}` | 改标题、顺序、隐藏、上下架。隐藏与发布只能是 `"0"` 或 `"1"` |
| POST `/admin/categories/{id}/delete` | 仅系列（有 `parent_id`）。删除分类行、资产行和文件 |
| POST `/admin/shares/{id}/publish` | `published=on` 为上架，其他值为下架 |
| POST `/admin/shares/{id}/edit` | 改标题、描述，并把展示点赞数写成 `likes_offset = 目标值 - 真实点赞行数` |
| POST `/admin/shares/{id}/likes` | 只改点赞基数。范围 0–1000000000 |
| POST `/admin/shares/{id}/title` | 只改标题 |
| POST `/admin/shares/{id}/delete` | 删点赞行、共享行和文件；空目录会 `rmdir` |
| GET `/admin/failures` | 303 `/admin/diagnostics` |

批量上传把非 `.jpg/.jpeg/.png` 计为 failed，不中断整批。单张上传的发布开关是 HTML checkbox：字段缺失即未发布。批量上传的新资产固定 `published = 1`。

## 客户端不依赖、但测试锁定的状态

- 重新登记后，旧 Bearer 调用 `/v1/events` 为 401。
- 目录 ETag 命中为 304。
- 未发布共享的原图与点赞为 404，列表为空。
- 后台把点赞数设成 N 后，列表 `likes` 为 N；其他用户再点赞变成 N+1。取消点赞减 1。基数可以是负数，对外用 `max(0, ...)`。
- 用户列表的应用状态：有成功的 `apply_result` 为「成功」，否则有任意 `apply_result` 为「失败」，否则「未尝试」。有成功记录后不再显示「失败」。
