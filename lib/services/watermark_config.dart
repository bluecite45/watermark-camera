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
  static const String _keyAnchor = 'watermark_anchor';
  static const String _keyOffsetX = 'watermark_offset_x';
  static const String _keyOffsetY = 'watermark_offset_y';
  static const String _keyAmapKey = 'watermark_amap_key';

  String customText; // 自定义文字
  bool showTime;
  bool showLocation;
  bool showAddress;
  double fontSize;

  /// 水印锚点位置（九宫格），默认左下
  WatermarkAnchor anchor;

  /// 相对锚点的水平偏移（相对照片宽度比例，-0.5 ~ 0.5）
  double offsetX;

  /// 相对锚点的垂直偏移（相对照片高度比例，-0.5 ~ 0.5）
  double offsetY;

  /// 高德开放平台 Web服务 Key（用于门牌级逆地理编码），空则回退系统定位
  String amapKey;

  WatermarkConfig({
    this.customText = '金纳船务',
    this.showTime = true,
    this.showLocation = true,
    this.showAddress = true,
    this.fontSize = 48,
    this.anchor = WatermarkAnchor.bottomLeft,
    this.offsetX = 0.0,
    this.offsetY = 0.0,
    this.amapKey = '',
  });

  /// 从本地读取配置
  static Future<WatermarkConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    return WatermarkConfig(
      customText: prefs.getString(_keyCustomText) ?? '金纳船务',
      showTime: prefs.getBool(_keyShowTime) ?? true,
      showLocation: prefs.getBool(_keyShowLocation) ?? true,
      showAddress: prefs.getBool(_keyShowAddress) ?? true,
      fontSize: prefs.getDouble(_keyFontSize) ?? 48,
      anchor: WatermarkAnchor.values[prefs.getInt(_keyAnchor) ??
          WatermarkAnchor.bottomLeft.index],
      offsetX: prefs.getDouble(_keyOffsetX) ?? 0.0,
      offsetY: prefs.getDouble(_keyOffsetY) ?? 0.0,
      amapKey: prefs.getString(_keyAmapKey) ?? '',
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
    await prefs.setInt(_keyAnchor, anchor.index);
    await prefs.setDouble(_keyOffsetX, offsetX);
    await prefs.setDouble(_keyOffsetY, offsetY);
    await prefs.setString(_keyAmapKey, amapKey.trim());
  }
}
