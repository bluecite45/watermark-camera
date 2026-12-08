import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';

/// 定位结果
class LocationResult {
  final double latitude;
  final double longitude;
  final String address;
  final DateTime timestamp;

  LocationResult({
    required this.latitude,
    required this.longitude,
    required this.address,
    required this.timestamp,
  });

  String get coordText =>
      '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}';
}

/// 定位服务：GPS + 网络定位，并反向解析地址
class LocationService {
  /// 检查定位权限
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
    // 确保服务开启
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('定位服务未开启，请在系统设置中开启定位');
    }

    // 获取位置
    final position = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.best,
      timeLimit: const Duration(seconds: 15),
    );

    // 逆地理编码获取地址
    String address = '';
    try {
      final placemarks = await placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      );
      if (placemarks.isNotEmpty) {
        final p = placemarks.first;
        final parts = [
          if (p.administrativeArea != null && p.administrativeArea!.isNotEmpty)
            p.administrativeArea,
          if (p.locality != null && p.locality!.isNotEmpty) p.locality,
          if (p.subLocality != null && p.subLocality!.isNotEmpty)
            p.subLocality,
          if (p.thoroughfare != null && p.thoroughfare!.isNotEmpty)
            p.thoroughfare,
        ];
        address = parts.join(' ');
      }
    } catch (_) {
      // 地址解析失败时仅保留坐标
      address = '';
    }

    return LocationResult(
      latitude: position.latitude,
      longitude: position.longitude,
      address: address,
      timestamp: position.timestamp ?? DateTime.now(),
    );
  }
}
