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
  String _statusText = '正在初始化...';

  // 相机初始化代次：并发调用（切换模式/摄像头、生命周期恢复）时
  // 只有最新一次初始化结果生效，避免旧控制器覆盖新控制器或泄漏。
  int _cameraGen = 0;
  bool _isSwitching = false; // 正在切换摄像头/拍照录像模式或重建控制器

  // 录像相关状态
  bool _isVideoMode = false;
  bool _isRecording = false;
  bool _isStartingRecording = false;
  bool _isStoppingRecording = false;
  Future<void>? _stoppingFuture;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  Timer? _previewTimer; // 仅用于刷新实时水印预览中的时间
  bool _microphoneGranted = false; // 录像录音权限实际授予状态
  Future<void>? _locatingFuture; // 正在进行中的定位请求，避免重复并发
  Future<void>? _pauseTask; // 后台释放相机的异步任务

  LocationResult? _currentLocation;
  WatermarkConfig _config = WatermarkConfig();
  String _currentVersion = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 实时预览中的时间每秒刷新一次；仅在预览可见时触发重建
    _previewTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent == false) return;
      if (_config.showTime &&
          _isInitialized &&
          _currentLocation != null &&
          !_isCapturing &&
          !_isRecording) {
        setState(() {});
      }
    });
    _init();
  }

  Future<void> _init() async {
    try {
      _config = await WatermarkConfig.load();
      _cameras = await availableCameras();
      if (!mounted) return;

      // 优先后置摄像头
      _cameraIndex = _cameras.indexWhere((c) =>
          c.lensDirection == CameraLensDirection.back);
      if (_cameraIndex < 0) _cameraIndex = 0;

      await _initCamera();
      await _refreshLocation();
      if (!mounted) return;
      _currentVersion = await UpdateService.currentVersion();
      // 启动后台静默检查更新（网络异常不打扰用户）
      if (_config.autoCheckUpdate) _autoCheckUpdate();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isInitialized = false;
        _statusText = '初始化失败: $e';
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
    final gen = ++_cameraGen;
    final old = _controller;
    _controller = null;
    // 先释放旧控制器再重建，避免重复初始化导致黑屏/资源泄漏
    await _safeDispose(old);
    // 释放期间可能已有更新的初始化请求，本次调用直接退出
    if (gen != _cameraGen) return;

    if (_cameras.isEmpty) {
      if (mounted) {
        setState(() {
          _isInitialized = false;
          _statusText = '未找到可用摄像头';
        });
      }
      return;
    }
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
      // 已被后续初始化取代：释放本次控制器，避免覆盖与泄漏
      if (gen != _cameraGen) {
        if (identical(_controller, controller)) _controller = null;
        await _safeDispose(controller);
        return;
      }
      if (!mounted) {
        if (identical(_controller, controller)) _controller = null;
        await _safeDispose(controller);
        return;
      }
      if (!controller.value.isInitialized) {
        setState(() {
          _isInitialized = false;
          _statusText = '相机初始化失败，请重试';
        });
        return;
      }
      setState(() {
        _isInitialized = true;
        if (!keepStatus) _statusText = '就绪';
      });
    } catch (e) {
      if (gen != _cameraGen) {
        if (identical(_controller, controller)) _controller = null;
        await _safeDispose(controller);
        return;
      }
      if (!mounted) return;
      setState(() {
        _isInitialized = false;
        _statusText = '相机初始化失败: $e';
      });
    }
  }

  Future<void> _safeDispose(CameraController? controller) async {
    if (controller == null) return;
    try {
      await controller.dispose();
    } catch (_) {
      // 控制器可能尚未完成初始化即被释放，忽略释放阶段的异常
    }
  }

  /// 刷新定位（同一时刻只保留一个定位请求，并发调用复用同一 Future）
  Future<void> _refreshLocation() {
    final pending = _locatingFuture;
    if (pending != null) return pending;
    final future = _doRefreshLocation();
    _locatingFuture = future;
    return future.whenComplete(() {
      if (identical(_locatingFuture, future)) _locatingFuture = null;
    });
  }

  Future<void> _doRefreshLocation() async {
    try {
      final hasPermission = await LocationService.requestPermission();
      if (!mounted) return;
      if (!hasPermission) {
        if (!_isRecording) {
          setState(() => _statusText = '定位权限未授予');
        }
        return;
      }
      final loc = await LocationService.getCurrentLocation(
        amapKey: _config.amapKey,
      );
      if (!mounted) return;
      setState(() {
        _currentLocation = loc;
        if (!_isRecording) {
          _statusText = loc.addressSource == 'amap' ? '已定位·高德' : '已定位';
        }
      });
    } catch (e) {
      if (!mounted) return;
      if (!_isRecording) {
        setState(() => _statusText = '定位失败: $e');
      }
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
    if (_cameras.length < 2 ||
        _isCapturing ||
        _isRecording ||
        _isStartingRecording ||
        _isStoppingRecording ||
        _isSwitching) {
      return;
    }
    _isSwitching = true;
    try {
      _cameraIndex = (_cameraIndex + 1) % _cameras.length;
      if (mounted) setState(() => _isInitialized = false);
      await _initCamera();
    } finally {
      _isSwitching = false;
    }
  }

  /// 切换拍照/录像模式：按对应档位重建控制器
  Future<void> _switchMode(bool toVideo) async {
    if (_isSwitching ||
        _isCapturing ||
        _isRecording ||
        _isStartingRecording ||
        _isStoppingRecording ||
        toVideo == _isVideoMode) {
      return;
    }
    _isSwitching = true;
    try {
      // 进入录像模式且开启录音时，先申请麦克风权限；拒绝则降级为静音
      if (toVideo && _config.recordAudio) {
        final status = await Permission.microphone.request();
        if (!mounted) return;
        _microphoneGranted = status.isGranted;
        if (!_microphoneGranted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('未获麦克风权限，将以静音模式录像')),
          );
        }
      }
      if (!mounted) return;

      setState(() {
        _isVideoMode = toVideo;
        _isInitialized = false;
      });
      await _initCamera(keepStatus: true);
      if (!mounted) return;
      // 初始化失败时保留错误状态，不覆盖为「就绪」
      if (_isInitialized) {
        setState(() => _statusText = toVideo ? '录像模式就绪' : '就绪');
      }
    } finally {
      _isSwitching = false;
    }
  }

  /// 开始录像
  Future<void> _startRecording() async {
    if (_controller == null ||
        !_isInitialized ||
        _isRecording ||
        _isStartingRecording ||
        _isStoppingRecording ||
        _isCapturing ||
        _isSwitching) {
      return;
    }
    _isStartingRecording = true;
    if (mounted) setState(() {});
    try {
      if (!_controller!.value.isInitialized) {
        await _initCamera(keepStatus: true);
      }
      if (_controller == null || !_controller!.value.isInitialized) {
        throw Exception('相机尚未就绪，请稍候重试');
      }
      if (_currentLocation == null) await _refreshLocation();
      // 等待定位期间状态可能已变化（页面销毁、切后台释放相机等）
      if (!mounted) return;
      final controller = _controller;
      if (controller == null || !controller.value.isInitialized) {
        throw Exception('相机尚未就绪，请稍候重试');
      }

      await controller.startVideoRecording();
      if (!mounted) {
        // 页面已销毁：立即结束录像，避免遗留录制会话
        try {
          await controller.stopVideoRecording();
        } catch (_) {}
        return;
      }
      _recordSeconds = 0;
      setState(() {
        _isRecording = true;
        _statusText = '正在录制';
      });
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _recordSeconds++);
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('开始录像失败: $e')),
        );
      }
    } finally {
      _isStartingRecording = false;
      if (mounted) setState(() {});
    }
  }

  String get _recordTimeText {
    final m = _recordSeconds ~/ 60;
    final s = _recordSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  /// 停止录像并保存（同一时刻只允许一次停止流程）
  Future<void> _stopRecording() {
    if (!_isRecording || _controller == null) {
      return _stoppingFuture ?? Future<void>.value();
    }
    final future = _doStopRecording();
    _stoppingFuture = future;
    return future.whenComplete(() {
      if (identical(_stoppingFuture, future)) _stoppingFuture = null;
    });
  }

  Future<void> _doStopRecording() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    _isStoppingRecording = true;
    _isRecording = false;
    if (mounted) setState(() {});
    try {
      final controller = _controller;
      if (controller == null || !controller.value.isInitialized) {
        throw Exception('相机已释放，录像未能保存');
      }
      final video = await controller.stopVideoRecording();
      final createdAt = DateTime.now();
      final loc = _currentLocation;

      // 1) 先保存一份到应用私有目录（我的作品），不依赖系统图库权限
      Object? storeError;
      try {
        await MediaStoreService.saveVideo(
          sourcePath: video.path,
          address: loc?.address ?? '',
          coordText: loc?.coordText ?? '',
          customText: _config.customText,
          createdAt: createdAt,
        );
      } catch (e) {
        storeError = e;
      }

      // 2) 再写入系统图库；失败不回滚本地作品，仅提示
      String? galleryError;
      try {
        final hasGallery = await GalleryService.hasGalleryPermission();
        if (!hasGallery) {
          final granted = await GalleryService.requestGalleryPermission();
          if (!granted) throw Exception('未获得相册写入权限');
        }
        await GalleryService.saveVideoToGallery(video.path);
      } catch (e) {
        galleryError = e.toString().replaceFirst('Exception: ', '');
      }

      if (storeError != null) {
        throw Exception('保存到我的作品失败: $storeError');
      }
      if (!mounted) return;
      if (galleryError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('视频已保存到我的作品，但写入系统图库失败: $galleryError')),
        );
        setState(() => _statusText = '视频已保存到我的作品');
      } else {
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
    } finally {
      _isStoppingRecording = false;
      if (mounted) setState(() {});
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
    if (_controller == null ||
        !_isInitialized ||
        _isCapturing ||
        _isSwitching ||
        _isStartingRecording ||
        _isStoppingRecording) {
      return;
    }
    setState(() => _isCapturing = true);

    const maxAttempts = 3; // 空白帧自动重拍次数
    try {
      // 相机就绪保护：切换/后台恢复后立即拍照可能取到空白帧
      if (_controller == null || !_controller!.value.isInitialized) {
        await _initCamera(keepStatus: true);
      }
      if (_controller == null || !_controller!.value.isInitialized) {
        throw Exception('相机尚未就绪，请稍候重试');
      }

      // 确保有定位；本次拍照统一使用同一份定位数据，避免中途刷新导致元数据不一致
      if (_currentLocation == null) {
        await _refreshLocation();
      }
      final location = _currentLocation;
      if (location == null) {
        throw Exception('未获取到定位，请检查定位权限');
      }

      Uint8List? signedBytes;
      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        // 每次取帧前等待预览稳定；重试时延长等待让相机自适应曝光/对焦完成
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 1 ? 150 : 300 * attempt),
        );
        if (!mounted) return;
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
            location: location,
            capturedAt: DateTime.now(),
          );

          // 一次调用完成「水印烧录 + EXIF 签名 + JPEG 编码」，
          // 编码在后台 isolate 执行，UI 不卡顿；内部检测空白帧并触发重拍。
          signedBytes = await WatermarkRenderer.renderWatermark(
            imageBytes: bytes,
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

      final savedAt = DateTime.now();

      // 1) 先写入应用内「我的作品」索引，不依赖系统图库权限
      await MediaStoreService.savePhoto(
        bytes: signedBytes,
        address: location.address,
        coordText: location.coordText,
        customText: _config.customText,
        createdAt: savedAt,
      );

      // 2) 再保存到系统图库；失败不回滚本地作品，仅提示
      String? galleryError;
      try {
        final hasGallery = await GalleryService.hasGalleryPermission();
        if (!hasGallery) {
          final granted = await GalleryService.requestGalleryPermission();
          if (!granted) throw Exception('未获得相册写入权限');
        }
        await GalleryService.saveToGallery(
          signedBytes,
          fileName: 'watermark_${savedAt.millisecondsSinceEpoch}',
        );
      } catch (e) {
        galleryError = e.toString().replaceFirst('Exception: ', '');
      }

      if (mounted) {
        if (galleryError != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已保存到我的作品，但写入系统图库失败: $galleryError')),
          );
          setState(() => _statusText = '已保存到我的作品');
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已保存到图库')),
          );
          setState(() => _statusText = '已保存');
        }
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
        if (!_isSwitching &&
            (_controller == null || !_controller!.value.isInitialized)) {
          _initCamera(keepStatus: true);
        }
      }
    }
  }

  /// 进入后台或被销毁：先结束正在进行的录像，再释放相机
  Future<void> _handleAppPaused() async {
    final gen = ++_cameraGen;
    if (_isRecording) {
      await _stopRecording();
    } else if (_stoppingFuture != null) {
      await _stoppingFuture;
    }
    if (gen != _cameraGen) return; // 期间已被恢复前台重新初始化
    final old = _controller;
    _controller = null;
    await _safeDispose(old);
    if (!mounted || gen != _cameraGen) return;
    setState(() => _isInitialized = false);
  }

  Future<void> _handleAppResumed() async {
    final pendingPause = _pauseTask;
    if (pendingPause != null) {
      try {
        await pendingPause;
      } catch (_) {}
      if (identical(_pauseTask, pendingPause)) _pauseTask = null;
    }
    if (!mounted || _isSwitching) return;
    if (_controller == null || !_controller!.value.isInitialized) {
      await _initCamera(keepStatus: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // 只在真正进入后台或页面销毁时释放相机。
      // inactive 只是短暂失焦（拍照、权限弹窗、切换应用瞬间），此前在该状态
      // 释放控制器，导致保存成功后预览无法恢复，界面停在加载圈 +「已保存」。
      _pauseTask = _handleAppPaused();
    } else if (state == AppLifecycleState.resumed) {
      _handleAppResumed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cameraGen++;
    _recordTimer?.cancel();
    _recordTimer = null;
    _previewTimer?.cancel();
    _previewTimer = null;
    // 页面销毁时若仍在录像，通知底层结束录制，避免遗留录像会话
    final c = _controller;
    _controller = null;
    if (c != null) {
      if (_isRecording) {
        _isRecording = false;
        unawaited(_disposeAfterStop(c));
      } else {
        _safeDispose(c);
      }
    }
    super.dispose();
  }

  Future<void> _disposeAfterStop(CameraController controller) async {
    try {
      await controller.stopVideoRecording();
    } catch (_) {}
    await _safeDispose(controller);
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
              color: Colors.black.withValues(alpha: 0.5),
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
                    onPressed: _isRecording ? null : _refreshLocation,
                    tooltip: '刷新定位',
                  ),
                  IconButton(
                    icon: const Icon(Icons.settings, color: Colors.white),
                    onPressed: (_isRecording ||
                            _isCapturing ||
                            _isStartingRecording ||
                            _isStoppingRecording ||
                            _isSwitching)
                        ? null
                        : () => _openSettings(),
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
                      Text('正在录制 $_recordTimeText',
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
                  onPressed: (_isRecording ||
                          _isStoppingRecording ||
                          _isStartingRecording)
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
                  onTap: (_isCapturing ||
                          _isStartingRecording ||
                          _isStoppingRecording ||
                          _isSwitching ||
                          !_isInitialized)
                      ? null
                      : _onShutterTap,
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
                  onPressed: (_isSwitching ||
                          _isCapturing ||
                          _isRecording ||
                          _isStartingRecording ||
                          _isStoppingRecording)
                      ? null
                      : _switchCamera,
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
    final enabled = !_isSwitching &&
        !_isCapturing &&
        !_isRecording &&
        !_isStartingRecording &&
        !_isStoppingRecording;
    return GestureDetector(
      onTap: enabled ? () => _switchMode(isVideo) : null,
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
    if (_isRecording ||
        _isCapturing ||
        _isStartingRecording ||
        _isStoppingRecording ||
        _isSwitching) {
      return;
    }
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
    if (!mounted || result != true) return;
    _isSwitching = true;
    try {
      final oldResolution = _config.resolution;
      final oldVideoQuality = _config.videoQuality;
      final oldRecordAudio = _config.recordAudio;
      _config = await WatermarkConfig.load();
      if (!mounted) return;
      setState(() {});
      // 录音开关变更：在录像模式下重新确认麦克风权限
      if (_config.recordAudio != oldRecordAudio && _isVideoMode) {
        if (_config.recordAudio) {
          final status = await Permission.microphone.request();
          if (!mounted) return;
          _microphoneGranted = status.isGranted;
          if (!_microphoneGranted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('未获麦克风权限，将以静音模式录像')),
            );
          }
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
      if (!mounted) return;
      // 配置变更（尤其高德 Key）后立即重新定位生效
      await _refreshLocation();
    } finally {
      _isSwitching = false;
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
  // 先给默认值，避免首帧构建访问 late 字段触发 LateInitializationError
  WatermarkConfig _config = WatermarkConfig();
  bool _loaded = false;
  String _currentVersion = '';
  final _textController = TextEditingController();
  final _amapKeyController = TextEditingController();
  final _updateSourceController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _textController.dispose();
    _amapKeyController.dispose();
    _updateSourceController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cfg = await WatermarkConfig.load();
    final version = await UpdateService.currentVersion();
    if (!mounted) return;
    final src = cfg.updateSource.trim();
    final isPreset = src == WatermarkConfig.defaultUpdateSource ||
        src == WatermarkConfig.githubUpdateSource;
    setState(() {
      _config = cfg;
      _textController.text = cfg.customText;
      _amapKeyController.text = cfg.amapKey;
      // 预设源不写入自定义框，避免预设按钮初始未高亮；自定义源才回填
      _updateSourceController.text = isPreset ? '' : src;
      _currentVersion = version;
      _loaded = true;
    });
  }

  Future<void> _save() async {
    if (!_loaded) return;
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
    if (!_loaded) {
      return Scaffold(
        appBar: AppBar(title: const Text('水印设置')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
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
              onChanged: (_) => setState(() {}),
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
