# 水印相机（Watermark Camera）

自动定位、定位信息防篡改、自动保存到系统图库、可编辑水印信息的跨平台相机 App（Android + iOS）。

## 功能特性

| 功能 | 说明 |
|------|------|
| 自动定位 | GPS + 网络定位，自动反向解析地址 |
| 定位防篡改 | 定位/时间/文字打包后 HMAC-SHA256 签名，写入 EXIF，篡改即校验失败 |
| 自动存图库 | 拍照后自动保存到系统相册（相册名「水印相机」） |
| 可编辑水印 | 自定义文字（默认「金纳船务」）、时间、坐标、地址、字号、位置均可配置 |
| 门牌级定位 | 可填入高德 Web 服务 Key，逆地理编码精确到门牌号 |
| 自动更新 | 启动后台静默检查 / 手动检查，下载最新版 APK 并调起系统安装 |
| 双端支持 | Flutter 一套代码，编译 Android APK / iOS IPA |

## 防篡改技术方案

1. 拍照后，将「经纬度、地址、时间戳、自定义文字、App 标识、版本号」按字典序拼接成规范字符串。
2. 使用内置密钥计算 HMAC-SHA256 签名。
3. 签名 + 原始字段序列化为 JSON，写入照片 EXIF 的 `UserComment` 字段。
4. 同时将标准 GPS 坐标写入 `GPSLatitude` / `GPSLongitude` 等 EXIF 标签。
5. 验真时重新计算签名比对，任何字段被改动即判定为「已被篡改」。

> 画面水印（Canvas 烧录）与 EXIF 签名（元数据校验）双重保障。
> 生产环境建议将密钥改为服务端下发或混淆存储，以提升安全性。

## 目录结构

```
lib/
├── main.dart                     # 入口
├── pages/
│   └── camera_page.dart          # 相机页 + 设置页
└── services/
    ├── location_service.dart     # 定位 + 逆地理编码
    ├── tamper_proof_service.dart # HMAC-SHA256 签名（防篡改核心）
    ├── exif_service.dart         # EXIF 读写（GPS + 签名写入）
    ├── watermark_renderer.dart   # Canvas 水印渲染
    ├── gallery_service.dart      # 自动保存图库
    └── watermark_config.dart     # 水印配置持久化
```

## 环境要求

- Flutter SDK >= 3.0
- Android：Android Studio + Android SDK（含 JDK 17）
- iOS：macOS + Xcode（iOS 仅能在 macOS 编译）

## 构建步骤

### 1. 安装 Flutter SDK

```bash
# 下载 Flutter（以官方稳定版为准）
# https://docs.flutter.dev/get-started/install

# 验证
flutter doctor
```

### 2. 安装依赖

```bash
cd watermark-camera
flutter pub get
```

### 3. 构建 Android APK

```bash
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

### 4. 构建 iOS（需 macOS）

```bash
flutter build ipa --release
# 产物：build/ios/ipa/*.ipa
```

## 关键依赖

| 依赖 | 用途 |
|------|------|
| `camera` | 相机取景与拍照 |
| `geolocator` / `geocoding` | 定位 + 地址解析 |
| `exif` / `image` | EXIF 读写 |
| `gal` | 保存到系统图库 |
| `crypto` | HMAC-SHA256 签名 |
| `permission_handler` | 权限管理 |
| `shared_preferences` | 水印配置持久化 |
| `package_info_plus` / `http` | 版本读取与更新检查 |
| `open_filex` / `url_launcher` | 下载后安装 APK / 打开发布页 |

## 自动更新

应用启动后延迟 2 秒后台静默检查新版本；也可在「设置 → 自动更新 → 检查更新」手动触发。
发现新版本时弹窗展示更新说明，点击「立即更新」下载 APK 并调起系统安装界面（需允许「安装未知应用」）。

更新源可在设置页配置，格式为返回如下 JSON 的 HTTP 地址：

```json
{"version":"1.4.0","apkUrl":"https://.../app.apk","changelog":"更新说明","downloadPageUrl":"https://.../releases"}
```

默认源为 **Gitee**（国内直连，返回结构与 GitHub 兼容）：

```
https://gitee.com/api/v5/repos/bluecite/watermark-camera/releases/latest
```

备用源为 GitHub Releases API：

```
https://api.github.com/repos/bluecite45/watermark-camera/releases/latest
```

**主备自动回退**：主源检查失败时自动尝试备用源；国内默认 Gitee，网络异常时自动切 GitHub。
设置页可一键选择「Gitee（国内）」或「GitHub（备用）」预设，也可填入自定义源地址（此时以 Gitee 兜底）。

## 权限说明

- **Android**：相机、精确定位、粗略定位、网络、媒体读取、安装未知应用（`AndroidManifest.xml` 已声明）。
- **iOS**：相机、定位（使用时）、相册写入（`Info.plist` 已声明）。

## 注意事项

1. iOS 必须使用真实设备测试（模拟器无相机/定位）。
2. 安卓 13+ 相册写入使用细分权限，`gal` 插件已处理。
3. 生产上线前，请替换 `tamper_proof_service.dart` 中的内置密钥为服务端密钥。
