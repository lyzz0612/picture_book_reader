import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../core/constants.dart';
import '../models/book.dart';
import '../models/book_index_entry.dart';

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
/// 支持两种包：
/// - 文字版：单个 book JSON（字段与内置 meta.json 一致）
/// - 绘本版：storybloom 导出的社交分享包 ZIP（images/page-NN.png + story-bilingual.txt）
class RemoteBookService {
  RemoteBookService._();
  static final RemoteBookService instance = RemoteBookService._();

  static const String _metaFileName = 'meta.json';
  static const String _sourceFileName = '.source.json';
  static const String _imagesDirName = 'images';

  static final RegExp _pageImagePattern =
      RegExp(r'^page[-_](\d+)\.(png|jpe?g|webp)$', caseSensitive: false);
  static final RegExp _pageBlockPattern =
      RegExp(r'^page\s*(\d+)$', caseSensitive: false);
  static final RegExp _zhPrefixPattern = RegExp(r'^中文\s*[:：]\s?');

  Directory? _rootDir;

  /// 索引所在目录（.../picture-book/books）
  String get _indexDirUrl {
    final url = AppConstants.booksIndexUrl;
    final index = url.lastIndexOf('/');
    return index > 0 ? url.substring(0, index) : url;
  }

  /// 书内相对路径的基地址（.../picture-book）
  String get _contentBaseUrl {
    final dir = _indexDirUrl;
    return dir.endsWith('/books')
        ? dir.substring(0, dir.length - '/books'.length)
        : dir;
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
      final metaFile = File('${entity.path}/$_metaFileName');
      if (!await metaFile.exists()) continue;
      try {
        final json =
            jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
        final source = await _readSourceFile(entity);
        entries.add(BookIndexEntry.fromLocalMeta(
          json,
          metaPath: metaFile.path,
          updatedAt: source?['updatedAt'] as String?,
        ));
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
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// 下载并落盘一本书；完成后书会出现在 [listLocalEntries] 里
  Future<void> download(
    BookIndexEntry entry, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
  }) async {
    final dir = await _bookDir(entry.id);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);

    try {
      if (entry.mode == BookMode.pictureBook && entry.zipUrl != null) {
        await _downloadStorybloomPackage(
          entry,
          dir,
          onProgress,
          cancelToken,
        );
      } else if (entry.bookUrl != null) {
        await _downloadBookJson(entry, dir, onProgress, cancelToken);
      } else {
        throw BookPackageException('这本书没有可用的下载地址');
      }
      await _writeSourceFile(entry, dir);
    } catch (err) {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      rethrow;
    }
  }

  Future<void> deleteLocalBook(String id) async {
    final dir = await _bookDir(id);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  Future<bool> isDownloaded(String id) async {
    final dir = await _bookDir(id);
    return File('${dir.path}/$_metaFileName').exists();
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
    void Function(int, int)? onProgress,
    DownloadCancelToken? cancelToken,
  ) async {
    final bytes = await _downloadBytes(
      entry.bookUrl!,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    json['id'] = entry.id;
    final title = json['title'];
    if (title is! String || title.trim().isEmpty) {
      json['title'] = entry.title;
    }

    await _localizeAssets(json, dir, cancelToken);

    await File('${dir.path}/$_metaFileName')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(json));
  }

  /// 把 book JSON 里的 asset 相对路径换成下载后的本地绝对路径
  Future<void> _localizeAssets(
    Map<String, dynamic> json,
    Directory dir,
    DownloadCancelToken? cancelToken,
  ) async {
    Future<void> localizeKey(Map<String, dynamic> target, String key) async {
      final value = target[key];
      if (value is! String || value.isEmpty) return;
      if (value.startsWith('http://') ||
          value.startsWith('https://') ||
          value.startsWith('/')) {
        return;
      }
      final local = await _downloadRelativeAsset(value, dir, cancelToken);
      if (local != null) {
        target[key] = local.path;
      } else {
        target[key] = '$_contentBaseUrl/$value';
      }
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

  Future<File?> _downloadRelativeAsset(
    String relativePath,
    Directory dir,
    DownloadCancelToken? cancelToken,
  ) async {
    try {
      final bytes = await _downloadBytes(
        '$_contentBaseUrl/$relativePath',
        cancelToken: cancelToken,
      );
      final target = File(
        '${dir.path}/$_imagesDirName/${relativePath.split('/').last}',
      );
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes);
      return target;
    } on DownloadCancelledException {
      rethrow;
    } catch (err) {
      debugPrint('[Books] 封面下载失败，退回远端地址: $relativePath ($err)');
      return null;
    }
  }

  /// 绘本版：storybloom 社交分享包
  Future<void> _downloadStorybloomPackage(
    BookIndexEntry entry,
    Directory dir,
    void Function(int, int)? onProgress,
    DownloadCancelToken? cancelToken,
  ) async {
    final bytes = await _downloadBytes(
      entry.zipUrl!,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    final expectedSha = entry.sha256;
    if (expectedSha != null && expectedSha.isNotEmpty) {
      final actual = sha256.convert(bytes).toString();
      if (actual != expectedSha.toLowerCase()) {
        throw BookPackageException('文件校验失败');
      }
    }

    final archive = ZipDecoder().decodeBytes(bytes);
    final images = <int, Uint8List>{};
    String? storyText;
    var totalBytes = 0;

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = file.name.replaceAll('\\', '/');
      if (name.startsWith('/') || name.contains('..')) continue;
      final content = file.content as List<int>;
      totalBytes += content.length;
      if (totalBytes > AppConstants.maxBookPackageBytes) {
        throw BookPackageException('压缩包解压后体积超出限制');
      }
      final baseName = name.split('/').last;
      final imageMatch = _pageImagePattern.firstMatch(baseName);
      if (imageMatch != null) {
        final pageNumber = int.parse(imageMatch.group(1)!);
        images[pageNumber] = Uint8List.fromList(content);
        continue;
      }
      final lower = baseName.toLowerCase();
      if (lower.endsWith('.txt') && !lower.startsWith('readme')) {
        storyText ??= utf8.decode(content, allowMalformed: true);
      }
    }

    if (images.isEmpty) {
      throw BookPackageException('压缩包里没有找到页面图片');
    }
    if (storyText == null) {
      throw BookPackageException('压缩包里没有找到故事文本');
    }

    final parsed = _parseStorybloomText(storyText);
    if (parsed.texts.isEmpty) {
      throw BookPackageException('故事文本里没有找到分页信息');
    }

    final imageDir = Directory('${dir.path}/$_imagesDirName');
    await imageDir.create(recursive: true);

    final pages = <Map<String, dynamic>>[];
    var firstImagePath = '';
    final pageNumbers = parsed.texts.keys.toList()..sort();
    for (final pageNumber in pageNumbers) {
      final text = parsed.texts[pageNumber]!.trim();
      if (text.isEmpty) continue;
      String? imagePath;
      final imageBytes = images[pageNumber];
      if (imageBytes != null) {
        final fileName =
            'page-${pageNumber.toString().padLeft(2, '0')}.png';
        final file = File('${imageDir.path}/$fileName');
        await file.writeAsBytes(imageBytes);
        imagePath = file.path;
        if (firstImagePath.isEmpty) firstImagePath = file.path;
      }
      pages.add({
        'id': 'p$pageNumber',
        'imagePath': imagePath,
        'segments': [
          {'id': 's$pageNumber', 'text': text},
        ],
      });
    }

    if (pages.isEmpty) {
      throw BookPackageException('故事文本解析后没有任何页面');
    }

    final totalChars = parsed.texts.values.fold<int>(0, (sum, t) => sum + t.length);
    final meta = {
      'id': entry.id,
      'title': (parsed.title?.trim().isNotEmpty == true)
          ? parsed.title!.trim()
          : entry.title,
      'coverPath': firstImagePath,
      'mode': 'pictureBook',
      'estimatedMinutes': entry.estimatedMinutes ??
          (totalChars / 300).ceil().clamp(1, 60).toInt(),
      'pages': pages,
    };
    await File('${dir.path}/$_metaFileName')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(meta));
  }

  /// 解析 story-bilingual.txt：首行为书名，之后按空行分块，每块取「中文：」一行
  _StorybloomStory _parseStorybloomText(String raw) {
    final lines = raw
        .replaceFirst('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .split('\n');

    final blocks = <List<String>>[];
    var current = <String>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (current.isNotEmpty) {
          blocks.add(current);
          current = <String>[];
        }
      } else {
        current.add(trimmed);
      }
    }
    if (current.isNotEmpty) blocks.add(current);

    String? title;
    final texts = <int, String>{};
    for (final block in blocks) {
      final match = _pageBlockPattern.firstMatch(block.first);
      if (match == null) {
        title ??= block.first;
        continue;
      }
      final pageNumber = int.parse(match.group(1)!);
      for (final line in block.skip(1)) {
        if (_zhPrefixPattern.hasMatch(line)) {
          texts[pageNumber] = line.replaceFirst(_zhPrefixPattern, '');
          break;
        }
      }
    }
    return _StorybloomStory(title: title, texts: texts);
  }

  Future<Uint8List> _downloadBytes(
    String url, {
    void Function(int received, int total)? onProgress,
    DownloadCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw DownloadCancelledException();
    }
    final client = http.Client();
    try {
      final response =
          await client.send(http.Request('GET', Uri.parse(url))).timeout(
                const Duration(minutes: 5),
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

class _StorybloomStory {
  final String? title;
  final Map<int, String> texts;
  _StorybloomStory({required this.title, required this.texts});
}
