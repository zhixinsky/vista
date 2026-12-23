# CarVista 创作者壁纸技术方案

> 状态：三期均已实现——第一期（投稿/审核/免费上架/下载应用上报）、第二期（付费闭环：作者定价、车机扫码购买、权益发放、后台退款与分成结算）、第三期（车机作品分享：来源记录、后台授权开关与分享审核）
> 范围：iOS / H5 投稿、后台审核、车机在线壁纸免费与付费、订单与权益、下载/应用统计、作者收益与分成、车机作品分享
> 依据：现有 `server-v2`（NestJS + Prisma/raw SQL + Next.js 后台）、`ios`（SwiftUI）、`android`（车机 APK）实现

---

## 0. 结论摘要

1. **不另起一套壁纸库**：审核通过的作品复制进现有 `v2_car_package_library`，复用现有列表、预览图、ZIP 下载、车机 `ThemePackages` 安装链路，只给包库补 `access`（免费/会员/付费）、`price_fen`、`author_id`、`work_id` 等字段。
2. **作者与车机分离**：作者用手机号短信验证 + 独立作者会话（作者 ID 不随手机号换绑变化）；车机继续用现有 `v2_car_sync_cars` + 设备密钥签名，买家免登录。
3. **支付复用微信 Native**：把现有会员支付的配置、签名、验签、解密抽成公共 `wechat-pay`，新增创作者订单与独立回调地址；订单保存售价与分成比例快照，客户端只传作品 ID，不传金额。
4. **下载成功与开始传输分离**：服务端签发一次性传输记录（transfer），车机完整收包并校验 SHA-256 后单独上报「下载成功」，安装完成后再上报「应用成功」；重复上报按传输记录/上报 ID 幂等。
5. **统计分两套口径**：所选日期内的订单、下载、应用按北京时间区间统计；「有效已购车机」「已购未下载」按当前权益状态统计，界面明确分区，避免互相相减。
6. **按 PRD 分三期**：先投稿/审核/免费发布/事件打点，再付费闭环，最后开放车机作品分享；每期都能单独验收、单独发版。

---

## 1. 现状与复用点

| 能力 | 现有实现 | 本方案复用方式 |
| --- | --- | --- |
| 车机身份 | `v2_car_sync_cars`、`v2_car_membership_device_keys`、`v1/car-membership-key.service.ts` | 订单、权益、传输记录全部绑定 `car`；敏感操作继续用设备密钥挑战签名 |
| 车机壁纸包库 | `v1/car-package-library.service.ts`、`v2_car_package_library` | 审核通过后写入同一张表和同一套目录，复用预览生成、上架、置顶、删除 |
| 包预览 | `packagePreviews()`、`kzb-preview.ts`、`buick-screen-mask.ts` | 作者只上传 ZIP 和可选封面；服务端沿用现有深浅缩略图 + 车机形状大图生成逻辑 |
| 在线壁纸列表 | `GET /v1/car-wallpaper/packages?screen=` | 扩展返回 `access / price_fen / author / car_models`，车机端增加筛选与价格标识 |
| 车机应用包 | `POST /v1/car-wallpaper/packages/:id/apply` + `ThemePackages.unpack()` | 新增创作者传输链路；免费/会员包保持原链路，避免影响老客户端 |
| 微信 Native 支付 | `v1/car-wallpaper-wechat.service.ts`、`car-wallpaper-wechat.controller.ts` | 抽取公共支付客户端，新增创作者订单服务与回调；会员支付行为保持不变 |
| 会员与额度 | `v2_car_wallpaper_memberships`、`v2_car_wallpaper_downloads` | 免费作品沿用每日免费额度；会员作品沿用会员额度；付费购买作品不占额度 |
| 后台框架 | `apps/web/components/shell.tsx`、`ui.tsx`、`lib/api.ts` | 新增「创作者壁纸」导航组与 5 个页面，沿用 Panel/Drawer/Pager/Badge/Toast/Confirm |
| 公开 H5 | `apps/web/app/car-wallpaper/upload` | 新增创作者 H5 页面，仍走同源 `/v1/creator/*` 接口 |
| iOS 车机成品 | `ServiceClient.createCarWallpaperJob`、`CarWallpaperStudioView` | 「发布 iOS 自制壁纸」直接把已就绪的 job 转成投稿，不重复上传图片 |
| 车机端 | `WallpaperStudio.java`、`CarVistaTransfer.java`、`ThemePackages.java` | 增加筛选、价格/作者展示、购买二维码、权益恢复、下载/应用上报 |

---

## 2. 总体架构与端到端流程

### 2.1 投稿与审核

```
iOS / H5
  │  1. 手机号 + 短信验证码 → 作者会话（作者 ID）
  │  2. 上传 ZIP + 封面 + 标题/简介/车系/发布方式/原创声明
  ▼
API /v1/creator/works
  │  校验 ZIP（主题 ID、主题目录、KZB、大小、路径穿越）
  │  校验价格（免费=0；付费=100~10000 分）
  │  落盘：$CARVISTA_DATA/creator-work/<workId>/<revisionId>/
  ▼
状态 pending ──后台审核──► approved（复制进 v2_car_package_library，published=1）
                    │
                    └──► rejected（记录驳回原因，作者可修改后重新提交）
```

### 2.2 车机购买

```
车机详情页
  │ GET /v1/creator/works/:id/access
  │   → 免费 / 未购买 / 已购买
  │ POST /v1/creator/works/:id/orders（作品 ID + 设备签名）
  ▼
服务端读取作品当前售价，保存订单快照（work/car/price/share_bps）
  │ 调用微信 Native 下单，返回 code_url
  ▼
车机展示二维码并轮询 /v1/creator/orders/:id/status
  │ 微信回调 /v1/creator/wechat/notify
  ▼
事务：订单置 paid → 发放 entitlement → 写收益账本（销售）
  │ 重复回调只允许成功一次
  ▼
车机按钮变为「已购买 · 可应用」
```

### 2.3 下载与应用上报

```
车机点击「应用壁纸」或「下载」
  │ POST /v1/creator/works/:id/transfers
  │   付费作品校验有效 entitlement；免费作品校验免费额度
  ▼
返回 transfer_id + 传输 token + 包大小/SHA-256
  │ GET /v1/creator/transfers/:id/package（传输 token）
  ▼
服务端记录 started_at，流式发送 ZIP
  │ 车机完整接收、校验字节数与 SHA-256
  │ POST /v1/creator/transfers/:id/downloaded
  ▼
下载成功记录（一次传输只记一次）
  │ 安装（ThemePackages.unpack）成功后
  │ POST /v1/creator/works/:id/applied
  ▼
应用成功记录（每次成功应用记一次；本地缓存重复应用也计数）
```

> 关键原则：服务端「开始发流」不等于下载成功；只有车机校验通过并上报后才计入下载成功。

---

## 3. 数据模型

数据库仍采用现有方式：在 `apps/api/src/extensions/extensions.module.ts` 中 `CREATE TABLE IF NOT EXISTS`，并用 `PRAGMA table_info` 做增量列。**不执行 prisma migrate/db push**。

### 3.1 现有表扩展

```sql
-- 包库增加访问类型、售价、作者、车型
ALTER TABLE v2_car_package_library ADD COLUMN access TEXT NOT NULL DEFAULT 'free'
  CHECK(access IN ('free', 'member', 'paid'));
ALTER TABLE v2_car_package_library ADD COLUMN price_fen INTEGER NOT NULL DEFAULT 0;
ALTER TABLE v2_car_package_library ADD COLUMN author_id TEXT;
ALTER TABLE v2_car_package_library ADD COLUMN work_id TEXT;
ALTER TABLE v2_car_package_library ADD COLUMN car_models TEXT NOT NULL DEFAULT '[]';
```

- `access = free`：平台免费 + 作者免费分享，走免费额度。
- `access = member`：平台会员作品，走现有会员权益与会员额度。
- `access = paid`：作者定价作品，**会员不自动解锁**，按套购买。
- 保留 `paid` 列并保持同步（`paid = access != 'free'`），用于兼容老 APK 的字段解码；老 APK 对 `paid` 作品仍会显示「会员」标识，但服务端在应用时会拒绝，引导升级。
- 首次升级用一次性标记回填，避免每次启动把后台手工改成免费的包又改回会员：

```sql
CREATE TABLE IF NOT EXISTS v2_creator_schema_meta (
  key TEXT PRIMARY KEY, value TEXT NOT NULL
);
-- key='access_backfill_v1' 不存在时执行：
UPDATE v2_car_package_library
SET access = CASE WHEN paid = 1 THEN 'member' ELSE 'free' END;
INSERT INTO v2_creator_schema_meta(key, value) VALUES ('access_backfill_v1', '1');
```

### 3.2 新增表

#### 作者、会话、短信

```sql
CREATE TABLE IF NOT EXISTS v2_creator_authors (
  id TEXT PRIMARY KEY,                     -- 独立作者 ID，不随手机号变化
  phone TEXT NOT NULL UNIQUE,              -- 11 位手机号，仅后台可见
  nickname TEXT NOT NULL,                  -- 公开昵称
  status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active', 'banned')),
  verified_at INTEGER,
  banned_reason TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS v2_creator_sessions (
  token_hash TEXT PRIMARY KEY,             -- 只存 SHA-256
  author_id TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL,
  ip TEXT
);
CREATE INDEX IF NOT EXISTS v2_creator_sessions_author
  ON v2_creator_sessions(author_id, expires_at);

CREATE TABLE IF NOT EXISTS v2_creator_sms_codes (
  phone TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL,                 -- HMAC(sessionSecret, phone + code)
  purpose TEXT NOT NULL CHECK(purpose IN ('login', 'rebind')),
  attempts INTEGER NOT NULL DEFAULT 0,
  sent_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  request_ip TEXT,
  provider_id TEXT
);

CREATE TABLE IF NOT EXISTS v2_creator_phone_changes (
  id TEXT PRIMARY KEY,
  author_id TEXT NOT NULL,
  old_phone TEXT,
  new_phone TEXT NOT NULL,
  verified_at INTEGER NOT NULL,
  ip TEXT
);
```

#### 作品与版本

```sql
CREATE TABLE IF NOT EXISTS v2_creator_works (
  id TEXT PRIMARY KEY,
  author_id TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  screen TEXT NOT NULL CHECK(screen IN ('buick', 'cadillac')),
  access TEXT NOT NULL CHECK(access IN ('free', 'paid')),
  price_fen INTEGER NOT NULL DEFAULT 0,
  car_models TEXT NOT NULL DEFAULT '[]',   -- JSON 数组，如 ["别克E5","别克GL8"]
  source TEXT NOT NULL CHECK(source IN ('ios_zip', 'h5_zip', 'ios_made')),
  source_ref TEXT,                         -- iOS 成品 job id 等
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending', 'approved', 'rejected', 'unlisted', 'frozen')),
  review_note TEXT,
  reviewer TEXT,
  reviewed_at INTEGER,
  live_revision_id TEXT,                   -- 当前线上版本
  published_package_id TEXT,               -- v2_car_package_library.id
  listed_at INTEGER,
  unlisted_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  CHECK ((access = 'free' AND price_fen = 0) OR
         (access = 'paid' AND price_fen BETWEEN 100 AND 10000))
);
CREATE INDEX IF NOT EXISTS v2_creator_works_author
  ON v2_creator_works(author_id, created_at DESC);
CREATE INDEX IF NOT EXISTS v2_creator_works_review
  ON v2_creator_works(status, created_at DESC);

-- 每次投稿 / 替换 ZIP / 替换封面都生成一个版本，旧线上版本在审核期间继续可用
CREATE TABLE IF NOT EXISTS v2_creator_work_revisions (
  id TEXT PRIMARY KEY,
  work_id TEXT NOT NULL,
  package_path TEXT NOT NULL,              -- 相对 CARVISTA_DATA
  cover_path TEXT,
  bytes INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  theme_id TEXT NOT NULL,
  theme_name TEXT NOT NULL,
  entries INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending', 'approved', 'rejected')),
  review_note TEXT,
  reviewer TEXT,
  reviewed_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS v2_creator_revisions_work
  ON v2_creator_work_revisions(work_id, created_at DESC);
CREATE INDEX IF NOT EXISTS v2_creator_revisions_sha
  ON v2_creator_work_revisions(sha256);
```

#### 订单、权益

```sql
CREATE TABLE IF NOT EXISTS v2_creator_orders (
  id TEXT PRIMARY KEY,                     -- 32 位 hex，直接作为微信 out_trade_no
  work_id TEXT NOT NULL,
  author_id TEXT NOT NULL,
  car TEXT NOT NULL REFERENCES v2_car_sync_cars(id),
  package_id TEXT NOT NULL,
  price_fen INTEGER NOT NULL CHECK(price_fen BETWEEN 100 AND 10000),
  author_share_bps INTEGER NOT NULL CHECK(author_share_bps BETWEEN 0 AND 10000),
  trade_type TEXT NOT NULL CHECK(trade_type IN ('NATIVE', 'JSAPI')),
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending', 'paid', 'closed', 'refund_pending', 'refunded')),
  payer TEXT,
  prepay_id TEXT,
  code_url TEXT,
  transaction_id TEXT UNIQUE,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  paid_at INTEGER,
  last_query INTEGER NOT NULL DEFAULT 0,
  refund_id TEXT,
  refunded_at INTEGER,
  refund_note TEXT
);
-- 同一车机同一作品只允许一笔有效已支付订单；退款后可重新购买
CREATE UNIQUE INDEX IF NOT EXISTS v2_creator_orders_paid
  ON v2_creator_orders(car, work_id) WHERE status = 'paid';
CREATE INDEX IF NOT EXISTS v2_creator_orders_work
  ON v2_creator_orders(work_id, paid_at DESC);
CREATE INDEX IF NOT EXISTS v2_creator_orders_author
  ON v2_creator_orders(author_id, paid_at DESC);

CREATE TABLE IF NOT EXISTS v2_creator_entitlements (
  id TEXT PRIMARY KEY,
  work_id TEXT NOT NULL,
  car TEXT NOT NULL REFERENCES v2_car_sync_cars(id),
  order_id TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'active'
    CHECK(status IN ('active', 'revoked', 'frozen')),
  granted_at INTEGER NOT NULL,
  revoked_at INTEGER,
  revoke_reason TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS v2_creator_entitlements_active
  ON v2_creator_entitlements(work_id, car) WHERE status = 'active';
```

#### 传输、下载、应用

```sql
CREATE TABLE IF NOT EXISTS v2_creator_transfers (
  id TEXT PRIMARY KEY,
  work_id TEXT NOT NULL,
  package_id TEXT NOT NULL,
  car TEXT NOT NULL,
  entitlement_id TEXT,                     -- 付费作品关联权益；免费作品为空
  token_hash TEXT NOT NULL,                -- 传输 token 的 SHA-256
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,             -- 建议 30 分钟
  started_at INTEGER,                      -- 服务端开始发流
  completed_at INTEGER,                    -- 车机校验通过并上报
  bytes INTEGER,                           -- 车机上报的实际字节数
  sha256 TEXT,                             -- 车机上报的哈希
  report_ip TEXT
);
CREATE INDEX IF NOT EXISTS v2_creator_transfers_work
  ON v2_creator_transfers(work_id, car, created_at DESC);

CREATE TABLE IF NOT EXISTS v2_creator_applies (
  id TEXT PRIMARY KEY,
  work_id TEXT NOT NULL,
  package_id TEXT NOT NULL,
  car TEXT NOT NULL,
  transfer_id TEXT,                        -- 本地缓存重复应用时为空
  report_id TEXT NOT NULL UNIQUE,          -- 客户端生成，防重复上报
  applied_at INTEGER NOT NULL,
  app_version TEXT,
  ip TEXT
);
CREATE INDEX IF NOT EXISTS v2_creator_applies_work
  ON v2_creator_applies(work_id, applied_at);
```

> 下载成功次数 = `v2_creator_transfers` 中 `completed_at IS NOT NULL` 的行数；同一次传输多次 GET 或重复上报不会新增记录。

#### 收益、结算、设置

```sql
CREATE TABLE IF NOT EXISTS v2_creator_ledger (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL,
  author_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('sale', 'refund')),
  amount_fen INTEGER NOT NULL,             -- 订单金额（正数）
  author_share_bps INTEGER NOT NULL,
  author_fen INTEGER NOT NULL,             -- 销售为正，退款为负
  platform_fen INTEGER NOT NULL,
  settlement_id TEXT,
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS v2_creator_ledger_order
  ON v2_creator_ledger(order_id, kind);    -- 同一订单销售/退款各只记一次
CREATE INDEX IF NOT EXISTS v2_creator_ledger_author
  ON v2_creator_ledger(author_id, created_at DESC);

CREATE TABLE IF NOT EXISTS v2_creator_settlements (
  id TEXT PRIMARY KEY,
  author_id TEXT NOT NULL,
  period_start TEXT NOT NULL,              -- 北京时间 YYYY-MM-DD
  period_end TEXT NOT NULL,
  amount_fen INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending', 'settled')),
  note TEXT,
  created_at INTEGER NOT NULL,
  settled_at INTEGER,
  operator TEXT
);

CREATE TABLE IF NOT EXISTS v2_creator_settings (
  id INTEGER PRIMARY KEY CHECK(id = 1),
  author_share_bps INTEGER NOT NULL DEFAULT 7000
    CHECK(author_share_bps BETWEEN 0 AND 10000),
  updated_at INTEGER NOT NULL
);
INSERT OR IGNORE INTO v2_creator_settings(id, author_share_bps, updated_at)
  VALUES (1, 7000, 0);

CREATE TABLE IF NOT EXISTS v2_creator_declarations (
  work_id TEXT PRIMARY KEY,
  author_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('original', 'licensed')),
  statement TEXT NOT NULL,
  accepted_at INTEGER NOT NULL,
  ip TEXT
);
```

### 3.3 状态机

| 对象 | 状态迁移 |
| --- | --- |
| 作品 | `pending → approved / rejected`；`approved → unlisted / frozen`；`unlisted → approved`（内容未变）或 `pending`（有内容变更）；`frozen` 只能由后台解冻 |
| 版本 | `pending → approved / rejected`；只有 `approved` 会复制进包库 |
| 订单 | `pending → paid → refund_pending → refunded`；`pending → closed`（超时/被替换）；`paid` 不允许回到 `pending` |
| 权益 | `active → revoked`（退款/违规）或 `frozen`（侵权冻结）；`active` 不允许重复发放 |
| 传输 | 创建 → 开始发流 → 完成（`completed_at`）；过期后不可再发流，但已完成的统计保留 |

### 3.4 约定

- 金额统一用 **整数分**；作者售价 100–10000 分，最多两位小数在客户端展示时格式化。
- 时间统一存毫秒时间戳（与现有 `v2_car_wallpaper_*` 一致）；统计日期按北京时间（`UTC+8`）换算。
- 作品 ZIP 上限沿用现有包库的 **256 MiB**；封面沿用 45 MiB 校验后归一化为 JPEG。
- 作者会话 token 形如 `cva_<43 位 base64url>`，数据库只存 SHA-256；默认 30 天，活跃续期。

---

## 4. 服务端接口

### 4.1 车机 / 公共接口

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| GET | `/v1/car-wallpaper/packages?screen=` | 无 | 扩展现有响应：`access`、`price_fen`、`author`、`car_models`、`creator` |
| GET | `/v1/creator/works/:id/access` | 车机 Bearer + `X-Car-Installation` | 返回 `{access, owned, price_fen, order_id}`；免费作品 `owned=true` |
| POST | `/v1/creator/works/:id/orders` | 车机 + 设备签名（purpose `creator-order:<workId>`） | 创建 Native 订单，返回 `{id, amount, url, expires_at}`；服务端读价，忽略客户端金额 |
| GET | `/v1/creator/orders/:id/status` | 车机 | 返回 `pending / paid / expired / refunded`；带 5 秒节流查询微信 |
| GET | `/v1/creator/entitlements` | 车机 | 返回该车机当前有效已购作品列表，用于覆盖安装后恢复 |
| POST | `/v1/creator/works/:id/transfers` | 车机 + 设备签名（付费作品 purpose `creator-transfer:<workId>`） | 校验权益/免费额度，签发传输记录 |
| GET | `/v1/creator/transfers/:id/package` | 车机 + `X-Creator-Transfer` | 流式发送 ZIP；记录 `started_at`；支持同一传输内重试 |
| POST | `/v1/creator/transfers/:id/downloaded` | 车机 + `X-Creator-Transfer` | 校验字节数/SHA-256，幂等写入 `completed_at` |
| POST | `/v1/creator/works/:id/applied` | 车机 | 校验有效权益/免费作品，写应用记录；`report_id` 幂等 |
| POST | `/v1/creator/wechat/notify` | 微信验签 | 创作者订单支付回调 |
| POST | `/v1/creator/wechat/refund-notify` | 微信验签 | 退款结果回调 |

**列表兼容**：`GET /v1/car-wallpaper/packages` 保持原有字段不变，只追加字段。低于 `0.2.172` 的 APK 不返回 `access='paid'` 的作品，避免老客户端显示成会员却无法应用。

**权益判断**：
- `access='paid'`：存在 `v2_creator_entitlements.status='active'` 才允许创建传输/应用；会员到期不影响；不写 `v2_car_wallpaper_downloads`，不占每日额度。
- `access='free'`（包括作者免费作品）：走现有免费额度（每日 10 套）。
- `access='member'`：保持现有会员逻辑（每日 30 套、需有效会员）。

### 4.2 作者接口（H5 / iOS 共用）

作者会话使用独立请求头：`X-Creator-Token: cva_...`，避免与 iOS 设备 Token 混淆。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| POST | `/v1/creator/auth/sms` | `{phone, scene}`；60 秒重发限制、手机号每日 5 次、IP 每小时 10 次；调用亿美短信 |
| POST | `/v1/creator/auth/verify` | `{phone, code, nickname?}`；验证成功创建/取回作者，返回 `{token, author}` |
| POST | `/v1/creator/auth/logout` | 使当前作者会话失效 |
| GET | `/v1/creator/me` | 作者资料、手机号、验证状态、昵称 |
| PATCH | `/v1/creator/me` | 修改昵称（公开展示） |
| POST | `/v1/creator/works` | multipart：`zip`、`cover?`、`title`、`description`、`screen`、`access`、`price_fen`、`car_models`、`declaration_kind`、`declaration`、`source` |
| POST | `/v1/creator/works/from-job` | iOS 自制壁纸：`{job_id, title, description, screen, access, price_fen, car_models, declaration...}`，服务端校验 job 归属并复制就绪包 |
| GET | `/v1/creator/works` | 我的作品列表：状态、驳回原因、售价、销量、收益 |
| GET | `/v1/creator/works/:id` | 作品详情（仅作者本人） |
| PATCH | `/v1/creator/works/:id` | 修改售价（立即生效）、标题/简介/适配车系；`access` 变更需要重新审核 |
| POST | `/v1/creator/works/:id/revision` | multipart 替换 ZIP / 封面 → 新版本 `pending`，旧线上版本继续可用 |
| POST | `/v1/creator/works/:id/unlist` | 作者主动下架（已购用户仍可应用） |
| POST | `/v1/creator/works/:id/relist` | 内容未变可直接恢复上架；有未审版本则保持 `pending` |
| GET | `/v1/creator/works/:id/stats` | 单作品：有效已购车机、下载车机、下载次数、应用次数、已购未下载 |
| GET | `/v1/creator/orders` | 作者订单列表；**不返回车机编号**，只返回订单号、时间、金额、状态 |
| GET | `/v1/creator/earnings` | 汇总 + 明细账本 + 结算状态，支持 `from/to` |
| GET | `/v1/creator/settlements` | 作者结算记录 |

**投稿校验顺序**：
1. 作者会话有效且未封禁；
2. 付费作品必须已完成手机号验证（免费作品可按最终决策放宽）；
3. 标题 1–60 字、简介 ≤ 500 字、车系数组 ≤ 12 项；
4. 价格：免费必须 0；付费 100–10000 分；
5. 原创/授权声明必须勾选并落 `v2_creator_declarations`；
6. ZIP 用现有 `inspectPackage()` 校验主题结构、KZB、条目数、解压体积、路径安全；
7. `screen` 与包内布局一致（别克非 `ipd/wallpaper`，凯迪必须分层）；
8. SHA-256 查重：同一作者重复包直接拒绝；跨作者重复包进入人工审核提示。

### 4.3 管理后台接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/admin/creator/works` | 筛选：`status/screen/author/q/page`；返回封面、售价、作者、数据摘要 |
| GET | `/api/admin/creator/works/:id` | 详情：版本、ZIP 结构、预览图、订单、统计、审核记录 |
| GET | `/api/admin/creator/works/:id/package` | 管理员下载 ZIP 审核（`Content-Disposition`） |
| POST | `/api/admin/creator/works/:id/review` | `{action: approve/reject, note}`；通过时生成包库记录并上架 |
| POST | `/api/admin/creator/works/bulk` | 批量上架/下架/冻结 |
| GET | `/api/admin/creator/authors` | 作者列表：验证状态、作品数、收益、封禁状态 |
| GET | `/api/admin/creator/authors/:id` | 作者详情：作品、订单、账本、结算、换绑记录 |
| POST | `/api/admin/creator/authors/:id/ban` | 封禁（可同时下架作品，已购订单按退款策略处理） |
| POST | `/api/admin/creator/authors/:id/unban` | 解封 |
| POST | `/api/admin/creator/authors/:id/sessions/reset` | 踢下线 |
| POST | `/api/admin/creator/authors/:id/phone` | 后台发起换绑：验证新手机号后更新 `phone`，作者 ID 不变 |
| GET | `/api/admin/creator/stats` | 日期/作品/作者/车系筛选，返回 KPI + 每日趋势 + 下载排名 |
| GET | `/api/admin/creator/stats.csv` | CSV 导出（UTF-8 BOM） |
| GET | `/api/admin/creator/orders` | 订单查询：状态、订单号、车机、作品、时间 |
| GET | `/api/admin/creator/orders/:id/trace` | 订单 → 权益 → 传输 → 下载 → 应用全链路，用于排查付款未下载 |
| POST | `/api/admin/creator/orders/:id/refund` | 发起退款（微信退款 API 或人工登记），完成后撤销权益、冲回收益 |
| POST | `/api/admin/creator/orders/:id/grant` | 支付成功但权益缺失时补发（幂等） |
| GET | `/api/admin/creator/settlement` | 分成设置、成交/退款/待结算/已结算汇总、按作者明细 |
| POST | `/api/admin/creator/settings` | 修改统一作者分成比例（只影响新订单） |
| POST | `/api/admin/creator/settlements` | 生成某作者某区间的结算单（把账本行标记 settlement_id） |
| GET | `/api/admin/creator/settlements.csv` | 对账明细导出 |

### 4.4 微信支付复用与改造

现状 `car-wallpaper-wechat.service.ts` 已包含：商户配置校验、RSA 请求签名、响应/回调验签、AEAD 解密、Native/JSAPI 下单、订单查询、关单。

改造建议：

1. 抽出 `apps/api/src/v1/wechat-pay.ts`：
   - `wechatConfig()`：保留现有环境变量与校验；
   - `wechatRequest(settings, method, path, payload)`；
   - `verifyWechatMessage(settings, headers, raw)`；
   - `decryptWechatResource(settings, resource)`；
   - `transactionBody()` 由调用方组装（描述、notify_url、金额不同）。
2. 会员服务改用公共模块，支付行为、订单表、回调地址全部不变。
3. 新增 `CreatorPaymentService`：
   - 下单：只接收 `workId`，读作品售价与当前分成比例；
   - 回调地址：`/v1/creator/wechat/notify`；
   - 事务：`pending → paid` 更新成功后再写 entitlement 与 ledger；重复回调校验 `transaction_id` 一致后直接返回；
   - 退款：`/v3/refund/domestic/refunds`，`out_refund_no` 用订单 ID 派生；回调或主动查询确认后执行 `refund_pending → refunded`、撤销权益、写退款账本。
4. `app.factory.ts` 的 `preParsing` 钩子目前只缓存会员回调与 `/v1/reports` 的 rawBody，需要补上创作者支付/退款回调路径，否则验签拿不到原始报文。

### 4.5 鉴权与设备签名

- 车机身份：沿用 `memberCar()` 的 `X-Car-Installation + Bearer` 校验。
- 购买/付费传输：使用 `v2_car_membership_challenges` 一次性挑战；`car-membership-key.service.ts` 的 `PURPOSE` 正则扩展：
  - `creator-order:<uuid>`
  - `creator-transfer:<uuid>`
- 同一请求只校验一次挑战码，禁止「预检查 + 下载」复用同一个 nonce（已有踩坑记录）。
- 作者接口：`X-Creator-Token`，服务端只存哈希；封禁作者立即拒绝。
- 管理接口：沿用 `AuthService.require/checkCsrf`。

### 4.6 错误与限流

- 错误正文继续使用 `{ "detail": "中文提示" }`。
- 限流沿用 `RateLimiter`：
  - 短信发送：手机号 60 秒 / 每日 5 次；IP 每小时 10 次；
  - 下单：每 IP 每分钟 30 次；
  - 传输创建：每车每分钟 20 次；
  - 上报接口：幂等，无需严格限流，但仍记录来源 IP。
- 所有列表/详情响应加 `Cache-Control: no-store`；预览图允许 `public, max-age=3600`。

---

## 5. 统计口径与查询

### 5.1 指标定义

| 指标 | 口径 |
| --- | --- |
| 支付成功订单数 | 所选日期内 `paid_at` 非空的订单数；退款订单单独列出 |
| 有效已购车机数 | 当前 `entitlements.status='active'` 按车机去重（当前状态，不受日期筛选影响） |
| 已购下载车机数 | 所选日期内完成下载、且当前仍持有有效权益的车机去重 |
| 下载成功次数 | 所选日期内 `transfers.completed_at` 非空的传输记录数，一次传输只算一次 |
| 应用成功次数 | 所选日期内 `applies` 记录数；本地缓存重复应用也计一次 |
| 已购未下载车机数 | 当前有效权益车机中，从未成功下载过该作品的车机数（当前状态） |

### 5.2 查询示意

```sql
-- 日期区间按北京时间零点换算成毫秒：from/to
SELECT COUNT(*) FROM v2_creator_orders
WHERE paid_at >= :from AND paid_at < :to;                         -- 支付成功订单

SELECT COUNT(*) FROM v2_creator_orders
WHERE refunded_at >= :from AND refunded_at < :to;                 -- 退款订单（另列）

SELECT COUNT(DISTINCT t.car)
FROM v2_creator_transfers t
JOIN v2_creator_entitlements e
  ON e.work_id = t.work_id AND e.car = t.car AND e.status = 'active'
WHERE t.completed_at >= :from AND t.completed_at < :to;           -- 已购下载车机

SELECT COUNT(*) FROM v2_creator_transfers
WHERE completed_at >= :from AND completed_at < :to;               -- 下载成功次数

SELECT COUNT(*) FROM v2_creator_applies
WHERE applied_at >= :from AND applied_at < :to;                   -- 应用成功次数

SELECT COUNT(*) FROM v2_creator_entitlements
WHERE status = 'active';                                          -- 有效已购车机（当前）

SELECT COUNT(*) FROM v2_creator_entitlements e
WHERE e.status = 'active'
  AND NOT EXISTS (SELECT 1 FROM v2_creator_transfers t
    WHERE t.work_id = e.work_id AND t.car = e.car AND t.completed_at IS NOT NULL);
                                                                  -- 已购未下载（当前）
```

### 5.3 界面口径提示

后台统计页固定分成两块：

- **所选日期内**：支付成功订单、退款订单、下载车机、下载成功次数、应用成功次数；
- **当前状态**：有效已购车机、已购未下载车机。

两块之间显示提示：「日期内下载/应用与当前已购状态口径不同，不能直接相减」。这样 PRD 中 100/80/110/95/20 的例子不会被误读。

### 5.4 趋势、排名、导出

- 每日趋势：按 `date(paid_at/1000, 'unixepoch', '+8 hours')` 聚合订单、下载、应用；
- 下载排名：按作品聚合所选日期内下载成功次数，附带有效已购车机、已购未下载；
- CSV：服务端生成，字段包含作品、作者、车系、售价、订单数、退款数、下载车机、下载次数、应用次数、作者收益；文件头加 UTF-8 BOM，Excel 直接打开不乱码。

---

## 6. 管理后台页面

导航：在 `components/shell.tsx` 增加「创作者壁纸」分组：

```
作品审核  /creator/reviews
作者管理  /creator/authors
下载统计  /creator/stats
订单退款  /creator/orders
分成结算  /creator/settlement
```

页面统一复用：`PageHeader`、`Panel`、`Drawer`、`Pager`、`Badge`、`useToast`、`useConfirm`、`api()`。

### 6.1 作品审核

- 顶部状态 Tab：待审核 / 已通过 / 已驳回 / 已下架 / 已冻结；
- 列表列：封面、标题、作者昵称、车系、发布方式（免费/¥xx.xx）、状态、提交时间；
- 批量操作：通过、驳回、上架、下架、冻结；
- 详情抽屉：
  - 预览图：矩形缩略图 + 车机形状大图（深浅各一套）；
  - ZIP 信息：主题 ID/主题名、条目数、体积、SHA-256、下载 ZIP；
  - 元信息：标题、简介、适配车系、原创/授权声明、作者验证状态；
  - 审核：通过 / 驳回（必填原因）；
  - 数据：订单数、有效已购车机、下载次数、应用次数。

### 6.2 作者管理

- 列表：昵称、手机号（脱敏）、验证状态、作品数、累计成交、待结算、状态；
- 详情：作品列表（跳审核）、订单（不含车机号？管理员可看）、收益账本、结算记录、换绑记录；
- 操作：封禁/解封、踢下线、发起换绑、查看申诉备注。

### 6.3 下载统计

- 筛选：日期范围（默认近 7 天）、作品、作者、车系；
- KPI 卡片：按 5.1 分两块展示；
- 每日趋势图：订单 / 下载 / 应用三条线（recharts 已存在）；
- 下载排名表：作品、作者、下载车机、下载次数、应用次数、已购未下载；
- 导出 CSV。

### 6.4 订单与退款

- 列表：订单号、作品、作者、车机、金额、状态、支付时间；
- 筛选：状态（待支付/已支付/退款中/已退款/已关闭）、日期、作品、车机；
- 详情：
  - 支付信息：微信交易号、金额、付款人；
  - 权益：是否发放、发放时间、状态；
  - 链路：传输记录（创建/开始/完成）、下载时间、应用次数；
  - 操作：查询微信状态、补发权益、发起退款（确认框说明撤销权益）；
- 目标：能直接定位「付款成功但没下载」的订单。

### 6.5 分成结算

- 顶部：统一作者分成比例设置（默认 70%，保存后只影响新订单）；
- 汇总卡：所选区间成交额、退款额、作者应得、平台留存、待结算、已结算；
- 作者明细表：作者、成交订单、退款、作者应得、已结算、待结算；
- 生成结算单：按作者 + 区间把未结算账本行归入结算单；
- 导出对账 CSV。

---

## 7. H5 投稿

新增公开路由（不放在 console 下）：

```
app/creator/page.tsx           作者中心（登录后）
app/creator/login/page.tsx     手机号登录
app/creator/submit/page.tsx    上传壁纸包
app/creator/works/[id]/page.tsx 作品详情 / 数据
```

- 作者中心：作品列表（待审核/已上架/已驳回/已下架）、驳回原因、售价、销量、收益、结算状态；
- 投稿表单：标题、简介、适配车系、封面、ZIP、免费/付费、售价、原创/授权声明；
- 上传：`XMLHttpRequest` 显示进度，`accept=".zip"`，前端先校验 256 MiB；
- 登录：手机号 + 验证码，60 秒倒计时；token 存 `localStorage`，退出清除；
- 风格：复用现有公开上传页的居中卡片与移动端适配，不引入新 UI 库；
- 接口全部同源 `/v1/creator/*`，不新增跨域配置。

> 反向代理需要放开 `client_max_body_size`（建议 260m），否则 256 MiB ZIP 会在 Nginx 层被 413。

---

## 8. iOS 端

### 8.1 新增文件

- `Sources/CreatorClient.swift`：作者会话、短信、投稿、作品、收益接口；
- `Sources/CreatorCenterView.swift`：作者中心 / 我的作品；
- `Sources/CreatorLoginView.swift`：手机号验证码登录；
- `Sources/CreatorSubmitView.swift`：投稿表单；
- `Sources/CreatorModels.swift`：作品、订单、统计模型。

### 8.2 入口

- `CarWallpaperStudioView` 工具栏增加「发布到在线壁纸」；
- 「我的壁纸」页增加「创作者中心」入口；
- 车机成品制作完成页增加「发布这套壁纸」，直接把当前 job 转投稿。

### 8.3 三种来源

1. **从文件选择 ZIP**：`.fileImporter` 限定 `.zip`，用 `URLSession.uploadTask(with:fromFile:)` 流式上传，避免整包进内存；
2. **发布 iOS 自制壁纸**：调用 `POST /v1/creator/works/from-job`，服务端校验 job 属于当前设备且 `state=ready`；
3. **从车机壁纸分享**：第三期开放；入口只出现在「当前作者自己投稿并通过的作品」上，绝不根据已购买/已收藏/已应用到车机来推断转售权。

### 8.4 表单与状态

- 手机号验证通过后才能选择「付费出售」；
- 免费/付费切换、售价输入（1.00–100.00，最多两位小数）、适配车系多选；
- 原创/授权声明必须勾选；
- 投稿后展示审核中；驳回展示原因并可修改重提；
- 作品列表展示状态、售价、销量、收益、下载/应用数据；
- 作者 token 存 Keychain（`CreatorAuthorToken`），不跟设备 token 混用。

> iOS 工程部署目标为 iOS 15；新页面只使用现有项目已在用的 SwiftUI API。当前工作区是 Windows，Swift 代码可以编写，但编译/签名需要在 macOS + Xcode 完成。

---

## 9. 车机 APK

当前版本 `0.2.171 / 371`（`android/build.ps1`）。建议第一期 `0.2.172`，第二期 `0.2.173`。

### 9.1 列表与筛选

- `WallpaperStudio.PriceFilter` 改为四项：全部 / 免费 / 会员 / 付费壁纸；
- `filterOnlinePhotos()` 按 `access` 字段筛选，而不是只按 `paid` 布尔值；
- 卡片角标：免费（灰/绿）、会员（现有蓝色）、付费显示 `¥xx.xx`；
- `ThemePackages.Item` 增加 `access`、`priceFen`、`author`、`carModels`、`workId` 字段解析，保持旧字段兼容。

### 9.2 详情页

- 展示作者昵称、适配车系、售价；
- `access='member'`：保持「会员专享 / 应用壁纸」逻辑；
- `access='free'`：直接可应用；
- `access='paid'`：
  - 未购买：按钮「购买 ¥xx.xx」，点击创建订单、展示现有微信 Native 二维码样式、轮询状态；
  - 已购买：按钮「应用壁纸」，并显示「已购买」标识；
  - 会员到期不影响该作品；
- 详情打开时调用 `/v1/creator/works/:id/access`，不要仅依赖列表缓存。

### 9.3 下载与应用

- `CarVistaTransfer` 新增：
  - `createCreatorTransfer(workId)`；
  - `downloadCreatorPackage(transfer, ...)` 流式写入临时文件并校验 SHA-256；
  - `reportCreatorDownloaded(...)`、`reportCreatorApplied(...)`；
- 应用：
  1. 申请传输记录；
  2. 下载并校验；
  3. `ThemePackages.unpack` 安装；
  4. 上报下载成功与应用成功；
- 「下载」按钮只保存到「我的壁纸 · 已下载」，同样上报下载成功；之后本地应用只上报应用成功；
- 本地记录扩展：`workId`、`orderId`、`access`、`priceFen`、`purchased`，用于覆盖安装后恢复；
- 覆盖安装：从 `/sdcard/CarVista/installation.json` 恢复车机身份后，拉取 `/v1/creator/entitlements`，把已购状态合并回本地；
- 退款/冻结后：详情与应用前检查 access；服务端拒绝时提示「购买权益已撤销」，不执行本地安装。

### 9.4 刷新与提示

- 沿用现有别克主题切换后的广播/FTP 刷新链路；
- 购买成功 Toast：「支付成功，已可应用」；
- 应用成功 Toast：「已写入车机，切换一次系统主题可看到」；
- 下载成功 Toast：「已下载，可在「我的壁纸」中应用」。

---

## 10. 审核、下架、退款、分成

### 10.1 审核

- 通过：复制版本 ZIP + 预览进包库目录，插入/更新 `v2_car_package_library`（`published=1`、`access`、`price_fen`、`author_id`、`work_id`），写 `live_revision_id`；
- 驳回：作品 `rejected`，记录 `review_note`；作者修改生成新版本后可再次提交；
- 内容变更（ZIP/封面）：新版本 `pending`，旧线上版本继续售卖与交付；通过后原地更新同一 `package_id`，权益不受影响，`updated_at` 递增让车机刷新预览。

### 10.2 下架与冻结

| 操作 | 新购买 | 已购应用 | 说明 |
| --- | --- | --- | --- |
| 普通下架 | 停止 | 允许 | `status='unlisted'`，`published=0` |
| 违规/侵权冻结 | 停止 | 停止交付 | `status='frozen'`，权益可置 `frozen`；后台可按需退款 |
| 封禁作者 | 停止该作者全部作品 | 按作品状态 | 作品批量下架/冻结 |

> 车机本地已缓存的 ZIP 无法远程删除；冻结能阻止服务端再次交付和再次校验通过，但无法阻止离线本地文件被使用。这一点在后台冻结确认框中明确提示。

### 10.3 退款

- 管理员在订单详情发起退款，填写原因；
- 微信退款成功（或人工登记）后：
  1. 订单 `refunded`，记录 `refund_id/refunded_at`；
  2. 对应 entitlement `revoked`；
  3. 账本写 `kind='refund'`，金额为负；
  4. 历史传输/应用记录保留，统计仍可按日期查到；
- 退款完成后再次应用：服务端校验不到有效权益，拒绝；车机清除已购标识；
- 已退款订单允许重新购买（部分唯一索引只约束 `status='paid'`）。

### 10.4 分成账本

- 订单创建时保存 `price_fen` 与 `author_share_bps` 快照；
- 支付成功：`author_fen = round(price_fen * author_share_bps / 10000)`，`platform_fen = price_fen - author_fen`；
- 退款：`author_fen` 取负，平台留存同样冲回；
- 改价、改分成比例只影响新订单；历史订单和账本不变；
- 第一期只做账本、人工对账、结算单状态；自动打款等收款/退款/作者结算方式确认后再接入。

---

## 11. 安全与风控

1. **金额不可篡改**：下单只传作品 ID，服务端读价并落订单快照；回调校验金额、币种、商户号、AppID。
2. **权益幂等**：支付回调事务内先抢占 `paid_at`，成功后再发权益/账本；`entitlement.order_id` 唯一。
3. **传输记录不可伪造**：传输 ID + 随机 token（只存哈希）+ 车机身份三重校验；记录绑定作品与车机。
4. **下载统计不可刷**：只有完整字节 + SHA-256 校验通过的上报才写 `completed_at`；重复上报不新增记录。
5. **应用统计幂等**：客户端生成 `report_id`，服务端唯一约束；退款/冻结后拒绝新的应用上报。
6. **设备凭证防复制**：购买与付费传输需要设备密钥签名；沿用现有硬件指纹换绑与多 IP 风控。
7. **作者账号防滥用**：短信频控、验证码哈希、会话哈希、封禁即时生效、后台可踢下线。
8. **上传安全**：沿用 `inspectPackage` 的 ZIP 路径穿越/加密/压缩炸弹防护；封面用 sharp 校验格式与像素上限；文件名不参与落盘路径。
9. **隐私**：公开页面只显示昵称；作者接口不返回买家车机编号；后台手机号默认脱敏，查看完整号码需要管理员权限。
10. **版权声明**：原创/授权声明与时间、IP 一起留档；侵权投诉走后台冻结/退款流程。

---

## 12. 兼容、迁移与发布

### 12.1 数据库

- 全部为增量 DDL，在 `ExtensionsService.onModuleInit()` 中执行；不跑 prisma migrate；
- 新列用 `PRAGMA table_info` 判断后 `ALTER TABLE ADD COLUMN`；
- 包库 `access` 回填只执行一次（`v2_creator_schema_meta` 标记）；
- 给 `v2_car_package_library` 补 `(work_id)`、`(author_id)` 索引，供统计 join。

### 12.2 客户端兼容

- 旧 APK：列表仍可读，付费作品不下发；免费/会员作品行为不变；
- 新 APK：通过 `X-Car-App-Version` 识别，列表返回付费作品与价格；
- 旧 iOS：不安装新页面即可继续使用；新接口均为新增；
- 后台：新导航分组不影响现有页面。

### 12.3 上传与代理

- API 全局 multipart 默认 45 MiB，但现有 `readMultipartList` 支持按请求覆盖到 256 MiB；创作者上传沿用该方式；
- Nginx / 网关需同步放开请求体大小与超时；
- iOS 使用文件流上传，避免 256 MiB 进入内存；H5 用 XHR 进度。

### 12.4 发布物

- 服务端更新包：后后台代码 + 部署脚本，不含 APK（沿用最近规则）；
- APK 单独出包：第一期 `0.2.172`，第二期 `0.2.173`；
- iOS 单独出包：在 macOS 上编译签名；
- 每次发版附数据库变更说明与回滚方式（新表可保留，功能开关关闭即可）。

---

## 13. 分期实施计划

### 第一期：投稿、审核、免费发布、事件打点

**服务端**
- 新表：作者/会话/短信/作品/版本/声明/传输/应用；
- 短信适配层：亿美接口 + 开发模式；
- 作者投稿（ZIP / from-job）、作品管理、作者中心接口；
- 后台审核、批量上下架、作品/作者基础查询；
- 免费作品审核通过后进入包库；
- 传输、下载成功、应用成功上报（免费作品全链路）；
- 列表扩展 `access/price_fen/author/car_models`；
- 统计基础版：下载车机、下载次数、应用次数。

**后台**
- 作品审核页、作者管理页（基础）、下载统计页（基础）。

**H5**
- 登录、投稿、我的作品。

**iOS**
- 作者登录、ZIP 投稿、iOS 自制投稿、我的作品与驳回原因。

**车机 APK 0.2.172**
- 免费/会员筛选与角标、作者/车系展示、免费作品应用与下载/应用上报。

**验收**：H5/iOS 投稿 → 后台通过 → 车机在线壁纸出现 → 应用 → 后台下载/应用次数增加；驳回原因可见。

### 第二期：付费闭环

**服务端**
- 作品定价与付费作品；
- 微信支付公共模块抽取 + 创作者订单/回调/退款；
- 权益发放、恢复、撤销；
- 账本、分成设置、结算单；
- 完整统计（5 个指标 + 趋势 + 排名 + CSV）；
- 订单补发、链路追踪。

**后台**
- 订单退款页、分成结算页、统计页完整版、作品审核增加售价/数据。

**H5 / iOS**
- 付费投稿、收益、订单（不含车机号）、结算状态。

**车机 APK 0.2.173**
- 付费筛选、详情售价/作者/车系、扫码购买、已购状态、覆盖安装恢复、下载/应用上报。

**验收**：PRD 列出的 6 个付费场景全部通过（见第 14 节）。

### 第三期：车机作品分享

- 明确可分享来源：仅作者本人作品，或后台标记 `resale_allowed` 的平台授权作品；
- 新增授权/来源记录表与后台开关；
- iOS 在「我的作品」中提供「分享到在线壁纸」；
- 绝不根据已购买、已收藏、已应用到车机推断转售权；
- 验收：购买他人作品后不出现分享入口；自己的作品可发起分享并进入审核。

---

## 14. 验收用例

| # | 场景 | 预期 |
| --- | --- | --- |
| 1 | 付款成功但没下载 | 订单 `paid`，权益 `active`，下载成功次数 0，已购未下载 +1 |
| 2 | 同车重复下载 | 下载车机只算 1 台；两次独立完成的传输各计 1 次 |
| 3 | 下载成功但应用失败 | 下载成功次数 +1，应用成功次数不变 |
| 4 | 退款后再次应用 | 权益 `revoked`，应用请求被拒；历史下载/应用记录保留；账本退款冲回 |
| 5 | 作者改价 | 新订单用新价格；历史订单金额、分成快照不变 |
| 6 | 车机覆盖安装 | 恢复车机身份后拉取权益，已购作品可重新下载/应用，无需再次付款 |
| 7 | 重复支付回调 | 只发放一次权益，账本只有一条销售记录 |
| 8 | 免费预览/收藏 | 不产生传输记录，不计下载成功 |
| 9 | 普通下架 | 不能新购买；已购车机仍可应用 |
| 10 | 冻结作品 | 停止新购买与交付；后台可退款并撤销权益 |
| 11 | 作者换绑手机号 | 作者 ID 不变，作品、订单、收益仍归属原账号 |
| 12 | 免费作品额度 | 沿用每日 10 套免费额度；付费购买作品不占额度 |
| 13 | 会员到期 | 已购付费作品仍可应用；会员作品恢复为不可应用 |
| 14 | 价格越界 | 0.99 元、100.01 元、三位小数均被服务端拒绝 |

---

## 15. 待确认事项

1. **亿美短信文档与参数**：接口地址、账号/密钥、签名、模板 ID、测试号码、频控与计费规则；确认后接 `SmsGateway`。
2. **默认分成比例**：方案暂定作者 70% / 平台 30%，可在后台修改；请确认首期比例与结算周期。
3. **退款方式**：第一期是否直接接微信退款 API，还是先人工退款 + 后台登记撤销权益。
4. **免费投稿是否也要求手机号验证**：方案默认要求（便于跨端同一作者账号）；若希望免费零门槛，可改为「设备作者 + 后续绑定手机号」。
5. **适配车系数据**：使用固定枚举（别克/凯迪车型列表）还是作者自由填写；影响 H5/iOS 表单与筛选。
6. **审核标准**：ZIP 尺寸上限是否沿用 256 MiB、预览图最低要求、审核时限、批量通过规则。
7. **违规冻结算不算退款**：冻结时是否默认全额退款并撤销权益，还是仅停止交付、等待申诉。
8. **同名作品与重复包**：跨作者相同 SHA-256 是直接拒绝还是进入人工复核。
9. **第三期分享来源**：已确定——作者只能分享「自己投稿并通过」的作品；平台包在后台「分享审核」页逐套开启 `resale_allowed` 后才能被作者分享，默认关闭；每次分享生成来源记录并进入审核。
10. **iOS 发版**：确认在 macOS 构建签名；本工作区只能完成 Swift 代码与工程配置。

---

## 16. 本轮不改代码的说明

本方案只定义表结构、接口、改造点和分期计划。确认上述待定项后，按第一期范围开始落地；服务端、后台、H5、iOS、车机 APK 均按本文接口与状态机实现，避免后续返工。
