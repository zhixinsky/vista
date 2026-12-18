# V2 后台、用户分析与 IPA 分发

本次改造位于 `server-v2`，iOS 配套源码位于 `ios`。未替换旧 Python 服务，也没有发布任何安装包或部署线上环境。

## 后台界面

- 分组导航、图标、折叠提示、账号菜单、浅色 / 深色主题。
- 统一页面标题、工具栏、按钮、状态标签、表格、空态、错误提示、弹窗和抽屉。
- 弹窗支持 Escape、Tab 焦点约束、关闭后焦点恢复；表单修改后点击遮罩关闭会提示放弃修改。
- 图库支持选中数量、当前结果全选、清空、批量执行状态、保留失败项、统一删除确认和上传批次重试。
- 图库视图与用户分析筛选保留；详情返回后可以继续原有查询。
- 诊断分区展示加载错误，报告在抽屉打开。

## 用户分析口径

入口：`/users`，接口：`GET /api/admin/analytics/users`。

- 时间选项：今天、近 7 / 30 / 90 天、全部；按上海自然日计算。
- 设备范围：最近活跃时间在范围内，排除 `carvista-library`。
- 机型、系统和 App 分布：使用设备最近上报的信息；统计完整匹配数据，不受列表每页 20 条限制。
- 操作结果：所选设备在时间范围内的扫描、替换或恢复事件。**不是按每次操作发生时的系统版本重新分组**。
- 成功率：成功 /（成功 + 失败）；未知单独展示。无有效事件时显示 `—`。
- “最近操作”是该设备最新一条对应类型事件，不再把“曾经成功”当作当前状态。
- 作品数、历史失败数为累计值；趋势按事件发生日统计。
- 点击分布分类可筛选明细；所有汇总和分页查询在一个数据库事务中读取。

参数：`days=0|1|7|30|90`、`operation=apply_result|scan_result|restore_result`、`q`、`machine`、`system`、`app`、`status`、`page`。

### 系统 Build 与 Beta 标签

iOS 注册增加 `ios_build`、`app_build` 和 `api_version`。系统 Build 通过 `kern.osversion` 获取；事件 payload 同时保留 Build，便于排查历史记录。

后台“系统设置 → 系统版本识别”维护 `Build → 系统版本 / 阶段 / 序号`，例如某个**已核实**的 Build 可映射为 `27.3 Beta 2`。支持 Beta、RC 和正式版。不附带未经核实的版本映射；未匹配时显示“阶段未知”。

历史设备有 Build 时，新增映射后会立即显示对应名称；没有 Build 的设备需使用配套客户端再次启动上报。不会根据 `27.3` 推测 Beta 序号。

## IPA 发布流程

1. 打开 `/releases`，上传不超过 512 MiB 的 IPA，填写渠道、更新说明和最低支持 Build。
2. 后台流式保存并计算 SHA-256，从 XML / 二进制 `Info.plist` 读取版本、Build、Bundle ID、最低系统版本，检查主应用可执行文件存在。
3. 默认只接收 `local.carvista`，可通过 `CARVISTA_BUNDLE_ID` 配置；自定义时需同步修改 iOS 的 `CarVistaUpdateBundleID`。版本 Build 采用最多三段的数字格式，同一 Bundle ID / Build / 渠道不允许重复。
4. 上传后保存为草稿。草稿及下架版本可编辑说明和最低支持 Build。
5. 发布时重新检查文件大小和 SHA-256。公开下载和更新检查仅包含已发布版本。
6. 下架立即停止新的公开下载请求，并停止推荐该版本；管理员仍可下载。

读取元数据不代表验证了 Apple 签名、描述文件或安装兼容性。IPA 需要通过实际使用的签名 / 安装流程进行设备测试。

“最低支持 Build = 0”表示不强制提示升级；客户端低于该阈值时收到 `required: true`，前提是存在系统兼容且 Build 更新的已发布版本。阈值不得高于当前包的 Build。后台不会因为一次更新检查失败阻断本地壁纸功能。

“公开下载请求”记录请求次数，不能等同于下载完成数或安装数。版本覆盖率在用户分析的 App 版本分布中查看。

### API

| 方法与路径 | 行为 |
| --- | --- |
| `GET /api/admin/releases` | 管理员查看版本 |
| `POST /api/admin/releases` | 管理员上传 multipart；字段 `file`、`notes`、`channel`、`min_build` |
| `PATCH /api/admin/releases/:id` | 发布 / 下架，或修改未发布版本的说明和阈值 |
| `GET /api/admin/releases/:id/download` | 管理员下载任意状态的包 |
| `GET /api/app/updates` | 公开更新检查 |
| `GET /api/app/releases/:id/download` | 下载已发布 IPA |
| `GET /api/admin/system-versions` | 查看系统 Build 映射 |
| `PUT /api/admin/system-versions` | 保存映射；字段 `build`、`version`、`stage`、`sequence` |

管理写操作沿用签名 Session 和 CSRF 校验。更新参数：`build`、`ios`、`bundle_id`、`channel=stable|beta`。稳定渠道只推荐稳定版，测试渠道接受稳定版和测试版；按 Build 数值比较，不按字符串排序。只返回最低系统满足且后台协议为 V2 的更新。

## iOS 配套

- 源码版本调整为 `0.9.0 (16)`。
- 设置页增加“检查 App 更新”；启动 / 返回前台自动检查，同一运行周期内自动检查间隔至少一小时。
- 可选测试版渠道、更新说明、IPA 下载入口、SHA-256 查看、失败重试。
- 下载在浏览器打开，不实现自动安装或静默安装。
- 通过 `CarVistaUpdateBundleID` 指定稳定的分发标识，避免重签改变应用 Bundle ID 后无法匹配版本。
- `CarVistaBackendAPIVersion = 2` 写入构建信息，现有 GitHub Actions 打包步骤校验这两个字段。
- 保留 V2 后台实现的 `/v1` 兼容接口供图库、遥测和分享使用；新更新功能使用 `/api/app`。
- 默认服务域名沿用 `ServiceGate`。切换线上 V2 时，应同时路由 `/v1/*` 和 `/api/*` 至 V2 API。

当前 Windows 环境没有 Xcode，未生成或验证新的可安装 IPA。仓库已有的 `build/CarCanvas-MobileHouseArrest.ipa` 为不同 Bundle ID 的旧包，只做了解析读取验证，没有上传发布。

## 数据与部署

新增表由 V2 启动时以 `CREATE TABLE IF NOT EXISTS` 建立：

- `v2_device_profiles`：设备 Build 与客户端协议。
- `v2_system_versions`：已核实的系统版本映射。
- `v2_app_releases`：IPA 元数据、发布状态与下载计数。

不更改原有表结构，不执行 `prisma migrate` / `db push`。安装包保存为 `CARVISTA_DATA/app-releases/<uuid>.ipa`。

Docker Compose 现在使用独立、可写的 V2 数据目录，默认是仓库根目录的 `data-v2`；原有 `data` 不会自动改为可写。

首次准备：暂停源服务的写入，使图片和数据库快照一致，然后在仓库根目录执行：

```powershell
python server-v2/scripts/prepare-v2-data.py data data-v2
```

脚本拒绝覆盖非空目录，通过 SQLite backup 复制数据库并检查完整性，同时复制媒体文件；不删除或移动源文件。自定义目录通过 `CARVISTA_V2_DATA_DIR` 传给 Compose。

首次部署可将 `server-v2/.env.example` 复制为 `server-v2/.env`。启动前在 `server-v2/.env` 设置管理员凭据、Session 密钥、`CARVISTA_PUBLIC_URL=https://carplayv2.dokor.cn`，必要时设置 `CARVISTA_BUNDLE_ID`。不要将测试凭据提交到仓库。

```powershell
cd server-v2
docker compose up -d --build
```

生产域名统一为 `https://carplayv2.dokor.cn`，`WEB_ORIGIN` 使用同一地址。DNS 指向部署服务器，外层反向代理为该域名配置有效 TLS 证书，并将整个站点转发至 `http://127.0.0.1:9787`，保留 Host 请求头；不要只转发到 API 的 8787 端口。APP 需重新构建并安装才能使用新的默认域名。本地开发时可单独设置 `WEB_ORIGIN=http://127.0.0.1:3000`。

Nginx 网关在本机 9787 端口统一转发后台和 API，IPA 请求直接流向 API，关闭请求缓冲。外层 HTTPS 反向代理也需要允许至少 513 MiB 请求体和足够长的上传超时。公开下载 URL 使用 `CARVISTA_PUBLIC_URL`；iOS 拒绝非 HTTPS 或不同服务主机的更新下载地址。

## 验证

```powershell
cd server-v2
pnpm typecheck
pnpm build
pnpm --filter @carvista/api test
```

专项测试覆盖：草稿下载隔离、Session / CSRF、渠道和最低系统筛选、数字 Build 比较、最低支持版本策略、发布下架、下载响应、重复版本、损坏文件、错误 Bundle ID、发布校验、二进制 plist、草稿编辑、全量聚合、分页、Beta 映射、未知成功率、最近操作状态和旧注册协议兼容。

已进行本地 HTTP 路由 / API 联通检查。按用户选择，本轮未进行 Playwright 浏览器视觉与操作实测；iOS 真机编译、签名安装及 Docker 实际部署亦未验证。

本轮验证结果：工作区类型检查通过，Web / API 生产构建通过，22 项 API 测试全部通过；本地 9 条页面与 API HTTP 检查通过；独立数据复制、媒体保留、源数据不变和拒绝覆盖检查通过。
