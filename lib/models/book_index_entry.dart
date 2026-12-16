import 'book.dart';
import 'json_value.dart';

/// 书目录条目的来源
enum BookOrigin {
  /// 打包在 assets 内的内置书
  bundled,

  /// 仅存在于 R2 索引、尚未下载到本地
  remote,

  /// 已下载到本地目录（内置书经 R2 更新后也走这里）
  local,
}

/// 书架索引条目
///
/// 内置书、R2 索引、本地已下载书统一用这一个结构，书架层不再区分来源。
class BookIndexEntry {
  final String id;
  final String title;
  final BookMode mode;

  /// 封面路径：assets 相对路径 / http URL / 本地绝对路径；缺失时为空串
  final String coverPath;
  final int? estimatedMinutes;

  /// 分类名（单值）；null 表示未分类
  final String? category;
  final BookOrigin origin;

  /// 内置书为 assets 相对路径；已下载书为本地绝对路径；远端书为 null
  final String? metaPath;

  /// 书目 JSON 地址（文字版 / 绘本版的 book.json）
  final String? bookUrl;

  /// 绘本版内页图片 ZIP（`pictures/<id>/images.zip`）；文字版或逐图绘本为 null
  final String? zipUrl;

  final int? sizeBytes;
  final String? sha256;

  /// 索引里的书籍版本（Worker 写入的 `updatedAt`），用于判断本地缓存是否过期
  final String? updatedAt;

  /// 本地已下载但索引版本已变化，需要重新下载覆盖
  final bool needsUpdate;

  /// 文本是否已经烧进图片；StoryBloom R2 阅读包固定为 false
  final bool textInImage;

  const BookIndexEntry({
    required this.id,
    required this.title,
    required this.mode,
    required this.origin,
    this.coverPath = '',
    this.estimatedMinutes,
    this.category,
    this.metaPath,
    this.bookUrl,
    this.zipUrl,
    this.sizeBytes,
    this.sha256,
    this.updatedAt,
    this.needsUpdate = false,
    this.textInImage = true,
  });

  /// 来自 `assets/books/index.json`；缺 id / title / metaPath 的条目直接丢弃
  static BookIndexEntry? tryFromBundledJson(Map<String, dynamic> json) {
    final id = jsonString(json['id']);
    final title = jsonString(json['title']);
    final metaPath = jsonString(json['metaPath']);
    if (id == null || title == null || metaPath == null) return null;
    return BookIndexEntry(
      id: id,
      title: title,
      mode: BookMode.tryFromString(jsonString(json['mode'])) ??
          BookMode.pictureBook,
      coverPath: jsonString(json['coverPath']) ?? '',
      estimatedMinutes: jsonInt(json['estimatedMinutes']),
      category: jsonString(json['category']),
      origin: BookOrigin.bundled,
      metaPath: metaPath,
    );
  }

  /// 来自 R2 的 `index.json`（由 `worker/` 生成），字段缺失时尽量降级而不是整条丢弃
  ///
  /// 绘本版条目可能同时带 `bookUrl` 和 `zipUrl`（zip 阅读包），也可能只有
  /// `bookUrl`（`format: images`，逐图下载）；文字版条目只有 `bookUrl`
  /// （书库的 `text-books/` 子目录）。只有 `metaPath` 的旧条目
  /// 仍按 [contentBaseUrl] 拼成远端地址。
  static BookIndexEntry? tryFromRemoteJson(
    Map<String, dynamic> json, {
    required String contentBaseUrl,
  }) {
    final id = jsonString(json['id']);
    final title = jsonString(json['title']);
    if (id == null || title == null) return null;

    final metaPath = jsonString(json['metaPath']);
    final bookUrl = jsonString(json['bookUrl']) ??
        jsonString(json['url']) ??
        (metaPath == null ? null : '$contentBaseUrl/$metaPath');
    final zipUrl = jsonString(json['zipUrl']) ?? jsonString(json['packageUrl']);
    if (bookUrl == null && zipUrl == null) return null;

    return BookIndexEntry(
      id: id,
      title: title,
      mode: BookMode.tryFromString(jsonString(json['mode'])) ??
          BookMode.pictureBook,
      origin: BookOrigin.remote,
      coverPath: _remotePath(
        jsonString(json['coverUrl']) ?? jsonString(json['coverPath']),
        contentBaseUrl,
      ),
      estimatedMinutes: jsonInt(json['estimatedMinutes']),
      category: jsonString(json['category']),
      bookUrl: bookUrl,
      zipUrl: zipUrl,
      sizeBytes: jsonInt(json['sizeBytes']),
      sha256: jsonString(json['sha256']),
      updatedAt: jsonString(json['updatedAt']),
      textInImage: jsonBool(json['textInImage']) ?? true,
    );
  }

  /// 索引里的相对封面路径在远端要拼成完整 URL 才能显示
  static String _remotePath(String? path, String contentBaseUrl) {
    if (path == null || path.isEmpty) return '';
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return '$contentBaseUrl/$path';
  }

  /// 来自本地已下载书的 meta.json；缺 id / title 的条目直接丢弃
  static BookIndexEntry? tryFromLocalMeta(
    Map<String, dynamic> json, {
    required String metaPath,
    String? updatedAt,
  }) {
    final id = jsonString(json['id']);
    final title = jsonString(json['title']);
    if (id == null || title == null) return null;
    return BookIndexEntry(
      id: id,
      title: title,
      mode: BookMode.tryFromString(jsonString(json['mode'])) ??
          BookMode.pictureBook,
      coverPath: jsonString(json['coverPath']) ?? '',
      estimatedMinutes: jsonInt(json['estimatedMinutes']),
      category: jsonString(json['category']),
      origin: BookOrigin.local,
      metaPath: metaPath,
      updatedAt: updatedAt,
    );
  }

  /// 旧版本下载的本地 meta 可能没有 category，用远端索引补齐分类
  BookIndexEntry withCategory(String category) {
    return BookIndexEntry(
      id: id,
      title: title,
      mode: mode,
      coverPath: coverPath,
      estimatedMinutes: estimatedMinutes,
      category: category,
      origin: origin,
      metaPath: metaPath,
      bookUrl: bookUrl,
      zipUrl: zipUrl,
      sizeBytes: sizeBytes,
      sha256: sha256,
      updatedAt: updatedAt,
      needsUpdate: needsUpdate,
      textInImage: textInImage,
    );
  }

  /// 索引版本已更新：保留本地可读路径，同时挂上远端新版本的下载地址。
  ///
  /// [updatedAt] 取远端版本，下载队列据此判断本地缓存已过期。
  BookIndexEntry updatingTo(BookIndexEntry remote) {
    return BookIndexEntry(
      id: id,
      title: title,
      mode: mode,
      coverPath: coverPath,
      estimatedMinutes: estimatedMinutes,
      category: category ?? remote.category,
      origin: origin,
      metaPath: metaPath,
      bookUrl: remote.bookUrl,
      zipUrl: remote.zipUrl,
      sizeBytes: remote.sizeBytes,
      sha256: remote.sha256,
      updatedAt: remote.updatedAt,
      needsUpdate: true,
      textInImage: remote.textInImage,
    );
  }
}
