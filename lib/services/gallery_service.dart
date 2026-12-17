import 'dart:io';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';

/// 图库保存服务：将水印照片自动保存到系统相册
class GalleryService {
  /// 保存图片字节到系统图库
  ///
  /// [imageBytes] 为最终带水印的照片字节。
  /// [fileName] 为文件名（不含扩展名）。
  static Future<String> saveToGallery(
    List<int> imageBytes, {
    String? fileName,
  }) async {
    // 先写入临时目录，再通过 gal 存入相册
    final dir = await getTemporaryDirectory();
    final name = fileName ?? DateTime.now().millisecondsSinceEpoch.toString();
    final tempPath = '${dir.path}/$name.jpg';
    final tempFile = File(tempPath);
    await tempFile.writeAsBytes(imageBytes);

    // 保存到系统图库；无论成功与否都清理临时文件
    try {
      await Gal.putImage(tempPath, album: '水印相机');
    } finally {
      try {
        await tempFile.delete();
      } catch (_) {}
    }

    return tempPath;
  }

  /// 保存视频到系统图库
  ///
  /// [videoPath] 为录像生成的临时文件路径。
  static Future<String> saveVideoToGallery(String videoPath) async {
    // camera 插件返回的文件即 .mp4，直接交给 gal 存相册
    await Gal.putVideo(videoPath, album: '水印相机');
    return videoPath;
  }

  /// 检查相册写入权限（安卓 13+ 需细分，iOS 需 NSPhotoLibraryAddUsageDescription）
  static Future<bool> hasGalleryPermission() async {
    return await Gal.hasAccess(toAlbum: true);
  }

  static Future<bool> requestGalleryPermission() async {
    return await Gal.requestAccess(toAlbum: true);
  }
}
