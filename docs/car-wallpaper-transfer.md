# 车机壁纸扫码传图

- 车机：制作壁纸 → 从手机接收。可接收单图或一组浅色、深色图片。
- CarVista iOS：我的壁纸 → 管理上传壁纸 → 上传车机壁纸。扫描二维码或输入配对码，使用现有设备凭证上传。
- H5：扫描车机二维码进入 /car-wallpaper/upload。无需管理员登录，扫码凭证只有本次上传权限。

上传只创建临时收件。车机确认接收并分别裁剪后，保存到我的壁纸。车机壁纸的替换还需要显式确认。

## API

- POST /v1/car-wallpaper/pair：生成配对码、上传链接和独立的车机领取凭证。上传凭证位于链接片段中，H5 读取后从地址栏移除。
- POST /v1/car-wallpaper/:code/upload/ios：验证现有 CarVista 设备 Bearer Token，记录设备归属。
- POST /v1/car-wallpaper/:code/upload/web：验证本次二维码的上传凭证。
- GET /v1/car-wallpaper/:code/inbox 和 GET /v1/car-wallpaper/:code/inbox/:mode：验证此次配对的车机领取凭证。
- DELETE /v1/car-wallpaper/:code/inbox：领完或取消时关闭会话和删除图片。

Multipart 字段为 single，或同时提交 light 和 dark。每张上传图片最大 20 MiB，服务端校验真实图片格式、规范化方向并去除原始元数据。会话等待上传 5 分钟，上传后保留 20 分钟。素材存放在 CARVISTA_DATA/car-wallpaper-inbox，与公开图库和壁纸分享码隔离。SQLite 新表由现有扩展初始化器创建。

## 联调

使用临时 SQLite 和独立数据目录。把 CARVISTA_PUBLIC_URL 指向运行 H5 的地址。Android 的 LocalTransferTest APK 通过 ADB reverse tcp:18787 tcp:18787 使用本机 API，正式 APK 使用 CarVista 的 HTTPS 地址。部署时 API 与 H5 需要一起更新。

## iOS 成品同步与群晖图库

- 群晖上传服务和 CarVista 用同一个 Compose 项目部署。在 `server-v2` 运行 `docker compose -f docker-compose.yml -f docker-compose.synology.yml up -d --build`。若旧群晖项目占用了 6055，切换时先停旧容器，保留上传目录与配置文件。
- 默认从 `/volume1/docker/buick` 构建上传服务并读取其中的 `.env`，继续使用 `uploads` 目录。可以在 CarVista 的 Compose 环境中设置 `SYN_UPLOAD_SOURCE`、`SYN_UPLOAD_ENV`、`SYN_UPLOADS_DIR` 覆盖路径。CarVista 网关提供 `/synology-upload/`，旧入口仍可代理到 6055。
- 把准备发布的 JPEG 或 PNG 放进群晖 `uploads/wallpapers`。这个目录向图库客户端公开，CarVista 使用只读挂载。手机和新版车机共用 `/v1/car-wallpaper/gallery`，列表只显示该目录下的有效图片。
- 在 iOS「图库 → 车机壁纸」选单图或浅深双图，进入「壁纸」页。双图可用缩略图切换，每张独立裁剪和调色。「应用到 CarPlay」使用当前选中的图片，「应用车机壁纸」将单图或浅深整组导出为 6008 × 934 成品并同步。首次同步时，在新版车机「我的壁纸 → 绑定手机」生成绑定码。车机打开或刷新「我的壁纸」后下载成品，完成入库才回报已同步，用户在车机确认替换。
- H5 继续通过上面的临时收件流程发送图片。iOS 的图库制作流程使用独立的 `/v1/car-wallpaper/sync` 接口。待同步图片存放在 SQLite 中，车机回执后清除图片内容并保留状态。
