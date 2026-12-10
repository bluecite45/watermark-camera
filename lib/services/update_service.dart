import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'watermark_config.dart';

/// 最新版本信息
class UpdateInfo {
  final String version;
  final String? changelog;
  final String? apkUrl;
  final String? downloadPageUrl;
  final int apkSize;

  const UpdateInfo({
    required this.version,
    this.changelog,
    this.apkUrl,
    this.downloadPageUrl,
    this.apkSize = 0,
  });

  bool get hasApk => apkUrl != null && apkUrl!.isNotEmpty;
}

/// 自动更新服务
///
/// 更新源支持两种格式：
/// 1. Gitee / GitHub Releases API（默认 Gitee，见 WatermarkConfig）
/// 2. 自定义 JSON：{"version":"1.4.0","apkUrl":"https://...","changelog":"...","downloadPageUrl":"..."}
class UpdateService {
  UpdateService._();

  /// 获取当前应用版本（形如 1.4.0+4）
  static Future<String> currentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final v = info.version.trim();
      return info.buildNumber.isEmpty ? v : '$v+${info.buildNumber}';
    } catch (_) {
      return '0.0.0';
    }
  }

  /// 从更新源检查最新版本。
  /// [fallbackSource] 为主源失败时自动尝试的备用源（如 GitHub）。
  static Future<UpdateInfo> check({
    String source = WatermarkConfig.defaultUpdateSource,
    String? fallbackSource,
  }) async {
    try {
      return await _checkOnce(source);
    } catch (e) {
      if (fallbackSource == null ||
          fallbackSource.trim().isEmpty ||
          fallbackSource.trim() == source.trim()) {
        rethrow;
      }
      return await _checkOnce(fallbackSource);
    }
  }

  static Future<UpdateInfo> _checkOnce(String source) async {
    final uri = Uri.parse(source.trim());
    final response = await http
        .get(
          uri,
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'watermark-camera-updater',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('更新源返回 ${response.statusCode}');
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw Exception('更新源响应格式错误');
    }
    if (decoded is! Map<String, dynamic>) {
      throw Exception('更新源响应格式错误');
    }

    final data = decoded;

    // GitHub Releases API 结构
    final tag = data['tag_name'] as String?;
    if (tag != null) {
      final assets = data['assets'];
      Map<String, dynamic>? apkAsset;
      if (assets is List) {
        for (final a in assets) {
          if (a is Map<String, dynamic>) {
            final name = (a['name'] as String? ?? '').toLowerCase();
            final url = a['browser_download_url'] as String? ?? '';
            if (name.endsWith('.apk') || url.toLowerCase().endsWith('.apk')) {
              apkAsset = a;
              break;
            }
          }
        }
      }
      return UpdateInfo(
        version: _normalizeVersion(tag),
        changelog: data['body'] as String?,
        apkUrl: apkAsset?['browser_download_url'] as String?,
        apkSize: (apkAsset?['size'] as num?)?.toInt() ?? 0,
        downloadPageUrl: data['html_url'] as String?,
      );
    }

    // 自定义 JSON 结构
    final version = data['version'] as String?;
    if (version == null || version.isEmpty) {
      throw Exception('更新源缺少版本信息');
    }
    return UpdateInfo(
      version: _normalizeVersion(version),
      changelog: data['changelog'] as String?,
      apkUrl: data['apkUrl'] as String?,
      apkSize: (data['apkSize'] as num?)?.toInt() ?? 0,
      downloadPageUrl: data['downloadPageUrl'] as String?,
    );
  }

  /// 比较远程版本是否高于本地版本
  static bool isNewer(String remote, String local) =>
      _compare(_normalizeVersion(remote), _normalizeVersion(local)) > 0;

  /// 下载 APK，返回本地文件路径。进度回调 [0.0, 1.0]
  static Future<String> downloadApk(
    String url, {
    void Function(double progress)? onProgress,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    request.headers['User-Agent'] = 'watermark-camera-updater';
    final response = await request.send().timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw Exception('下载失败（HTTP ${response.statusCode}）');
    }

    final dir = await getApplicationDocumentsDirectory();
    final updateDir = Directory('${dir.path}/updates');
    if (!await updateDir.exists()) await updateDir.create(recursive: true);
    final outPath = '${updateDir.path}/app-update.apk';
    final out = File(outPath);
    if (await out.exists()) await out.delete();

    final total = response.contentLength ?? 0;
    var received = 0;
    final sink = out.openWrite();
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress?.call((received / total).clamp(0.0, 1.0));
        }
      }
    } finally {
      await sink.close();
    }

    final size = await out.length();
    if (size < 1024 * 100) {
      throw Exception('下载文件异常，请重试');
    }
    return outPath;
  }

  /// 安装 APK（Android）。iOS 无侧载能力，仅打开下载页。
  static Future<void> installOrOpen({
    required String apkPath,
    String? downloadPageUrl,
  }) async {
    if (kIsWeb || Platform.isIOS || Platform.isMacOS) {
      final url = downloadPageUrl;
      if (url != null && url.isNotEmpty) {
        final uri = Uri.parse(url);
        if (await canLaunchUrl(uri)) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
          return;
        }
      }
      throw Exception('当前系统不支持自动安装，请前往发布页手动下载');
    }

    final result = await OpenFilex.open(
      apkPath,
      type: 'application/vnd.android.package-archive',
    );
    if (result.type != ResultType.done) {
      throw Exception('无法发起安装：${result.message}（请允许安装未知来源应用）');
    }
  }

  /// 规范化版本号：去掉 v 前缀与 +build 号，保留 x.y.z
  static String _normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    final dash = s.indexOf('-');
    if (dash >= 0) s = s.substring(0, dash);
    return s.isEmpty ? '0.0.0' : s;
  }

  /// 语义化版本比较：a > b 返回 1，a < b 返回 -1，相等返回 0
  static int _compare(String a, String b) {
    final pa = a.split('.').map(_parseInt).toList();
    final pb = b.split('.').map(_parseInt).toList();
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x > y) return 1;
      if (x < y) return -1;
    }
    return 0;
  }

  static int _parseInt(String s) => int.tryParse(s) ?? 0;
}
