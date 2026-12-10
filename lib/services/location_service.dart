import 'dart:convert';
import 'dart:io';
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

  /// 地址来源标记：'amap'（高德门牌级）/ 'system'（系统粗略）/ ''（仅坐标）
  final String addressSource;

  final DateTime timestamp;

  LocationResult({
    required this.latitude,
    required this.longitude,
    required this.address,
    required this.shortAddress,
    required this.timestamp,
    this.addressSource = '',
  });

  String get coordText =>
      '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}';
}

/// 定位服务：GPS + 网络定位，逆地理编码优先高德（门牌级），失败回退系统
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
  ///
  /// [amapKey] 为高德开放平台 Web服务 Key。非空时优先使用高德逆地理编码，
  /// 可精确到门牌号；网络失败或 Key 无效时自动回退系统地理编码。
  static Future<LocationResult> getCurrentLocation({
    String amapKey = '',
  }) async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('定位服务未开启，请在系统设置中开启定位');
    }

    final position = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.best,
      timeLimit: const Duration(seconds: 15),
    );

    String address = '';
    String shortAddress = '';
    String source = '';

    // 1) 优先高德逆地理编码（门牌级）
    if (amapKey.trim().isNotEmpty) {
      try {
        final amap = await _resolveByAmap(
          position.latitude,
          position.longitude,
          amapKey.trim(),
        );
        if (amap != null && amap.address.isNotEmpty) {
          address = amap.address;
          shortAddress = amap.shortAddress;
          source = 'amap';
        }
      } catch (_) {
        // 高德失败，回退系统
      }
    }

    // 2) 回退系统地理编码（中文优先，失败再试默认）
    if (address.isEmpty) {
      try {
        address = await _resolveBySystem(
          position.latitude,
          position.longitude,
          'zh_CN',
        );
      } catch (_) {}
    }
    if (address.isEmpty) {
      try {
        address = await _resolveBySystem(
          position.latitude,
          position.longitude,
          null,
        );
      } catch (_) {}
    }
    if (address.isNotEmpty && source.isEmpty) {
      shortAddress = _extractShortName(address);
      source = 'system';
    }

    return LocationResult(
      latitude: position.latitude,
      longitude: position.longitude,
      address: address,
      shortAddress: shortAddress,
      addressSource: source,
      timestamp: position.timestamp ?? DateTime.now(),
    );
  }

  // ---------------- 高德逆地理编码 ----------------

  static final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);

  /// 高德逆地理编码（门牌级），失败返回 null
  static Future<_AmapResult?> _resolveByAmap(
    double lat,
    double lng,
    String key,
  ) async {
    // coordsys=gps：输入为 GPS(WGS-84) 坐标，由高德转换为 GCJ-02 后解析
    final uri = Uri.https('restapi.amap.com', '/v3/geocode/regeo', {
      'key': key,
      'location': '${lng.toStringAsFixed(6)},${lat.toStringAsFixed(6)}',
      'extensions': 'all',
      'coordsys': 'gps',
      'radius': '1000',
    });

    final request = await _httpClient.getUrl(uri);
    final response = await request.close().timeout(const Duration(seconds: 10));
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != 200) return null;

    final json = jsonDecode(body) as Map<String, dynamic>;
    if (json['status']?.toString() != '1') return null;
    final regeo = json['regeocode'] as Map<String, dynamic>?;
    if (regeo == null) return null;

    final formatted = (regeo['formatted_address'] ?? '').toString();
    final ac = regeo['addressComponent'] as Map<String, dynamic>? ?? {};

    final province = _str(ac['province']);
    final city = _str(ac['city']);
    final district = _str(ac['district']);
    final township = _str(ac['township']);

    // 门牌：streetNumber.street + number
    final streetNumber = ac['streetNumber'] as Map<String, dynamic>? ?? {};
    final street = _str(streetNumber['street']);
    final number = _str(streetNumber['number']);

    // 小区 / 楼宇
    final neighborhood = ac['neighborhood'] as Map<String, dynamic>? ?? {};
    final building = ac['building'] as Map<String, dynamic>? ?? {};
    final village = _firstStr(neighborhood['name']);
    final buildingName = _firstStr(building['name']);

    // 完整地址：formatted_address 已含省市区街道门牌，优先使用
    final address = formatted.isNotEmpty
        ? formatted
        : [province, city, district, township, street, number]
            .where((s) => s.isNotEmpty)
            .join('');

    // 小地名：乡镇街道 + 路 + 门牌 + 小区/楼宇（越靠后越具体）
    final shortParts = <String>[
      township,
      street,
      number,
      village,
      buildingName,
    ].where((s) => s.isNotEmpty).toList();
    final dedup = <String>[];
    for (final s in shortParts) {
      if (dedup.isEmpty || dedup.last != s) dedup.add(s);
    }
    final shortAddress = dedup.join('');

    return _AmapResult(address: address, shortAddress: shortAddress);
  }

  // ---------------- 系统地理编码 ----------------

  /// 系统逆地理编码并拼接完整地址
  static Future<String> _resolveBySystem(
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
    final parts = <String>[
      p.administrativeArea ?? '',
      p.locality ?? '',
      p.subAdministrativeArea ?? '',
      p.subLocality ?? '',
      p.thoroughfare ?? '',
      p.subThoroughfare ?? '',
      p.name ?? '',
    ];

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

  /// 从完整地址中提取小地名（取最后 3 段）
  static String _extractShortName(String address) {
    if (address.isEmpty) return '';
    final parts = address.split(' ').where((s) => s.isNotEmpty).toList();
    if (parts.length <= 3) return parts.join('');
    return parts.sublist(parts.length - 3).join('');
  }

  // ---------------- 工具 ----------------

  static String _str(dynamic v) => (v ?? '').toString().trim();
  static String _firstStr(dynamic v) {
    if (v is List && v.isNotEmpty) return v.first.toString().trim();
    return _str(v);
  }
}

class _AmapResult {
  final String address;
  final String shortAddress;
  _AmapResult({required this.address, required this.shortAddress});
}
