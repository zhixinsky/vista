# CarVista 服务架构审计

审计范围：`server/` 现有 Python 服务，以及 iOS 客户端里实际调用这些接口的代码（`ios/Sources/ServiceClient.swift`、`GalleryCategory.swift`、`CatalogLibrary.swift`、`SharedGalleryView.swift`）。本阶段不修改业务代码。

源码许可头为 `GPL-3.0-or-later`。

## 1. 运行形态

单进程 FastAPI 应用，由 Uvicorn 监听 `0.0.0.0:8787`。

- 入口：`server/app/main.py` 的 `create_app()`。模块导入时会调用一次；环境变量缺失时捕获 `RuntimeError`，导出一个空的 `FastAPI()`，容器能启动但没有路由。
- 进程启动（lifespan）再次执行 `init_db()`、`seed_wallpapers()`、`prune()`。
- 管理后台每次打开概览页 `/admin` 也会再执行一次 `prune()`。
- OpenAPI、Swagger、ReDoc 全部关闭（`docs_url=None`）。
- 静态文件挂在 `/static`，目前只有 `server/app/static/app-icon.png`。
- 模板在 `server/app/templates/`，Jinja2。
- 反向代理头：`ProxyHeadersMiddleware(trusted_hosts="*")`，信任任意来源的 `X-Forwarded-*`。
- 管理会话：Starlette `SessionMiddleware`，cookie 名默认 `session`，`https_only=False`，`same_site=lax`，未设置 `max_age`（浏览器会话 cookie）。签名密钥来自 `CARVISTA_SESSION_SECRET`。

Docker：`server/Dockerfile` 基于 `python:3.12-slim`，把壁纸种子拷进镜像 `/seed/wallpapers`，并设置 `CARVISTA_DATA=/data`、`CARVISTA_SEED=/seed/wallpapers`。`server/docker-compose.yml` 只发布 `127.0.0.1:8787:8787`，数据卷为 `${CARVISTA_DATA_DIR:-./data}:/data`。外网地址由群晖反代到 `CARVISTA_PUBLIC_URL`（示例为 `https://carplayv2.dokor.cn`）。

依赖（`server/requirements.txt`）：FastAPI 0.115.6、Uvicorn 0.34.0、python-multipart 0.0.20、Jinja2 3.1.5、Pillow 11.1.0、itsdangerous 2.2.0。测试额外使用 pytest 8.3.4 与 httpx 0.28.1。

## 2. 代码分层

当前没有控制器 / Service / Repository 分层。`main.py` 同时负责路由、校验、SQL、文件写入和 HTML 渲染。数据访问集中在 `db.py` 的 `connect()` / `init_db()` / `prune()`。图片校验与预览生成在 `images.py`。首次导入内置壁纸在 `seed.py`。

业务可以按计划拆成这些模块，边界如下：

| 模块 | 现有职责 |
| --- | --- |
| Auth | 管理端账号密码（环境变量）+ CSRF + 签名 cookie；设备 Bearer Token 的 SHA-256 校验 |
| Devices | `POST /v1/devices`，内部名 `cv-` + 8 位，用户列表与详情 |
| Gallery / Categories | 分类树、`/v1/gallery/*`、`/v1/catalog/*`、后台分类与图库页 |
| Assets | 壁纸上传、替换、排序、发布、批量上传、媒体文件 |
| Works | 客户端作品上报与后台查看、下载 |
| Shares | 精选壁纸上传、点赞、元数据、后台编辑与上下架 |
| Events | 行为事件上报，失败聚合 |
| Reports | 诊断 JSON 上报与后台阅读 |
| Admin | 上述 HTML 页面。没有独立的「系统设置」页 |

## 3. 环境变量

| 变量 | 谁读取 | 作用 |
| --- | --- | --- |
| `CARVISTA_DATA` | `db.data_dir()`，Dockerfile 设为 `/data` | SQLite 与上传文件根目录。未设置时代码默认 `/data` |
| `CARVISTA_DATA_DIR` | 只出现在 compose 的卷插值 | 宿主机目录，不进入 Python |
| `CARVISTA_PUBLIC_URL` | `public_base()` | 手机下载图片时用的外网根地址，优先于请求 Host |
| `CARVISTA_SESSION_SECRET` | 启动必需 | 会话签名 |
| `CARVISTA_ADMIN_PASSWORD` | 启动必需 | 后台密码 |
| `CARVISTA_ADMIN_USER` | 登录，默认 `admin` | 后台用户名 |
| `CARVISTA_SEED` | `seed.seed_root()` | 种子目录。设为空字符串则跳过种子。未设置时用镜像内或仓库内 `seed/wallpapers`，再退回 `ios/BuiltinWallpapers` |

`http://` 且主机名包含 `dokor.cn` 的地址会被改写成 `https://`。请求 Host 是 `127.0.0.1`、`localhost` 或 `::1`，且没有配置 `CARVISTA_PUBLIC_URL` 时，媒体 URL 固定回落到 `https://carplayv2.dokor.cn`。

## 4. 鉴权

两套互不相通的身份：

1. 设备。`Authorization: Bearer <token>`。服务端只保存 `sha256(token UTF-8)` 的十六进制串，响应当中不返回 `internal_name`。同一 `install_id` 再次登记会换新 Token，旧 Token 立即 401。没有 Bearer 头，或哈希对不上，都是 401，FastAPI 默认正文 `{"detail":"Unauthorized"}`。`optional_device()` 在列表接口上吞掉 401，把无效 Token 当成未登录设备。
2. 管理员。会话键 `admin=True`。未登录访问后台页面时抛出 `HTTPException(303)`，响应头 `Location: /admin/login`。变更操作校验会话里的 CSRF，失败为 403，正文 `{"detail":"页面已过期，请刷新后重试"}`。登录失败不返回 401，而是 303 回登录页并带 `msg` 查询参数。账号比较使用 `hmac.compare_digest`。

限流是进程内存里的滑动窗口（`_HITS`），重启即清空，多进程之间不共享。当前镜像只起一个 Uvicorn 进程。

| 键 | 限额 |
| --- | --- |
| 登记 `register:<ip>` | 10 次 / 3600 秒 |
| 登录 `login:<ip>` | 5 次 / 600 秒 |
| 事件 `events:<device>` | 60 次 / 60 秒 |
| 诊断 `reports:<device>` | 12 次 / 3600 秒 |
| 作品 `works:<device>` | 30 次 / 3600 秒 |
| 共享 `shares:<device>` | 30 次 / 3600 秒 |
| 点赞 `likes:<device>` | 120 次 / 3600 秒 |

IP 取 `request.client.host`，没有单独解析 `X-Forwarded-For`。在群晖反代后面，这个地址通常是代理自己，而不是手机。

## 5. 时间与标识

- 库存时间是 UTC，格式 `%Y-%m-%dT%H:%M:%SZ`，没有小数秒。
- 后台展示转换成 `Asia/Shanghai`（固定 UTC+8），格式 `%Y-%m-%d %H:%M:%S`。iOS 上报使用带时区的 ISO8601（`Asia/Shanghai`），服务端 `parse_instant()` 能解析 `Z` 和 `+08:00`，再写成 UTC `Z`。
- 设备、作品、事件、共享、资产 ID 在写入前用 `uuid.UUID` 规范化，存成小写带连字符的字符串。
- 路径参数里的共享 ID（metadata、like、媒体）没有做这步规范化，按原字符串查库。
- 新分类 ID 为 `custom-` + 32 位 hex。系列 ID 为 `series-` + 12 位 hex。
- 内置图库设备：`install_id = carvista-library`，显示名「内置图库」。它不出现在用户列表里，其共享记录不参与 180 天清理。

## 6. 启动时的数据副作用

每次进程启动都会：

1. 建表并补列（见数据库报告）。已有行的 ID 不会被重建。
2. 把 `collection = builtin` 的资产挪进 `shares`（标题相同则跳过），然后删除原资产和 `media/<id>` 目录。
3. 按种子目录导入 stock、测试图库、Builtin0–8 共享图、以及在 `buick_gallery` 为空时导入别克图。`seeded_files` 用来避免重复导入 stock/test。
4. `prune(180)` 删除超过 180 天的作品、事件、诊断报告，以及非图库设备的共享，并删除对应文件。

新服务如果在生产库上重复执行第 2 步和第 4 步，会改写现有数据。Phase 3 必须把这两步从「每次启动必跑」里拆出去。

## 7. 现有后台页面

侧边栏来自 `base.html`，分类列表来自数据库，不是写死的菜单。

| 计划中的页面 | 现有入口 | 现状 |
| --- | --- | --- |
| 登录 | `/admin/login` | 有 |
| 数据概览 | `/admin` | 今日新设备、今日作品、今日失败、最近失败文案 Top 8。现有实现打开页面会触发 prune。新后台打开概览不再删除数据 |
| 壁纸图库 | `/admin/assets?collection=` | 有上传、发布、改名、替换、上下移动、删除、批量文件/文件夹上传（最多 40 张）。没有网格/列表切换、搜索、多选、拖拽队列、右侧抽屉 |
| 分类管理 | `/admin/categories` | 新增、改名、排序、隐藏、上下架。顶层分类没有删除接口。系列可删除，并连带删除该系列资产文件 |
| 精选分享 | `/admin/shares` | 列表按点赞数排序，可改标题、描述、点赞基数、上下架、删除、下载原图 |
| 用户设备 | `/admin/users`、`/admin/users/{id}` | 现有页只列最近 200 台。详情只有最近 50 个作品和 100 条事件，没有诊断报告和该用户上传的精选。新后台按下一节做成可分析的用户档案 |
| 用户作品 | `/admin/works` | 最近 120 条，可看预览和下载原图 |
| 诊断中心 | `/admin/diagnostics` | 失败事件聚合 + 诊断报告。`/admin/failures` 303 到这里 |
| 系统设置 | 无 | 新后台在这里提供手动数据清理。不在启动或打开页面时清理 |

`kind=bing` 与 `kind=commons` 的后台页只是说明文字：数据不在本服务，App 分别访问必应和 Wikimedia Commons。`kind=share` 的导航指向精选页，不指向资产表。

## 8. 用户档案（已确认要做）

新后台的「用户信息」按设备给出完整档案，供后续数据分析。图库占位设备 `carvista-library` 仍不进用户列表。`token_hash` 不出现在任何后台响应里。

列表要能翻页，不再截断在 200 台。每行除内部名、机型、系统、App 版本、首次出现、最近出现、替换结果外，还给出该设备的作品数、诊断报告数、精选上传数和失败事件数。点进一行看到四块数据，都按时间倒序并分页：

| 块 | 来源 | 分析时要看到的内容 |
| --- | --- | --- |
| 壁纸作品 | `works` | 预览、原图、宽高、模式、来源、来源资产、创建时间。现有详情只取 50 条 |
| 诊断报告 | `reports` 及 `/data/reports/<id>.json` | 摘要、App 版本、系统版本、字节数、创建时间、完整 JSON。现有用户页没有这块，只在诊断中心按全局列表展示 |
| 行为事件 | `events` | 类型、成败、时间、payload。可按类型和成败筛选。现有详情只取 100 条 |
| 精选与点赞 | `shares`、`share_likes` | 该设备上传的精选（含下架）和它点过的精选 |

替换结果沿用现有规则：有一次成功的 `apply_result` 记为成功，否则有任意 `apply_result` 记为失败，否则未尝试。详情页保留内部名，并显示 `install_id`，因为同一安装重复登记不会换设备行，这个值用来把多次上报归到同一个人。客户端 `/v1` 仍然不返回内部名和 `install_id`。

自动清理已确认停用。新服务启动、打开概览和定时任务都不调用 `prune()`。超过 180 天的作品、事件、诊断和普通用户精选会一直保留，直到管理员在「系统设置」里手动执行清理。

手动清理沿用现有删除范围：UTC 现在减去 180 天以前的 `works`、`events`、`reports`，以及设备不是 `carvista-library` 的 `shares`，并删除对应文件。图库设备的精选不删。执行前展示将删除的行数，管理员确认后才写入。清理只通过后台入口触发，不提供启动参数去自动打开它。

现有 Python 进程仍会在启动和打开 `/admin` 时清理。这份行为留在 `server/` 里，切换到新服务之前，线上 1.0 仍会删旧数据。

## 9. 与 Phase 2 脚手架直接相关的事实

- 客户端协议只使用 `/v1/*`。现有 `/admin/*` 是 HTML 表单，不是 JSON API。新后台应使用计划中的 `/api/admin/*`，不要复用这些 HTML 路径作为 JSON。
- 图库批量上传已经有 JSON 接口 `POST /admin/assets/batch`，但这是管理员会话接口，不是 `/v1`。
- 图片规则在 `images.py`：原图仅 JPEG/PNG，最大 40MB，最大 8000 万像素；预览图最大 2MB；服务端预览为最长边 960 的 JPEG，quality 80。文件必须落在数据目录内，`safe_file()` 拒绝目录穿越。
- 测试在 `server/tests/test_api.py`，用临时目录和 `CARVISTA_SEED=` 避免碰真实数据。兼容性测试应沿用这个隔离方式。
