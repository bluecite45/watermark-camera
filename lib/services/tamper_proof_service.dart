import 'dart:convert';
import 'package:crypto/crypto.dart';

/// 水印防篡改签名服务
///
/// 设计目标：定位坐标、时间戳、自定义文字等信息一旦写入照片 EXIF，
/// 任何对其中字段的修改都会导致 HMAC-SHA256 签名校验失败，
/// 从而实现对「定位信息不可更改」的密码学保障。
///
/// 原理：
/// 1. 将需要保护的字段按固定顺序拼接成规范字符串（canonical string）。
/// 2. 使用内置密钥计算 HMAC-SHA256 得到签名。
/// 3. 签名与字段一并写入 EXIF 的 UserComment 字段。
/// 4. 验真时重新计算签名并比对，不一致即说明被篡改。
class TamperProofService {
  // 内置签名密钥（生产环境建议改为服务端下发或混淆存储）
  static const String _secretKey =
      'JN-Shipping-Watermark-Key-2026-v1-@#%&';

  /// 生成水印元数据签名
  ///
  /// [payload] 为需要保护的字段键值对（lat, lng, address, time, text 等）。
  /// 返回 [payload] 与 [signature] 的组合 Map。
  static Map<String, String> sign(Map<String, String> payload) {
    final canonical = _canonicalize(payload);
    final signature = _hmacSha256(canonical);
    return {
      ...payload,
      'signature': signature,
      'algorithm': 'HMAC-SHA256',
    };
  }

  /// 校验签名是否有效
  ///
  /// [data] 为包含 signature 字段的完整数据。返回是否未被篡改。
  static bool verify(Map<String, String> data) {
    final signature = data['signature'];
    if (signature == null || signature.isEmpty) return false;

    // 去掉签名本身，还原被签名的原始字段
    final payload = Map<String, String>.from(data)
      ..remove('signature')
      ..remove('algorithm');

    final expected = _hmacSha256(_canonicalize(payload));
    return _constantTimeEquals(expected, signature);
  }

  /// 规范化字符串：字段按 key 字典序排序后拼接 key=value
  static String _canonicalize(Map<String, String> payload) {
    final keys = payload.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final k in keys) {
      buffer.write('$k=${payload[k]}&');
    }
    return buffer.toString();
  }

  static String _hmacSha256(String message) {
    final hmac = Hmac(sha256, utf8.encode(_secretKey));
    final digest = hmac.convert(utf8.encode(message));
    return digest.toString();
  }

  /// 常量时间比较，避免时序攻击
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var result = 0;
    for (var i = 0; i < a.length; i++) {
      result |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return result == 0;
  }

  /// 将元数据（含签名）序列化为 JSON，用于写入 EXIF UserComment
  static String encodeToComment(Map<String, String> signedData) {
    return jsonEncode(signedData);
  }

  /// 从 EXIF UserComment 解析元数据
  static Map<String, String> decodeFromComment(String? comment) {
    if (comment == null || comment.isEmpty) return {};
    try {
      final decoded = jsonDecode(comment);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {
      // 非 JSON 格式，返回空
    }
    return {};
  }
}
