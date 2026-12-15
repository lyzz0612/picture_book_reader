import 'book.dart';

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

  /// 封面路径：assets 相对路径 / http URL / 本地绝对路径
  final String coverPath;
  final int? estimatedMinutes;
  final BookCategory? category;
  final BookOrigin origin;

  /// 内置书为 assets 相对路径；已下载书为本地绝对路径；远端书为 null
  final String? metaPath;

  /// 书目 JSON 地址（文字版 / 绘本版的 book.json）
  final String? bookUrl;

  /// 绘本版内页图片 ZIP（`pictures/<id>/images.zip`）；文字版为 null
  final String? zipUrl;

  final int? sizeBytes;
  final String? sha256;
  final String? updatedAt;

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
    this.textInImage = true,
  });

  /// 来自 `assets/books/index.json`
  factory BookIndexEntry.fromBundledJson(Map<String, dynamic> json) {
    return BookIndexEntry(
      id: json['id'] as String,
      title: json['title'] as String,
      mode: BookMode.fromString(json['mode'] as String),
      coverPath: (json['coverPath'] as String?) ?? '',
      estimatedMinutes: json['estimatedMinutes'] as int?,
      category: _parseCategory(json['category'] as String?),
      origin: BookOrigin.bundled,
      metaPath: json['metaPath'] as String,
    );
  }

  /// 来自 R2 的 `index.json`（由 `worker/` 生成），字段缺失时尽量降级而不是整条丢弃
  ///
  /// 绘本版条目同时带 `bookUrl` 和 `zipUrl`；文字版条目只有 `bookUrl`
  /// （书库的 `text-books/` 子目录）。只有 `metaPath` 的旧条目
  /// 仍按 [contentBaseUrl] 拼成远端地址。
  static BookIndexEntry? tryFromRemoteJson(
    Map<String, dynamic> json, {
    required String contentBaseUrl,
  }) {
    final id = json['id'];
    final title = json['title'];
    if (id is! String || id.isEmpty || title is! String || title.isEmpty) {
      return null;
    }
    BookMode mode;
    try {
      mode = BookMode.fromString((json['mode'] as String?) ?? 'pictureBook');
    } catch (_) {
      return null;
    }
    final metaPath = json['metaPath'] as String?;
    final bookUrl = (json['bookUrl'] ?? json['url']) as String? ??
        (metaPath == null ? null : '$contentBaseUrl/$metaPath');
    final zipUrl = (json['zipUrl'] ?? json['packageUrl']) as String?;
    if (bookUrl == null && zipUrl == null) return null;

    return BookIndexEntry(
      id: id,
      title: title,
      mode: mode,
      origin: BookOrigin.remote,
      coverPath: (json['coverUrl'] as String?) ??
          _remoteCoverPath(json['coverPath'] as String?, contentBaseUrl),
      estimatedMinutes: json['estimatedMinutes'] as int?,
      category: _parseCategory(json['category'] as String?),
      bookUrl: bookUrl,
      zipUrl: zipUrl,
      sizeBytes: json['sizeBytes'] as int?,
      sha256: json['sha256'] as String?,
      updatedAt: json['updatedAt'] as String?,
      textInImage: (json['textInImage'] as bool?) ?? true,
    );
  }

  /// 索引里的相对封面路径在远端要拼成完整 URL 才能显示
  static String _remoteCoverPath(String? path, String contentBaseUrl) {
    if (path == null || path.isEmpty) return '';
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return '$contentBaseUrl/$path';
  }

  /// 来自本地已下载书的 meta.json
  factory BookIndexEntry.fromLocalMeta(
    Map<String, dynamic> json, {
    required String metaPath,
    String? updatedAt,
  }) {
    return BookIndexEntry(
      id: json['id'] as String,
      title: json['title'] as String,
      mode: BookMode.fromString(json['mode'] as String),
      coverPath: (json['coverPath'] as String?) ?? '',
      estimatedMinutes: json['estimatedMinutes'] as int?,
      category: _parseCategory(json['category'] as String?),
      origin: BookOrigin.local,
      metaPath: metaPath,
      updatedAt: updatedAt,
    );
  }

  static BookCategory? _parseCategory(String? value) {
    if (value == null) return null;
    try {
      return BookCategory.fromString(value);
    } catch (_) {
      return null;
    }
  }
}
