import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/book.dart';
import '../models/book_index_entry.dart';
import '../models/json_value.dart';
import 'remote_book_service.dart';

/// 书架加载服务
///
/// 两个来源合并成同一个列表：
/// - 远端：R2 上由 Worker 生成的 `index.json`（书架的主数据源）
/// - 本地：已下载到设备的书（同 id 覆盖远端，卡片显示为可读）
///
/// 内置 `assets/books/index.json` 只在远端索引拉不到时兜底（纯离线场景），
/// 避免远端已删除的内置示例书继续出现在书架上。
class BookService {
  BookService._();
  static final BookService instance = BookService._();

  static const String _indexPath = 'assets/books/index.json';

  List<BookIndexEntry>? _remoteCache;

  /// 读取书架索引
  ///
  /// 远端索引可用时以远端为准；远端失败时回退到上次缓存，从未拉到过远端
  /// 索引（纯离线）才使用内置书目。本地已下载的书始终叠加。
  /// [refreshRemote] 为 false 时只重新扫描本地，用于下载完成后刷新卡片。
  Future<List<BookIndexEntry>> loadIndex({bool refreshRemote = true}) async {
    if (refreshRemote || _remoteCache == null) {
      try {
        final fetched = await RemoteBookService.instance.fetchIndex();
        if (fetched.isNotEmpty) {
          _remoteCache = fetched;
        }
        debugPrint('[Books] 远端索引 ${fetched.length} 本');
      } catch (err) {
        debugPrint('[Books] 远端索引拉取失败，使用缓存/内置书目: $err');
      }
    }

    final local = await RemoteBookService.instance.listLocalEntries();
    final remote = _remoteCache;
    final merged = <String, BookIndexEntry>{};

    if (remote != null && remote.isNotEmpty) {
      // 远端索引为准：不并入内置示例书，远端已删除的书不会再出现
      for (final entry in remote) {
        merged[entry.id] = entry;
      }
      // 已下载的书覆盖同 id 的远端条目，书架直接显示为可读；
      // 索引版本变化时标记 needsUpdate，交给下载队列重新下载覆盖；
      // 旧版本下载的 meta 没有 category，用远端索引补齐，避免掉进未分类
      for (final entry in local) {
        final remoteEntry = merged[entry.id];
        if (remoteEntry == null) continue;
        final remoteVersion = jsonString(remoteEntry.updatedAt);
        final stale = remoteVersion != null &&
            remoteVersion != jsonString(entry.updatedAt);
        if (stale) {
          merged[entry.id] = entry.updatingTo(remoteEntry);
        } else if (entry.category == null && remoteEntry.category != null) {
          merged[entry.id] = entry.withCategory(remoteEntry.category!);
        } else {
          merged[entry.id] = entry;
        }
      }
    } else {
      // 纯离线兜底：内置示例书 + 已下载的书
      for (final entry in await _loadBundledIndex()) {
        merged[entry.id] = entry;
      }
      for (final entry in local) {
        merged[entry.id] = entry;
      }
    }
    return merged.values.toList();
  }

  Future<List<BookIndexEntry>> _loadBundledIndex() async {
    try {
      final raw = await rootBundle.loadString(_indexPath);
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final books = decoded['books'];
      if (books is! List) return const [];
      return books
          .map(jsonMap)
          .whereType<Map<String, dynamic>>()
          .map(BookIndexEntry.tryFromBundledJson)
          .whereType<BookIndexEntry>()
          .toList();
    } catch (err) {
      debugPrint('[Books] 内置书目不可用: $err');
      return const [];
    }
  }

  /// 读取一本书的完整内容
  Future<Book> loadBook(BookIndexEntry entry) async {
    final raw = switch (entry.origin) {
      BookOrigin.bundled => await _loadBundledMeta(entry),
      BookOrigin.local =>
        await RemoteBookService.instance.loadLocalMetaRaw(entry),
      BookOrigin.remote =>
        throw BookPackageException('《${entry.title}》还没有下载到本地'),
    };
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw BookPackageException('《${entry.title}》内容格式不正确');
    }
    return Book.fromJson(jsonMap(decoded)!);
  }

  Future<String> _loadBundledMeta(BookIndexEntry entry) async {
    final metaPath = entry.metaPath;
    if (metaPath == null || metaPath.isEmpty) {
      throw BookPackageException('《${entry.title}》缺少内置书目路径');
    }
    return rootBundle.loadString('assets/$metaPath');
  }
}
