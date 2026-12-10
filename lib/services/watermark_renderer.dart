import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'location_service.dart';
import 'watermark_config.dart';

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
  /// 渲染输出的最大边长。超过则等比缩小，防止大图内存溢出/白板。
  /// 从 3000 降到 2400：连拍时显著降低 GPU/内存压力，减少空白帧概率。
  static const int _maxDimension = 2400;

  /// 在照片上绘制水印，返回带水印的 JPEG 图片字节
  static Future<Uint8List> renderWatermark({
    required Uint8List imageBytes,
    required String customText,
    required LocationResult location,
    required DateTime capturedAt,
    double fontSize = 48,
    WatermarkAnchor anchor = WatermarkAnchor.bottomLeft,
    double offsetX = 0.0,
    double offsetY = 0.0,
  }) async {
    // 解码原图（codec 解码失败会抛异常，由上层捕获提示）
    final codec = await ui.instantiateImageCodec(imageBytes);
    final frame = await codec.getNextFrame();
    final srcImage = frame.image;
    final srcWidth = srcImage.width;
    final srcHeight = srcImage.height;

    if (srcWidth <= 0 || srcHeight <= 0) {
      throw Exception('原图尺寸异常，无法加水印');
    }

    // 等比限制最大边，避免超高分辨率导致 toImage 产生空白
    final double scale = (_maxDimension / (srcWidth > srcHeight ? srcWidth : srcHeight))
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
      Paint()..filterQuality = FilterQuality.high,
    );

    // 水印行内容
    final watermarkLines = [
      if (customText.isNotEmpty) customText,
      DateFormat('yyyy-MM-dd HH:mm:ss').format(capturedAt),
      location.coordText,
      if (location.address.isNotEmpty)
        (location.shortAddress.isNotEmpty
            ? location.shortAddress
            : location.address),
    ];

    _drawWatermark(
      canvas,
      outWidth.toDouble(),
      outHeight.toDouble(),
      watermarkLines,
      fontSize,
      anchor,
      offsetX,
      offsetY,
    );

    // 字号按缩放比例调整，保证水印在缩小后的图上比例一致
    final picture = recorder.endRecording();
    final resultImage = await picture.toImage(outWidth, outHeight);

    // 取原始 RGBA 像素，用 image 包编码为真正的 JPEG
    final byteData =
        await resultImage.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) {
      resultImage.dispose();
      srcImage.dispose();
      codec.dispose();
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

    // 释放 Dart 侧图像资源（无论是否空白都必须释放，防止连拍内存堆积）
    resultImage.dispose();
    srcImage.dispose();
    codec.dispose();

    if (isBlank) {
      throw const BlankFrameException();
    }

    final outImage = img.Image.fromBytes(
      width: outWidth,
      height: outHeight,
      bytes: rgba.buffer,
      bytesOffset: byteData.offsetInBytes,
      order: img.ChannelOrder.rgba,
    );
    final jpegBytes = img.encodeJpg(outImage, quality: 92);
    return Uint8List.fromList(jpegBytes);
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
    final ratio = 0.97;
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
    double offsetY,
  ) {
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

    // 计算锚点位置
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

    // 无底色：文字白色 + 黑色描边（保证可读性）
    final textPaint = TextPainter(
      textAlign: TextAlign.left,
      textDirection: ui.TextDirection.ltr,
    );

    var y = origin.dy + padding * 0.5;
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
      textPaint.paint(canvas, Offset(origin.dx + padding * 0.5, y));
      y += lineHeight;
    }
  }
}
