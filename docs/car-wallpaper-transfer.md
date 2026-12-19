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
