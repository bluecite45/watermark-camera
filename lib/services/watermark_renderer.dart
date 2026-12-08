import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'location_service.dart';
import 'watermark_config.dart';

/// 水印渲染服务
///
/// 将「时间 + 定位 + 自定义文字」绘制到照片上，实现画面级水印烧录。
/// 水印无底色，采用白色文字 + 黑色描边，保证亮/暗背景均可读。
class WatermarkRenderer {
  /// 在照片上绘制水印，返回带水印的图片字节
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
    // 解码原图
    final codec = await ui.instantiateImageCodec(imageBytes);
    final frame = await codec.getNextFrame();
    final srcImage = frame.image;
    final width = srcImage.width.toDouble();
    final height = srcImage.height.toDouble();

    // 创建画布
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(srcImage, Offset.zero, Paint());

    // 水印行内容
    final watermarkLines = [
      if (customText.isNotEmpty) customText,
      DateFormat('yyyy-MM-dd HH:mm:ss').format(capturedAt),
      location.coordText,
      if (location.address.isNotEmpty) location.address,
    ];

    _drawWatermark(
      canvas,
      width,
      height,
      watermarkLines,
      fontSize,
      anchor,
      offsetX,
      offsetY,
    );

    final picture = recorder.endRecording();
    final resultImage = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await resultImage.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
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
    left = left.clamp(0.0, width - boxWidth);
    top = top.clamp(0.0, height - boxHeight);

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
