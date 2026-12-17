import 'package:shared_preferences/shared_preferences.dart';

/// 水印位置锚点（九宫格）
enum WatermarkAnchor {
  topLeft,
  topCenter,
  topRight,
  centerLeft,
  center,
  centerRight,
  bottomLeft,
  bottomCenter,
  bottomRight,
}

/// 水印配置（可编辑）
class WatermarkConfig {
  static const String _keyCustomText = 'watermark_custom_text';
  static const String _keyShowTime = 'watermark_show_time';
  static const String _keyShowLocation = 'watermark_show_location';
  static const String _keyShowAddress = 'watermark_show_address';
  static const String _keyFontSize = 'watermark_font_size';
  static const String _keyResolution = 'watermark_resolution';
  static const String _keyVideoQuality = 'watermark_video_quality';
  static const String _keyRecordAudio = 'watermark_record_audio';
  static const String _keyAnchor = 'watermark_anchor';
  static const String _keyOffsetX = 'watermark_offset_x';
  static const String _keyOffsetY = 'watermark_offset_y';
  static const String _keyAmapKey = 'watermark_amap_key';
  static const String _keyRotateForLandscape = 'watermark_rotate_landscape';
  static const String _keyAutoCheckUpdate = 'auto_check_update';
  static const String _keyUpdateSource = 'update_source';

  /// 默认更新源（Gitee，国内直连）
  static const String defaultUpdateSource =
      'https://gitee.com/api/v5/repos/bluecite/watermark-camera/releases/latest';

  /// GitHub 备用源
  static const String githubUpdateSource =
      'https://api.github.com/repos/bluecite45/watermark-camera/releases/latest';

  String customText; // 自定义文字
  bool showTime;
  bool showLocation;
  bool showAddress;
  double fontSize;

  /// 拍照分辨率档位：low/medium/high/veryHigh，默认 medium（标准，兼顾清晰与性能）
  String resolution;

  /// 录像质量档位：low/medium/high/veryHigh，默认 medium（480p，兼顾清晰与流畅）
  String videoQuality;

  /// 录像时是否录制声音，默认关闭（静音录像，避免录音权限打扰）
  bool recordAudio;

  /// 水印锚点位置（九宫格），默认左下
  WatermarkAnchor anchor;

  /// 相对锚点的水平偏移（相对照片宽度比例，-0.5 ~ 0.5）
  double offsetX;

  /// 相对锚点的垂直偏移（相对照片高度比例，-0.5 ~ 0.5）
  double offsetY;

  /// 高德开放平台 Web服务 Key（用于门牌级逆地理编码），空则回退系统定位
  String amapKey;

  /// 横屏照片上将水印旋转 90°，横屏握持观看时文字正向
  bool rotateForLandscape;

  /// 启动时自动检查更新
  bool autoCheckUpdate;

  /// 更新源地址（GitHub Releases API 或自定义 JSON）
  String updateSource;

  WatermarkConfig({
    this.customText = '金纳船务',
    this.showTime = true,
    this.showLocation = true,
    this.showAddress = true,
    this.fontSize = 48,
    this.resolution = 'medium',
    this.videoQuality = 'medium',
    this.recordAudio = false,
    this.anchor = WatermarkAnchor.bottomLeft,
    this.offsetX = 0.0,
    this.offsetY = 0.0,
    this.amapKey = '',
    this.rotateForLandscape = true,
    this.autoCheckUpdate = true,
    this.updateSource = defaultUpdateSource,
  });

  /// 从本地读取配置
  static Future<WatermarkConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final rawAnchor = prefs.getInt(_keyAnchor) ?? WatermarkAnchor.bottomLeft.index;
    final anchorIndex = (rawAnchor >= 0 && rawAnchor < WatermarkAnchor.values.length)
        ? rawAnchor
        : WatermarkAnchor.bottomLeft.index;
    return WatermarkConfig(
      customText: prefs.getString(_keyCustomText) ?? '金纳船务',
      showTime: prefs.getBool(_keyShowTime) ?? true,
      showLocation: prefs.getBool(_keyShowLocation) ?? true,
      showAddress: prefs.getBool(_keyShowAddress) ?? true,
      fontSize: prefs.getDouble(_keyFontSize) ?? 48,
      resolution: prefs.getString(_keyResolution) ?? 'medium',
      videoQuality: prefs.getString(_keyVideoQuality) ?? 'medium',
      recordAudio: prefs.getBool(_keyRecordAudio) ?? false,
      anchor: WatermarkAnchor.values[anchorIndex],
      offsetX: prefs.getDouble(_keyOffsetX) ?? 0.0,
      offsetY: prefs.getDouble(_keyOffsetY) ?? 0.0,
      amapKey: prefs.getString(_keyAmapKey) ?? '',
      rotateForLandscape: prefs.getBool(_keyRotateForLandscape) ?? true,
      autoCheckUpdate: prefs.getBool(_keyAutoCheckUpdate) ?? true,
      updateSource: prefs.getString(_keyUpdateSource) ?? defaultUpdateSource,
    );
  }

  /// 保存配置
  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyCustomText, customText);
    await prefs.setBool(_keyShowTime, showTime);
    await prefs.setBool(_keyShowLocation, showLocation);
    await prefs.setBool(_keyShowAddress, showAddress);
    await prefs.setDouble(_keyFontSize, fontSize);
    await prefs.setString(_keyResolution, resolution);
    await prefs.setString(_keyVideoQuality, videoQuality);
    await prefs.setBool(_keyRecordAudio, recordAudio);
    await prefs.setInt(_keyAnchor, anchor.index);
    await prefs.setDouble(_keyOffsetX, offsetX);
    await prefs.setDouble(_keyOffsetY, offsetY);
    await prefs.setString(_keyAmapKey, amapKey.trim());
    await prefs.setBool(_keyRotateForLandscape, rotateForLandscape);
    await prefs.setBool(_keyAutoCheckUpdate, autoCheckUpdate);
    await prefs.setString(_keyUpdateSource, updateSource.trim());
  }
}
