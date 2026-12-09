import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';

/// 定位结果
class LocationResult {
  final double latitude;
  final double longitude;

  /// 完整地址（省 + 市 + 区 + 街道 + 门牌）
  final String address;

  /// 小地名（区/街道/门牌/地点名），用于状态栏与水印优先显示
  final String shortAddress;

  final DateTime timestamp;

  LocationResult({
    required this.latitude,
    required this.longitude,
    required this.address,
    required this.shortAddress,
    required this.timestamp,
  });

  String get coordText =>
      '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}';
}

/// 定位服务：GPS + 网络定位，并反向解析地址
class LocationService {
  /// 检查定位服务是否开启
  static Future<bool> checkPermission() async {
    return await Geolocator.isLocationServiceEnabled();
  }

  /// 申请定位权限
  static Future<bool> requestPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      return false;
    }
    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  /// 获取当前位置（高精度，含地址解析）
  static Future<LocationResult> getCurrentLocation() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('定位服务未开启，请在系统设置中开启定位');
    }

    final position = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.best,
      timeLimit: const Duration(seconds: 15),
    );

    // 逆地理编码：优先中文 locale，失败则退回系统默认
    String address = '';
    String shortAddress = '';
    try {
      address = await _resolveAddress(
        position.latitude,
        position.longitude,
        'zh_CN',
      );
    } catch (_) {
      // 忽略，尝试系统默认 locale
    }
    if (address.isEmpty) {
      try {
        address = await _resolveAddress(
          position.latitude,
          position.longitude,
          null,
        );
      } catch (_) {
        address = '';
      }
    }
    shortAddress = _extractShortName(address);

    return LocationResult(
      latitude: position.latitude,
      longitude: position.longitude,
      address: address,
      shortAddress: shortAddress,
      timestamp: position.timestamp ?? DateTime.now(),
    );
  }

  /// 反向解析并拼接完整地址
  static Future<String> _resolveAddress(
    double lat,
    double lng,
    String? locale,
  ) async {
    final placemarks = await placemarkFromCoordinates(
      lat,
      lng,
      localeIdentifier: locale,
    );
    if (placemarks.isEmpty) return '';

    final p = placemarks.first;
    // 完整地址字段：省 → 市 → 区 → 街道 → 门牌 → 地点名
    final parts = <String>[
      p.administrativeArea ?? '',
      p.locality ?? '',
      p.subAdministrativeArea ?? '',
      p.subLocality ?? '',
      p.thoroughfare ?? '',
      p.subThoroughfare ?? '',
      p.name ?? '',
    ];

    // 清洗：去空、去首尾空格、相邻去重、去掉被更长字段包含的子串
    final cleaned = <String>[];
    for (final raw in parts) {
      final s = raw.trim();
      if (s.isEmpty || cleaned.contains(s)) continue;
      final covered = cleaned.any((c) => c.contains(s) && c.length > s.length);
      if (covered) continue;
      cleaned.removeWhere((c) => s.contains(c) && s.length > c.length);
      cleaned.add(s);
    }
    return cleaned.join(' ');
  }

  /// 从完整地址中提取「小地名」（区 / 街道 / 门牌 / 地点名）
  ///
  /// 用于在状态栏等窄空间优先显示具体位置，避免被省略号截断后只剩省市。
  static String _extractShortName(String address) {
    if (address.isEmpty) return '';
    final parts = address.split(' ').where((s) => s.isNotEmpty).toList();
    // 取后半段（越靠后越具体），最多 3 段
    if (parts.length <= 3) return parts.join('');
    return parts.sublist(parts.length - 3).join('');
  }
}
