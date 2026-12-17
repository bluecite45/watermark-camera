import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'tamper_proof_service.dart';

/// 媒体类型
enum MediaType { photo, video }

/// 一条本地媒体记录（本 App 拍摄的照片/视频）
///
/// 同时保存一份文件副本到应用私有目录，保证「查看效果」不依赖系统图库权限，
/// 且元数据与 HMAC 签名随记录持久化，可在查看页校验是否被篡改。
class MediaRecord {
  final String id;
  final MediaType type;
  final String filePath;
  final DateTime createdAt;
  final String address;
  final String coordText;
  final String customText;
  final String signature;
  final int fileSize;

  MediaRecord({
    required this.id,
    required this.type,
    required this.filePath,
    required this.createdAt,
    required this.address,
    required this.coordText,
    required this.customText,
    required this.signature,
    required this.fileSize,
  });

  bool get isVideo => type == MediaType.video;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type == MediaType.video ? 'video' : 'photo',
        'filePath': filePath,
        'createdAt': createdAt.toIso8601String(),
        'address': address,
        'coordText': coordText,
        'customText': customText,
        'signature': signature,
        'fileSize': fileSize,
      };

  static MediaRecord fromJson(Map<String, dynamic> m) => MediaRecord(
        id: m['id'] as String,
        type: m['type'] == 'video' ? MediaType.video : MediaType.photo,
        filePath: m['filePath'] as String,
        createdAt: DateTime.parse(m['createdAt'] as String),
        address: m['address'] as String? ?? '',
        coordText: m['coordText'] as String? ?? '',
        customText: m['customText'] as String? ?? '',
        signature: m['signature'] as String? ?? '',
        fileSize: m['fileSize'] as int? ?? 0,
      );

  /// 验真：按记录字段重算 HMAC-SHA256，与保存时签名比对。
  bool verifySignature() {
    if (signature.isEmpty) return false;
    final payload = <String, String>{
      'address': address,
      'coordText': coordText,
      'customText': customText,
      'createdAt': createdAt.toIso8601String(),
    };
    final signed = TamperProofService.sign(payload);
    return signed['signature'] == signature;
  }
}

/// 本地媒体存储服务
class MediaStoreService {
  static const int _maxRecords = 200; // 索引最多保留条数，防止无限增长

  static Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}camera_media');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<File> _indexFile() async {
    final dir = await _dir();
    return File('${dir.path}${Platform.pathSeparator}index.json');
  }

  /// 读取全部媒体记录（按时间倒序）
  static Future<List<MediaRecord>> loadAll() async {
    try {
      final f = await _indexFile();
      if (!await f.exists()) return <MediaRecord>[];
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! List) return <MediaRecord>[];
      final list = <MediaRecord>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final record = MediaRecord.fromJson(Map<String, dynamic>.from(item));
          // 清理文件已不存在的记录
          if (await File(record.filePath).exists()) list.add(record);
        } catch (_) {
          // 跳过损坏的单条记录，避免一条坏数据导致全部作品不可见
        }
      }
      list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return list;
    } catch (_) {
      return <MediaRecord>[];
    }
  }

  /// 保存照片字节副本并追加索引
  static Future<MediaRecord> savePhoto({
    required List<int> bytes,
    required String address,
    required String coordText,
    required String customText,
    required DateTime createdAt,
  }) async {
    final dir = await _dir();
    final id = 'p_${createdAt.millisecondsSinceEpoch}_${bytes.length}';
    final path = '${dir.path}${Platform.pathSeparator}$id.jpg';
    await File(path).writeAsBytes(bytes);
    return _append(
      id: id,
      type: MediaType.photo,
      filePath: path,
      address: address,
      coordText: coordText,
      customText: customText,
      createdAt: createdAt,
      fileSize: bytes.length,
    );
  }

  /// 复制视频文件到应用私有目录并追加索引
  static Future<MediaRecord> saveVideo({
    required String sourcePath,
    required String address,
    required String coordText,
    required String customText,
    required DateTime createdAt,
  }) async {
    final dir = await _dir();
    final src = File(sourcePath);
    final size = await src.length();
    final id = 'v_${createdAt.millisecondsSinceEpoch}_$size';
    final path = '${dir.path}${Platform.pathSeparator}$id.mp4';
    await src.copy(path);
    return _append(
      id: id,
      type: MediaType.video,
      filePath: path,
      address: address,
      coordText: coordText,
      customText: customText,
      createdAt: createdAt,
      fileSize: size,
    );
  }

  static Future<MediaRecord> _append({
    required String id,
    required MediaType type,
    required String filePath,
    required String address,
    required String coordText,
    required String customText,
    required DateTime createdAt,
    required int fileSize,
  }) async {
    final signature = TamperProofService.sign({
      'address': address,
      'coordText': coordText,
      'customText': customText,
      'createdAt': createdAt.toIso8601String(),
    })['signature']!;

    final record = MediaRecord(
      id: id,
      type: type,
      filePath: filePath,
      createdAt: createdAt,
      address: address,
      coordText: coordText,
      customText: customText,
      signature: signature,
      fileSize: fileSize,
    );

    final list = await loadAll();
    list.add(record);
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final keep = list.take(_maxRecords).toList();
    // 删除超出上限的旧文件
    for (final old in list.skip(_maxRecords)) {
      try {
        await File(old.filePath).delete();
      } catch (_) {}
    }
    final f = await _indexFile();
    await f.writeAsString(
      jsonEncode(keep.map((r) => r.toJson()).toList()),
    );
    return record;
  }

  /// 删除一条记录及其文件
  static Future<void> delete(MediaRecord record) async {
    final list = await loadAll();
    list.removeWhere((r) => r.id == record.id);
    final f = await _indexFile();
    await f.writeAsString(jsonEncode(list.map((r) => r.toJson()).toList()));
    try {
      await File(record.filePath).delete();
    } catch (_) {}
  }
}
