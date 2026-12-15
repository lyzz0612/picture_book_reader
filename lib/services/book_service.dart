import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/book.dart';
import '../models/book_index_entry.dart';
import 'remote_book_service.dart';

/// 书架加载服务
///
/// 三个来源合并成同一个列表：
/// - 内置：`assets/books/index.json`（离线兜底）
/// - 远端：R2 上由 Worker 生成的 `index.json`（同 id 覆盖内置，内容更新不必发版）
/// - 本地：已下载到设备的书（同 id 覆盖远端）
class BookService {
  BookService._();
  static final BookService instance = BookService._();

  static const String _indexPath = 'assets/books/index.json';

  List<BookIndexEntry>? _remoteCache;

  /// 读取书架索引；远端拉取失败时回退到上次缓存与内置书目
  ///
  /// [refreshRemote] 为 false 时只重新扫描本地，用于下载完成后刷新卡片。
  Future<List<BookIndexEntry>> loadIndex({bool refreshRemote = true}) async {
    final bundled = await _loadBundledIndex();
    final local = await RemoteBookService.instance.listLocalEntries();

    if (refreshRemote || _remoteCache == null) {
      try {
        _remoteCache = await RemoteBookService.instance.fetchIndex();
        debugPrint('[Books] 远端索引 ${_remoteCache!.length} 本');
      } catch (err) {
        debugPrint('[Books] 远端索引拉取失败，使用缓存: $err');
      }
    }

    final merged = <String, BookIndexEntry>{};
    for (final entry in bundled) {
      merged[entry.id] = entry;
    }
    for (final entry in _remoteCache ?? const <BookIndexEntry>[]) {
      merged[entry.id] = entry;
    }
    for (final entry in local) {
      merged[entry.id] = entry;
    }
    return merged.values.toList();
  }

  Future<List<BookIndexEntry>> _loadBundledIndex() async {
    final raw = await rootBundle.loadString(_indexPath);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return (json['books'] as List)
        .map((e) => BookIndexEntry.fromBundledJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 读取一本书的完整内容
  Future<Book> loadBook(BookIndexEntry entry) async {
    final raw = switch (entry.origin) {
      BookOrigin.bundled =>
        await rootBundle.loadString('assets/${entry.metaPath}'),
      BookOrigin.local =>
        await RemoteBookService.instance.loadLocalMetaRaw(entry),
      BookOrigin.remote =>
        throw BookPackageException('《${entry.title}》还没有下载到本地'),
    };
    return Book.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }
}
