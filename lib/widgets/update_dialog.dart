import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/update_service.dart';

/// 更新对话框
///
/// [auto] 为 true 表示启动时自动检查触发（无新版本时静默），
/// 为 false 表示用户手动检查（无论结果都给出反馈）。
class UpdateDialog extends StatefulWidget {
  final String source;
  final String? fallbackSource;
  final bool auto;
  final String currentVersion;
  final UpdateInfo? initialInfo;

  const UpdateDialog({
    super.key,
    required this.source,
    required this.currentVersion,
    this.fallbackSource,
    this.auto = false,
    this.initialInfo,
  });

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _checking = true;
  String? _error;
  UpdateInfo? _info;
  bool _downloading = false;
  double _progress = 0;
  String? _downloadError;

  @override
  void initState() {
    super.initState();
    if (widget.initialInfo != null) {
      _info = widget.initialInfo;
      _checking = false;
    } else {
      _check();
    }
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
      _info = null;
    });
    try {
      final info = await UpdateService.check(
        source: widget.source,
        fallbackSource: widget.fallbackSource,
      );
      final newer = UpdateService.isNewer(info.version, widget.currentVersion);
      if (!mounted) return;
      setState(() {
        _checking = false;
        if (newer) _info = info;
      });
      if (!newer && !widget.auto) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('当前已是最新版本（${widget.currentVersion}）')),
          );
          Navigator.of(context).pop();
        }
      } else if (!newer && widget.auto) {
        if (mounted) Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _downloadAndInstall() async {
    final info = _info;
    if (info == null) return;
    if (!info.hasApk) {
      await _openDownloadPage();
      return;
    }
    setState(() {
      _downloading = true;
      _progress = 0;
      _downloadError = null;
    });
    try {
      final path = await UpdateService.downloadApk(
        info.apkUrl!,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      await UpdateService.installOrOpen(
        apkPath: path,
        downloadPageUrl: info.downloadPageUrl ?? info.apkUrl,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _openDownloadPage() async {
    final info = _info;
    if (info == null) return;
    final url = info.downloadPageUrl ?? info.apkUrl;
    if (url == null) return;
    try {
      await UpdateService.installOrOpen(apkPath: '', downloadPageUrl: url);
    } catch (e) {
      if (!mounted) return;
      setState(() => _downloadError = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isIOS = !kIsWeb && Platform.isIOS;
    Widget body;
    if (_checking) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 36),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('正在检查更新...'),
            ],
          ),
        ),
      );
    } else if (_error != null) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 40, color: Colors.grey),
            const SizedBox(height: 12),
            Text('检查失败：$_error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            TextButton(onPressed: _check, child: const Text('重试')),
          ],
        ),
      );
    } else if (_info == null) {
      body = const SizedBox.shrink();
    } else {
      final info = _info!;
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.system_update, color: Colors.blue, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '发现新版本 ${info.version}',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('当前版本：${widget.currentVersion}',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          if (info.changelog != null && info.changelog!.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(maxHeight: 160),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: Text(info.changelog!.trim(),
                    style: const TextStyle(fontSize: 13)),
              ),
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 6),
            Text('正在下载 ${(_progress * 100).round()}%',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ] else if (_downloadError != null) ...[
            const SizedBox(height: 12),
            Text('下载失败：$_downloadError',
                style: const TextStyle(fontSize: 12, color: Colors.red)),
          ],
        ],
      );
    }

    final actions = <Widget>[
      if (!_checking && _error != null)
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      if (!_checking && _info != null && !_downloading)
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后'),
        ),
      if (!_checking && _info != null && !_downloading)
        ElevatedButton(
          onPressed: _downloadAndInstall,
          child: Text(isIOS ? '前往下载' : '立即更新'),
        ),
    ];

    return AlertDialog(
      title: const Text('软件更新'),
      content: SingleChildScrollView(child: body),
      actions: actions,
    );
  }
}
