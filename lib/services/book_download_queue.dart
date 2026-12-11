import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/book_index_entry.dart';
import 'remote_book_service.dart';

/// 书架下载队列
///
/// - 进入书架后按顺序静默下载（一次一本），不打扰用户
/// - 用户点击某本时把它插到队首，并抢占正在进行的静默下载
/// - 正在进行的下载如果本身就是用户手动触发的，不会被打断
class BookDownloadQueue {
  BookDownloadQueue._();
  static final BookDownloadQueue instance = BookDownloadQueue._();

  final List<BookIndexEntry> _queue = [];
  final Set<String> _queuedIds = {};
  final Map<String, Completer<void>> _completers = {};
  final Map<String, void Function(int, int)> _progress = {};

  bool _running = false;
  String? _currentId;
  bool _currentManual = false;
  DownloadCancelToken? _token;

  /// 每完成一本自增，书架据此刷新列表
  final ValueNotifier<int> version = ValueNotifier<int>(0);

  bool isDownloading(String id) => _currentId == id;
  bool isQueued(String id) => _queuedIds.contains(id);

  /// 把远端未下载的书排进静默队列
  void seed(Iterable<BookIndexEntry> entries) {
    var added = false;
    for (final entry in entries) {
      if (entry.origin != BookOrigin.remote) continue;
      if (entry.id == _currentId || _queuedIds.contains(entry.id)) continue;
      _queue.add(entry);
      _queuedIds.add(entry.id);
      added = true;
    }
    if (added) unawaited(_pump());
  }

  /// 用户点击：插到队首并抢占静默下载，返回该书的下载结果
  Future<void> downloadNow(
    BookIndexEntry entry, {
    void Function(int received, int total)? onProgress,
  }) {
    if (onProgress != null) {
      _progress[entry.id] = onProgress;
    }
    if (_currentId == entry.id) {
      return _completerOf(entry.id).future;
    }
    if (!_currentManual) {
      _token?.cancel();
    }
    _queue.removeWhere((e) => e.id == entry.id);
    _queue.insert(0, entry);
    _queuedIds.add(entry.id);
    unawaited(_pump());
    return _completerOf(entry.id).future;
  }

  Completer<void> _completerOf(String id) =>
      _completers.putIfAbsent(id, () => Completer<void>());

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        final entry = _queue.removeAt(0);
        _queuedIds.remove(entry.id);
        final isManual = _completers.containsKey(entry.id);
        _currentId = entry.id;
        _currentManual = isManual;
        final token = DownloadCancelToken();
        _token = token;
        try {
          if (await RemoteBookService.instance.isDownloaded(entry.id)) {
            version.value++;
            _complete(entry.id);
            continue;
          }
          await RemoteBookService.instance.download(
            entry,
            cancelToken: token,
            onProgress: (received, total) {
              _progress[entry.id]?.call(received, total);
            },
          );
          version.value++;
          _complete(entry.id);
        } on DownloadCancelledException {
          // 被用户操作抢占，稍后重排到队尾
          _queue.add(entry);
          _queuedIds.add(entry.id);
        } catch (err) {
          debugPrint('[Books] 下载失败 ${entry.id}: $err');
          _completeError(entry.id, err);
        } finally {
          _currentId = null;
          _currentManual = false;
          _token = null;
          _progress.remove(entry.id);
        }
      }
    } finally {
      _running = false;
    }
  }

  void _complete(String id) {
    final completer = _completers.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _completeError(String id, Object error) {
    final completer = _completers.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
  }
}
