import 'dart:io';
import 'dart:typed_data';
import 'package:exif/exif.dart';
import 'package:image/image.dart' as img;
import 'location_service.dart';
import 'tamper_proof_service.dart';

/// 水印元数据
class WatermarkMeta {
  final String customText; // 自定义文字，如「金纳船务」
  final LocationResult location;
  final DateTime capturedAt;

  WatermarkMeta({
    required this.customText,
    required this.location,
    required this.capturedAt,
  });
}

/// EXIF 写入服务
///
/// 职责：
/// 1. 将定位写入标准 GPS EXIF 标签（GPSLatitude/GPSLongitude/GPSAltitude 等）。
/// 2. 将「定位 + 时间 + 自定义文字」签名后写入 UserComment 字段，实现防篡改。
class ExifService {
  /// 生成签名后的元数据 Map（供写入 UserComment）
  static Map<String, String> buildSignedMeta(WatermarkMeta meta) {
    final payload = <String, String>{
      'lat': meta.location.latitude.toString(),
      'lng': meta.location.longitude.toString(),
      'address': meta.location.address,
      'capturedAt': meta.capturedAt.toIso8601String(),
      'customText': meta.customText,
      'appId': 'JN-Watermark-Camera',
      'version': '1.0.0',
    };
    return TamperProofService.sign(payload);
  }

  /// 将水印元数据写入 JPEG 文件的 EXIF
  ///
  /// 返回写入成功与否。注意：`image` 库保存时会保留并追加 EXIF；
  /// 签名元数据写入 UserComment，标准 GPS 标签写入 GPSInfo。
  static Future<String> writeMetadataToJpeg(
    String srcPath,
    WatermarkMeta meta,
  ) async {
    final bytes = await File(srcPath).readAsBytes();
    final image = img.decodeJpg(bytes);
    if (image == null) {
      throw Exception('无法解码图片');
    }

    final signedMeta = buildSignedMeta(meta);
    final comment = TamperProofService.encodeToComment(signedMeta);

    // 使用 image 库写入 EXIF UserComment
    image.exif.imageIfd['UserComment'] = comment;

    // 写入标准 GPS 标签（lat/lng）
    _writeGpsExif(image, meta.location);

    final outBytes = img.encodeJpg(image, quality: 95);

    // 写回同一路径（或新路径）
    final outPath = srcPath.replaceAll('.jpg', '_wm.jpg');
    await File(outPath).writeAsBytes(outBytes);
    return outPath;
  }

  /// 将签名元数据直接写入「带水印的 JPEG 字节」，返回写入后的 JPEG 字节。
  ///
  /// 这是实际保存到图库的入口：确保用户拿到手的照片既烧录了画面水印，
  /// 又在 EXIF 中携带了防篡改签名。
  static Uint8List writeMetadataToJpegBytes(
    Uint8List jpegBytes,
    WatermarkMeta meta,
  ) {
    final image = img.decodeJpg(jpegBytes);
    if (image == null) {
      throw Exception('无法解码水印照片，签名写入失败');
    }

    final signedMeta = buildSignedMeta(meta);
    final comment = TamperProofService.encodeToComment(signedMeta);
    image.exif.imageIfd['UserComment'] = comment;
    _writeGpsExif(image, meta.location);

    return Uint8List.fromList(img.encodeJpg(image, quality: 92));
  }

  /// 将签名与 GPS 直接写入已解码的 [img.Image]（不重新编码）。
  /// 供渲染管线在后台 isolate 中调用：画布像素只需编码一次即可同时
  /// 烧录水印与写入 EXIF，避免「先编码再解码写 EXIF」的二次全图编解码。
  static void writeMetaToImage(img.Image image, WatermarkMeta meta) {
    final signedMeta = buildSignedMeta(meta);
    final comment = TamperProofService.encodeToComment(signedMeta);
    image.exif.imageIfd['UserComment'] = comment;
    _writeGpsExif(image, meta.location);
  }

  static void _writeGpsExif(img.Image image, LocationResult location) {
    final lat = location.latitude;
    final lng = location.longitude;

    // GPSLatitudeRef / GPSLatitude / GPSLongitudeRef / GPSLongitude
    final latRef = lat >= 0 ? 'N' : 'S';
    final lngRef = lng >= 0 ? 'E' : 'W';

    image.exif.imageIfd['GPSLatitudeRef'] = latRef;
    image.exif.imageIfd['GPSLatitude'] =
        _toDms(lat.abs()).map((e) => e.toStringAsFixed(4)).join(',');
    image.exif.imageIfd['GPSLongitudeRef'] = lngRef;
    image.exif.imageIfd['GPSLongitude'] =
        _toDms(lng.abs()).map((e) => e.toStringAsFixed(4)).join(',');
    image.exif.imageIfd['GPSAltitudeRef'] = '0';
    image.exif.imageIfd['GPSAltitude'] = '0/1';
  }

  /// 十进制转度分秒
  static List<double> _toDms(double value) {
    final d = value.floorToDouble();
    final mFull = (value - d) * 60;
    final m = mFull.floorToDouble();
    final s = (mFull - m) * 60;
    return [d, m, s];
  }

  /// 校验照片 EXIF 中的签名是否有效（验真入口）
  static Future<bool> verifyJpeg(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final data = await readExifFromBytes(bytes);
      final comment = data['Image UserComment'] ?? data['UserComment'];
      if (comment == null) return false;

      final meta = TamperProofService.decodeFromComment(comment.toString());
      if (meta.isEmpty) return false;
      return TamperProofService.verify(meta);
    } catch (_) {
      return false;
    }
  }
}
