import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'watermark_config.dart';
import 'exif_service.dart';

/// 渲染结果为空白帧时抛出，由上层触发重拍重试。
class BlankFrameException implements Exception {
  const BlankFrameException();
  @override
  String toString() => '检测到空白帧';
}

/// 水印渲染服务
///
/// 将「时间 + 定位 + 自定义文字」绘制到照片上，实现画面级水印烧录。
/// 水印无底色，采用白色文字 + 黑色描边，保证亮/暗背景均可读。
///
/// 重要：输出为真正的 JPEG 字节（此前误输出 PNG 却存成 .jpg，导致图库白板）。
/// 同时对超高分辨率照片做等比缩放，避免 picture.toImage() 在内存压力下产生空白图。
/// 连拍时 Flutter 的 picture.toImage() 偶发返回空白纹理，本服务在编码前检测
/// 空白像素比例，命中则抛出 [BlankFrameException]，由调用方重拍。
class WatermarkRenderer {
  /// 默认渲染输出最大边长。高档位可传入更大值（如 2400），
  /// 低档位传更小值（如 960）以降低低端机内存与编码压力。
  static const int defaultMaxDimension = 1600;

  /// 在照片上绘制水印并写入 EXIF 签名，返回最终 JPEG 字节。
  ///
  /// 性能要点：画布像素只编码一次，且「建图 + EXIF 写入 + JPEG 编码」
  /// 全部放入后台 isolate（[compute]），避免阻塞 UI 线程造成卡顿。
  static Future<Uint8List> renderWatermark({
    required Uint8List imageBytes,
    required WatermarkMeta meta,
    double fontSize = 48,
    WatermarkAnchor anchor = WatermarkAnchor.bottomLeft,
    double offsetX = 0.0,
    double offsetY = 0.0,
    bool showTime = true,
    bool showLocation = true,
    bool showAddress = true,
    bool rotateForLandscape = false,
    int maxDimension = defaultMaxDimension,
  }) async {
    // 解码原图（codec 解码失败会抛异常，由上层捕获提示）
    final codec = await ui.instantiateImageCodec(imageBytes);
    ui.Image? srcImage;
    ui.Image? resultImage;
    try {
      final frame = await codec.getNextFrame();
      srcImage = frame.image;
      final srcWidth = srcImage.width;
      final srcHeight = srcImage.height;

      if (srcWidth <= 0 || srcHeight <= 0) {
        throw Exception('原图尺寸异常，无法加水印');
      }

      // 等比限制最大边，避免超高分辨率导致 toImage 产生空白
      final double scale = (maxDimension / (srcWidth > srcHeight ? srcWidth : srcHeight))
          .clamp(0.0, 1.0);
      final int outWidth = (srcWidth * scale).round();
      final int outHeight = (srcHeight * scale).round();

      // 创建画布并按目标尺寸绘制
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        srcImage,
        Rect.fromLTWH(0, 0, srcWidth.toDouble(), srcHeight.toDouble()),
        Rect.fromLTWH(0, 0, outWidth.toDouble(), outHeight.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );

      // 水印行内容：严格按设置页开关过滤（此前开关只影响预览，
      // 保存时无条件绘制时间/坐标/地址，导致开关对照片无效）
      final watermarkLines = <String>[
        if (meta.customText.isNotEmpty) meta.customText,
        if (showTime) DateFormat('yyyy-MM-dd HH:mm:ss').format(meta.capturedAt),
        if (showLocation) meta.location.coordText,
        if (showAddress && meta.location.address.isNotEmpty)
          (meta.location.shortAddress.isNotEmpty
              ? meta.location.shortAddress
              : meta.location.address),
      ];

      // 横屏适配：横屏照片（宽 > 高）上将水印整体旋转 90°，
      // 使横屏握持观看照片时水印文字正向可读。
      final isLandscape = outWidth > outHeight;
      final double rotation =
          (rotateForLandscape && isLandscape) ? -1.5707963267948966 : 0.0;

      _drawWatermark(
        canvas,
        outWidth.toDouble(),
        outHeight.toDouble(),
        watermarkLines,
        fontSize,
        anchor,
        offsetX,
        offsetY,
        rotation,
      );

      final picture = recorder.endRecording();
      resultImage = await picture.toImage(outWidth, outHeight);
      picture.dispose();

      // 取原始 RGBA 像素，用 image 包编码为真正的 JPEG
      final byteData =
          await resultImage.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (byteData == null) {
        throw const BlankFrameException();
      }
      // 关键修正：使用 offsetInBytes/lengthInBytes 限定视图，避免把 ByteBuffer 中
      // 无关字节一并交给编码器造成色彩错位。
      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );

      // 连拍时 picture.toImage 可能返回全白/全透明纹理；在编码前检测，
      // 命中空白帧则抛出异常，由上层重拍，避免把白图存进图库。
      final isBlank = _isBlankFrame(rgba);
      if (isBlank) {
        throw const BlankFrameException();
      }

      // 后台 isolate 完成「建图 + EXIF 写入 + JPEG 编码」，UI 线程零阻塞。
      // 此前在主 isolate 编码，且 EXIF 服务又对整图做了一次解码+编码，
      // 是低端机拍照后卡顿、转圈的主要原因。
      return await compute(
        _encodeJpegWithMeta,
        _EncodeArgs(
          rgba: rgba,
          width: outWidth,
          height: outHeight,
          meta: meta,
        ),
      );
    } finally {
      // 无论成功、空白帧还是异常都必须释放图像资源，防止连拍内存堆积
      resultImage?.dispose();
      srcImage?.dispose();
      codec.dispose();
    }
  }

  /// 采样检测是否为空白帧：全透明、全白或全黑的像素占比过高即判定为空白。
  /// 采用等间隔采样，成本与图片大小无关，适合连拍高频调用。
  static bool _isBlankFrame(Uint8List rgba) {
    const sampleCount = 256; // 固定采样点数
    final totalPixels = rgba.length ~/ 4;
    if (totalPixels <= 0 || rgba.length < totalPixels * 4) return true;

    final step = (totalPixels / sampleCount).floor().clamp(1, 1 << 30);
    var transparent = 0;
    var white = 0;
    var black = 0;
    var sampled = 0;

    for (var p = 0; p < totalPixels; p += step) {
      final i = p * 4;
      final r = rgba[i];
      final g = rgba[i + 1];
      final b = rgba[i + 2];
      final a = rgba[i + 3];
      sampled++;
      if (a == 0) {
        transparent++;
      } else if (r >= 250 && g >= 250 && b >= 250) {
        white++;
      } else if (r <= 5 && g <= 5 && b <= 5) {
        black++;
      }
    }
    if (sampled == 0) return true;

    // 阈值 0.97：正常照片即使有大面积天空/水面也难以全样本同色；
    // 纯白/纯黑/全透明纹理几乎 100% 命中。
    const ratio = 0.97;
    return transparent / sampled >= ratio ||
        white / sampled >= ratio ||
        black / sampled >= ratio;
  }

  /// 根据锚点计算水印左上角坐标
  static Offset _resolveAnchor({
    required double width,
    required double height,
    required double boxWidth,
    required double boxHeight,
    required double margin,
    required WatermarkAnchor anchor,
    required double offsetX,
    required double offsetY,
  }) {
    double left;
    double top;

    switch (anchor) {
      case WatermarkAnchor.topLeft:
        left = margin;
        top = margin;
        break;
      case WatermarkAnchor.topCenter:
        left = (width - boxWidth) / 2;
        top = margin;
        break;
      case WatermarkAnchor.topRight:
        left = width - boxWidth - margin;
        top = margin;
        break;
      case WatermarkAnchor.centerLeft:
        left = margin;
        top = (height - boxHeight) / 2;
        break;
      case WatermarkAnchor.center:
        left = (width - boxWidth) / 2;
        top = (height - boxHeight) / 2;
        break;
      case WatermarkAnchor.centerRight:
        left = width - boxWidth - margin;
        top = (height - boxHeight) / 2;
        break;
      case WatermarkAnchor.bottomLeft:
        left = margin;
        top = height - boxHeight - margin;
        break;
      case WatermarkAnchor.bottomCenter:
        left = (width - boxWidth) / 2;
        top = height - boxHeight - margin;
        break;
      case WatermarkAnchor.bottomRight:
        left = width - boxWidth - margin;
        top = height - boxHeight - margin;
        break;
    }

    // 应用相对偏移（比例制，防止水印超出画面）
    left += offsetX * width;
    top += offsetY * height;
    left = left.clamp(0.0, (width - boxWidth).clamp(0.0, double.infinity));
    top = top.clamp(0.0, (height - boxHeight).clamp(0.0, double.infinity));

    return Offset(left, top);
  }

  static void _drawWatermark(
    Canvas canvas,
    double width,
    double height,
    List<String> lines,
    double fontSize,
    WatermarkAnchor anchor,
    double offsetX,
    double offsetY, [
    double rotation = 0.0,
  ]) {
    if (lines.isEmpty) return;

    final lineHeight = fontSize * 1.4;
    final padding = fontSize * 0.5;
    final boxHeight = lineHeight * lines.length + padding;
    final margin = fontSize * 0.5;

    // 先测量最大行宽，确定水印整体尺寸
    final measurePaint = TextPainter(
      textAlign: TextAlign.left,
      textDirection: ui.TextDirection.ltr,
    );
    double maxLineWidth = 0;
    for (final line in lines) {
      measurePaint.text = TextSpan(
        text: line,
        style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
      );
      measurePaint.layout();
      if (measurePaint.width > maxLineWidth) {
        maxLineWidth = measurePaint.width;
      }
    }
    final boxWidth = maxLineWidth + padding;

    final textPaint = TextPainter(
      textAlign: TextAlign.left,
      textDirection: ui.TextDirection.ltr,
    );

    void paintLines(double x, double y) {
      var cursorY = y + padding * 0.5;
      for (final line in lines) {
        textPaint.text = TextSpan(
          text: line,
          style: TextStyle(
            color: const Color(0xFFFFFFFF),
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            shadows: const [
              Shadow(
                color: Color(0xFF000000),
                blurRadius: 6,
                offset: Offset(1, 1),
              ),
            ],
          ),
        );
        textPaint.layout();
        textPaint.paint(canvas, Offset(x + padding * 0.5, cursorY));
        cursorY += lineHeight;
      }
    }

    if (rotation == 0.0) {
      // 无旋转：按原始画面尺寸计算锚点
      final origin = _resolveAnchor(
        width: width,
        height: height,
        boxWidth: boxWidth,
        boxHeight: boxHeight,
        margin: margin,
        anchor: anchor,
        offsetX: offsetX,
        offsetY: offsetY,
      );
      paintLines(origin.dx, origin.dy);
      return;
    }

    // 旋转 90°：在旋转后的坐标系里，宽高互换。
    // 先按「互换后的画布尺寸 + 互换后的水印尺寸」求锚点，
    // 再平移到锚点并旋转画布，从原点绘制水印。
    final rotatedBoxWidth = boxHeight;
    final rotatedBoxHeight = boxWidth;
    final origin = _resolveAnchor(
      width: height, // 旋转后画布宽 = 原高
      height: width, // 旋转后画布高 = 原宽
      boxWidth: rotatedBoxWidth,
      boxHeight: rotatedBoxHeight,
      margin: margin,
      anchor: anchor,
      offsetX: offsetX,
      offsetY: offsetY,
    );

    // 建立旋转坐标系：先把原点移到左下角，再逆时针旋转 90°。
    // 旋转后新坐标系的 x 轴指向原图上方，y 轴指向原图右方，
    // 其逻辑画布尺寸为 (height, width)，与上方 origin 的计算基准一致。
    canvas.save();
    canvas.translate(0, height);
    canvas.rotate(-1.5707963267948966);
    paintLines(origin.dx, origin.dy);
    canvas.restore();
  }
}

/// 后台编码参数（跨 isolate 传递）
class _EncodeArgs {
  final Uint8List rgba;
  final int width;
  final int height;
  final WatermarkMeta meta;
  const _EncodeArgs({
    required this.rgba,
    required this.width,
    required this.height,
    required this.meta,
  });
}

/// 在后台 isolate 中执行：RGBA → img.Image → 写入 EXIF 签名 → JPEG。
/// 只做一次编码，避免主线程卡顿与二次全图编解码。
Uint8List _encodeJpegWithMeta(_EncodeArgs args) {
  final outImage = img.Image.fromBytes(
    width: args.width,
    height: args.height,
    bytes: args.rgba.buffer,
    // 使用视图自身的偏移：跨 isolate 后 buffer 可能被拷贝为独立数据，
    // 沿用主 isolate 的偏移量会导致像素错位或越界。
    bytesOffset: args.rgba.offsetInBytes,
    order: img.ChannelOrder.rgba,
  );
  ExifService.writeMetaToImage(outImage, args.meta);
  return img.encodeJpg(outImage, quality: 90);
}
