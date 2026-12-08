# 水印相机（Watermark Camera）

自动定位、定位信息防篡改、自动保存到系统图库、可编辑水印信息的跨平台相机 App（Android + iOS）。

## 功能特性

| 功能 | 说明 |
|------|------|
| 自动定位 | GPS + 网络定位，自动反向解析地址 |
| 定位防篡改 | 定位/时间/文字打包后 HMAC-SHA256 签名，写入 EXIF，篡改即校验失败 |
| 自动存图库 | 拍照后自动保存到系统相册（相册名「水印相机」） |
| 可编辑水印 | 自定义文字（默认「金纳船务」）、时间、坐标、地址、字号均可配置 |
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

## 权限说明

- **Android**：相机、精确定位、粗略定位、网络、媒体读取（`AndroidManifest.xml` 已声明）。
- **iOS**：相机、定位（使用时）、相册写入（`Info.plist` 已声明）。

## 注意事项

1. iOS 必须使用真实设备测试（模拟器无相机/定位）。
2. 安卓 13+ 相册写入使用细分权限，`gal` 插件已处理。
3. 生产上线前，请替换 `tamper_proof_service.dart` 中的内置密钥为服务端密钥。
