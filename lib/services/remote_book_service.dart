import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../core/constants.dart';
import '../models/book.dart';
import '../models/book_index_entry.dart';
import '../models/json_value.dart';

class BookPackageException implements Exception {
  final String message;
  BookPackageException(this.message);
  @override
  String toString() => message;
}

/// 下载取消令牌：后台静默下载被用户手动操作抢占时使用
class DownloadCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class DownloadCancelledException implements Exception {
  @override
  String toString() => '下载已取消';
}

/// 远端书库：拉 R2 索引、按需下载、解压、解析、落盘
///
/// 支持三种包（均由 Worker 索引，目录见 [AppConstants.booksIndexUrl]）：
/// - 文字版：`text-books/<id>/book.json`，单个 JSON（字段与内置 meta.json 一致）
/// - 绘本版（zip）：`pictures/<id>/` 阅读包（book.json + cover.webp + images.zip）
/// - 绘本版（images）：`pictures/<id>/` 只有 book.json + cover.webp + 逐页图片
class RemoteBookService {
  RemoteBookService._();

  /// 测试用：指定书库根目录，绕开 path_provider 插件
  @visibleForTesting
  RemoteBookService.forTesting({required Directory rootDir})
      : _rootDir = rootDir;

  static final RemoteBookService instance = RemoteBookService._();

  static const String _metaFileName = 'meta.json';
  static const String _sourceFileName = '.source.json';
  static const String _imagesDirName = 'images';
  static const String _stagingDirName = '.staging';

  static final RegExp _imageFilePattern =
      RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false);

  Directory? _rootDir;

  /// 索引所在目录（.../picture-book/books）
  ///
  /// 索引固定放在书库根目录，内容来自其下的 `text-books/` 与 `pictures/`。
  String get _booksRootUrl {
    final url = AppConstants.booksIndexUrl;
    final index = url.lastIndexOf('/');
    return index > 0 ? url.substring(0, index) : url;
  }

  /// 书内相对路径的基地址（.../picture-book）
  ///
  /// 索引位于 `<书库根>/index.json`，所以基地址取书库根的上一级；
  /// 书目里的相对路径按 `books/...` 书写（与内置书一致）。
  /// 这里不依赖目录名恰好是 `books`，换目录时无需再改推导逻辑。
  String get _contentBaseUrl {
    final uri = Uri.parse(_booksRootUrl);
    final segments =
        uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
    if (segments.length < 2) return _booksRootUrl;
    final parent = segments.take(segments.length - 1).join('/');
    return '${uri.origin}/$parent';
  }

  /// 单本书自己的目录（.../text-books/<id>），用于解析包内相对图片
  String _bookBaseUrl(String bookUrl) {
    final uri = Uri.parse(bookUrl);
    final slash = uri.path.lastIndexOf('/');
    if (slash < 0) return bookUrl;
    return '${uri.origin}${uri.path.substring(0, slash)}';
  }

  Future<Directory> _ensureRootDir() async {
    final cached = _rootDir;
    if (cached != null) return cached;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/books');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _rootDir = dir;
    return dir;
  }

  Future<Directory> _bookDir(String id) async {
    final root = await _ensureRootDir();
    return Directory('${root.path}/${_safeSegment(id)}');
  }

  String _safeSegment(String value) {
    return value.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  }

  /// 图片目录带书籍版本和本次下载标识：同名图片在新版本/重试下换成新路径，
  /// 图片内存缓存（FileImage 以路径为 key）与磁盘上的旧文件同时失效。
  Directory _versionedImageDir(
    Directory dir,
    BookIndexEntry entry,
    String downloadToken,
  ) {
    final version = jsonString(entry.updatedAt);
    final token = version == null ? 'unversioned' : _safeSegment(version);
    return Directory('${dir.path}/$_imagesDirName/$token-$downloadToken');
  }

  /// 拉取 R2 上的书架索引
  Future<List<BookIndexEntry>> fetchIndex() async {
    final response = await http
        .get(Uri.parse(AppConstants.booksIndexUrl))
        .timeout(AppConstants.booksIndexTimeout);
    if (response.statusCode != 200) {
      throw BookPackageException('获取绘本索引失败: HTTP ${response.statusCode}');
    }
    final dynamic decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final dynamic rawList =
        decoded is Map<String, dynamic> ? decoded['books'] : decoded;
    if (rawList is! List) {
      throw BookPackageException('绘本索引格式不正确');
    }
    final entries = <BookIndexEntry>[];
    for (final item in rawList) {
      if (item is Map<String, dynamic>) {
        final entry = BookIndexEntry.tryFromRemoteJson(
          item,
          contentBaseUrl: _contentBaseUrl,
        );
        if (entry != null) entries.add(entry);
      }
    }
    return entries;
  }

  /// 扫描本地已下载的书
  Future<List<BookIndexEntry>> listLocalEntries() async {
    final root = await _ensureRootDir();
    if (!await root.exists()) return const [];
    final entries = <BookIndexEntry>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      // 下载中的暂存目录不参与书架扫描
      if (entity.path.endsWith('/$_stagingDirName')) continue;
      final metaFile = File('${entity.path}/$_metaFileName');
      if (!await metaFile.exists()) continue;
      try {
        final decoded = jsonDecode(await metaFile.readAsString());
        final json = jsonMap(decoded);
        if (json == null) continue;
        if (!await _isMetaUsable(json)) {
          debugPrint('[Books] 跳过不可用的本地书 ${entity.path}');
          continue;
        }
        final source = await _readSourceFile(entity);
        final entry = BookIndexEntry.tryFromLocalMeta(
          json,
          metaPath: metaFile.path,
          updatedAt:
              jsonString(source?['updatedAt']) ?? jsonString(json['updatedAt']),
        );
        if (entry != null) entries.add(entry);
      } catch (err) {
        debugPrint('[Books] 跳过损坏的本地书 ${entity.path}: $err');
      }
    }
    return entries;
  }

  Future<Map<String, dynamic>?> _readSourceFile(Directory dir) async {
    final file = File('${dir.path}/$_sourceFileName');
    if (!await file.exists()) return null;
    try {
      return jsonMap(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  /// 本地 meta 是否可用
  ///
  /// - 旧版本会把 images 格式的 book.json 原样落盘：页里只有 text，既没有
  ///   `imagePath` 也没有 `segments`，打开是空白绘本。
  /// - 新 meta 会标 `hasImage`；标了有图但路径为空，或图片文件不存在/0 字节，
  ///   都按「未下载」处理，让书架重新下载修复。
  Future<bool> _isMetaUsable(Map<String, dynamic> json) async {
    if (jsonString(json['mode']) != BookMode.pictureBook.name) return true;
    final pages = json['pages'];
    if (pages is! List || pages.isEmpty) return false;

    var hasContent = false;
    for (final page in pages.whereType<Map>()) {
      final imagePath = jsonString(page['imagePath']);
      if (imagePath != null) {
        final stat = await File(imagePath).stat();
        if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
          return false;
        }
        hasContent = true;
      } else if (page['hasImage'] == true) {
        return false;
      }

      final segments = page['segments'];
      if (segments is List && segments.isNotEmpty) hasContent = true;
    }
    return hasContent;
  }

  /// 下载并落盘一本书；完成后书会出现在 [listLocalEntries] 里
  ///
  /// 先写进 `.staging/<id>`，全部图片校验通过后再替换旧目录；
  /// 失败时只删暂存目录，已下载的旧版本不受影响。
  Future<void> download(
    BookIndexEntry entry, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
  }) async {
    final root = await _ensureRootDir();
    final target = await _bookDir(entry.id);
    final staging = Directory(
      '${root.path}/$_stagingDirName/${_safeSegment(entry.id)}',
    );
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    await staging.create(recursive: true);

    // 每次下载用独立标识，重试同一版本时也不会命中旧的图片缓存
    final downloadToken =
        DateTime.now().microsecondsSinceEpoch.toRadixString(36);

    try {
      if (entry.bookUrl != null && entry.mode == BookMode.pictureBook) {
        // 绘本版：有 zipUrl 走 images.zip，没有则按 pages[].image 逐图下载
        if (entry.zipUrl != null) {
          await _downloadStorybloomBook(
            entry,
            staging,
            downloadToken,
            onProgress,
            cancelToken,
          );
        } else {
          await _downloadImagesBook(
            entry,
            staging,
            downloadToken,
            onProgress,
            cancelToken,
          );
        }
      } else if (entry.bookUrl != null) {
        await _downloadBookJson(
          entry,
          staging,
          downloadToken,
          onProgress,
          cancelToken,
        );
      } else if (entry.zipUrl != null) {
        throw BookPackageException('绘本包缺少 book.json，请刷新书架');
      } else {
        throw BookPackageException('这本书没有可用的下载地址');
      }
      await _rewriteMetaPaths(staging, target);
      await _writeSourceFile(entry, staging);
      if (await target.exists()) {
        await target.delete(recursive: true);
      }
      await staging.rename(target.path);
    } catch (err) {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
      rethrow;
    }
  }

  /// 把 meta 里的绝对路径从暂存目录改到正式目录
  Future<void> _rewriteMetaPaths(
    Directory staging,
    Directory target,
  ) async {
    final metaFile = File('${staging.path}/$_metaFileName');
    if (!await metaFile.exists()) return;
    final decoded = jsonDecode(await metaFile.readAsString());
    if (decoded is! Map) return;
    final json = Map<String, dynamic>.from(decoded);

    String? rewrite(Object? value) {
      final path = jsonString(value);
      if (path == null || !path.startsWith(staging.path)) return null;
      return path.replaceFirst(staging.path, target.path);
    }

    final cover = rewrite(json['coverPath']);
    if (cover != null) json['coverPath'] = cover;
    final pages = json['pages'];
    if (pages is List) {
      for (final page in pages) {
        if (page is! Map<String, dynamic>) continue;
        final image = rewrite(page['imagePath']);
        if (image != null) page['imagePath'] = image;
      }
    }
    await metaFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(json),
    );
  }

  Future<void> deleteLocalBook(String id) async {
    final dir = await _bookDir(id);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// 本地是否已经下载了索引指定的版本
  ///
  /// [version] 为索引里的书籍版本；索引没有版本字段时沿用旧行为，只校验
  /// meta 是否可用，避免无法判断版本时反复下载。
  Future<bool> isDownloaded(String id, {String? version}) async {
    final dir = await _bookDir(id);
    final metaFile = File('${dir.path}/$_metaFileName');
    if (!await metaFile.exists()) return false;
    try {
      final json = jsonMap(jsonDecode(await metaFile.readAsString()));
      if (json == null || !await _isMetaUsable(json)) return false;
      final expected = jsonString(version);
      if (expected == null) return true;
      return await _readLocalVersion(dir, json) == expected;
    } catch (_) {
      return false;
    }
  }

  /// 本地记录的书籍版本：优先 `.source.json`，兼容旧书从 meta.json 读取
  Future<String?> _readLocalVersion(
    Directory dir,
    Map<String, dynamic> meta,
  ) async {
    final source = await _readSourceFile(dir);
    return jsonString(source?['updatedAt']) ?? jsonString(meta['updatedAt']);
  }

  /// 版本一致时跳过下载；版本变化或尚未下载时重新下载整本并覆盖旧文件。
  ///
  /// 返回 true 表示确实执行了下载。
  Future<bool> ensureCurrent(
    BookIndexEntry entry, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
  }) async {
    if (await isDownloaded(entry.id, version: entry.updatedAt)) {
      return false;
    }
    await download(
      entry,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    return true;
  }

  Future<String> loadLocalMetaRaw(BookIndexEntry entry) async {
    final path = entry.metaPath;
    if (path == null) {
      throw BookPackageException('本地书目缺少 meta 路径');
    }
    return File(path).readAsString();
  }

  /// 文字版：下载 book JSON，连同它引用的相对图片一起落到本地
  Future<void> _downloadBookJson(
    BookIndexEntry entry,
    Directory dir,
    String downloadToken,
    void Function(int, int)? onProgress,
    DownloadCancelToken? cancelToken,
  ) async {
    final bookUrl = entry.bookUrl!;
    final bytes = await _downloadBytes(
      bookUrl,
      onProgress: onProgress,
      cancelToken: cancelToken,
      attempts: 2,
    );
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) {
      throw BookPackageException('book.json 格式不正确');
    }
    final json = Map<String, dynamic>.from(decoded);
    json['id'] = entry.id;
    final title = json['title'];
    if (title is! String || title.trim().isEmpty) {
      json['title'] = entry.title;
    }
    // 索引已确定模式/分类/时长，书目缺这些字段时补齐，避免打开时解析失败
    json['mode'] ??= entry.mode.name;
    json['estimatedMinutes'] ??= entry.estimatedMinutes;
    if (jsonString(json['category']) == null && entry.category != null) {
      json['category'] = entry.category;
    }
    // 本地版本落进 meta，索引没有版本字段时也能用 .source.json 兜底判断
    if (jsonString(json['updatedAt']) == null && entry.updatedAt != null) {
      json['updatedAt'] = entry.updatedAt;
    }

    await _localizeAssets(
      json,
      dir,
      cancelToken,
      entry: entry,
      bookBaseUrl: _bookBaseUrl(bookUrl),
      downloadToken: downloadToken,
    );

    await File('${dir.path}/$_metaFileName')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(json));
  }

  /// 把 book JSON 里的 asset 相对路径换成下载后的本地绝对路径
  ///
  /// 相对路径以 `books/` 开头时按书库基地址解析（与内置书一致），
  /// 否则按这本书自己的目录解析（`text-books/<id>/cover.webp` 这种写法）。
  Future<void> _localizeAssets(
    Map<String, dynamic> json,
    Directory dir,
    DownloadCancelToken? cancelToken, {
    required BookIndexEntry entry,
    required String bookBaseUrl,
    required String downloadToken,
  }) async {
    final imageDir = _versionedImageDir(dir, entry, downloadToken);

    Future<void> localizeKey(Map<String, dynamic> target, String key) async {
      final value = jsonString(target[key]);
      if (value == null) return;
      if (value.startsWith('http://') ||
          value.startsWith('https://') ||
          value.startsWith('/')) {
        return;
      }
      final urls = _candidateAssetUrls(value, bookBaseUrl);
      final local =
          await _downloadRelativeAsset(value, urls, imageDir, cancelToken);
      target[key] = local?.path ?? urls.first;
    }

    await localizeKey(json, 'coverPath');
    final pages = json['pages'];
    if (pages is List) {
      for (final page in pages) {
        if (page is Map<String, dynamic>) {
          await localizeKey(page, 'imagePath');
        }
      }
    }
  }

  /// 书目里的相对路径可能相对书库根（`books/...`），也可能相对这本书自己的
  /// 目录（`cover.png`）。逐个候选地址尝试，避免写法差异导致封面/内页图丢失。
  List<String> _candidateAssetUrls(String relativePath, String bookBaseUrl) {
    final urls = <String>[];
    if (relativePath.startsWith('books/')) {
      urls.add('$_contentBaseUrl/$relativePath');
    }
    urls.add('$bookBaseUrl/$relativePath');
    final baseNameUrl = '$bookBaseUrl/${relativePath.split('/').last}';
    if (!urls.contains(baseNameUrl)) urls.add(baseNameUrl);
    return urls;
  }

  Future<File?> _downloadRelativeAsset(
    String relativePath,
    List<String> urls,
    Directory imageDir,
    DownloadCancelToken? cancelToken,
  ) async {
    Object? lastError;
    for (final url in urls) {
      try {
        final bytes = await _downloadBytes(
          url,
          cancelToken: cancelToken,
        );
        final target = File(
          '${imageDir.path}/${relativePath.split('/').last}',
        );
        await target.parent.create(recursive: true);
        await target.writeAsBytes(bytes);
        return target;
      } on DownloadCancelledException {
        rethrow;
      } catch (err) {
        lastError = err;
      }
    }
    debugPrint('[Books] 图片下载失败，退回远端地址: $relativePath ($lastError)');
    return null;
  }

  /// 绘本版：StoryBloom R2 阅读包（book.json + cover.webp + images.zip）
  Future<void> _downloadStorybloomBook(
    BookIndexEntry entry,
    Directory dir,
    String downloadToken,
    void Function(int, int)? onProgress,
    DownloadCancelToken? cancelToken,
  ) async {
    final bookBytes = await _downloadBytes(
      entry.bookUrl!,
      cancelToken: cancelToken,
      attempts: 2,
    );
    final decoded = jsonDecode(utf8.decode(bookBytes));
    if (decoded is! Map) {
      throw BookPackageException('book.json 格式不正确');
    }
    final book = Map<String, dynamic>.from(decoded);

    final rawPages = book['pages'];
    if (rawPages is! List || rawPages.isEmpty) {
      throw BookPackageException('book.json 里没有页面');
    }

    final title = _nonEmptyString(book['title']) ?? entry.title;
    final coverName = _nonEmptyString(book['cover']);
    final category = entry.category ?? _nonEmptyString(book['category']);
    final imageDir = _versionedImageDir(dir, entry, downloadToken);
    await imageDir.create(recursive: true);

    String? coverPath;
    final coverUrl = _resolveCoverUrl(entry, coverName);
    if (coverUrl != null) {
      final coverFileName = _coverFileName(coverName, coverUrl);
      try {
        final coverBytes = await _downloadBytes(
          coverUrl,
          cancelToken: cancelToken,
          attempts: 2,
          timeout: const Duration(seconds: 45),
        );
        await _validateImageBytes(coverBytes, coverFileName);
        final coverFile = File('${imageDir.path}/$coverFileName');
        await coverFile.writeAsBytes(coverBytes);
        coverPath = coverFile.path;
      } on DownloadCancelledException {
        rethrow;
      } catch (err) {
        debugPrint('[Books] 封面下载失败，改用第一页图片: $err');
      }
    }

    final zipBytes = await _downloadBytes(
      entry.zipUrl!,
      onProgress: onProgress,
      cancelToken: cancelToken,
      attempts: 2,
    );
    final expectedSha = entry.sha256;
    if (expectedSha != null && expectedSha.isNotEmpty) {
      final actual = sha256.convert(zipBytes).toString();
      if (actual != expectedSha.toLowerCase()) {
        throw BookPackageException('文件校验失败');
      }
    }

    final archive = ZipDecoder().decodeBytes(zipBytes);
    final images = <String, Uint8List>{};
    var totalBytes = 0;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = file.name.replaceAll('\\', '/');
      if (name.startsWith('/') || name.split('/').contains('..')) continue;
      final baseName = name.split('/').last;
      if (!_imageFilePattern.hasMatch(baseName)) continue;
      final content = file.content as List<int>;
      totalBytes += content.length;
      if (totalBytes > AppConstants.maxBookPackageBytes) {
        throw BookPackageException('压缩包解压后体积超出限制');
      }
      images[baseName] = Uint8List.fromList(content);
    }

    final indexedPages = rawPages.whereType<Map>().toList();
    final orderedPages = <({int number, Map page})>[
      for (var index = 0; index < indexedPages.length; index++)
        (
          number: _pageNumber(indexedPages[index]) ?? index + 1,
          page: indexedPages[index],
        ),
    ]..sort((left, right) => left.number.compareTo(right.number));

    final referencesImage = orderedPages.any(
      (item) => _nonEmptyString(item.page['image']) != null,
    );
    if (images.isEmpty && referencesImage) {
      throw BookPackageException('images.zip 里没有找到页面图片');
    }

    final pages = <Map<String, dynamic>>[];
    var totalChars = 0;
    String? firstImagePath;

    for (final item in orderedPages) {
      final raw = item.page;
      final pageNumber = item.number;
      final text = _nonEmptyString(raw['text']) ?? '';
      final imageName = _nonEmptyString(raw['image']);

      String? imagePath;
      if (imageName != null) {
        final imageBytes =
            images[imageName] ?? images[imageName.split('/').last];
        if (imageBytes == null) {
          throw BookPackageException('压缩包缺少页面图片: $imageName');
        }
        await _validateImageBytes(imageBytes, imageName);
        final file = File(
          '${imageDir.path}/${_safeSegment(imageName.split('/').last)}',
        );
        await file.writeAsBytes(imageBytes);
        imagePath = file.path;
        firstImagePath ??= imagePath;
      }

      if (text.isEmpty && imagePath == null) continue;
      totalChars += text.length;
      pages.add({
        'id': 'p$pageNumber',
        'imagePath': imagePath,
        'hasImage': imageName != null,
        'segments': text.isEmpty
            ? const <Map<String, dynamic>>[]
            : <Map<String, dynamic>>[
                {'id': 's$pageNumber', 'text': text},
              ],
      });
    }

    if (pages.isEmpty) {
      throw BookPackageException('book.json 解析后没有任何页面');
    }

    final meta = {
      'id': entry.id,
      'title': title,
      'coverPath': coverPath ?? firstImagePath ?? '',
      'mode': 'pictureBook',
      'estimatedMinutes': entry.estimatedMinutes ??
          (totalChars / 300).ceil().clamp(1, 60).toInt(),
      if (category != null) 'category': category,
      if (entry.updatedAt != null) 'updatedAt': entry.updatedAt,
      'pages': pages,
    };
    await File('${dir.path}/$_metaFileName')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(meta));
  }

  /// 绘本版（images 格式）：book.json 只给出逐页图片名，没有 images.zip
  ///
  /// 拉 `book.json`、封面，再按 `pages[].image` 逐张下载到 `images/<version>-<token>/`；
  /// 生成的 meta.json 与 zip 分支保持一致（`imagePath` + `segments`）。
  /// 单张图重试后仍失败会整本失败，避免把缺图的书当成功落盘。
  /// 累计体积仍受 [AppConstants.maxBookPackageBytes] 约束。
  Future<void> _downloadImagesBook(
    BookIndexEntry entry,
    Directory dir,
    String downloadToken,
    void Function(int, int)? onProgress,
    DownloadCancelToken? cancelToken,
  ) async {
    final bookUrl = entry.bookUrl!;
    final bookBytes = await _downloadBytes(
      bookUrl,
      cancelToken: cancelToken,
      attempts: 2,
    );
    final decoded = jsonDecode(utf8.decode(bookBytes));
    if (decoded is! Map) {
      throw BookPackageException('book.json 格式不正确');
    }
    final book = Map<String, dynamic>.from(decoded);

    final rawPages = book['pages'];
    if (rawPages is! List || rawPages.isEmpty) {
      throw BookPackageException('book.json 里没有页面');
    }

    final title = _nonEmptyString(book['title']) ?? entry.title;
    final coverName = _nonEmptyString(book['cover']);
    final category = entry.category ?? _nonEmptyString(book['category']);
    final imageDir = _versionedImageDir(dir, entry, downloadToken);
    await imageDir.create(recursive: true);

    String? coverPath;
    final coverUrl = _resolveCoverUrl(entry, coverName);
    if (coverUrl != null) {
      final coverFileName = _coverFileName(coverName, coverUrl);
      try {
        final coverBytes = await _downloadBytes(
          coverUrl,
          cancelToken: cancelToken,
          attempts: 2,
          timeout: const Duration(seconds: 45),
        );
        await _validateImageBytes(coverBytes, coverFileName);
        final coverFile = File('${imageDir.path}/$coverFileName');
        await coverFile.writeAsBytes(coverBytes);
        coverPath = coverFile.path;
      } on DownloadCancelledException {
        rethrow;
      } catch (err) {
        debugPrint('[Books] 封面下载失败，改用第一页图片: $err');
      }
    }

    final indexedPages = rawPages.whereType<Map>().toList();
    final orderedPages = <({int number, Map page})>[
      for (var index = 0; index < indexedPages.length; index++)
        (
          number: _pageNumber(indexedPages[index]) ?? index + 1,
          page: indexedPages[index],
        ),
    ]..sort((left, right) => left.number.compareTo(right.number));

    final pages = <Map<String, dynamic>>[];
    var totalChars = 0;
    var totalBytes = 0;
    String? firstImagePath;

    for (var index = 0; index < orderedPages.length; index++) {
      final raw = orderedPages[index].page;
      final pageNumber = orderedPages[index].number;
      final text = _pageText(raw);
      final imageName =
          _nonEmptyString(raw['image']) ?? _nonEmptyString(raw['imagePath']);

      String? imagePath;
      if (imageName != null) {
        final bytes = await _downloadPageImage(
          _resolveRelativeUrl(bookUrl, imageName),
          imageName,
          cancelToken,
        );
        totalBytes += bytes.length;
        if (totalBytes > AppConstants.maxBookPackageBytes) {
          throw BookPackageException('图片累计体积超出限制');
        }
        final file = File(
          '${imageDir.path}/${_safeSegment(imageName.split('/').last)}',
        );
        await file.writeAsBytes(bytes);
        imagePath = file.path;
        firstImagePath ??= imagePath;
      }

      if (text.isEmpty && imagePath == null) {
        onProgress?.call(index + 1, orderedPages.length);
        continue;
      }
      totalChars += text.length;
      pages.add({
        'id': 'p$pageNumber',
        'imagePath': imagePath,
        'hasImage': imageName != null,
        'segments': text.isEmpty
            ? const <Map<String, dynamic>>[]
            : <Map<String, dynamic>>[
                {'id': 's$pageNumber', 'text': text},
              ],
      });
      onProgress?.call(index + 1, orderedPages.length);
    }

    if (pages.isEmpty) {
      throw BookPackageException('book.json 解析后没有任何页面');
    }

    final meta = {
      'id': entry.id,
      'title': title,
      'coverPath': coverPath ?? firstImagePath ?? '',
      'mode': 'pictureBook',
      'estimatedMinutes': entry.estimatedMinutes ??
          (totalChars / 300).ceil().clamp(1, 60).toInt(),
      if (category != null) 'category': category,
      if (entry.updatedAt != null) 'updatedAt': entry.updatedAt,
      'pages': pages,
    };
    await File('${dir.path}/$_metaFileName')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(meta));
  }

  /// 单张内页图下载：网络失败或图片校验失败都重试，最终仍失败则整本失败
  Future<Uint8List> _downloadPageImage(
    String url,
    String imageName,
    DownloadCancelToken? cancelToken,
  ) async {
    Object? lastError;
    StackTrace? lastStack;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        if (cancelToken?.isCancelled ?? false) {
          throw DownloadCancelledException();
        }
      }
      try {
        final bytes = await _downloadBytes(
          url,
          cancelToken: cancelToken,
          timeout: const Duration(seconds: 45),
        );
        await _validateImageBytes(bytes, imageName);
        return bytes;
      } on DownloadCancelledException {
        rethrow;
      } catch (err, stack) {
        lastError = err;
        lastStack = stack;
        debugPrint('[Books] 页面图片失败（第 ${attempt + 1}/3 次）: $imageName ($err)');
      }
    }
    Error.throwWithStackTrace(
      lastError ?? BookPackageException('页面图片下载失败: $imageName'),
      lastStack ?? StackTrace.current,
    );
  }

  /// 图片字节校验：非空 + 常见图片头 + 真正解码一次
  Future<void> _validateImageBytes(Uint8List bytes, String name) async {
    if (bytes.isEmpty) {
      throw BookPackageException('页面图片为空: $name');
    }
    if (!_looksLikeImage(bytes)) {
      throw BookPackageException('页面图片格式不正确: $name');
    }
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } catch (_) {
      throw BookPackageException('页面图片无法解码: $name');
    } finally {
      codec?.dispose();
    }
  }

  bool _looksLikeImage(Uint8List bytes) {
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x45 && // E
        bytes[10] == 0x42 && // B
        bytes[11] == 0x50) {
      return true; // WEBP
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true; // PNG
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true; // JPEG
    }
    return false;
  }

  /// 页面正文：优先 `text`，兼容旧数据里按段存放的 `segments`
  String _pageText(Map page) {
    final direct = _nonEmptyString(page['text']);
    if (direct != null) return direct;
    final segments = page['segments'];
    if (segments is! List) return '';
    final buffer = StringBuffer();
    for (final segment in segments) {
      if (segment is! Map) continue;
      final text = _nonEmptyString(segment['text']);
      if (text != null) buffer.write(text);
    }
    return buffer.toString();
  }

  String? _resolveCoverUrl(BookIndexEntry entry, String? coverName) {
    final indexed = entry.coverPath;
    if (indexed.startsWith('http://') || indexed.startsWith('https://')) {
      return indexed;
    }
    final base = entry.bookUrl;
    if (base == null) return null;
    final relative = coverName ?? indexed;
    if (relative.isEmpty) return null;
    return _resolveRelativeUrl(base, relative);
  }

  String _resolveRelativeUrl(String base, String relative) {
    if (relative.startsWith('http://') || relative.startsWith('https://')) {
      return relative;
    }
    final uri = Uri.parse(base);
    final slash = uri.path.lastIndexOf('/');
    final dirPath = slash >= 0 ? uri.path.substring(0, slash + 1) : '/';
    final path = relative.startsWith('/') ? relative : '$dirPath$relative';
    return '${uri.origin}$path';
  }

  String _coverFileName(String? coverName, String url) {
    var name = coverName?.split('/').last ?? '';
    if (name.isEmpty) {
      name = Uri.parse(url).path.split('/').last;
    }
    if (name.isEmpty || !_imageFilePattern.hasMatch(name)) {
      return 'cover.webp';
    }
    return _safeSegment(name);
  }

  int? _pageNumber(Map page) {
    final value = page['page'];
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<Uint8List> _downloadBytes(
    String url, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
    int attempts = 1,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    Object? lastError;
    StackTrace? lastStack;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        if (cancelToken?.isCancelled ?? false) {
          throw DownloadCancelledException();
        }
      }
      try {
        return await _downloadBytesOnce(
          url,
          onProgress: onProgress,
          cancelToken: cancelToken,
          timeout: timeout,
        );
      } on DownloadCancelledException {
        rethrow;
      } catch (err, stack) {
        lastError = err;
        lastStack = stack;
        debugPrint('[Books] 下载失败（第 ${attempt + 1}/$attempts 次）: $url ($err)');
      }
    }
    Error.throwWithStackTrace(
      lastError ?? BookPackageException('下载失败: $url'),
      lastStack ?? StackTrace.current,
    );
  }

  Future<Uint8List> _downloadBytesOnce(
    String url, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
    required Duration timeout,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw DownloadCancelledException();
    }
    final client = http.Client();
    try {
      final response =
          await client.send(http.Request('GET', Uri.parse(url))).timeout(
                timeout,
              );
      if (response.statusCode != 200) {
        throw BookPackageException('下载失败: HTTP ${response.statusCode}');
      }
      final total = response.contentLength ?? 0;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in response.stream) {
        if (cancelToken?.isCancelled ?? false) {
          throw DownloadCancelledException();
        }
        received += chunk.length;
        if (received > AppConstants.maxBookPackageBytes) {
          throw BookPackageException('文件体积超出限制');
        }
        builder.add(chunk);
        onProgress?.call(received, total);
      }
      return builder.takeBytes();
    } finally {
      client.close();
    }
  }

  Future<void> _writeSourceFile(BookIndexEntry entry, Directory dir) async {
    final data = {
      'id': entry.id,
      'updatedAt': entry.updatedAt,
      'sha256': entry.sha256,
      'importedAt': DateTime.now().toIso8601String(),
    };
    await File('${dir.path}/$_sourceFileName').writeAsString(jsonEncode(data));
  }
}
