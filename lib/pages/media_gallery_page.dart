import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:video_player/video_player.dart';

import '../services/media_store_service.dart';

/// 媒体查看页：浏览本 App 拍摄的照片与视频，支持预览/播放、验真与删除
class MediaGalleryPage extends StatefulWidget {
  const MediaGalleryPage({super.key});

  @override
  State<MediaGalleryPage> createState() => _MediaGalleryPageState();
}

class _MediaGalleryPageState extends State<MediaGalleryPage> {
  List<MediaRecord> _records = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await MediaStoreService.loadAll();
    if (!mounted) return;
    setState(() {
      _records = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的作品'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
            tooltip: '刷新',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _records.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.photo_library_outlined,
                          size: 64, color: Colors.grey),
                      SizedBox(height: 12),
                      Text('暂无作品', style: TextStyle(color: Colors.grey)),
                      SizedBox(height: 6),
                      Text('拍摄的照片与视频会显示在这里',
                          style: TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(8),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 6,
                    mainAxisSpacing: 6,
                  ),
                  itemCount: _records.length,
                  itemBuilder: (context, index) {
                    final r = _records[index];
                    return _buildThumb(r);
                  },
                ),
    );
  }

  Widget _buildThumb(MediaRecord record) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => MediaViewerPage(record: record),
        ),
      ).then((_) => _load()),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (record.isVideo)
              const ColoredBox(
                color: Colors.black87,
                child: Icon(Icons.videocam, color: Colors.white70, size: 40),
              )
            else
              Image.file(
                File(record.filePath),
                fit: BoxFit.cover,
                cacheWidth: 360,
                errorBuilder: (_, __, ___) => const ColoredBox(
                  color: Colors.black12,
                  child: Icon(Icons.broken_image, color: Colors.grey),
                ),
              ),
            Positioned(
              left: 4,
              top: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  record.isVideo ? '视频' : '照片',
                  style: const TextStyle(color: Colors.white, fontSize: 10),
                ),
              ),
            ),
            if (record.isVideo)
              const Center(
                child: Icon(Icons.play_circle_fill,
                    color: Colors.white, size: 44),
              ),
          ],
        ),
      ),
    );
  }
}

/// 单个媒体查看/播放页
class MediaViewerPage extends StatefulWidget {
  final MediaRecord record;

  const MediaViewerPage({super.key, required this.record});

  @override
  State<MediaViewerPage> createState() => _MediaViewerPageState();
}

class _MediaViewerPageState extends State<MediaViewerPage> {
  VideoPlayerController? _videoController;
  bool _videoReady = false;
  bool _videoInitializing = false;
  String? _videoError;
  bool _lastPlaying = false;

  @override
  void initState() {
    super.initState();
    if (widget.record.isVideo) _initVideo();
  }

  Future<void> _initVideo() async {
    if (_videoInitializing) return;
    _videoInitializing = true;
    final old = _videoController;
    _videoController = null;
    _videoReady = false;
    _videoError = null;
    _lastPlaying = false;
    try {
      old?.removeListener(_onVideoStateChanged);
      await old?.dispose();
    } catch (_) {}
    if (!mounted) {
      _videoInitializing = false;
      return;
    }
    if (widget.record.isVideo) setState(() {});

    final c = VideoPlayerController.file(File(widget.record.filePath));
    _videoController = c;
    c.addListener(_onVideoStateChanged);
    try {
      await c.initialize();
      // 初始化期间页面可能已关闭或发起重试
      if (!mounted || !identical(_videoController, c)) {
        c.removeListener(_onVideoStateChanged);
        try {
          await c.dispose();
        } catch (_) {}
        return;
      }
      setState(() {
        _videoReady = true;
        _videoError = null;
      });
      await c.play();
    } catch (e) {
      if (identical(_videoController, c)) {
        _videoController = null;
        _videoReady = false;
      }
      c.removeListener(_onVideoStateChanged);
      try {
        await c.dispose();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _videoError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      _videoInitializing = false;
    }
  }

  /// 仅在播放/暂停状态变化时重建，避免进度更新导致高频刷新
  void _onVideoStateChanged() {
    final playing = _videoController?.value.isPlaying ?? false;
    if (playing != _lastPlaying && mounted) {
      _lastPlaying = playing;
      setState(() {});
    }
  }

  @override
  void dispose() {
    final c = _videoController;
    _videoController = null;
    c?.removeListener(_onVideoStateChanged);
    c?.dispose();
    super.dispose();
  }

  /// 内置播放器失败时的兜底：交给系统播放器播放本地文件。
  Future<void> _openWithSystemPlayer() async {
    final result = await OpenFilex.open(widget.record.filePath);
    if (!mounted) return;
    if (result.type != ResultType.done) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('系统播放器打开失败：${result.message}')),
      );
    }
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('删除作品'),
        content: const Text('删除后无法恢复，且会同时从本地作品列表移除。\n系统图库中的副本需手动删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      // 删除前先暂停并释放视频控制器，避免占用的文件句柄导致删除失败
      final c = _videoController;
      if (c != null) {
        try {
          await c.pause();
        } catch (_) {}
      }
      await MediaStoreService.delete(widget.record);
      if (mounted) Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.record;
    final verified = r.verifySignature();
    final time = DateFormat('yyyy-MM-dd HH:mm:ss').format(r.createdAt);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(r.isVideo ? '视频预览' : '照片预览',
            style: const TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete, color: Colors.white),
            onPressed: _confirmDelete,
            tooltip: '删除',
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: r.isVideo
                  ? (_videoError != null
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline,
                                  color: Colors.orangeAccent, size: 48),
                              const SizedBox(height: 12),
                              Text(
                                '视频加载失败：$_videoError',
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 13),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  OutlinedButton(
                                    onPressed: _initVideo,
                                    child: const Text('重试'),
                                  ),
                                  const SizedBox(width: 12),
                                  ElevatedButton(
                                    onPressed: _openWithSystemPlayer,
                                    child: const Text('用系统播放器打开'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        )
                      : (_videoReady && _videoController != null
                          ? AspectRatio(
                              aspectRatio: _videoController!.value.aspectRatio,
                              child: VideoPlayer(_videoController!),
                            )
                          : const CircularProgressIndicator(
                              color: Colors.white)))
                  : InteractiveViewer(
                      minScale: 0.5,
                      maxScale: 4.0,
                      child: Image.file(
                        File(r.filePath),
                        errorBuilder: (_, __, ___) => const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.broken_image,
                                color: Colors.white54, size: 56),
                            SizedBox(height: 8),
                            Text('图片加载失败',
                                style: TextStyle(color: Colors.white54)),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
          if (r.isVideo && _videoReady && _videoController != null)
            VideoProgressIndicator(
              _videoController!,
              allowScrubbing: true,
              colors: const VideoProgressColors(
                playedColor: Colors.redAccent,
                bufferedColor: Colors.grey,
                backgroundColor: Colors.white24,
              ),
            ),
          if (r.isVideo && _videoReady && _videoController != null)
            IconButton(
              icon: Icon(
                _videoController!.value.isPlaying
                    ? Icons.pause_circle_filled
                    : Icons.play_circle_filled,
                color: Colors.white,
                size: 40,
              ),
              onPressed: () {
                setState(() {
                  if (_videoController!.value.isPlaying) {
                    _videoController!.pause();
                  } else {
                    _videoController!.play();
                  }
                });
              },
            ),
          Container(
            width: double.infinity,
            color: const Color(0xFF1C1C1C),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      verified ? Icons.verified_user : Icons.warning_amber,
                      color: verified ? Colors.greenAccent : Colors.orangeAccent,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      verified ? '元数据校验通过（未被篡改）' : '元数据校验未通过',
                      style: TextStyle(
                        color: verified ? Colors.greenAccent : Colors.orangeAccent,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _infoLine('拍摄时间', time),
                _infoLine('水印文字', r.customText.isEmpty ? '—' : r.customText),
                _infoLine('坐标', r.coordText.isEmpty ? '—' : r.coordText),
                _infoLine('地址', r.address.isEmpty ? '—' : r.address),
                _infoLine(
                  '文件大小',
                  '${(r.fileSize / 1024 / 1024).toStringAsFixed(2)} MB',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 68,
            child: Text(label,
                style: const TextStyle(color: Colors.grey, fontSize: 12)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(color: Colors.white, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
