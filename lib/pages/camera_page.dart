import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/location_service.dart';
import '../services/watermark_config.dart';
import '../services/watermark_renderer.dart';
import '../services/exif_service.dart';
import '../services/gallery_service.dart';
import '../services/media_store_service.dart';
import '../services/update_service.dart';
import '../widgets/update_dialog.dart';
import 'media_gallery_page.dart';

/// 相机主页面
class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage>
    with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;
  bool _isInitialized = false;
  bool _isCapturing = false;
  bool _isLoading = true;
  String _statusText = '正在初始化...';

  // 录像相关状态
  bool _isVideoMode = false;
  bool _isRecording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  bool _microphoneGranted = false; // 录像录音权限实际授予状态

  LocationResult? _currentLocation;
  WatermarkConfig _config = WatermarkConfig();
  String _currentVersion = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    try {
      _config = await WatermarkConfig.load();
      _cameras = await availableCameras();

      // 优先后置摄像头
      _cameraIndex = _cameras.indexWhere((c) =>
          c.lensDirection == CameraLensDirection.back);
      if (_cameraIndex < 0) _cameraIndex = 0;

      await _initCamera();
      await _refreshLocation();
      _currentVersion = await UpdateService.currentVersion();
      // 启动后台静默检查更新（网络异常不打扰用户）
      if (_config.autoCheckUpdate) _autoCheckUpdate();
    } catch (e) {
      setState(() {
        _statusText = '初始化失败: $e';
        _isLoading = false;
      });
    }
  }

  /// 分辨率档位 → camera 枚举。默认 medium（标准）兼顾清晰与性能。
  static ResolutionPreset _resolutionPreset(String r) {
    switch (r) {
      case 'low':
        return ResolutionPreset.low;
      case 'high':
        return ResolutionPreset.high;
      case 'veryHigh':
        return ResolutionPreset.veryHigh;
      case 'medium':
      default:
        return ResolutionPreset.medium;
    }
  }

  /// 分辨率档位 → 水印渲染输出最大边长。
  /// 高档位保留更多细节，低档位降低内存与编码开销。
  static int _resolutionMaxDimension(String r) {
    switch (r) {
      case 'low':
        return 960;
      case 'high':
        return 1920;
      case 'veryHigh':
        return 2400;
      case 'medium':
      default:
        return 1600;
    }
  }

  Future<void> _initCamera({bool keepStatus = false}) async {
    if (_cameras.isEmpty) {
      if (mounted) {
        setState(() {
          _isInitialized = false;
          _isLoading = false;
          _statusText = '未找到可用摄像头';
        });
      }
      return;
    }
    // 先释放旧控制器再重建，避免重复初始化导致黑屏/资源泄漏
    await _controller?.dispose();
    _controller = null;
    // 拍照用拍照分辨率档位，录像用录像质量档位；两档独立配置互不干扰
    final activePreset = _isVideoMode
        ? _resolutionPreset(_config.videoQuality)
        : _resolutionPreset(_config.resolution);
    // 仅在录像模式、用户开启「录制声音」且已获麦克风权限时启用音频
    final enableAudio = _isVideoMode && _config.recordAudio && _microphoneGranted;
    final controller = CameraController(
      _cameras[_cameraIndex],
      activePreset,
      enableAudio: enableAudio,
    );
    _controller = controller;
    try {
      await controller.initialize();
      if (!mounted) return;
      if (!controller.value.isInitialized) {
        setState(() {
          _isInitialized = false;
          _isLoading = false;
          _statusText = '相机初始化失败，请重试';
        });
        return;
      }
      setState(() {
        _isInitialized = true;
        _isLoading = false;
        if (!keepStatus) _statusText = '就绪';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isInitialized = false;
        _isLoading = false;
        _statusText = '相机初始化失败: $e';
      });
    }
  }

  Future<void> _refreshLocation() async {
    try {
      final hasPermission = await LocationService.requestPermission();
      if (!hasPermission) {
        setState(() => _statusText = '定位权限未授予');
        return;
      }
      final loc = await LocationService.getCurrentLocation(
        amapKey: _config.amapKey,
      );
      setState(() {
        _currentLocation = loc;
        _statusText = loc.addressSource == 'amap' ? '已定位·高德' : '已定位';
      });
    } catch (e) {
      setState(() => _statusText = '定位失败: $e');
    }
  }

  void _autoCheckUpdate() {
    // 延迟到首帧后，避免与定位/相机初始化争抢资源
    Future<void>.delayed(const Duration(seconds: 2), () async {
      if (!mounted) return;
      try {
        final info = await UpdateService.check(
          source: _config.updateSource,
          fallbackSource: _config.updateSource == WatermarkConfig.githubUpdateSource
              ? WatermarkConfig.defaultUpdateSource
              : WatermarkConfig.githubUpdateSource,
        );
        if (!mounted) return;
        if (UpdateService.isNewer(info.version, _currentVersion)) {
          await showDialog<void>(
            context: context,
            builder: (_) => UpdateDialog(
              source: _config.updateSource,
              currentVersion: _currentVersion,
              auto: true,
              initialInfo: info,
            ),
          );
        }
      } catch (_) {
        // 自动检查失败静默忽略
      }
    });
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _isCapturing || _isRecording) return;
    _cameraIndex = (_cameraIndex + 1) % _cameras.length;
    setState(() => _isInitialized = false);
    await _initCamera();
  }

  /// 切换拍照/录像模式：按对应档位重建控制器
  Future<void> _switchMode(bool toVideo) async {
    if (_isCapturing || _isRecording || toVideo == _isVideoMode) return;

    // 进入录像模式且开启录音时，先申请麦克风权限；拒绝则降级为静音
    if (toVideo && _config.recordAudio) {
      final status = await Permission.microphone.request();
      _microphoneGranted = status.isGranted;
      if (!_microphoneGranted && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未获麦克风权限，将以静音模式录像')),
        );
      }
    }

    setState(() {
      _isVideoMode = toVideo;
      _isInitialized = false;
    });
    await _initCamera(keepStatus: true);
    if (mounted) {
      setState(() => _statusText = toVideo ? '录像模式就绪' : '就绪');
    }
  }

  /// 开始录像
  Future<void> _startRecording() async {
    if (_controller == null || !_isInitialized || _isRecording || _isCapturing) {
      return;
    }
    try {
      if (!_controller!.value.isInitialized) {
        await _initCamera(keepStatus: true);
      }
      if (_controller == null || !_controller!.value.isInitialized) {
        throw Exception('相机尚未就绪，请稍候重试');
      }
      if (_currentLocation == null) await _refreshLocation();

      await _controller!.startVideoRecording();
      _recordSeconds = 0;
      if (mounted) {
        setState(() {
          _isRecording = true;
          _statusText = '正在录制 00:00';
        });
      }
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        _recordSeconds++;
        if (mounted) {
          setState(() {
            final m = _recordSeconds ~/ 60;
            final s = _recordSeconds % 60;
            _statusText = '正在录制 ${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
          });
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('开始录像失败: $e')),
        );
      }
    }
  }

  /// 停止录像并保存
  Future<void> _stopRecording() async {
    if (!_isRecording || _controller == null) return;
    _recordTimer?.cancel();
    _recordTimer = null;
    setState(() => _isRecording = false);
    try {
      final video = await _controller!.stopVideoRecording();
      final createdAt = DateTime.now();

      // 保存到系统图库
      final hasGallery = await GalleryService.hasGalleryPermission();
      if (!hasGallery) await GalleryService.requestGalleryPermission();
      await GalleryService.saveVideoToGallery(video.path);

      // 写入本地媒体索引（含元数据与签名），供「我的作品」查看
      final loc = _currentLocation;
      await MediaStoreService.saveVideo(
        sourcePath: video.path,
        address: loc?.address ?? '',
        coordText: loc?.coordText ?? '',
        customText: _config.customText,
        createdAt: createdAt,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('视频已保存到图库')),
        );
        setState(() => _statusText = '视频已保存');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存视频失败: $e')),
        );
      }
    }
  }

  /// 拍照/录像快门统一入口
  void _onShutterTap() {
    if (_isVideoMode) {
      if (_isRecording) {
        _stopRecording();
      } else {
        _startRecording();
      }
    } else {
      _capture();
    }
  }

  Future<void> _capture() async {
    if (_controller == null || !_isInitialized || _isCapturing) return;
    setState(() => _isCapturing = true);

    const maxAttempts = 3; // 空白帧自动重拍次数
    try {
      // 相机就绪保护：切换/后台恢复后立即拍照可能取到空白帧
      if (!_controller!.value.isInitialized) {
        await _initCamera(keepStatus: true);
      }
      if (!_controller!.value.isInitialized) {
        throw Exception('相机尚未就绪，请稍候重试');
      }

      // 确保有定位
      if (_currentLocation == null) {
        await _refreshLocation();
      }
      if (_currentLocation == null) {
        throw Exception('未获取到定位，请检查定位权限');
      }

      Uint8List? signedBytes;
      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        // 每次取帧前等待预览稳定；重试时延长等待让相机自适应曝光/对焦完成
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 1 ? 150 : 300 * attempt),
        );
        if (_controller == null || !_controller!.value.isInitialized) {
          await _initCamera(keepStatus: true);
        }
        if (_controller == null || !_controller!.value.isInitialized) {
          throw Exception('相机尚未就绪，请稍候重试');
        }

        try {
          final image = await _controller!.takePicture();
          final bytes = await image.readAsBytes();

          final meta = WatermarkMeta(
            customText: _config.customText,
            location: _currentLocation!,
            capturedAt: DateTime.now(),
          );

          // 一次调用完成「水印烧录 + EXIF 签名 + JPEG 编码」，
          // 编码在后台 isolate 执行，UI 不卡顿；内部检测空白帧并触发重拍。
          signedBytes = await WatermarkRenderer.renderWatermark(
            imageBytes: Uint8List.fromList(bytes),
            meta: meta,
            fontSize: _config.fontSize,
            anchor: _config.anchor,
            offsetX: _config.offsetX,
            offsetY: _config.offsetY,
            showTime: _config.showTime,
            showLocation: _config.showLocation,
            showAddress: _config.showAddress,
            rotateForLandscape: _config.rotateForLandscape,
            maxDimension: _resolutionMaxDimension(_config.resolution),
          );
          break; // 取帧有效，退出重试循环
        } on BlankFrameException {
          if (attempt == maxAttempts) {
            throw Exception('连续 $maxAttempts 次取到空白画面，请重拍');
          }
          // 短暂等待后重拍，让相机预览重新稳定
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }

      if (signedBytes == null) {
        throw Exception('拍照失败，请重试');
      }

      // 保存到图库
      final hasGallery = await GalleryService.hasGalleryPermission();
      if (!hasGallery) {
        await GalleryService.requestGalleryPermission();
      }
      final savedAt = DateTime.now();
      await GalleryService.saveToGallery(
        signedBytes,
        fileName: 'watermark_${savedAt.millisecondsSinceEpoch}',
      );

      // 写入本地媒体索引（含元数据与签名），供「我的作品」查看
      await MediaStoreService.savePhoto(
        bytes: signedBytes,
        address: _currentLocation!.address,
        coordText: _currentLocation!.coordText,
        customText: _config.customText,
        createdAt: savedAt,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已保存到图库')),
        );
        setState(() => _statusText = '已保存');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('拍照失败: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isCapturing = false);
        // 拍照或保存图库期间系统可能短暂切到后台导致相机被释放；
        // 此处兜底重建预览，避免界面停留在加载圈 +「已保存」的假死状态。
        if (_controller == null || !_controller!.value.isInitialized) {
          _initCamera(keepStatus: true);
        }
      }
    }
  }


  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // 只在真正进入后台或页面销毁时释放相机。
      // inactive 只是短暂失焦（拍照、权限弹窗、切换应用瞬间），此前在该状态
      // 释放控制器，导致保存成功后预览无法恢复，界面停在加载圈 +「已保存」。
      _controller?.dispose();
      _controller = null;
      if (mounted) setState(() => _isInitialized = false);
    } else if (state == AppLifecycleState.resumed) {
      if (_controller == null || !_controller!.value.isInitialized) {
        _initCamera(keepStatus: true);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _recordTimer?.cancel();
    _recordTimer = null;
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // 相机预览
          if (_isInitialized && _controller != null)
            Positioned.fill(
              child: Center(
                child: CameraPreview(_controller!),
              ),
            )
          else
            Positioned.fill(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 16),
                    Text(
                      _statusText,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),

          // 实时水印预览（按锚点定位）
          if (_isInitialized && _currentLocation != null)
            _buildWatermarkPreview(),

          // 顶部状态栏
          Positioned(
            top: 40,
            left: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: Colors.black.withOpacity(0.5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _currentLocation != null &&
                              _currentLocation!.shortAddress.isNotEmpty
                          ? _currentLocation!.shortAddress
                          : (_currentLocation?.address.isNotEmpty == true
                              ? _currentLocation!.address
                              : _statusText),
                      style: const TextStyle(color: Colors.white),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.my_location, color: Colors.white),
                    onPressed: _refreshLocation,
                    tooltip: '刷新定位',
                  ),
                  IconButton(
                    icon: const Icon(Icons.settings, color: Colors.white),
                    onPressed: _isRecording ? null : () => _openSettings(),
                    tooltip: '设置',
                  ),
                ],
              ),
            ),
          ),

          // 模式切换（拍照 / 录像）
          if (!_isRecording)
            Positioned(
              bottom: 132,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _modeChip('拍照', false),
                      _modeChip('录像', true),
                    ],
                  ),
                ),
              ),
            ),

          // 录制中提示
          if (_isRecording)
            Positioned(
              top: 90,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.fiber_manual_record,
                          color: Colors.red, size: 14),
                      const SizedBox(width: 6),
                      Text(_statusText,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 13)),
                    ],
                  ),
                ),
              ),
            ),

          // 底部操作栏
          Positioned(
            bottom: 24,
            left: 0,
            right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  icon: const Icon(Icons.photo_library,
                      color: Colors.white, size: 30),
                  onPressed: _isRecording
                      ? null
                      : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const MediaGalleryPage(),
                            ),
                          ),
                  tooltip: '我的作品',
                ),
                GestureDetector(
                  onTap: _isCapturing || !_isInitialized ? null : _onShutterTap,
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _isRecording ? Colors.red : Colors.white,
                        width: 4,
                      ),
                      color: _isRecording
                          ? Colors.red
                          : (_isCapturing ? Colors.grey : Colors.white),
                      borderRadius: _isRecording
                          ? BorderRadius.circular(12)
                          : null,
                    ),
                    child: _isRecording
                        ? const Icon(Icons.stop, color: Colors.white, size: 32)
                        : null,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.flip_camera_ios,
                      color: Colors.white, size: 30),
                  onPressed: _switchCamera,
                  tooltip: '切换摄像头',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 拍照/录像模式切换标签
  Widget _modeChip(String label, bool isVideo) {
    final selected = _isVideoMode == isVideo;
    return GestureDetector(
      onTap: () => _switchMode(isVideo),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.black : Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  Widget _buildWatermarkPreview() {
    final previewFontSize = _config.fontSize / 3.0; // 预览缩放，适配屏幕
    final lines = <String>[
      if (_config.customText.isNotEmpty) _config.customText,
      if (_config.showTime)
        DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now()),
      if (_config.showLocation) _currentLocation!.coordText,
      if (_config.showAddress && _currentLocation!.address.isNotEmpty)
        (_currentLocation!.shortAddress.isNotEmpty
            ? _currentLocation!.shortAddress
            : _currentLocation!.address),
    ];

    // 无底色纯文字水印（白色 + 描边）
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: lines
          .map((l) => Text(
                l,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: previewFontSize,
                  fontWeight: FontWeight.w600,
                  shadows: const [
                    Shadow(color: Colors.black, blurRadius: 4, offset: Offset(1, 1)),
                  ],
                ),
              ))
          .toList(),
    );

    // 锚点定位
    Alignment alignment;
    switch (_config.anchor) {
      case WatermarkAnchor.topLeft:
        alignment = Alignment.topLeft;
        break;
      case WatermarkAnchor.topCenter:
        alignment = Alignment.topCenter;
        break;
      case WatermarkAnchor.topRight:
        alignment = Alignment.topRight;
        break;
      case WatermarkAnchor.centerLeft:
        alignment = Alignment.centerLeft;
        break;
      case WatermarkAnchor.center:
        alignment = Alignment.center;
        break;
      case WatermarkAnchor.centerRight:
        alignment = Alignment.centerRight;
        break;
      case WatermarkAnchor.bottomLeft:
        alignment = Alignment.bottomLeft;
        break;
      case WatermarkAnchor.bottomCenter:
        alignment = Alignment.bottomCenter;
        break;
      case WatermarkAnchor.bottomRight:
        alignment = Alignment.bottomRight;
        break;
    }

    return Positioned.fill(
      child: Align(
        alignment: alignment,
        child: Transform.translate(
          offset: Offset(
            _config.offsetX * MediaQuery.of(context).size.width,
            _config.offsetY * MediaQuery.of(context).size.height,
          ),
          child: IgnorePointer(child: text),
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
    if (result == true) {
      final oldResolution = _config.resolution;
      final oldVideoQuality = _config.videoQuality;
      final oldRecordAudio = _config.recordAudio;
      _config = await WatermarkConfig.load();
      setState(() {});
      // 录音开关变更：在录像模式下重新确认麦克风权限
      if (_config.recordAudio != oldRecordAudio && _isVideoMode) {
        if (_config.recordAudio) {
          final status = await Permission.microphone.request();
          _microphoneGranted = status.isGranted;
        } else {
          _microphoneGranted = false;
        }
      }
      // 分辨率/录像质量/录音开关变更：重建相机控制器使新设置生效
      if (_config.resolution != oldResolution ||
          _config.videoQuality != oldVideoQuality ||
          _config.recordAudio != oldRecordAudio) {
        await _initCamera(keepStatus: true);
      }
      // 配置变更（尤其高德 Key）后立即重新定位生效
      await _refreshLocation();
    }
  }
}

/// 水印设置页（编辑水印信息）
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late WatermarkConfig _config;
  String _currentVersion = '';
  final _textController = TextEditingController();
  final _amapKeyController = TextEditingController();
  final _updateSourceController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _config = await WatermarkConfig.load();
    _textController.text = _config.customText;
    _amapKeyController.text = _config.amapKey;
    _updateSourceController.text = _config.updateSource;
    _currentVersion = await UpdateService.currentVersion();
    setState(() {});
  }

  Future<void> _save() async {
    _config.customText = _textController.text.trim();
    _config.amapKey = _amapKeyController.text.trim();
    final source = _updateSourceController.text.trim();
    // 自定义框有值则用它；留空则保留点选的预设（不再强制覆盖为 Gitee）
    if (source.isNotEmpty) _config.updateSource = source;
    await _config.save();
    if (mounted) {
      Navigator.pop(context, true);
    }
  }

  /// 当前生效的更新源：自定义框有值时用它，否则用选中的预设
  String get _effectiveSource {
    final custom = _updateSourceController.text.trim();
    return custom.isEmpty ? _config.updateSource : custom;
  }

  /// 主源之外的备用源；若主源是 Gitee 则备 GitHub，反之亦然
  String? _fallbackFor(String source) {
    final s = source.trim();
    if (s == WatermarkConfig.githubUpdateSource) {
      return WatermarkConfig.defaultUpdateSource;
    }
    if (s.isEmpty || s == WatermarkConfig.defaultUpdateSource) {
      return WatermarkConfig.githubUpdateSource;
    }
    // 自定义源：默认以 Gitee 兜底
    return WatermarkConfig.defaultUpdateSource;
  }

  /// 更新源预设按钮（点击即设为当前源，并清空自定义框）
  Widget _buildSourcePreset({
    required String label,
    required IconData icon,
    required String url,
  }) {
    final selected = _updateSourceController.text.trim().isEmpty &&
        _config.updateSource == url;
    return GestureDetector(
      onTap: () => setState(() {
        _config.updateSource = url;
        _updateSourceController.clear();
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: selected ? Theme.of(context).colorScheme.primary : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.grey.shade400,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                size: 18,
                color: selected ? Colors.white : Colors.grey.shade700),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: selected ? Colors.white : Colors.grey.shade800,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 九宫格位置选择器
  Widget _buildAnchorGrid() {
    const anchors = [
      [WatermarkAnchor.topLeft, WatermarkAnchor.topCenter, WatermarkAnchor.topRight],
      [WatermarkAnchor.centerLeft, WatermarkAnchor.center, WatermarkAnchor.centerRight],
      [WatermarkAnchor.bottomLeft, WatermarkAnchor.bottomCenter, WatermarkAnchor.bottomRight],
    ];
    return Column(
      children: anchors.map((row) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: row.map((a) {
            final selected = _config.anchor == a;
            return GestureDetector(
              onTap: () => setState(() => _config.anchor = a),
              child: Container(
                width: 56,
                height: 40,
                margin: const EdgeInsets.symmetric(vertical: 3),
                decoration: BoxDecoration(
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : Colors.grey,
                  ),
                ),
                child: Icon(
                  Icons.circle,
                  size: 12,
                  color: selected ? Colors.white : Colors.grey.shade600,
                ),
              ),
            );
          }).toList(),
        );
      }).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('水印设置')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _textController,
              decoration: const InputDecoration(
                labelText: '自定义文字（如：金纳船务）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amapKeyController,
              decoration: const InputDecoration(
                labelText: '高德 Key（选填，门牌级定位）',
                hintText: '高德开放平台 Web服务 Key',
                border: OutlineInputBorder(),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '留空则用系统定位（仅到街道级）；填入高德 Web服务 Key 可精确到门牌号。',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              title: const Text('显示时间'),
              value: _config.showTime,
              onChanged: (v) => setState(() => _config.showTime = v),
            ),
            SwitchListTile(
              title: const Text('显示定位坐标'),
              value: _config.showLocation,
              onChanged: (v) => setState(() => _config.showLocation = v),
            ),
            SwitchListTile(
              title: const Text('显示地址'),
              value: _config.showAddress,
              onChanged: (v) => setState(() => _config.showAddress = v),
            ),
            SwitchListTile(
              title: const Text('横屏水印旋转90°'),
              subtitle: const Text('横屏拍照时旋转水印，握持观看时正向'),
              value: _config.rotateForLandscape,
              onChanged: (v) =>
                  setState(() => _config.rotateForLandscape = v),
            ),
            const SizedBox(height: 16),
            const Text('拍照分辨率:',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              initialValue: _config.resolution,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              items: const [
                DropdownMenuItem(
                    value: 'low', child: Text('省电（约 240p，最省内存）')),
                DropdownMenuItem(
                    value: 'medium', child: Text('标准（约 480p，推荐）')),
                DropdownMenuItem(
                    value: 'high', child: Text('高清（约 720p）')),
                DropdownMenuItem(
                    value: 'veryHigh', child: Text('超清（约 1080p，占内存大）')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _config.resolution = v);
              },
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '分辨率越高照片越清晰，但占用内存与处理时间也越大；低端机建议标准档。',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
            const SizedBox(height: 16),
            const Text('录像质量:',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              initialValue: _config.videoQuality,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              items: const [
                DropdownMenuItem(
                    value: 'low', child: Text('省电（约 360p，最省空间）')),
                DropdownMenuItem(
                    value: 'medium', child: Text('标准（约 480p，推荐）')),
                DropdownMenuItem(
                    value: 'high', child: Text('高清（约 720p）')),
                DropdownMenuItem(
                    value: 'veryHigh', child: Text('超清（约 1080p，占空间大）')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _config.videoQuality = v);
              },
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '录像质量独立于此处的拍照分辨率；质量越高文件越大，低端机建议标准档。',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
            SwitchListTile(
              title: const Text('录像时录制声音'),
              subtitle: const Text('关闭则静音录像（默认）；开启需授权麦克风'),
              value: _config.recordAudio,
              onChanged: (v) => setState(() => _config.recordAudio = v),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Text('水印字号:'),
                Expanded(
                  child: Slider(
                    value: _config.fontSize,
                    min: 12,
                    max: 80,
                    divisions: 34,
                    label: _config.fontSize.round().toString(),
                    onChanged: (v) =>
                        setState(() => _config.fontSize = v),
                  ),
                ),
                Text('${_config.fontSize.round()}'),
              ],
            ),
            const SizedBox(height: 8),
            const Text('水印位置:', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            _buildAnchorGrid(),
            const SizedBox(height: 8),
            Row(
              children: [
                const SizedBox(width: 60, child: Text('左右偏移')),
                Expanded(
                  child: Slider(
                    value: _config.offsetX,
                    min: -0.4,
                    max: 0.4,
                    divisions: 40,
                    label: _config.offsetX.toStringAsFixed(2),
                    onChanged: (v) => setState(() => _config.offsetX = v),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                const SizedBox(width: 60, child: Text('上下偏移')),
                Expanded(
                  child: Slider(
                    value: _config.offsetY,
                    min: -0.4,
                    max: 0.4,
                    divisions: 40,
                    label: _config.offsetY.toStringAsFixed(2),
                    onChanged: (v) => setState(() => _config.offsetY = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Divider(),
            const Text('自动更新',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            SwitchListTile(
              title: const Text('启动时自动检查更新'),
              value: _config.autoCheckUpdate,
              onChanged: (v) => setState(() => _config.autoCheckUpdate = v),
            ),
            const Text('更新源（国内默认 Gitee，失败自动切换 GitHub）',
                style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _buildSourcePreset(
                    label: 'Gitee（国内）',
                    icon: Icons.public,
                    url: WatermarkConfig.defaultUpdateSource,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildSourcePreset(
                    label: 'GitHub（备用）',
                    icon: Icons.cloud,
                    url: WatermarkConfig.githubUpdateSource,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _updateSourceController,
              decoration: const InputDecoration(
                labelText: '自定义更新源（可选，留空用上方预设）',
                hintText: 'https://... 返回版本 JSON 的地址',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.system_update),
                    label: const Text('检查更新'),
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => UpdateDialog(
                        source: _effectiveSource,
                        currentVersion: _currentVersion,
                        fallbackSource: _fallbackFor(_effectiveSource),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text('当前：$_currentVersion',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _save,
                child: const Text('保存'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
